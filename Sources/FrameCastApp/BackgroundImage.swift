import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture the user chose for the canvas background. Any aspect ratio works: it fills the
/// canvas and the overflowing edges are cropped, like a desktop picture.
final class BackgroundImage {
    let id: String
    let name: String
    let image: CGImage
    /// Whether the picture is light overall, so text over it can stay legible.
    let isLight: Bool
    private let ciImage: CIImage

    init(id: String, name: String, image: CGImage) {
        self.id = id
        self.name = name
        self.image = image
        self.ciImage = CIImage(cgImage: image)
        self.isLight = Self.averageLuminance(of: image) > 0.6
    }

    /// The picture scaled to fill `rect` and centred (Core Image coordinates).
    func filling(_ rect: CGRect) -> CIImage {
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return CIImage(color: .black).cropped(to: rect) }
        let scale = max(rect.width / extent.width, rect.height / extent.height)
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        return scaled
            .transformed(by: CGAffineTransform(translationX: rect.midX - scaled.extent.midX,
                                               y: rect.midY - scaled.extent.midY))
            .cropped(to: rect)
    }

    private static func averageLuminance(of image: CGImage) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (0.2126 * Double(pixel[0]) + 0.7152 * Double(pixel[1]) + 0.0722 * Double(pixel[2])) / 255
    }
}

/// What fills the canvas behind the device: a preset, a solid colour or the user's own picture.
struct Background {
    var backdrop: Backdrop
    var image: BackgroundImage?
    var color = RGBColor.defaultBackground

    func ciImage(in rect: CGRect) -> CIImage {
        switch backdrop {
        case .image where image != nil: return image!.filling(rect)
        case .color: return CIImage(color: CIColor(color: color.nsColor) ?? .black).cropped(to: rect)
        default: return backdrop.ciImage(in: rect)
        }
    }
}

/// Keeps one custom background picture in Application Support, remembered across launches.
enum BackgroundLibrary {
    private static let key = "backgroundImageFile"
    /// Large enough for 4K exports, small enough to composite every recorded frame.
    private static let maxPixelSize = 4096
    private static var cached: BackgroundImage?

    private static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("FrameCast/Backgrounds", isDirectory: true)
    }

    /// Main thread only.
    static var current: BackgroundImage? {
        guard let file = UserDefaults.standard.string(forKey: key) else { return nil }
        if let cached, cached.id == file { return cached }
        guard let source = CGImageSourceCreateWithURL(directory.appendingPathComponent(file) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        cached = BackgroundImage(id: file, name: displayName(file), image: image)
        return cached
    }

    /// Reads, orients and downsizes the picture off the main thread, then makes it the background.
    static func importImage(from url: URL, completion: @escaping (Result<BackgroundImage, Error>) -> Void) {
        let accessing = url.startAccessingSecurityScopedResource()
        DispatchQueue.global(qos: .userInitiated).async {
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let result = Result<BackgroundImage, Error> {
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                ]
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let file = "\(UUID().uuidString.prefix(8))-\(url.deletingPathExtension().lastPathComponent).png"
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let target = directory.appendingPathComponent(file)
                guard let destination = CGImageDestinationCreateWithURL(target as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                return BackgroundImage(id: file, name: displayName(file), image: image)
            }
            DispatchQueue.main.async {
                if case .success(let background) = result {
                    removeStoredFile()
                    cached = background
                    UserDefaults.standard.set(background.id, forKey: key)
                }
                completion(result)
            }
        }
    }

    static func remove() {
        removeStoredFile()
        cached = nil
        UserDefaults.standard.removeObject(forKey: key)
    }

    private static func removeStoredFile() {
        guard let file = UserDefaults.standard.string(forKey: key) else { return }
        try? FileManager.default.removeItem(at: directory.appendingPathComponent(file))
    }

    private static func displayName(_ file: String) -> String {
        String(file.drop(while: { $0 != "-" }).dropFirst())
    }
}
