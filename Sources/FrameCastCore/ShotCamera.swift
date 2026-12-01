import CoreGraphics
import Foundation

/// Where the virtual camera points: how far it is pushed in, and on which spot of the phone
/// screen, in 0...1 coordinates with y down.
public struct ShotCameraState: Equatable, Sendable {
    public static let zoomRange = 1.0...4.0
    public static let fit = ShotCameraState(zoom: 1, focus: CGPoint(x: 0.5, y: 0.5))

    public var zoom: Double
    public var focus: CGPoint

    public init(zoom: Double, focus: CGPoint) {
        self.zoom = zoom
        self.focus = focus
    }
}

/// An eased camera move over time. Recording samples it once per frame, so it runs on the
/// recording's clock and not on the steps of the script.
public struct ShotCamera: Equatable, Sendable {
    private var from = ShotCameraState.fit
    private var to = ShotCameraState.fit
    private var start: TimeInterval = 0
    private var duration: TimeInterval = 0

    public init() {}

    public func state(at time: TimeInterval) -> ShotCameraState {
        guard duration > 0 else { return to }
        let progress = Self.eased(min(1, max(0, (time - start) / duration)))
        return ShotCameraState(
            zoom: from.zoom + (to.zoom - from.zoom) * progress,
            focus: CGPoint(x: from.focus.x + (to.focus.x - from.focus.x) * progress,
                           y: from.focus.y + (to.focus.y - from.focus.y) * progress))
    }

    /// Starts from wherever the camera is now, even partway through another move.
    public mutating func move(to target: ShotCameraState, at time: TimeInterval, seconds: TimeInterval) {
        from = state(at: time)
        to = target
        start = time
        duration = max(0, seconds)
    }

    private static func eased(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    /// The part of the canvas to show: `canvas` divided by `zoom` around `centre`, pushed back
    /// inside the canvas so a zoom near an edge never reveals empty space.
    public static func crop(canvas: CGSize, centre: CGPoint, zoom: Double) -> CGRect {
        let size = CGSize(width: canvas.width / zoom, height: canvas.height / zoom)
        return CGRect(x: min(canvas.width - size.width, max(0, centre.x - size.width / 2)),
                      y: min(canvas.height - size.height, max(0, centre.y - size.height / 2)),
                      width: size.width, height: size.height)
    }
}

/// A word on the phone screen, in 0...1 coordinates with y down.
public struct ScreenText: Equatable, Sendable {
    public var text: String
    public var frame: CGRect

    public init(text: String, frame: CGRect) {
        self.text = text
        self.frame = frame
    }

    public var centre: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    /// Exact matches win over partial ones, then reading order settles which is which.
    public static func find(_ query: String, in items: [ScreenText], occurrence: Int = 1) -> ScreenText? {
        let wanted = query.trimmingCharacters(in: .whitespaces).lowercased()
        func normalised(_ item: ScreenText) -> String { item.text.trimmingCharacters(in: .whitespaces).lowercased() }
        let exact = items.filter { normalised($0) == wanted }
        let matches = exact.isEmpty ? items.filter { normalised($0).contains(wanted) } : exact
        let index = max(1, occurrence) - 1
        return index < matches.count ? matches[index] : nil
    }
}

/// Where the phone's screen sits inside the iPhone Mirroring window, which adds a toolbar strip
/// above it and a thin border around it. Measured from the live window; both scale with it.
public enum MirroringGeometry {
    private static let referenceWindow = CGSize(width: 326, height: 720)
    private static let sideInset: CGFloat = 8
    private static let topInset: CGFloat = 38
    private static let bottomInset: CGFloat = 8
    private static let nativeLongSide: CGFloat = 2622

    /// The screen area in window points, with the origin at the window's top left.
    public static func screenRect(window: CGSize) -> CGRect {
        let scale = window.width / referenceWindow.width
        return CGRect(x: sideInset * scale, y: topInset * scale,
                      width: window.width - 2 * sideInset * scale,
                      height: window.height - (topInset + bottomInset) * scale)
    }

    /// A 0...1 screen position as a global display point, the space macOS input events use.
    public static func displayPoint(_ point: CGPoint, window: CGRect) -> CGPoint {
        let screen = screenRect(window: window.size)
        return CGPoint(x: window.minX + screen.minX + point.x * screen.width,
                       y: window.minY + screen.minY + point.y * screen.height)
    }

    /// Stream size for the screen area. The video surface holds much more detail than the
    /// window shows, so this asks for it at about the phone's own resolution.
    public static func captureSize(window: CGSize) -> CGSize {
        let screen = screenRect(window: window)
        let scale = nativeLongSide / max(screen.width, screen.height)
        func even(_ value: CGFloat) -> CGFloat { (value * scale / 2).rounded() * 2 }
        return CGSize(width: even(screen.width), height: even(screen.height))
    }
}
