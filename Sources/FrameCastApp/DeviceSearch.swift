/// What the empty canvas shows after "Look for devices": a short search, then what it found.
enum DeviceSearch: Equatable {
    case idle
    case searching
    /// A USB screen is available, named as the device calls itself.
    case found(String)
    case notFound
}
