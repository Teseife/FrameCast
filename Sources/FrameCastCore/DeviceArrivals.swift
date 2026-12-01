import Foundation

/// A USB screen as the device switch and the plug-in popup see it.
public struct ScreenEntry: Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var kind: DeviceKind

    public init(id: String, name: String, kind: DeviceKind) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

/// Decides what a newly plugged-in screen does: connects when nothing is live, otherwise waits
/// in a popup so it never takes over a source that is already in use.
public struct DeviceArrivals: Sendable {
    public enum Decision: Equatable, Sendable {
        case none
        case connect(ScreenEntry)
        case announce([ScreenEntry])
    }

    /// Announced and not yet opened, dismissed or unplugged.
    public private(set) var pending: [ScreenEntry] = []
    private var known: Set<String>?

    public init() {}

    /// Call with every listing. The first call only records what is already there.
    /// `preferredKind` decides which of several screens that turn up together connects.
    public mutating func update(screens: [ScreenEntry], liveID: String?, preferredKind: DeviceKind? = nil) -> Decision {
        let ids = Set(screens.map(\.id))
        pending.removeAll { !ids.contains($0.id) }
        defer { known = ids }
        guard let known else { return .none }
        let arrived = screens.filter { !known.contains($0.id) && $0.id != liveID }
        guard !arrived.isEmpty else { return .none }
        if liveID == nil { return .connect(arrived.first { $0.kind == preferredKind } ?? arrived[0]) }
        pending += arrived.filter { entry in !pending.contains { $0.id == entry.id } }
        return .announce(arrived)
    }

    public mutating func dismiss(_ id: String) {
        pending.removeAll { $0.id == id }
    }

    /// True while a device of the kind used last is plugged in but its screen hasn't been listed
    /// yet. macOS lists iOS screens a moment apart, so connecting the first one would pick the
    /// wrong device at launch.
    public static func waitsForPreferred(_ kind: DeviceKind, screens: [ScreenEntry], usbCounts: [DeviceKind: Int]) -> Bool {
        (usbCounts[kind] ?? 0) > 0 && !screens.contains { $0.kind == kind }
    }

    /// What to connect at launch: a screen of the kind used last, else the first one.
    public static func launchChoice(screens: [ScreenEntry], rememberedKind: DeviceKind?) -> ScreenEntry? {
        screens.first { $0.kind == rememberedKind } ?? screens.first
    }
}
