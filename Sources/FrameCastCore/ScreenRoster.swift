/// Works out which listed USB screens are really there. macOS keeps listing a phone that was
/// unplugged while being captured, and still calls it connected, so the app would wait on it
/// forever. The USB bus knows better: more screens than plugged-in devices means one is left over.
public struct ScreenRoster: Sendable {
    private var unplugged = Set<String>()

    public init() {}

    /// The listed screens that can be used. A selected screen that has stopped sending video is
    /// the one left over, and stays hidden until macOS forgets it or it is plugged back in.
    public mutating func usableScreens(listed: [String], pluggedIn: Int,
                                       selected: String?, selectedIsLive: Bool) -> [String] {
        unplugged.formIntersection(listed)
        if listed.count <= pluggedIn { unplugged.removeAll() }
        var usable = listed.filter { !unplugged.contains($0) }
        if usable.count > pluggedIn, !selectedIsLive, let selected, usable.contains(selected) {
            unplugged.insert(selected)
            usable.removeAll { $0 == selected }
        }
        return usable
    }
}
