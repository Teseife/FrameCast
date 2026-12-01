import Foundation

/// A body colour. Stored as `"#RRGGBB"` or as `[red, green, blue]` sRGB components from 0 to 1.
public struct DeviceFinish: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(id: String, name: String, red: Double, green: Double, blue: Double) {
        self.id = id
        self.name = name
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `"#RRGGBB"`, with or without the hash.
    public init?(id: String, name: String, hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(id: id, name: name, red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    /// Reads a hex code the way people paste it — `#1F2A44`, `1f2a44`, `0x1F2A44`, the short `#FA4`, or
    /// with stray spaces — and returns it as `"#RRGGBB"`, or nil when it isn't one.
    public static func normalizedHex(_ text: String) -> String? {
        var digits = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if digits.hasPrefix("#") {
            digits = digits.dropFirst()
        } else if digits.lowercased().hasPrefix("0x") {
            digits = digits.dropFirst(2)
        }
        guard digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        switch digits.count {
        case 6: return "#" + digits.uppercased()
        case 3: return "#" + digits.uppercased().map { "\($0)\($0)" }.joined()
        default: return nil
        }
    }

    public var hex: String {
        func byte(_ value: Double) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    private enum CodingKeys: String, CodingKey { case id, name, color }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let id = try values.decode(String.self, forKey: .id)
        let name = try values.decode(String.self, forKey: .name)
        if let hex = try? values.decode(String.self, forKey: .color) {
            guard let finish = DeviceFinish(id: id, name: name, hex: hex) else {
                throw DecodingError.dataCorruptedError(forKey: .color, in: values, debugDescription:
                    "Colour \"\(hex)\" of finish \"\(id)\" is not #RRGGBB.")
            }
            self = finish
            return
        }
        let parts = try values.decode([Double].self, forKey: .color)
        guard parts.count == 3, parts.allSatisfy({ (0...1).contains($0) }) else {
            throw DecodingError.dataCorruptedError(forKey: .color, in: values, debugDescription:
                "Colour of finish \"\(id)\" needs three numbers from 0 to 1.")
        }
        self.init(id: id, name: name, red: parts[0], green: parts[1], blue: parts[2])
    }

    /// Hex when it reproduces the colour exactly, components otherwise.
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(name, forKey: .name)
        let hexFinish = DeviceFinish(id: id, name: name, hex: hex)
        if hexFinish == self {
            try values.encode(hex, forKey: .color)
        } else {
            try values.encode([red, green, blue], forKey: .color)
        }
    }
}

/// Every model and finish FrameCast can draw. The app ships `DeviceCatalog.json`; a user catalog in
/// the same format can add models and finishes or replace built-in ones with the same ID, so new
/// devices and colours need only data.
public struct DeviceCatalog: Codable, Equatable, Sendable {
    public var version: Int
    /// Offered for models that list no finishes of their own, such as generic frames.
    public var defaultFinishes: [String]
    public var finishes: [DeviceFinish]
    /// Newest first. When several share a resolution, the first one wins automatic matching, so a
    /// new model whose screen can't be told apart from an older one's goes after it until most
    /// people with that screen have the new one: the iPhone 18 Pros follow the 17 Pros.
    public var models: [DeviceProfile]

    public static let currentVersion = 1
    /// Used when nothing has been picked, so a device looks the same as it always has.
    public static let defaultFinishID = "black"

    public init(version: Int = DeviceCatalog.currentVersion, defaultFinishes: [String] = [],
                finishes: [DeviceFinish] = [], models: [DeviceProfile] = []) {
        self.version = version
        self.defaultFinishes = defaultFinishes
        self.finishes = finishes
        self.models = models
    }

    private enum CodingKeys: String, CodingKey { case version, defaultFinishes, finishes, models }

