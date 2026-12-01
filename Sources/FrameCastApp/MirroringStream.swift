import AppKit
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Video and sound of the phone, taken from the iPhone Mirroring window with ScreenCaptureKit.
/// The surface inside that window holds far more detail than the window shows, so asking for
/// the phone's own resolution gives a sharp picture at about 55 fps, even on a 1x display.
final class MirroringStream: NSObject, SCStreamOutput, SCStreamDelegate {
    enum StreamError: LocalizedError {
        case noWindow
        var errorDescription: String? { "iPhone Mirroring isn't open. Open it and unlock it, then try again." }
    }

    /// Both are called on the queue given to `start`.
    var onVideo: ((CMSampleBuffer) -> Void)?
    var onAudio: ((CMSampleBuffer) -> Void)?
    /// Called on the main thread when the picture's health changes. Stage Manager shrinks the
    /// window into its strip when another app comes forward on the same display.
    var onHealthChange: ((CaptureHealth) -> Void)?
    var onStop: ((Error?) -> Void)?

    private let lock = NSLock()
    private var stream: SCStream?
    /// Frames before this time are dropped, which covers Stage Manager's unhide animation.
    private var acceptFramesAfter = CFTimeInterval.infinity
    private var capturedSize = CGSize.zero
    private var windowID: CGWindowID = 0
    /// Judged from the picture, not from which app is in front. `nil` until the first check.
    private var health: CaptureHealth?
    /// The fill seen while the window was full size and in front.
    private var referenceFill: (width: Double, height: Double)?
    private var completeFrames = 0
    private static let healthEvery = 15
    private var activation: NSObjectProtocol?
    private var resizeTimer: DispatchSourceTimer?

    private static let settleAfterUnhide: CFTimeInterval = 1

    func start(on queue: DispatchQueue) async throws {
        stop()
        guard let window = MirroringWindow.current() else { throw StreamError.noWindow }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let target = content.windows.first(where: { $0.windowID == window.id }) else { throw StreamError.noWindow }
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: target),
                              configuration: Self.configuration(for: window.frame.size), delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try await stream.startCapture()
        lock.withLock {
            self.stream = stream
            capturedSize = window.frame.size
            windowID = window.id
            acceptFramesAfter = 0
            health = nil
            referenceFill = nil
            completeFrames = 0
        }
        watchVisibility()
        watchWindowSize(on: queue)
    }

    func stop() {
        let stopping = lock.withLock { () -> SCStream? in
            defer { stream = nil }
            acceptFramesAfter = .infinity
            health = nil
            return stream
        }
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        resizeTimer?.cancel()
        resizeTimer = nil
        stopping?.stopCapture { _ in }
    }

    private static func configuration(for window: CGSize) -> SCStreamConfiguration {
        let size = MirroringGeometry.captureSize(window: window)
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = MirroringGeometry.screenRect(window: window)
        configuration.width = Int(size.width)
        configuration.height = Int(size.height)
        configuration.scalesToFit = true
        // Without this the picture is limited to the display's own scale, which is soft on a 1x monitor.
        configuration.captureResolution = .best
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.queueDepth = 8
        configuration.capturesAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        return configuration
    }

    private func watchVisibility() {
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == MirroringWindow.bundleID else { return }
            // Coming back from Stage Manager's strip animates; frames during it are half-drawn.
            self.lock.withLock {
                if self.health != .live { self.acceptFramesAfter = CACurrentMediaTime() + Self.settleAfterUnhide }
            }
        }
    }

    /// The window changes shape when the phone rotates.
    private func watchWindowSize(on queue: DispatchQueue) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            guard let self, let window = MirroringWindow.current() else { return }
            let (stream, size) = self.lock.withLock { (self.stream, self.capturedSize) }
            guard let stream, window.frame.size != size else { return }
            self.lock.withLock {
                self.capturedSize = window.frame.size
                // The picture's shape changed with the phone, so the old reference no longer fits.
                self.referenceFill = nil
            }
            stream.updateConfiguration(Self.configuration(for: window.frame.size)) { error in
                if let error { NSLog("FrameCast: could not follow the Mirroring window: %@", error.localizedDescription) }
            }
        }
        resizeTimer = timer
        timer.resume()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        let accepting = lock.withLock { CACurrentMediaTime() >= acceptFramesAfter }
        guard accepting, sampleBuffer.isValid else { return }
        switch type {
        case .audio:
            onAudio?(sampleBuffer)
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let status = attachments.first?[.status] as? Int,
                  status == SCFrameStatus.complete.rawValue else { return }
            guard checkHealth(sampleBuffer) == .live else { return }
            onVideo?(sampleBuffer)
        default:
            break
        }
    }

    /// Judges every 15th complete frame and returns the health that applies to this one.
    private func checkHealth(_ sampleBuffer: CMSampleBuffer) -> CaptureHealth? {
        let (count, known, id) = lock.withLock { () -> (Int, CaptureHealth?, CGWindowID) in
            completeFrames += 1
            return (completeFrames, health, windowID)
        }
        guard known == nil || count % Self.healthEvery == 0,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return known }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return known }
        let thumbnail = FrameThumbnail(bgra: base.assumingMemoryBound(to: UInt8.self),
                                       width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels),
                                       bytesPerRow: CVPixelBufferGetBytesPerRow(pixels))
        let shortSide = MirroringWindow.listedShortSide(of: id).map(Double.init) ?? 0
        let (judged, changed) = lock.withLock { () -> (CaptureHealth, Bool) in
            if referenceFill == nil, health == nil, MirroringWindow.isFrontmost,
               thumbnail.fillWidth > 0, thumbnail.fillHeight > 0 {
                referenceFill = (thumbnail.fillWidth, thumbnail.fillHeight)
            }
            let judged = CaptureHealth.judge(fillWidth: thumbnail.fillWidth, fillHeight: thumbnail.fillHeight,
                                             referenceFill: referenceFill ?? (1, 1), listedShortSide: shortSide)
            defer { health = judged }
            return (judged, judged != health)
        }
        if changed { DispatchQueue.main.async { [weak self] in self?.onHealthChange?(judged) } }
        return judged
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        lock.withLock { if self.stream === stream { self.stream = nil } }
        onStop?(error)
    }
}
