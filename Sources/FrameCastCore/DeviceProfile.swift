import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Public physical facts about an Apple device front, used to draw an original frame in code.
/// Measurements are approximations derived from published screen resolutions, pixel densities
/// and body dimensions. No vendor artwork is involved. The built-in models live in
/// `DeviceCatalog.json`; see `DeviceCatalog` for adding or overriding them.
public struct DeviceProfile: Identifiable, Equatable, Hashable, Sendable {
    public enum Family: String, Codable, CaseIterable, Sendable { case iPhone, iPad }

    /// Dynamic Island or notch, measured in points.
    public struct Cutout: Codable, Equatable, Hashable, Sendable {
        public enum Shape: String, Codable, CaseIterable, Sendable {
            /// Pill floating below the top edge of the display.
            case island
            /// Attached to the top edge of the display.
            case notch
        }

        public var shape: Shape
        public var width: Double
        public var height: Double
        /// Gap between the top of the display and the island. Notches ignore it.
        public var top: Double
        /// Nil draws the usual shape: a full pill for an island, 62% of the height for a notch.
        public var cornerRadius: Double?

        public init(shape: Shape, width: Double, height: Double, top: Double = 0, cornerRadius: Double? = nil) {
            self.shape = shape
            self.width = width
            self.height = height
            self.top = top
            self.cornerRadius = cornerRadius
        }

        private enum CodingKeys: String, CodingKey { case shape, width, height, top, cornerRadius }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(shape: try values.decode(Shape.self, forKey: .shape),
                      width: try values.decode(Double.self, forKey: .width),
                      height: try values.decode(Double.self, forKey: .height),
                      top: try values.decodeIfPresent(Double.self, forKey: .top) ?? 0,
                      cornerRadius: try values.decodeIfPresent(Double.self, forKey: .cornerRadius))
        }
    }

    public enum Buttons: Equatable, Hashable, Sendable {
        /// Face ID iPhone. Action button replaces the mute switch on newer models.
        case phone(actionButton: Bool, cameraControl: Bool)
        /// Home-button iPhone.
        case classicPhone
        case tablet
    }

    public var id: String
    public var name: String
    public var family: Family
    /// Native portrait display size in pixels.
    public private(set) var pixelWidth: Int
    public private(set) var pixelHeight: Int
    /// Pixels per point.
    public var scale: Double
    /// Physical pixel density of `pixelWidth`/`pixelHeight`, used for true-to-life sizing.
    public var ppi: Double
    /// Display corner radius, points.
    public var cornerRadius: Double
    /// Distance from the display edge to the outside of the body at the sides, points.
    public var border: Double
    /// Visible metal band, points. Part of `border`.
    public var band: Double
    /// Additional border above and below the display on home-button devices, points.
    public var chin: Double
    public var cutout: Cutout?
    public var buttons: Buttons
    /// Finish IDs this model came in, first one first. Empty uses the catalog's default finishes.
    public var finishes: [String]
    /// For a custom model, the ID of the model it was made from, so it can be reset to it.
    public var basedOn: String?

    public var aspectRatio: Double { Double(pixelWidth) / Double(pixelHeight) }
    public var physicalScreenWidthMM: Double { Double(pixelWidth) / ppi * 25.4 }
    public var isGeneric: Bool { id.hasPrefix("generic") }

    public init(id: String, name: String, family: Family, pixelWidth: Int, pixelHeight: Int,
                scale: Double, ppi: Double, cornerRadius: Double, border: Double, band: Double,
                chin: Double = 0, cutout: Cutout?, buttons: Buttons, finishes: [String] = [],
                basedOn: String? = nil) {
        self.id = id
        self.name = name
        self.family = family
        self.pixelWidth = min(pixelWidth, pixelHeight)
        self.pixelHeight = max(pixelWidth, pixelHeight)
        self.scale = scale
        self.ppi = ppi
        self.cornerRadius = cornerRadius
        self.border = border
        self.band = band
        self.chin = chin
        self.cutout = cutout
        self.buttons = buttons
        self.finishes = finishes
        self.basedOn = basedOn
    }

    /// Sets the native display size; it is always stored portrait.
    public mutating func setPixelSize(width: Int, height: Int) {
        pixelWidth = min(width, height)
        pixelHeight = max(width, height)
    }

    /// Problems that would stop the frame drawing sensibly, in plain words. Empty when valid.
    public var problems: [String] {
        var problems: [String] = []
        if id.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("The model needs an ID.") }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { problems.append("The model needs a name.") }
        if pixelWidth <= 0 { problems.append("The screen size must be larger than zero.") }
        if !(scale > 0) { problems.append("Scale must be larger than zero.") }
        if !(ppi > 0) { problems.append("Pixel density must be larger than zero.") }
        if cornerRadius < 0 || chin < 0 { problems.append("Corner radius and chin can't be negative.") }
        if !(band >= 0 && border >= band) { problems.append("The border must be at least as wide as the band.") }
        if let cutout, !(cutout.width > 0 && cutout.height > 0) {
            problems.append("The Dynamic Island or notch needs a width and height.")
        }
        return problems
    }
}

