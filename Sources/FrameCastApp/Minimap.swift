import SwiftUI

/// Overview of the canvas: the device, and the part currently visible as a frame.
/// Click or drag on it to move the view. For a View capture the frame is the shot itself, and
/// dragging its corners resizes it. Coordinates are canvas points at zoom 1, centred on the device.
struct Minimap: View {
    @ObservedObject var navigator: CanvasNavigator
    let layers: DeviceLayers
    /// Outlines the visible area in red while a View recording captures it.
    let recording: Bool
    /// The frame shows the View capture, with a handle on each corner.
    let framing: Bool

    static let size = CGSize(width: 176, height: 112)
    /// Larger while framing a shot, so the corners are easy to grab.
    static let framingSize = CGSize(width: 248, height: 158)
    private static let handleSize: CGFloat = 8
    private static let handleReach: CGFloat = 12
    private static let smallestSide: CGFloat = 24

    private enum Grab {
        /// Resizing from this corner, starting from this frame.
        case corner(CaptureFrame.Corner, CGRect)
        /// Moving, with the frame's centre this far from the pointer.
        case move(CGSize)
    }

    /// World bounds held still while dragging, so the map does not rescale under the pointer.
    @State private var frozenWorld: CGRect?
    @State private var grab: Grab?

    private var size: CGSize { framing ? Self.framingSize : Self.size }
    /// A recording's shape is fixed when it starts, so it can only be moved.
    private var resizable: Bool { framing && !recording }

    private var deviceRect: CGRect {
        let size = navigator.contentSize
        return CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    }

    private var viewportRect: CGRect {
        navigator.region(covering: framing ? navigator.frameSize : navigator.canvasFrame.size)
    }

    private var world: CGRect {
        if let frozenWorld { return frozenWorld }
        let union = deviceRect.union(viewportRect)
        let margin = max(union.width, union.height) * 0.06
        return union.insetBy(dx: -margin, dy: -margin)
    }

    private func startGrab(at point: CGPoint, reach: CGFloat) -> Grab {
        let frame = viewportRect
        if resizable, let corner = CaptureFrame.corner(of: frame, near: point, reach: reach) {
            return .corner(corner, frame)
        }
        // Grabbing inside moves the frame from where it is; outside, it jumps to the pointer.
        guard frame.contains(point) else { return .move(.zero) }
        return .move(CGSize(width: frame.midX - point.x, height: frame.midY - point.y))
    }

    var body: some View {
        let world = world
        let size = size
        let scale = min(size.width / max(1, world.width), size.height / max(1, world.height))
        let origin = CGPoint(x: (size.width - world.width * scale) / 2 - world.minX * scale,
                             y: (size.height - world.height * scale) / 2 - world.minY * scale)
        func mapped(_ rect: CGRect) -> CGRect {
            CGRect(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale,
                   width: rect.width * scale, height: rect.height * scale)
        }
        func unmapped(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
        }
        let device = mapped(deviceRect), viewport = mapped(viewportRect)

        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.28))
            ZStack(alignment: .topLeading) {
                Image(decorative: layers.underlay, scale: 1).resizable()
                // The drawn screen is black; lighten it so the device reads on the dark map.
                let unit = device.width / max(1, layers.layout.canvasSize.width)
                let screen = layers.layout.screen
                RoundedRectangle(cornerRadius: screen.radius * unit, style: .continuous)
                    .fill(Color.white.opacity(0.3))
                    .frame(width: screen.rect.width * unit, height: screen.rect.height * unit)
                    .offset(x: screen.rect.minX * unit, y: screen.rect.minY * unit)
            }
            .frame(width: device.width, height: device.height, alignment: .topLeading)
            .offset(x: device.minX, y: device.minY)
            Rectangle()
                .fill(Color.white.opacity(framing ? 0.14 : 0.07))
                .overlay(Rectangle().strokeBorder(recording ? Color.red : Color.white.opacity(0.85),
                                                  lineWidth: recording ? 1.5 : 1))
                .frame(width: max(4, viewport.width), height: max(4, viewport.height))
                .offset(x: viewport.minX, y: viewport.minY)
            if resizable {
                ForEach(CaptureFrame.Corner.allCases, id: \.self) { corner in
                    let isLeft = corner == .topLeft || corner == .bottomLeft
                    let isTop = corner == .topLeft || corner == .topRight
                    Rectangle()
                        .fill(Color.white)
                        .frame(width: Self.handleSize, height: Self.handleSize)
                        .offset(x: (isLeft ? viewport.minX : viewport.maxX) - Self.handleSize / 2,
                                y: (isTop ? viewport.minY : viewport.maxY) - Self.handleSize / 2)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                if frozenWorld == nil { frozenWorld = world }
                let point = unmapped(value.location)
                let current = grab ?? startGrab(at: unmapped(value.startLocation), reach: Self.handleReach / scale)
                grab = current
                switch current {
                case .corner(let corner, let start):
                    navigator.showRegion(CaptureFrame.dragged(start, corner: corner, to: point,
                                                              aspect: navigator.frameShape.aspect,
                                                              minimumSide: Self.smallestSide))
                case .move(let offset):
                    navigator.pan(to: CGSize(width: -(point.x + offset.width) * navigator.zoom,
                                             height: -(point.y + offset.height) * navigator.zoom))
                }
            }
            .onEnded { _ in
                frozenWorld = nil
                grab = nil
            })
        .help(framing
              ? "Your shot. Drag a corner to resize it, or inside it to move it."
              : "Map of the canvas. The frame is what you see; click or drag to move it.")
        .accessibilityLabel("Canvas map")
    }
}
