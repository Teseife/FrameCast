import AppKit
import CoreImage
import Foundation

enum Backdrop: String, CaseIterable, Identifiable {
    case ink = "Ink"
    case fog = "Fog"
    case linen = "Linen"
    case dusk = "Dusk"
    case aurora = "Aurora"
    case sunset = "Sunset"
    case ocean = "Ocean"
    case blossom = "Blossom"
    case greenScreen = "Green screen"
    case transparent = "Transparent"
    /// One solid colour the user picks.
    case color = "Colour"
    /// The user's own picture, kept by `BackgroundLibrary`.
    case image = "Image"
    var id: String { rawValue }

    var colors: (NSColor, NSColor) {
        switch self {
        case .ink, .image: return (NSColor(srgbRed: 0.065, green: 0.073, blue: 0.09, alpha: 1),
                           NSColor(srgbRed: 0.18, green: 0.205, blue: 0.24, alpha: 1))
        case .fog: return (NSColor(srgbRed: 0.73, green: 0.77, blue: 0.80, alpha: 1),
                           NSColor(srgbRed: 0.94, green: 0.95, blue: 0.94, alpha: 1))
        case .linen: return (NSColor(srgbRed: 0.86, green: 0.79, blue: 0.71, alpha: 1),
                             NSColor(srgbRed: 0.96, green: 0.94, blue: 0.89, alpha: 1))
        case .dusk: return (NSColor(srgbRed: 0.16, green: 0.13, blue: 0.30, alpha: 1),
                            NSColor(srgbRed: 0.55, green: 0.33, blue: 0.47, alpha: 1))
        case .greenScreen: return (NSColor(srgbRed: 0, green: 0.69, blue: 0.25, alpha: 1),
                                   NSColor(srgbRed: 0, green: 0.69, blue: 0.25, alpha: 1))
        case .color: return (NSColor(srgbRed: 0.27, green: 0.33, blue: 0.45, alpha: 1),
                             NSColor(srgbRed: 0.27, green: 0.33, blue: 0.45, alpha: 1))
        case .transparent: return (.clear, .clear)
        case .aurora, .sunset, .ocean, .blossom:
            let base = wallpaper?.baseColor ?? .black
            return (base, base)
        }
    }

    var isLight: Bool { self == .fog || self == .linen || self == .blossom }

    /// The soft colour wash behind this backdrop, if it is one of the wallpapers.
    var wallpaper: Wallpaper? {
        switch self {
        case .aurora:
            return Wallpaper(base: 0x0B1026, glows: [
                Glow(x: 0.15, y: 0.20, radius: 0.55, color: 0x12C2B0),
                Glow(x: 0.85, y: 0.25, radius: 0.60, color: 0x6A3DE8),
                Glow(x: 0.60, y: 0.95, radius: 0.60, color: 0xD6308F),
                Glow(x: 0.10, y: 0.90, radius: 0.50, color: 0x2456E6),
            ])
        case .sunset:
            return Wallpaper(base: 0x2B0F3A, glows: [
                Glow(x: 0.20, y: 0.15, radius: 0.60, color: 0xFF8A3D),
                Glow(x: 0.85, y: 0.30, radius: 0.60, color: 0xFF3D7F),
                Glow(x: 0.75, y: 0.95, radius: 0.60, color: 0x7A2BD9),
                Glow(x: 0.10, y: 0.85, radius: 0.50, color: 0xFFC24B),
            ])
        case .ocean:
            return Wallpaper(base: 0x06213F, glows: [
                Glow(x: 0.20, y: 0.20, radius: 0.60, color: 0x27D3E6),
                Glow(x: 0.85, y: 0.20, radius: 0.60, color: 0x2F6BFF),
                Glow(x: 0.80, y: 0.95, radius: 0.65, color: 0x3B2BBF),
                Glow(x: 0.10, y: 0.90, radius: 0.50, color: 0x14B8A6),
            ])
        case .blossom:
            return Wallpaper(base: 0xFBEFF2, glows: [
                Glow(x: 0.15, y: 0.15, radius: 0.60, color: 0xFFC9A8),
                Glow(x: 0.90, y: 0.25, radius: 0.60, color: 0xFFB3D1),
                Glow(x: 0.80, y: 0.95, radius: 0.60, color: 0xCDB8FF),
                Glow(x: 0.10, y: 0.90, radius: 0.50, color: 0xB5E3FF),
            ])
        default:
            return nil
        }
    }

