import CoreGraphics
import Foundation
import ImageIO

/// Frame artwork the user supplies, such as Apple's official product bezels from
/// developer.apple.com/design/resources. The screen opening must be transparent.
final class CustomFrame {
    let id: String
    let name: String
    let image: CGImage
    /// Screen opening in image pixels, top-left origin.
    let hole: CGRect
    /// White, alpha-shaped mask the size of `hole`.
    let mask: CGImage

    enum AnalysisError: LocalizedError {
        case unreadable, unsupportedSize, noOpening
        var errorDescription: String? {
            switch self {
            case .unreadable: return "The image could not be read. Use a PNG with transparency."
            case .unsupportedSize: return "The image is too small or too large to use as a frame."
            case .noOpening: return "No transparent screen area found in the middle of the image."
            }
        }
    }

    init(id: String, name: String, image: CGImage) throws {
        self.id = id
        self.name = name
        self.image = image
        (hole, mask) = try Self.findOpening(in: image)
    }

    /// Flood-fills the transparent region around the image centre. It must not reach the
    /// image edge, otherwise it is the outside of the device rather than the screen.
    private static func findOpening(in image: CGImage) throws -> (CGRect, CGImage) {
        let width = image.width, height = image.height
        guard width >= 64, height >= 64, width * height <= 40_000_000 else { throw AnalysisError.unsupportedSize }
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw AnalysisError.unreadable }

        var region = [UInt8](repeating: 0, count: width * height)
        var minX = width, minY = height, maxX = 0, maxY = 0
        var reachedEdge = false
        rgba.withUnsafeBufferPointer { pixels in
            region.withUnsafeMutableBufferPointer { region in
                func open(_ index: Int) -> Bool { pixels[index * 4 + 3] < 128 }
                let centreY = height / 2
                var seed: Int?
                for offset in 0..<(width / 2) where seed == nil {
                    for x in [width / 2 - offset, width / 2 + offset] where open(centreY * width + x) {
                        seed = centreY * width + x
                        break
                    }
                }
                guard let seed else { reachedEdge = true; return }
                var stack = [seed]
                region[seed] = 255
                while let index = stack.popLast() {
                    let x = index % width, y = index / width
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                    if x == 0 || y == 0 || x == width - 1 || y == height - 1 { reachedEdge = true; continue }
                    for next in [index - 1, index + 1, index - width, index + width]
                    where region[next] == 0 && open(next) {
                        region[next] = 255
                        stack.append(next)
                    }
                }
            }
        }
        let area = (maxX - minX + 1) * (maxY - minY + 1)
        guard !reachedEdge, maxX > minX, area >= width * height / 10 else { throw AnalysisError.noOpening }

        // Grow the opening slightly so anti-aliased frame edges sit over picture, not background.
        let grow = 3
        let hole = CGRect(x: max(0, minX - grow), y: max(0, minY - grow),
                          width: min(width, maxX + grow + 1) - max(0, minX - grow),
                          height: min(height, maxY + grow + 1) - max(0, minY - grow))
        let holeWidth = Int(hole.width), holeHeight = Int(hole.height)
        let originX = Int(hole.minX), originY = Int(hole.minY)
        // Separable dilation: grow along rows, then along columns.
        var rows = [UInt8](repeating: 0, count: holeWidth * holeHeight)
        for y in 0..<holeHeight {
            let sourceRow = (y + originY) * width
            for x in 0..<holeWidth {
                let sourceX = x + originX
                for column in max(0, sourceX - grow)...min(width - 1, sourceX + grow)
                where region[sourceRow + column] != 0 {
                    rows[y * holeWidth + x] = 255
                    break
                }
            }
        }
        var maskBytes = [UInt8](repeating: 0, count: holeWidth * holeHeight * 4)
        for y in 0..<holeHeight {
            for x in 0..<holeWidth {
                for row in max(0, y - grow)...min(holeHeight - 1, y + grow) where rows[row * holeWidth + x] != 0 {
                    let offset = (y * holeWidth + x) * 4
                    maskBytes[offset] = 255; maskBytes[offset + 1] = 255
                    maskBytes[offset + 2] = 255; maskBytes[offset + 3] = 255
                    break
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(maskBytes) as CFData),
              let mask = CGImage(width: holeWidth, height: holeHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                                 bytesPerRow: holeWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                 provider: provider, decode: nil, shouldInterpolate: true,
                                 intent: .defaultIntent) else { throw AnalysisError.unreadable }
        return (hole, mask)
    }
}

/// Imported frames are copied into Application Support and remembered per device model.
enum FrameLibrary {
    private static let key = "frameImagesByModel"
    private static var cache: [String: CustomFrame] = [:]

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("FrameCast/Frames", isDirectory: true)
    }

    private static var assignments: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Main thread only.
    static func frame(forModel modelID: String) -> CustomFrame? {
        guard let file = assignments[modelID] else { return nil }
        if let cached = cache[file] { return cached }
        let url = directory.appendingPathComponent(file)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let frame = try? CustomFrame(id: file, name: displayName(file), image: image) else { return nil }
        cache[file] = frame
        return frame
    }

    /// Reads and analyses the image off the main thread, then records it for `modelID`.
    static func importFrame(from url: URL, forModel modelID: String,
                            completion: @escaping (Result<CustomFrame, Error>) -> Void) {
        let accessing = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let result = Result<CustomFrame, Error> {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CustomFrame.AnalysisError.unreadable }
                let file = "\(UUID().uuidString.prefix(8))-\(url.deletingPathExtension().lastPathComponent).\(url.pathExtension)"
                let frame = try CustomFrame(id: file, name: displayName(file), image: image)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: url, to: directory.appendingPathComponent(file))
                return frame
            }
            DispatchQueue.main.async {
                if case .success(let frame) = result {
                    cache[frame.id] = frame
                    assignments[modelID] = frame.id
                }
                completion(result)
            }
        }
    }

    static func removeFrame(forModel modelID: String) {
        guard let file = assignments[modelID] else { return }
        assignments[modelID] = nil
        cache[file] = nil
        if !assignments.values.contains(file) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
        }
    }

    private static func displayName(_ file: String) -> String {
        String(file.drop(while: { $0 != "-" }).dropFirst())
    }
}
