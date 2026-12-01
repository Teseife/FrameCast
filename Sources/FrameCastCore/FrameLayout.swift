import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum FrameStyle: String, CaseIterable, Identifiable, Sendable {
    case device = "Device"
    case screen = "Screen"
    case clean = "Clean"

    public var id: String { rawValue }
}

/// A rounded rectangle in layout units.
public struct RoundedBox: Equatable, Sendable {
    public var rect: CGRect
    public var radius: Double

    public init(_ rect: CGRect, radius: Double) {
        self.rect = rect
        self.radius = max(0, min(radius, Double(min(rect.width, rect.height)) / 2))
    }
}

/// Resolution-independent geometry for one framed device, shared by the live preview,
/// screenshot export and recordings. Units are native device pixels for code-drawn frames and
/// image pixels for imported frame artwork. Origin is top-left, y grows downwards.
/// The canvas holds only the device plus room for its shadow; export padding is added later.
public struct FrameLayout: Equatable, Sendable {
    public private(set) var canvasSize: CGSize
    /// Outer metal body.
    public private(set) var body: RoundedBox?
    /// Black front glass, inside the band.
    public private(set) var glass: RoundedBox?
    public private(set) var screen: RoundedBox
    /// Dynamic Island or notch, drawn over the screen.
    public private(set) var cutout: RoundedBox?
    public private(set) var buttons: [RoundedBox] = []
    public private(set) var homeButton: CGRect?
    public private(set) var earpiece: RoundedBox?
    public private(set) var camera: CGRect?
    /// Where imported frame artwork is drawn, when the frame comes from an image.
    public private(set) var frameImage: CGRect?
    public private(set) var isLandscape = false
    /// Native device pixels per layout unit, for pixel-perfect sizing.
    public let nativePixelsPerUnit: Double