    /// Top-left to bottom-right gradient filling `rect` (Core Image coordinates).
    func ciImage(in rect: CGRect) -> CIImage {
        guard self != .transparent else { return CIImage(color: .clear).cropped(to: rect) }
        if let wallpaper { return wallpaper.ciImage(in: rect) }
        let (start, end) = colors
        let gradient = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: rect.minX, y: rect.maxY),
            "inputPoint1": CIVector(x: rect.maxX, y: rect.minY),
            "inputColor0": CIColor(color: start) ?? .black,
            "inputColor1": CIColor(color: end) ?? .black,
        ])?.outputImage ?? CIImage(color: .black)
        return gradient.cropped(to: rect)
    }
}

/// A soft patch of colour. Position and radius are fractions of the canvas, y down.
struct Glow {
    var x: CGFloat
    var y: CGFloat
    var radius: CGFloat
    var color: UInt32
}

/// Patches of colour melting into each other over a base colour, drawn fresh at any size. They
/// stretch with the canvas, so the preview and every output shape show the same wash.
struct Wallpaper {
    var base: UInt32
    var glows: [Glow]

    private static let unit: CGFloat = 1000
    /// How far the grain darkens a pixel. Just enough to stop large gradients showing bands.
    private static let grain: CGFloat = 0.02

    var baseColor: NSColor {
        NSColor(srgbRed: CGFloat((base >> 16) & 0xFF) / 255, green: CGFloat((base >> 8) & 0xFF) / 255,
                blue: CGFloat(base & 0xFF) / 255, alpha: 1)
    }

    func ciImage(in rect: CGRect) -> CIImage {
        var image = CIImage(color: Self.color(base, alpha: 1))
        for glow in glows {
            let patch = CIFilter(name: "CIGaussianGradient", parameters: [
                "inputCenter": CIVector(x: glow.x * Self.unit, y: (1 - glow.y) * Self.unit),
                "inputRadius": glow.radius * Self.unit,
                "inputColor0": Self.color(glow.color, alpha: 1),
                "inputColor1": Self.color(glow.color, alpha: 0),
            ])?.outputImage
            if let patch { image = patch.composited(over: image) }
        }
        let wash = image
            .transformed(by: CGAffineTransform(scaleX: rect.width / Self.unit, y: rect.height / Self.unit))
            .transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
            .cropped(to: rect)
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return wash }
        let amount = Self.grain
        // The noise's alpha is random too, which would blow up its colours in the matrix below.
        return noise
            .cropped(to: rect)
            .settingAlphaOne(in: rect)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: amount, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: amount, w: 0),
                "inputBiasVector": CIVector(x: 1 - amount, y: 1 - amount, z: 1 - amount, w: 0),
            ])
            .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: wash])
    }

    /// A small copy for the canvas and swatches, stretched to fit them. Main thread only.
    static func preview(of backdrop: Backdrop) -> CGImage? {
        if let cached = previews[backdrop] { return cached }
        let rect = CGRect(x: 0, y: 0, width: 512, height: 512)
        guard let image = backdrop.wallpaper?.ciImage(in: rect),
              let bitmap = FrameCompositor.context.createCGImage(image, from: rect, format: .RGBA8,
                                                                 colorSpace: FrameCompositor.colorSpace) else { return nil }
        previews[backdrop] = bitmap
        return bitmap
    }

    private static var previews: [Backdrop: CGImage] = [:]

    private static func color(_ hex: UInt32, alpha: CGFloat) -> CIColor {
        CIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha, colorSpace: FrameCompositor.colorSpace) ?? .black
    }
}

