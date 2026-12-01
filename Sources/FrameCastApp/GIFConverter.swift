import AVFoundation
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns a finished recording into a looping GIF with ImageIO. No external tools are needed.
enum GIFConverter {
    enum ConversionError: LocalizedError {
        case unreadable, cannotWrite
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The recording could not be read for conversion."
            case .cannotWrite: return "The GIF could not be written."
            }
        }
    }

    /// GIFs are large; a lower frame rate and size keep them shareable.
    static let framesPerSecond = 15
    static let maxLongSide: CGFloat = 1200

    static func convert(_ source: URL, to destination: URL,
                        progress: @escaping (Double) -> Void,
                        completion: @escaping (Result<Void, Error>) -> Void) {
        Task.detached(priority: .userInitiated) {
            let result: Result<Void, Error>
            do {
                try await run(source, destination, progress)
                result = .success(())
            } catch {
                try? FileManager.default.removeItem(at: destination)
                result = .failure(error)
            }
            await MainActor.run { completion(result) }
        }
    }

    private static func run(_ source: URL, _ destination: URL, _ progress: @escaping (Double) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConversionError.unreadable }
        let duration = try await asset.load(.duration).seconds
        let size = try await track.load(.naturalSize)
        guard size.width > 0, size.height > 0, duration > 0 else { throw ConversionError.unreadable }
        let shrink = min(1, maxLongSide / max(size.width, size.height))
        let output = CGSize(width: (size.width * shrink).rounded(), height: (size.height * shrink).rounded())

        let reader = try AVAssetReader(asset: asset)
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else { throw ConversionError.unreadable }
        reader.add(trackOutput)
        guard reader.startReading() else { throw reader.error ?? ConversionError.unreadable }

        let totalFrames = max(1, Int((duration * Double(framesPerSecond)).rounded(.up)))
        try? FileManager.default.removeItem(at: destination)
        guard let gif = CGImageDestinationCreateWithURL(destination as CFURL, UTType.gif.identifier as CFString,
                                                        totalFrames, nil) else { throw ConversionError.cannotWrite }
        CGImageDestinationSetProperties(gif, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        /// Adds a picture shown from tick `start` until tick `end`.
        func add(_ image: CGImage, from start: Int, to end: Int) {
            // GIF delays are whole centiseconds; counting from the first tick keeps rounding from drifting.
            func centiseconds(_ tick: Int) -> Double { (Double(tick) * 100 / Double(framesPerSecond)).rounded() }
            let delay = (centiseconds(end) - centiseconds(start)) / 100
            CGImageDestinationAddImage(gif, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay],
            ] as CFDictionary)
        }

        var current: CMSampleBuffer?
        var upcoming = trackOutput.copyNextSampleBuffer()
        let firstTime = upcoming.map { CMSampleBufferGetPresentationTimeStamp($0).seconds } ?? 0
        // ImageIO keeps every added frame until the file is finalised, several megabytes each, so a
        // picture that holds still is added once with a longer delay rather than once per tick.
        var held: (image: CGImage, start: Int)?
        let rect = CGRect(origin: .zero, size: output)
        for index in 0..<totalFrames {
            // Decoded frames are autoreleased; without a pool per tick they pile up until the end.
            autoreleasepool {
                let time = firstTime + Double(index) / Double(framesPerSecond)
                var changed = false
                while let next = upcoming, current == nil || CMSampleBufferGetPresentationTimeStamp(next).seconds <= time {
                    current = next
                    upcoming = trackOutput.copyNextSampleBuffer()
                    changed = true
                }
                if changed, let current, let pixels = CMSampleBufferGetImageBuffer(current) {
                    let image = CIImage(cvPixelBuffer: pixels)
                        .transformed(by: CGAffineTransform(scaleX: shrink, y: shrink), highQualityDownsample: true)
                    // Recordings also hold a still screen as repeated frames, decoded with slight noise.
                    if let held, looksSame(image, as: held.image, in: rect) { return }
                    if let frame = FrameCompositor.context.createCGImage(image, from: rect, format: .RGBA8,
                                                                         colorSpace: FrameCompositor.colorSpace) {
                        if let held { add(held.image, from: held.start, to: index) }
                        held = (frame, index)
                    }
                }
            }
            if index % 15 == 0 { progress(Double(index) / Double(totalFrames)) }
        }
        if let held { add(held.image, from: held.start, to: totalFrames) }
        reader.cancelReading()
        guard CGImageDestinationFinalize(gif) else { throw ConversionError.cannotWrite }
        progress(1)
    }

    /// Whether `image` differs from the held frame by no more than video compression noise, a few
    /// levels per channel, which the GIF's 256-colour palette cannot show anyway.
    private static func looksSame(_ image: CIImage, as held: CGImage, in rect: CGRect) -> Bool {
        func encoded(_ image: CIImage) -> CIImage { image.applyingFilter("CILinearToSRGBToneCurve") }
        let difference = encoded(image).applyingFilter("CIDifferenceBlendMode", parameters: [
            kCIInputBackgroundImageKey: encoded(CIImage(cgImage: held)),
        ])
        let largest = difference.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
        var pixel = [UInt8](repeating: 0, count: 4)
        FrameCompositor.context.render(largest, toBitmap: &pixel, rowBytes: 4,
                                       bounds: CGRect(x: largest.extent.minX, y: largest.extent.minY, width: 1, height: 1),
                                       format: .RGBA8, colorSpace: nil)
        return max(pixel[0], pixel[1], pixel[2]) <= 6
    }
}