    /// A frame drawn entirely in code from public device dimensions.
    public init(profile: DeviceProfile, style: FrameStyle, landscape: Bool = false) {
        let s = profile.scale
        let width = Double(profile.pixelWidth), height = Double(profile.pixelHeight)
        nativePixelsPerUnit = 1

        switch style {
        case .device:
            let band = profile.band * s
            let bezel = (profile.border - profile.band) * s
            let chin = profile.chin * s
            let glassSize = CGSize(width: width + 2 * bezel, height: height + 2 * (bezel + chin))
            let bodySize = CGSize(width: glassSize.width + 2 * band, height: glassSize.height + 2 * band)
            let protrusion = (profile.family == .iPad ? 1.6 : 2.4) * s
            let margin = (max(bodySize.width * 0.075, protrusion * 4)).rounded()
            let bodyRect = CGRect(origin: CGPoint(x: margin, y: margin), size: bodySize)
            let glassRect = bodyRect.insetBy(dx: band, dy: band)
            let screenRect = CGRect(x: glassRect.minX + bezel, y: glassRect.minY + bezel + chin,
                                    width: width, height: height)
            let screenRadius = profile.cornerRadius * s
            let glassRadius: Double
            if screenRadius > 0 {
                glassRadius = screenRadius + bezel
            } else {
                glassRadius = Double(glassRect.width) * (profile.family == .iPad ? 0.045 : 0.13)
            }
            canvasSize = CGSize(width: bodySize.width + 2 * margin, height: bodySize.height + 2 * margin)
            body = RoundedBox(bodyRect, radius: glassRadius + band)
            glass = RoundedBox(glassRect, radius: glassRadius)
            screen = RoundedBox(screenRect, radius: screenRadius)

            if let shape = profile.cutout {
                let w = shape.width, h = shape.height
                switch shape.shape {
                case .island:
                    let rect = CGRect(x: screenRect.midX - w * s / 2, y: screenRect.minY + shape.top * s,
                                      width: w * s, height: h * s)
                    cutout = RoundedBox(rect, radius: shape.cornerRadius.map { $0 * s } ?? h * s / 2)
                case .notch:
                    // Extends above the display so only the rounded lower corners show once clipped.
                    let rect = CGRect(x: screenRect.midX - w * s / 2, y: screenRect.minY - h * s,
                                      width: w * s, height: 2 * h * s)
                    cutout = RoundedBox(rect, radius: shape.cornerRadius.map { $0 * s } ?? h * s * 0.62)
                }
            }

            let top = Double(bodyRect.minY), length = Double(bodyRect.height)
            func side(_ left: Bool, _ from: Double, _ to: Double) -> RoundedBox {
                let x = left ? Double(bodyRect.minX) - protrusion : Double(bodyRect.maxX) - band * 0.6
                let rect = CGRect(x: x, y: top + from * length, width: protrusion + band * 0.6,
                                  height: (to - from) * length)
                return RoundedBox(rect, radius: protrusion * 0.7)
            }
            switch profile.buttons {
            case let .phone(actionButton, cameraControl):
                buttons = [actionButton ? side(true, 0.175, 0.222) : side(true, 0.17, 0.2),
                           side(true, 0.255, 0.33), side(true, 0.35, 0.425), side(false, 0.27, 0.4)]
                if cameraControl { buttons.append(side(false, 0.585, 0.65)) }
            case .classicPhone:
                buttons = [side(true, 0.13, 0.163), side(true, 0.215, 0.27), side(true, 0.3, 0.355),
                           side(false, 0.215, 0.29)]
            case .tablet:
                let widthSpan = Double(bodyRect.width)
                let topButton = CGRect(x: Double(bodyRect.minX) + 0.8 * widthSpan,
                                       y: Double(bodyRect.minY) - protrusion,
                                       width: 0.09 * widthSpan, height: protrusion + band * 0.6)
                buttons = [RoundedBox(topButton, radius: protrusion * 0.7),
                           side(false, 0.07, 0.125), side(false, 0.145, 0.2)]
            }

            let topBorder = CGRect(x: glassRect.minX, y: glassRect.minY,
                                   width: glassRect.width, height: screenRect.minY - glassRect.minY)
            let bottomBorder = CGRect(x: glassRect.minX, y: screenRect.maxY,
                                      width: glassRect.width, height: glassRect.maxY - screenRect.maxY)
            if chin > 0 {
                let diameter = Double(bottomBorder.height) * (profile.family == .iPad ? 0.52 : 0.6)
                homeButton = CGRect(x: Double(bottomBorder.midX) - diameter / 2,
                                    y: Double(bottomBorder.midY) - diameter / 2,
                                    width: diameter, height: diameter)
            }
            if profile.family == .iPhone && chin > 0 {
                let slot = CGRect(x: Double(topBorder.midX) - width * 0.1, y: Double(topBorder.midY) - 3.5 * s,
                                  width: width * 0.2, height: 7 * s)
                earpiece = RoundedBox(slot, radius: 3.5 * s)
                camera = CGRect(x: Double(topBorder.midX) - width * 0.2, y: Double(topBorder.midY) - 4.5 * s,
                                width: 9 * s, height: 9 * s)
            } else if profile.family == .iPad {
                camera = CGRect(x: Double(topBorder.midX) - 3 * s, y: Double(topBorder.midY) - 3 * s,
                                width: 6 * s, height: 6 * s)
            }

        case .screen, .clean:
            let margin = style == .screen ? (width * 0.06).rounded() : 0
            canvasSize = CGSize(width: width + 2 * margin, height: height + 2 * margin)
            let radius = style == .clean ? 0 : (profile.cornerRadius > 0 ? profile.cornerRadius * s : width * 0.04)
            screen = RoundedBox(CGRect(x: margin, y: margin, width: width, height: height), radius: radius)
        }
        evenOutCanvas()
        if landscape { rotateToLandscape() }
    }