extension FrameStyle {
    /// Frame draws the device. The others show the picture on its own, in its own shape.
    var title: String {
        switch self {
        case .device: return "Frame"
        case .screen: return "Rounded"
        case .clean: return "Plain"
        }
    }
}

/// Where the Screenshot workspace gets its picture.
enum ScreenshotSource: String, CaseIterable, Identifiable {
    case image = "Image"
    case device = "Phone"
    var id: String { rawValue }
}

extension DeviceFinish {
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    init(id: String, name: String, color: NSColor) {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        self.init(id: id, name: name, red: Double(srgb.redComponent), green: Double(srgb.greenComponent),
                  blue: Double(srgb.blueComponent))
    }
}

enum RecordingFormat: String, CaseIterable, Identifiable {
    case mov = "MOV"
    case mp4 = "MP4"
    case webm = "WebM"
    case gif = "GIF"
    var id: String { rawValue }

    var fileExtension: String { rawValue.lowercased() }

    var summary: String {
        switch self {
        case .mov: return "HEVC. Keeps transparency for Final Cut, Cap, Diffusion Studio and other editors."
        case .mp4: return "H.264. Plays everywhere. No transparency: a Transparent background records on black."
        case .webm: return "VP9. Keeps transparency in browsers, for web pages and HyperFrames. Uses ffmpeg."
        case .gif: return "Looping GIF at 15 fps for READMEs, docs and chat. No sound; at most 1200 px on the long side."
        }
    }
}

enum VideoSize: String, CaseIterable, Identifiable {
    case full = "Full"
    case half = "Half"
    var id: String { rawValue }
    var scale: CGFloat { self == .full ? 1 : 0.5 }
}

/// How strongly the device lifts off the background. Medium is the original look.
enum ShadowStrength: String, CaseIterable, Identifiable {
    case off = "Off"
    case soft = "Soft"
    case medium = "Medium"
    case strong = "Strong"
    var id: String { rawValue }

    /// Multiplies the frame's shadow opacity, blur and offset.
    var scale: CGFloat {
        switch self {
        case .off: return 0
        case .soft: return 0.6
        case .medium: return 1
        case .strong: return 1.45
        }
    }
}

/// The size of exported images and Device recordings: wrapped around the device, or a fixed
/// shape for a platform with the device centred inside it.
enum OutputSize: String, CaseIterable, Identifiable {
    case device = "Fit device"
    case landscape = "16:9"
    case portrait = "9:16"
    case square = "1:1"
    case social = "4:5"
    case appStore = "App Store"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .device: return "Fit to device"
        case .landscape: return "Landscape 16:9 · YouTube"
        case .portrait: return "Portrait 9:16 · Reels, Shorts, TikTok"
        case .square: return "Square 1:1"
        case .social: return "Portrait 4:5 · Instagram"
        case .appStore: return "App Store preview"
        }
    }

    /// Pixel size at full resolution, or nil to wrap the device and its padding.
    func pixelSize(deviceIsLandscape: Bool) -> CGSize? {
        switch self {
        case .device: return nil
        case .landscape: return CGSize(width: 3840, height: 2160)
        case .portrait: return CGSize(width: 2160, height: 3840)
        case .square: return CGSize(width: 2160, height: 2160)
        case .social: return CGSize(width: 1728, height: 2160)
        // App Store Connect's iPhone preview size; it is exact, so Half does not apply.
        case .appStore: return deviceIsLandscape ? CGSize(width: 1920, height: 886) : CGSize(width: 886, height: 1920)
        }
    }

    /// The Half video size scales every shape except the exact App Store size.
    func scale(for size: VideoSize) -> CGFloat { self == .appStore ? 1 : size.scale }
}