    /// Every key is optional, so a user catalog can hold just a few models or just finishes.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(version: try values.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion,
                  defaultFinishes: try values.decodeIfPresent([String].self, forKey: .defaultFinishes) ?? [],
                  finishes: try values.decodeIfPresent([DeviceFinish].self, forKey: .finishes) ?? [],
                  models: try values.decodeIfPresent([DeviceProfile].self, forKey: .models) ?? [])
    }

    /// Leaves out empty lists so a hand-edited user file stays short.
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        if !defaultFinishes.isEmpty { try values.encode(defaultFinishes, forKey: .defaultFinishes) }
        if !finishes.isEmpty { try values.encode(finishes, forKey: .finishes) }
        if !models.isEmpty { try values.encode(models, forKey: .models) }
    }

    public static func decode(_ data: Data) throws -> DeviceCatalog {
        let catalog = try JSONDecoder().decode(DeviceCatalog.self, from: data)
        guard catalog.version <= currentVersion else { throw CatalogError.newerVersion(catalog.version) }
        if let model = catalog.models.first(where: { !$0.problems.isEmpty }) {
            throw CatalogError.invalidModel(id: model.id, problems: model.problems)
        }
        return catalog
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public enum CatalogError: LocalizedError, Equatable {
        case missingBundledCatalog
        case newerVersion(Int)
        case invalidModel(id: String, problems: [String])

        public var errorDescription: String? {
            switch self {
            case .missingBundledCatalog: return "The built-in device catalog is missing from the app."
            case let .newerVersion(version): return "The catalog is version \(version), which needs a newer FrameCast."
            case let .invalidModel(id, problems): return "Model \"\(id)\": " + problems.joined(separator: " ")
            }
        }
    }

    /// The catalog that ships with FrameCast.
    public static let bundled: DeviceCatalog = {
        do {
            return try loadBundled()
        } catch {
            fatalError("DeviceCatalog.json could not be loaded: \(error)")
        }
    }()

    public static func loadBundled() throws -> DeviceCatalog {
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let url = bundle.url(forResource: "DeviceCatalog", withExtension: "json") else {
            throw CatalogError.missingBundledCatalog
        }
        return try decode(Data(contentsOf: url))
    }

    /// `overrides` replaces models and finishes with the same ID in place. Its new models go first
    /// so they win automatic matching; its new finishes go last.
    public func merging(_ overrides: DeviceCatalog) -> DeviceCatalog {
        var merged = self
        var added: [DeviceProfile] = []
        for model in overrides.models {
            if let index = merged.models.firstIndex(where: { $0.id == model.id }) {
                merged.models[index] = model
            } else {
                added.append(model)
            }
        }
        merged.models = added + merged.models
        for finish in overrides.finishes {
            if let index = merged.finishes.firstIndex(where: { $0.id == finish.id }) {
                merged.finishes[index] = finish
            } else {
                merged.finishes.append(finish)
            }
        }
        if !overrides.defaultFinishes.isEmpty { merged.defaultFinishes = overrides.defaultFinishes }
        return merged
    }

    public func model(id: String) -> DeviceProfile? {
        models.first { $0.id == id }
    }

    /// Exact resolution first, then the closest aspect ratio within 0.6%, which covers capture
    /// streams that macOS delivers scaled down. Returns nil when nothing plausible matches.
    public func match(width: Int, height: Int) -> DeviceProfile? {
        guard width > 0, height > 0 else { return nil }
        let short = min(width, height), long = max(width, height)
        if let exact = models.first(where: { $0.pixelWidth == short && $0.pixelHeight == long }) {
            return exact
        }
        let ratio = Double(short) / Double(long)
        let nearest = models.min { abs($0.aspectRatio - ratio) < abs($1.aspectRatio - ratio) }
        guard let nearest, abs(nearest.aspectRatio - ratio) / nearest.aspectRatio < 0.006 else { return nil }
        return nearest
    }

    public func resolve(width: Int, height: Int) -> DeviceProfile {
        match(width: width, height: height) ?? DeviceProfile.generic(width: width, height: height)
    }

    /// The models of one kind, in catalog order.
    public func models(of kind: DeviceKind) -> [DeviceProfile] {
        models.filter { DeviceKind($0.family) == kind }
    }

    /// Like `match(width:height:)`, among the models of one kind only.
    public func match(width: Int, height: Int, kind: DeviceKind) -> DeviceProfile? {
        var restricted = self
        restricted.models = models(of: kind)
        return restricted.match(width: width, height: height)
    }

    /// The model of `kind` for a screen of this size. Falls back to a generic frame when the
    /// screen has that kind's shape, otherwise to the kind's newest model, so a tab never offers
    /// another kind's frame.
    public func resolve(width: Int, height: Int, kind: DeviceKind) -> DeviceProfile {
        if let found = match(width: width, height: height, kind: kind) { return found }
        let generic = DeviceProfile.generic(width: width, height: height)
        if DeviceKind(generic.family) == kind { return generic }
        return models(of: kind).first ?? generic
    }

    /// The model for an imported picture. With no kind chosen the picture's own shape decides;
    /// a chosen kind keeps to that kind's frames, as the switch does for a connected device.
    public func resolve(width: Int, height: Int, choosing kind: DeviceKind?) -> DeviceProfile {
        guard let kind else { return resolve(width: width, height: height) }
        return resolve(width: width, height: height, kind: kind)
    }

    /// The iPhone or iPad choice to carry over to a newly imported picture. A picture that is the
    /// screen of a model of the other kind decides for itself; any other picture keeps the choice,
    /// so a run of cropped screenshots doesn't need it made again each time.
    public func kind(_ chosen: DeviceKind?, keptForPictureWidth width: Int, height: Int) -> DeviceKind? {
        guard let chosen, let model = match(width: width, height: height) else { return chosen }
        return DeviceKind(model.family) == chosen ? chosen : nil
    }

    /// By ID, or by name for settings saved before finishes had IDs ("Deep blue").
    public func finish(id: String) -> DeviceFinish? {
        finishes.first { $0.id == id }
            ?? finishes.first { $0.name.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// The finishes a model came in, in catalog order of the model's list. Unknown IDs are skipped.
    public func finishes(for profile: DeviceProfile) -> [DeviceFinish] {
        let ids = profile.finishes.isEmpty ? defaultFinishes : profile.finishes
        return ids.compactMap { id in finishes.first { $0.id == id } }
    }
}