    /// A frame from imported artwork whose transparent screen opening is `hole` (image pixels).
    public init(frameImageSize: CGSize, hole: CGRect, nativeScreenShortSide: Double, landscape: Bool = false) {
        let margin = (Double(frameImageSize.width) * 0.06).rounded()
        canvasSize = CGSize(width: frameImageSize.width + 2 * margin, height: frameImageSize.height + 2 * margin)
        frameImage = CGRect(origin: CGPoint(x: margin, y: margin), size: frameImageSize)
        screen = RoundedBox(hole.offsetBy(dx: margin, dy: margin), radius: 0)
        let holeShort = max(1, Double(min(hole.width, hole.height)))
        nativePixelsPerUnit = nativeScreenShortSide > 0 ? nativeScreenShortSide / holeShort : 1
        evenOutCanvas()
        if landscape { rotateToLandscape() }
    }

    /// Video encoders need even dimensions; grow the canvas and keep the device centred.
    private mutating func evenOutCanvas() {
        func even(_ value: CGFloat) -> CGFloat {
            let rounded = value.rounded(.up)
            return rounded.truncatingRemainder(dividingBy: 2) == 0 ? rounded : rounded + 1
        }
        let target = CGSize(width: even(canvasSize.width), height: even(canvasSize.height))
        let dx = (target.width - canvasSize.width) / 2, dy = (target.height - canvasSize.height) / 2
        canvasSize = target
        transform { $0.offsetBy(dx: dx, dy: dy) }
    }

    /// Quarter turn counter-clockwise: the top of the device ends up on the left.
    private mutating func rotateToLandscape() {
        let oldWidth = canvasSize.width
        transform { CGRect(x: $0.minY, y: oldWidth - $0.maxX, width: $0.height, height: $0.width) }
        canvasSize = CGSize(width: canvasSize.height, height: canvasSize.width)
        isLandscape = true
    }

    private mutating func transform(_ map: (CGRect) -> CGRect) {
        func box(_ value: RoundedBox?) -> RoundedBox? {
            value.map { RoundedBox(map($0.rect), radius: $0.radius) }
        }
        body = box(body)
        glass = box(glass)
        screen = RoundedBox(map(screen.rect), radius: screen.radius)
        cutout = box(cutout)
        buttons = buttons.map { RoundedBox(map($0.rect), radius: $0.radius) }
        earpiece = box(earpiece)
        homeButton = homeButton.map(map)
        camera = camera.map(map)
        frameImage = frameImage.map(map)
    }
}

/// How the live device is sized in the window.
public enum SizingMode: String, CaseIterable, Identifiable, Sendable {
    case fit = "Fit"
    case actualPixels = "Pixels"
    case trueSize = "True size"

    public var id: String { rawValue }

    /// Display points per layout unit, or nil for `.fit`, which depends on the window.
    public func pointsPerUnit(layout: FrameLayout, profile: DeviceProfile,
                              backingScale: Double, displayPointsPerMM: Double) -> Double? {
        switch self {
        case .fit:
            return nil
        case .actualPixels:
            return backingScale > 0 ? layout.nativePixelsPerUnit / backingScale : nil
        case .trueSize:
            let unitsAcross = Double(min(layout.screen.rect.width, layout.screen.rect.height))
            guard displayPointsPerMM > 0, unitsAcross > 0 else { return nil }
            return profile.physicalScreenWidthMM * displayPointsPerMM / unitsAcross
        }
    }
}

/// The part of the canvas a View capture keeps. It sits centred on the canvas, and picking a
/// region of the device zooms and moves the device so that region fills it. Regions are in
/// canvas points at zoom 1, centred on the device, y down.
public enum CaptureFrame {
    public enum Corner: CaseIterable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight

        var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        var isTop: Bool { self == .topLeft || self == .topRight }
    }

    /// Space around a shaped frame, so what's outside it stays visible.
    public static let margin: CGFloat = 24

    /// The frame on screen for a shape, width over height. No shape means the whole canvas.
    public static func size(aspect: CGFloat?, in canvas: CGSize) -> CGSize {
        guard let aspect else { return canvas }
        let fitted = PreviewSize.fitted(aspectRatio: Double(aspect),
                                        maxWidth: Double(canvas.width - 2 * margin),
                                        maxHeight: Double(canvas.height - 2 * margin))
        return CGSize(width: fitted.width, height: fitted.height)
    }

    /// The shape, zoom and position that make `region` fill the frame.
    public static func placement(showing region: CGRect, in canvas: CGSize,
                                 zoomRange: ClosedRange<CGFloat>) -> (aspect: CGFloat, zoom: CGFloat, pan: CGSize) {
        let aspect = region.width / max(region.height, 1)
        let frame = size(aspect: aspect, in: canvas)
        let zoom = min(max(frame.width / max(region.width, 1), zoomRange.lowerBound), zoomRange.upperBound)
        return (aspect, zoom, CGSize(width: -region.midX * zoom, height: -region.midY * zoom))
    }

    /// `region` with one corner moved to `point` and the opposite corner held still.
    public static func dragged(_ region: CGRect, corner: Corner, to point: CGPoint,
                               aspect: CGFloat?, minimumSide: CGFloat) -> CGRect {
        let anchor = CGPoint(x: corner.isLeft ? region.maxX : region.minX,
                             y: corner.isTop ? region.maxY : region.minY)
        var width = max(minimumSide, corner.isLeft ? anchor.x - point.x : point.x - anchor.x)
        var height = max(minimumSide, corner.isTop ? anchor.y - point.y : point.y - anchor.y)
        if let aspect {
            width = max(width, minimumSide * aspect)
            height = width / aspect
        }
        return CGRect(x: corner.isLeft ? anchor.x - width : anchor.x,
                      y: corner.isTop ? anchor.y - height : anchor.y,
                      width: width, height: height)
    }

    /// `region` in a new shape, with the same centre and area.
    public static func reshaped(_ region: CGRect, aspect: CGFloat) -> CGRect {
        let area = region.width * region.height
        let width = (area * aspect).squareRoot(), height = width / aspect
        return CGRect(x: region.midX - width / 2, y: region.midY - height / 2, width: width, height: height)
    }

    /// The corner of `region` within `reach` of `point`, for grabbing it.
    public static func corner(of region: CGRect, near point: CGPoint, reach: CGFloat) -> Corner? {
        Corner.allCases.first { corner in
            let x = corner.isLeft ? region.minX : region.maxX, y = corner.isTop ? region.minY : region.maxY
            return abs(point.x - x) <= reach && abs(point.y - y) <= reach
        }
    }
}

/// The pixel size of a picture of exactly what the canvas shows.
public enum ViewShot {
    private static let longestSide: CGFloat = 8192

    /// Retina at least, and more when the view is zoomed out, so the picture stays as sharp as
    /// the source instead of as small as the window.
    public static func size(canvasPoints: CGSize, pointsPerUnit: Double) -> CGSize {
        func even(_ value: CGFloat) -> CGFloat { max(2, (value / 2).rounded() * 2) }
        let longest = max(1, canvasPoints.width, canvasPoints.height)
        let density = min(max(2, 1 / CGFloat(max(pointsPerUnit, 0.0001))), longestSide / longest)
        return CGSize(width: even(canvasPoints.width * density), height: even(canvasPoints.height * density))
    }
}

/// Aspect-fitting without relying on arbitrary preview heights or device names.
public struct PreviewSize: Equatable, Sendable {
    public let width: Double
    public let height: Double

    public static func fitted(aspectRatio: Double, maxWidth: Double, maxHeight: Double) -> PreviewSize {
        guard aspectRatio.isFinite, aspectRatio > 0,
              maxWidth.isFinite, maxHeight.isFinite,
              maxWidth > 0, maxHeight > 0 else { return PreviewSize(width: 0, height: 0) }
        let width = min(maxWidth, maxHeight * aspectRatio)
        return PreviewSize(width: width, height: width / aspectRatio)
    }
}
