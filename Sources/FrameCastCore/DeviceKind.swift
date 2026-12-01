import Foundation

/// The kinds of device FrameCast records, as offered by the iPhone · iPad switch.
public enum DeviceKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case iPhone, iPad

    public var id: String { rawValue }

    public init(_ family: DeviceProfile.Family) {
        switch family {
        case .iPhone: self = .iPhone
        case .iPad: self = .iPad
        }
    }

    public var title: String {
        switch self {
        case .iPhone: return "iPhone"
        case .iPad: return "iPad"
        }
    }
}

extension DeviceKind {
    /// What a USB device is, from Apple's product ID or, failing that, its product name.
    public static func forUSB(productID: Int, productName: String?) -> DeviceKind? {
        switch productID {
        case 0x12A8: return .iPhone
        case 0x12AB: return .iPad
        default: return productName.flatMap(kind(named:))
        }
    }

    private static func kind(named name: String) -> DeviceKind? {
        if name.localizedCaseInsensitiveContains("iPad") { return .iPad }
        if name.localizedCaseInsensitiveContains("iPhone") { return .iPhone }
        return nil
    }

    /// Sorts USB screens, given by capture ID and name, into iPhones and iPads. macOS gives a
    /// screen a random ID unrelated to its USB entry, so a kind seen in its video before wins,
    /// then a name like "Thomas's iPad", then whichever kind the USB bus has left over. A screen
    /// still in doubt is listed as an iPhone until its first frame says otherwise.
    public static func classify(names: [String: String], remembered: [String: DeviceKind],
                                usbCounts: [DeviceKind: Int]) -> [String: DeviceKind] {
        var kinds: [String: DeviceKind] = [:]
        for (id, name) in names {
            if let known = remembered[id] ?? kind(named: name) { kinds[id] = known }
        }
        let unknown = names.keys.filter { kinds[$0] == nil }
        guard !unknown.isEmpty else { return kinds }
        let left = [DeviceKind.iPhone, .iPad].filter { kind in
            (usbCounts[kind] ?? 0) > kinds.values.filter { $0 == kind }.count
        }
        let fallback = left.count == 1 ? left[0] : .iPhone
        for id in unknown { kinds[id] = fallback }
        return kinds
    }
}