/// An sRGB colour stored as "r,g,b" so it can live in user defaults.
struct RGBColor: Equatable, RawRepresentable {
    var red: Double
    var green: Double
    var blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 3 else { return nil }
        self.init(red: parts[0], green: parts[1], blue: parts[2])
    }

    init(_ color: NSColor) {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        self.init(red: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent))
    }

    var rawValue: String { "\(red),\(green),\(blue)" }
    var nsColor: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
    var isLight: Bool { 0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.6 }

    static let defaultBackground = RGBColor(red: 0.27, green: 0.33, blue: 0.45)
}

struct FrameAppearance: Hashable {
    var style: FrameStyle
    var finish: DeviceFinish
    var showCutout: Bool
    var shadow: ShadowStrength = .medium
}

/// Everything needed to turn one screen image into a framed canvas.
struct RenderSettings: Equatable {
    var profile: DeviceProfile
    var customFrame: CustomFrame?
    var appearance: FrameAppearance
    var backdrop: Backdrop
    var backgroundImage: BackgroundImage?
    var backgroundColor = RGBColor.defaultBackground
    var padding: Double
    var outputSize: OutputSize = .device

    /// The picture is only used while the Image backdrop is chosen.
    var background: Background {
        Background(backdrop: backdrop, image: backdrop == .image ? backgroundImage : nil, color: backgroundColor)
    }

    static func == (lhs: RenderSettings, rhs: RenderSettings) -> Bool {
        lhs.profile == rhs.profile && lhs.customFrame?.id == rhs.customFrame?.id
            && lhs.appearance == rhs.appearance && lhs.backdrop == rhs.backdrop && lhs.padding == rhs.padding
            && lhs.background.image?.id == rhs.background.image?.id
            && lhs.backgroundColor == rhs.backgroundColor && lhs.outputSize == rhs.outputSize
    }
}

/// The shape of the View capture frame. Free takes whatever shape is dragged on the map.
enum FrameShape: String, CaseIterable, Identifiable {
    case free = "Free"
    case wide = "16:9"
    case square = "1:1"
    case social = "4:5"
    case tall = "9:16"
    var id: String { rawValue }

    var aspect: CGFloat? {
        switch self {
        case .free: return nil
        case .wide: return 16.0 / 9
        case .square: return 1
        case .social: return 4.0 / 5
        case .tall: return 9.0 / 16
        }
    }
}

/// What pictures and recordings include: everything, or exactly what the capture frame shows.
enum CaptureArea: String, CaseIterable, Identifiable {
    case device = "Device"
    case view = "View"
    var id: String { rawValue }
    var title: String { self == .device ? "Whole" : "View" }
}

struct RecordingOptions: Equatable {
    var format: RecordingFormat = .mov
    var size: VideoSize = .full
    var includeAudio = true
    var area: CaptureArea = .device
}

/// How the canvas currently shows the device, in points. View recordings follow it live.
struct ViewTransform: Equatable {
    var canvasSize: CGSize
    /// Points per layout unit, including zoom.
    var pointsPerUnit: CGFloat
    /// Offset of the device centre from the canvas centre, y down.
    var pan: CGSize
}

/// Choices remembered for each connected device (by capture unique ID) and for imported screenshots.
struct DeviceSettings: Codable, Equatable {
    /// A finish ID, or a finish name for settings saved before finishes had IDs.
    var finish: String?
    /// Nil means the model is detected from the screen resolution.
    var modelID: String?
    /// For an imported picture: iPhone or iPad, when that was chosen rather than read from its shape.
    var kind: DeviceKind?

    /// The settings every imported picture shares, as opposed to one connected device's.
    static let pictureKey = "screenshot"

    private static let key = "deviceSettings"

    static func load(for id: String) -> DeviceSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let all = try? JSONDecoder().decode([String: DeviceSettings].self, from: data) else { return DeviceSettings() }
        return all[id] ?? DeviceSettings()
    }

    func save(for id: String) {
        var all: [String: DeviceSettings] = [:]
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([String: DeviceSettings].self, from: data) { all = decoded }
        all[id] = self
        if let data = try? JSONEncoder().encode(all) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}
