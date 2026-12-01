import AppKit
import SwiftUI

/// Zoom and pan for the device canvas, on top of the chosen sizing mode.
/// Trackpad pinch and ⌘ or ⌃ with the scroll wheel zoom around the pointer; scrolling and
/// dragging with the left or middle button move the device; the buttons zoom around the centre.
final class CanvasNavigator: ObservableObject {
    static let range: ClosedRange<CGFloat> = 0.25...8

    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var pan: CGSize = .zero
    /// The shape of the View capture frame, width over height. Nil uses the whole canvas.
    @Published private(set) var frameAspect: CGFloat?
    @Published private(set) var frameShape = FrameShape.free

    /// Canvas rectangle in the window's top-left coordinate space.
    @Published var canvasFrame: CGRect = .zero { didSet { clampPan() } }
    /// Device size in points at zoom 1.
    @Published var contentSize: CGSize = .zero { didSet { clampPan() } }

    private var monitor: Any?
    private var middleDragging = false

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func zoom(to value: CGFloat, around point: CGPoint? = nil) {
        let clamped = min(max(value, Self.range.lowerBound), Self.range.upperBound)
        guard clamped != zoom else { return }
        let ratio = clamped / zoom
        // Keep the point under the pointer (relative to the canvas centre) fixed while scaling.
        let anchor = point ?? .zero
        pan = CGSize(width: anchor.x - (anchor.x - pan.width) * ratio,
                     height: anchor.y - (anchor.y - pan.height) * ratio)
        zoom = clamped
        clampPan()
    }

    func zoomIn() { zoom(to: zoom * 1.25) }
    func zoomOut() { zoom(to: zoom / 1.25) }

    func reset() {
        zoom = 1
        pan = .zero
        frameAspect = frameShape.aspect
    }

    /// The View capture frame on screen, centred on the canvas.
    var frameSize: CGSize { CaptureFrame.size(aspect: frameAspect, in: canvasFrame.size) }

    /// What a size on screen covers around the canvas centre, in points at zoom 1 centred on
    /// the device.
    func region(covering size: CGSize) -> CGRect {
        let width = size.width / zoom, height = size.height / zoom
        return CGRect(x: -pan.width / zoom - width / 2, y: -pan.height / zoom - height / 2,
                      width: width, height: height)
    }

    /// Makes `region` fill the capture frame, taking on its shape.
    func showRegion(_ region: CGRect) {
        guard canvasFrame.width > 0 else { return }
        let placement = CaptureFrame.placement(showing: region, in: canvasFrame.size, zoomRange: Self.range)
        frameAspect = placement.aspect
        zoom = placement.zoom
        pan(to: placement.pan)
    }

    /// Locks the frame to a shape around what it shows now. Free unlocks it and leaves it as it is.
    func setFrameShape(_ shape: FrameShape) {
        frameShape = shape
        guard let aspect = shape.aspect else { return }
        showRegion(CaptureFrame.reshaped(region(covering: frameSize), aspect: aspect))
    }

    func pan(by delta: CGSize) {
        pan(to: CGSize(width: pan.width + delta.width, height: pan.height + delta.height))
    }

    func pan(to offset: CGSize) {
        pan = offset
        clampPan()
    }

    /// Never let the device slide completely out of view.
    private func clampPan() {
        guard canvasFrame.width > 0 else { return }
        let keepVisible: CGFloat = 80
        let limitX = max(0, (contentSize.width * zoom + canvasFrame.width) / 2 - keepVisible)
        let limitY = max(0, (contentSize.height * zoom + canvasFrame.height) / 2 - keepVisible)
        let clamped = CGSize(width: min(max(pan.width, -limitX), limitX),
                             height: min(max(pan.height, -limitY), limitY))
        if clamped != pan { pan = clamped }
    }

    /// Trackpad and wheel input reach the canvas through a local event monitor, since SwiftUI
    /// has no modifier-aware scroll or pointer-anchored pinch on macOS 14.
    func startMonitoring() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel, .magnify, .otherMouseDown, .otherMouseDragged, .otherMouseUp]
        ) { [weak self] event in
            guard let self else { return event }
            // A middle-button drag keeps moving the device even if the pointer leaves the canvas.
            if self.middleDragging {
                switch event.type {
                case .otherMouseDragged:
                    self.pan(by: CGSize(width: event.deltaX, height: event.deltaY))
                    return nil
                case .otherMouseUp:
                    self.middleDragging = false
                    NSCursor.pop()
                    return nil
                default:
                    break
                }
            }
            guard let point = self.canvasPoint(for: event) else { return event }
            switch event.type {
            case .otherMouseDown where event.buttonNumber == 2:
                self.middleDragging = true
                NSCursor.closedHand.push()
                return nil
            case .magnify:
                self.zoom(to: self.zoom * (1 + event.magnification), around: point)
                return nil
            case .scrollWheel:
                let lines: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
                if !event.modifierFlags.intersection([.command, .control]).isEmpty {
                    self.zoom(to: self.zoom * exp(event.scrollingDeltaY * lines * 0.01), around: point)
                    return nil
                }
                self.pan(by: CGSize(width: event.scrollingDeltaX * lines, height: event.scrollingDeltaY * lines))
                return nil
            default:
                return event
            }
        }
    }

    /// The event location relative to the canvas centre, or nil when it is outside the canvas,
    /// belongs to a panel such as a save dialog, or a sheet is open over the studio.
    private func canvasPoint(for event: NSEvent) -> CGPoint? {
        guard let window = event.window, !(window is NSPanel),
              window.sheetParent == nil, window.attachedSheet == nil,
              let height = window.contentView?.bounds.height else { return nil }
        let location = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
        guard canvasFrame.contains(location) else { return nil }
        return CGPoint(x: location.x - canvasFrame.midX, y: location.y - canvasFrame.midY)
    }
}