extension DeviceProfile: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, name, family, pixelWidth, pixelHeight, scale, ppi, cornerRadius, border, band, chin
        case cutout, buttons, finishes, basedOn
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(String.self, forKey: .id),
                  name: try values.decode(String.self, forKey: .name),
                  family: try values.decode(Family.self, forKey: .family),
                  pixelWidth: try values.decode(Int.self, forKey: .pixelWidth),
                  pixelHeight: try values.decode(Int.self, forKey: .pixelHeight),
                  scale: try values.decode(Double.self, forKey: .scale),
                  ppi: try values.decode(Double.self, forKey: .ppi),
                  cornerRadius: try values.decode(Double.self, forKey: .cornerRadius),
                  border: try values.decode(Double.self, forKey: .border),
                  band: try values.decode(Double.self, forKey: .band),
                  chin: try values.decodeIfPresent(Double.self, forKey: .chin) ?? 0,
                  cutout: try values.decodeIfPresent(Cutout.self, forKey: .cutout),
                  buttons: try values.decode(Buttons.self, forKey: .buttons),
                  finishes: try values.decodeIfPresent([String].self, forKey: .finishes) ?? [],
                  basedOn: try values.decodeIfPresent(String.self, forKey: .basedOn))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        try values.encode(family, forKey: .family)
        try values.encode(pixelWidth, forKey: .pixelWidth)
        try values.encode(pixelHeight, forKey: .pixelHeight)
        try values.encode(scale, forKey: .scale)
        try values.encode(ppi, forKey: .ppi)
        try values.encode(cornerRadius, forKey: .cornerRadius)
        try values.encode(border, forKey: .border)
        try values.encode(band, forKey: .band)
        if chin != 0 { try values.encode(chin, forKey: .chin) }
        try values.encodeIfPresent(cutout, forKey: .cutout)
        try values.encode(buttons, forKey: .buttons)
        if !finishes.isEmpty { try values.encode(finishes, forKey: .finishes) }
        try values.encodeIfPresent(basedOn, forKey: .basedOn)
    }
}

/// Stored as `{"layout": "phone", "actionButton": true, "cameraControl": false}`,
/// `{"layout": "classicPhone"}` or `{"layout": "tablet"}`.
extension DeviceProfile.Buttons: Codable {
    private enum CodingKeys: String, CodingKey { case layout, actionButton, cameraControl }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        switch try values.decode(String.self, forKey: .layout) {
        case "phone":
            self = .phone(actionButton: try values.decodeIfPresent(Bool.self, forKey: .actionButton) ?? false,
                          cameraControl: try values.decodeIfPresent(Bool.self, forKey: .cameraControl) ?? false)
        case "classicPhone": self = .classicPhone
        case "tablet": self = .tablet
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .layout, in: values, debugDescription:
                "Unknown button layout \"\(other)\". Use phone, classicPhone or tablet.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .phone(actionButton, cameraControl):
            try values.encode("phone", forKey: .layout)
            try values.encode(actionButton, forKey: .actionButton)
            try values.encode(cameraControl, forKey: .cameraControl)
        case .classicPhone: try values.encode("classicPhone", forKey: .layout)
        case .tablet: try values.encode("tablet", forKey: .layout)
        }
    }
}

extension DeviceProfile {
    /// The island used by generic frames.
    private static let island = Cutout(shape: .island, width: 125, height: 37, top: 11.3)

    /// The built-in models, newest first. When several share a resolution, the first one wins
    /// automatic matching.
    public static var catalog: [DeviceProfile] { DeviceCatalog.bundled.models }

    public static func profile(id: String) -> DeviceProfile? {
        DeviceCatalog.bundled.model(id: id)
    }

    public static func match(width: Int, height: Int) -> DeviceProfile? {
        DeviceCatalog.bundled.match(width: width, height: height)
    }

    /// A plausible modern frame for screens that match nothing in the catalog.
    public static func generic(width: Int, height: Int) -> DeviceProfile {
        let short = max(1, min(width, height)), long = max(1, max(width, height))
        let ratio = Double(short) / Double(long)
        let isTablet = ratio > 0.62
        let scale = Double(short) / (isTablet ? 820 : 393)
        return DeviceProfile(id: isTablet ? "generic-tablet" : "generic-phone",
                             name: isTablet ? "Generic tablet" : "Generic phone",
                             family: isTablet ? .iPad : .iPhone,
                             pixelWidth: short, pixelHeight: long, scale: scale,
                             ppi: isTablet ? 264 : 460,
                             cornerRadius: isTablet ? 18 : 55, border: isTablet ? 44 : 16.6,
                             band: isTablet ? 2.5 : 7,
                             cutout: isTablet || ratio > 0.5 ? nil : island,
                             buttons: isTablet ? .tablet : .phone(actionButton: true, cameraControl: false))
    }

    public static func resolve(width: Int, height: Int) -> DeviceProfile {
        DeviceCatalog.bundled.resolve(width: width, height: height)
    }
}
