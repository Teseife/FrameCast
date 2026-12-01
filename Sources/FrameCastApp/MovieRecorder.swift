import AVFoundation
import CoreImage
import Foundation
import VideoToolbox

/// Writes composed frames and device audio. Every method must be called on the same serial queue.
final class MovieRecorder {
    enum RecorderError: LocalizedError {
        case cannotWrite, noFrames
        var errorDescription: String? {
            switch self {
            case .cannotWrite: return "The video writer could not be set up."
            case .noFrames: return "No video was received while recording."
            }
        }
    }

    let url: URL
    let canvasSize: CGSize
    let format: RecordingFormat
    /// WebM and GIF recordings are first written as a MOV, transparent when needed, then converted.
    let keepsAlpha: Bool

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var startTime: CMTime?
    private var lastVideoTime = CMTime.negativeInfinity
    private var lastPixelBuffer: CVPixelBuffer?

    init(canvasSize: CGSize, format: RecordingFormat, transparent: Bool,
         audioFormat: AudioStreamBasicDescription?) throws {
        self.canvasSize = canvasSize
        self.format = format
        let isMP4 = format == .mp4
        keepsAlpha = format == .webm || ((format == .mov || format == .gif) && transparent)
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("FrameCast-\(UUID().uuidString).\(isMP4 ? "mp4" : "mov")")
        writer = try AVAssetWriter(outputURL: url, fileType: isMP4 ? .mp4 : .mov)

        let width = Int(canvasSize.width), height = Int(canvasSize.height)
        // Roughly 0.12 bits per pixel at 60 fps; screen content compresses well.
        let bitRate = min(80_000_000, max(6_000_000, Int(Double(width * height) * 60 * 0.12)))
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoExpectedSourceFrameRateKey: 60,
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
        ]
        if keepsAlpha { compression[kVTCompressionPropertyKey_TargetQualityForAlpha as String] = 0.9 }
        let codec: AVVideoCodecType = isMP4 ? .h264 : (keepsAlpha ? .hevcWithAlpha : .hevc)
        if isMP4 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ])
        videoInput.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        guard writer.canAdd(videoInput) else { throw RecorderError.cannotWrite }
        writer.add(videoInput)

        if let audioFormat {
            let channels = max(1, min(2, Int(audioFormat.mChannelsPerFrame)))
            let sampleRate = audioFormat.mSampleRate > 0 ? audioFormat.mSampleRate : 48_000
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: channels,
                AVSampleRateKey: sampleRate,
                AVEncoderBitRateKey: channels == 2 ? 192_000 : 128_000,
            ])
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            } else {
                audioInput = nil
            }
        } else {
            audioInput = nil
        }
        guard writer.startWriting() else { throw writer.error ?? RecorderError.cannotWrite }
    }

    func appendVideo(_ image: CIImage, at time: CMTime) {
        guard time.isValid, time > lastVideoTime, writer.status == .writing else { return }
        if startTime == nil {
            writer.startSession(atSourceTime: time)
            startTime = time
        }
        guard videoInput.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        let bounds = CGRect(origin: .zero, size: canvasSize)
        // MP4 has no alpha channel, so transparent areas are flattened onto black.
        let output = keepsAlpha ? image : image.composited(over: CIImage(color: .black).cropped(to: bounds))
        FrameCompositor.context.render(output, to: buffer, bounds: bounds, colorSpace: FrameCompositor.colorSpace)
        if adaptor.append(buffer, withPresentationTime: time) {
            lastVideoTime = time
            lastPixelBuffer = buffer
        }
    }

    func appendAudio(_ sampleBuffer: CMSampleBuffer) {
        guard let audioInput, let startTime, writer.status == .writing,
              CMSampleBufferGetPresentationTimeStamp(sampleBuffer) >= startTime,
              audioInput.isReadyForMoreMediaData else { return }
        audioInput.append(sampleBuffer)
    }

    /// Holds the last picture until `time`, so a still screen at the end is not cut off.
    func finish(at time: CMTime, completion: @escaping (Result<URL, Error>) -> Void) {
        guard startTime != nil, writer.status == .writing else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            completion(.failure(writer.error ?? RecorderError.noFrames))
            return
        }
        if let lastPixelBuffer, time.isValid, time > lastVideoTime, videoInput.isReadyForMoreMediaData,
           adaptor.append(lastPixelBuffer, withPresentationTime: time) {
            lastVideoTime = time
        }
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        writer.endSession(atSourceTime: lastVideoTime)
        writer.finishWriting { [writer, url] in
            if writer.status == .completed {
                completion(.success(url))
            } else {
                try? FileManager.default.removeItem(at: url)
                completion(.failure(writer.error ?? RecorderError.cannotWrite))
            }
        }
    }
}

/// Converts a transparent MOV into a transparent WebM with ffmpeg: the one bundled in the app
/// (built by tools/build-ffmpeg.sh), or else a locally installed one.
enum WebMConverter {
    enum ConversionError: LocalizedError {
        case missingFFmpeg, unreadable, failed(String)
        var errorDescription: String? {
            switch self {
            case .missingFFmpeg: return "This copy of FrameCast doesn't include ffmpeg, which WebM needs. Install it with: brew install ffmpeg"
            case .unreadable: return "The recording could not be read for conversion."
            case .failed(let detail): return "ffmpeg could not create the WebM. \(detail)"
            }
        }
    }

    /// The bundled copy first, so WebM works without Homebrew and always gets the build we tested.
    static let ffmpegURL: URL? = {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg")
        let installed = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg"]
            .map(URL.init(fileURLWithPath:))
        return ([bundled] + installed).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()

    static var isAvailable: Bool { ffmpegURL != nil }

    static func convert(_ source: URL, to destination: URL, framesPerSecond: Int = 30,
                        progress: @escaping (Double) -> Void,
                        completion: @escaping (Result<Void, Error>) -> Void) {
        Task.detached(priority: .userInitiated) {
            let result: Result<Void, Error>
            do {
                try await run(source, destination, framesPerSecond, progress)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            await MainActor.run { completion(result) }
        }
    }

    private static func run(_ source: URL, _ destination: URL, _ fps: Int,
                            _ progress: @escaping (Double) -> Void) async throws {
        guard let ffmpegURL else { throw ConversionError.missingFFmpeg }
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConversionError.unreadable }
        let duration = try await asset.load(.duration).seconds
        let size = try await track.load(.naturalSize)
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0, duration > 0 else { throw ConversionError.unreadable }

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ConversionError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ConversionError.unreadable }

        try? FileManager.default.removeItem(at: destination)
        let process = Process()
        process.executableURL = ffmpegURL
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-y",
            "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(width)x\(height)", "-framerate", "\(fps)", "-i", "pipe:0",
            "-i", source.path,
            "-map", "0:v:0", "-map", "1:a:0?",
            "-vf", "scale=out_color_matrix=bt709:out_range=tv",
            "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv",
            "-c:v", "libvpx-vp9", "-pix_fmt", "yuva420p", "-b:v", "0", "-crf", "30",
            "-row-mt", "1", "-deadline", "good", "-cpu-used", "4", "-auto-alt-ref", "0",
            "-c:a", "libopus", "-b:a", "128k", "-shortest",
            destination.path,
        ]
        let input = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        // Drain stderr continuously so ffmpeg never blocks on a full pipe.
        let errorText = Task.detached { String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }

        let bytesPerRow = width * 4
        var frameBytes = Data(count: bytesPerRow * height)
        var current: CMSampleBuffer?
        var upcoming = output.copyNextSampleBuffer()
        let firstTime = upcoming.map { CMSampleBufferGetPresentationTimeStamp($0).seconds } ?? 0
        let totalFrames = max(1, Int((duration * Double(fps)).rounded(.up)))
        var writeError: Error?

        for index in 0..<totalFrames {
            let time = firstTime + Double(index) / Double(fps)
            var changed = false
            while let next = upcoming, current == nil || CMSampleBufferGetPresentationTimeStamp(next).seconds <= time {
                current = next
                upcoming = output.copyNextSampleBuffer()
                changed = true
            }
            if changed, let current, let pixels = CMSampleBufferGetImageBuffer(current) {
                // ffmpeg's bgra is straight alpha; Core Image renders premultiplied by default.
                // Pass values through untouched; colour matching here would shift mid-tones.
                let image = CIImage(cvPixelBuffer: pixels, options: [.colorSpace: NSNull()]).unpremultiplyingAlpha()
                frameBytes.withUnsafeMutableBytes { bytes in
                    FrameCompositor.context.render(image, toBitmap: bytes.baseAddress!, rowBytes: bytesPerRow,
                                                   bounds: CGRect(x: 0, y: 0, width: width, height: height),
                                                   format: .BGRA8, colorSpace: nil)
                }
            }
            do {
                try input.fileHandleForWriting.write(contentsOf: frameBytes)
            } catch {
                writeError = error
                break
            }
            if index % 15 == 0 { progress(Double(index) / Double(totalFrames)) }
        }
        reader.cancelReading()
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
        let detail = await errorText.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, writeError == nil else {
            try? FileManager.default.removeItem(at: destination)
            throw ConversionError.failed(detail.isEmpty ? (writeError?.localizedDescription ?? "") : detail)
        }
        progress(1)
    }
}
