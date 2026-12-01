import AppKit
import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Static artwork for one device, orientation and appearance. Drawn once, reused for every frame.
final class DeviceLayers {
    let layout: FrameLayout
    /// Body, glass and shadow under the screen. Canvas sized.
    let underlay: CGImage
    /// Cutouts or imported frame artwork over the screen. Canvas sized.
    let overlay: CGImage?
    /// Screen shape, sized to `layout.screen.rect`.
    let mask: CGImage

    fileprivate let ciUnderlay: CIImage
    fileprivate let ciOverlay: CIImage?
    fileprivate let ciMask: CIImage

    init(layout: FrameLayout, underlay: CGImage, overlay: CGImage?, mask: CGImage) {
        self.layout = layout
        self.underlay = underlay
        self.overlay = overlay
        self.mask = mask
        ciUnderlay = CIImage(cgImage: underlay)
        ciOverlay = overlay.map { CIImage(cgImage: $0) }
        ciMask = CIImage(cgImage: mask)
    }
}

/// Everything in a recorded frame except the screen, already drawn at the output size.
final class CanvasPlate {
    let size: CGSize
    /// Where the screen picture goes, in output pixels (Core Image coordinates).
    let screenRect: CGRect
    fileprivate let back: CIImage
    fileprivate let front: CIImage?
    fileprivate let mask: CIImage

    fileprivate init(size: CGSize, screenRect: CGRect, back: CIImage, front: CIImage?, mask: CIImage) {
        self.size = size
        self.screenRect = screenRect
        self.back = back
        self.front = front
        self.mask = mask
    }
}

enum FrameCompositor {
    /// Thread-safe, shared by preview export and the recording queue.
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    struct LayerKey: Hashable {
        var profile: DeviceProfile
        var frameID: String?
        var appearance: FrameAppearance
        var landscape: Bool
    }

    static func key(for settings: RenderSettings, landscape: Bool) -> LayerKey {
        let usesFrame = settings.appearance.style == .device ? settings.customFrame?.id : nil
        return LayerKey(profile: settings.profile, frameID: usesFrame, appearance: settings.appearance,
                        landscape: landscape)
    }

    static func makeLayers(_ settings: RenderSettings, landscape: Bool) -> DeviceLayers? {
        if settings.appearance.style == .device, let frame = settings.customFrame {
            return makeLayers(frame: frame, profile: settings.profile, shadow: settings.appearance.shadow, landscape: landscape)
        }
        let layout = FrameLayout(profile: settings.profile, style: settings.appearance.style, landscape: landscape)
        let appearance = settings.appearance
        guard let underlay = draw(layout.canvasSize, { drawBody(layout, appearance, in: $0) }),
              let mask = draw(layout.screen.rect.size, { context in
                  context.setFillColor(.white)
                  context.addPath(continuous(CGRect(origin: .zero, size: layout.screen.rect.size),
                                             layout.screen.radius))
                  context.fillPath()
              }) else { return nil }
        var overlay: CGImage?
        if appearance.style == .device, appearance.showCutout, let cutout = layout.cutout {
            overlay = draw(layout.canvasSize) { context in
                context.addPath(continuous(layout.screen.rect, layout.screen.radius))
                context.clip()
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.addPath(continuous(cutout.rect, cutout.radius))
                context.fillPath()
            }
        }
        return DeviceLayers(layout: layout, underlay: underlay, overlay: overlay, mask: mask)
    }

    private static func makeLayers(frame: CustomFrame, profile: DeviceProfile, shadow strength: ShadowStrength,
                                   landscape: Bool) -> DeviceLayers? {
        let layout = FrameLayout(frameImageSize: CGSize(width: frame.image.width, height: frame.image.height),
                                 hole: frame.hole, nativeScreenShortSide: Double(profile.pixelWidth),
                                 landscape: landscape)
        guard let artwork = landscape ? rotatedCounterClockwise(frame.image) : frame.image,
              let mask = landscape ? rotatedCounterClockwise(frame.mask) : frame.mask,
              let placement = layout.frameImage else { return nil }
        let shadow = draw(layout.canvasSize) { context in
            // Draw far off-canvas so only the offset shadow lands in view.
            let away = layout.canvasSize.width * 4
            let scale = strength.scale
            guard scale > 0 else { return }
            context.setShadow(offset: CGSize(width: -away, height: -layout.canvasSize.height * 0.012 * scale),
                              blur: layout.canvasSize.width * 0.04 * min(scale, 1.2),
                              color: CGColor(gray: 0, alpha: min(0.75, 0.45 * scale)))
            drawImage(artwork, in: placement.offsetBy(dx: away, dy: 0), context)
        }
        let overlay = draw(layout.canvasSize) { drawImage(artwork, in: placement, $0) }
        guard let shadow, let overlay else { return nil }
        return DeviceLayers(layout: layout, underlay: shadow, overlay: overlay, mask: mask)
    }

    // MARK: Per-frame composition

    /// The framed device on a transparent canvas of `layout.canvasSize`.
    static func composeDevice(screen: CIImage, layers: DeviceLayers) -> CIImage {
        let canvas = CGRect(origin: .zero, size: layers.layout.canvasSize)
        let target = flipped(layers.layout.screen.rect, in: canvas.height)
        let source = screen.extent
        guard source.width > 0, source.height > 0 else { return layers.ciUnderlay }
        let scale = max(target.width / source.width, target.height / source.height)
        let filled = screen
            .transformed(by: CGAffineTransform(translationX: -source.minX, y: -source.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
            .transformed(by: CGAffineTransform(translationX: target.minX - (source.width * scale - target.width) / 2,
                                               y: target.minY - (source.height * scale - target.height) / 2))
            .cropped(to: target)
        let maskExtent = layers.ciMask.extent
        let mask = layers.ciMask
            .transformed(by: CGAffineTransform(scaleX: target.width / maskExtent.width,
                                               y: target.height / maskExtent.height))
            .transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY))
        var image = filled.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: layers.ciUnderlay,
            kCIInputMaskImageKey: mask,
        ])
        if let overlay = layers.ciOverlay { image = overlay.composited(over: image) }
        return image.cropped(to: canvas)
    }

    /// Places a composed device, centred and fitted inside `padding`, on the background.
    static func composeCanvas(device: CIImage, deviceSize: CGSize, canvas: CGSize,
                              padding: CGFloat, background: Background) -> CIImage {
        let rect = CGRect(origin: .zero, size: canvas)
        let placed = device.transformed(by: canvasPlacement(deviceSize: deviceSize, canvas: canvas, padding: padding),
                                        highQualityDownsample: true)
        return placed.composited(over: background.ciImage(in: rect)).cropped(to: rect)
    }

    /// Reproduces the canvas as the user sees it: same zoom and position, scaled to `output`
    /// pixels. If the window has been resized since recording started, the view is fitted.
    static func composeViewport(device: CIImage, deviceSize: CGSize, transform: ViewTransform,
                                output: CGSize, background: Background) -> CIImage {
        let rect = CGRect(origin: .zero, size: output)
        guard let placement = viewportPlacement(deviceSize: deviceSize, transform: transform, output: output) else {
            return background.ciImage(in: rect)
        }
        let placed = device.transformed(by: placement, highQualityDownsample: true)
        return placed.composited(over: background.ciImage(in: rect)).cropped(to: rect)
    }

    /// Maps the device canvas into an output canvas: centred and fitted inside `padding`.
    static func canvasPlacement(deviceSize: CGSize, canvas: CGSize, padding: CGFloat) -> CGAffineTransform {
        let available = CGSize(width: max(1, canvas.width - 2 * padding), height: max(1, canvas.height - 2 * padding))
        let scale = min(available.width / deviceSize.width, available.height / deviceSize.height)
        return CGAffineTransform(translationX: (canvas.width - deviceSize.width * scale) / 2,
                                 y: (canvas.height - deviceSize.height * scale) / 2)
            .scaledBy(x: scale, y: scale)
    }

    /// Maps the device canvas into `output` with the view's zoom and position, or nil when the
    /// view has no size yet.
    static func viewportPlacement(deviceSize: CGSize, transform: ViewTransform, output: CGSize) -> CGAffineTransform? {
        guard transform.canvasSize.width > 0, transform.canvasSize.height > 0 else { return nil }
        let pixelsPerPoint = min(output.width / transform.canvasSize.width,
                                 output.height / transform.canvasSize.height)
        let scale = transform.pointsPerUnit * pixelsPerPoint
        // Core Image is y-up, the view's pan is y-down.
        let centre = CGPoint(x: output.width / 2 + transform.pan.width * pixelsPerPoint,
                             y: output.height / 2 - transform.pan.height * pixelsPerPoint)
        return CGAffineTransform(translationX: centre.x - deviceSize.width * scale / 2,
                                 y: centre.y - deviceSize.height * scale / 2)
            .scaledBy(x: scale, y: scale)
    }

    // MARK: Direction

    /// A touch to show in a recording, at a 0...1 spot of the phone screen with y down.
    struct TapMark {
        static let lifetime: TimeInterval = 0.55
        var point: CGPoint
        var time: TimeInterval
    }

    /// Adds touches and the virtual camera to a finished frame. Core Image joins this crop to
    /// the scaling of the screen picture, so the phone stays sharp while the camera is pushed in.
    static func direct(_ image: CIImage, canvas: CGSize, screen: CGRect, camera: ShotCameraState,
                       taps: [TapMark], at time: TimeInterval) -> CIImage {
        func canvasPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: screen.minX + point.x * screen.width, y: screen.maxY - point.y * screen.height)
        }
        var result = image
        for tap in taps {
            let age = (time - tap.time) / TapMark.lifetime
            guard age >= 0, age < 1 else { continue }
            let radius = screen.width * (0.045 + 0.03 * age)
            guard let touch = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(cgPoint: canvasPoint(tap.point)),
                "inputRadius0": radius * 0.82,
                "inputRadius1": radius,
                "inputColor0": CIColor(red: 1, green: 1, blue: 1, alpha: 0.5 * (1 - age)),
                "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0),
            ])?.outputImage else { continue }
            result = touch.cropped(to: CGRect(origin: canvasPoint(tap.point), size: .zero).insetBy(dx: -radius, dy: -radius))
                .composited(over: result)
        }
        guard camera.zoom > 1.001 else { return result }
        let bounds = CGRect(origin: .zero, size: canvas)
        let crop = ShotCamera.crop(canvas: canvas, centre: canvasPoint(camera.focus), zoom: camera.zoom)
        return result
            .transformed(by: CGAffineTransform(scaleX: camera.zoom, y: camera.zoom)
                .translatedBy(x: -crop.minX, y: -crop.minY))
            .cropped(to: bounds)
    }

    // MARK: Recording plates

    /// Draws everything except the screen once, at the output size: background, body and shadow
    /// behind, cutout or frame artwork in front, and the screen shape. Recording then only has to
    /// scale each new screen picture, instead of redrawing and resampling the whole device.
    static func makePlate(layers: DeviceLayers, placement: CGAffineTransform, output: CGSize,
                          background: Background) -> CanvasPlate? {
        let rect = CGRect(origin: .zero, size: output)
        let deviceCanvas = CGRect(origin: .zero, size: layers.layout.canvasSize)
        let screenRect = flipped(layers.layout.screen.rect, in: deviceCanvas.height).applying(placement)
        let maskRect = screenRect.integral.intersection(rect)
        guard !maskRect.isEmpty else { return nil }
        let back = layers.ciUnderlay.transformed(by: placement, highQualityDownsample: true)
            .composited(over: background.ciImage(in: rect))
        let maskExtent = layers.ciMask.extent
        let mask = layers.ciMask
            .transformed(by: CGAffineTransform(scaleX: screenRect.width / maskExtent.width,
                                               y: screenRect.height / maskExtent.height))
            .transformed(by: CGAffineTransform(translationX: screenRect.minX, y: screenRect.minY))
        guard let backImage = bitmap(back, rect),
              let maskImage = bitmap(mask, maskRect) else { return nil }
        var frontImage: CIImage?
        if let overlay = layers.ciOverlay {
            guard let front = bitmap(overlay.transformed(by: placement, highQualityDownsample: true), rect) else { return nil }
            frontImage = front
        }
        return CanvasPlate(size: output, screenRect: screenRect, back: backImage, front: frontImage, mask: maskImage)
    }

    /// One recorded frame: the screen picture scaled into the plate's screen opening.
    static func compose(screen: CIImage, on plate: CanvasPlate) -> CIImage {
        let rect = CGRect(origin: .zero, size: plate.size)
        let target = plate.screenRect
        let source = screen.extent
        guard source.width > 0, source.height > 0 else { return plate.back }
        let scale = max(target.width / source.width, target.height / source.height)
        let filled = screen
            .transformed(by: CGAffineTransform(translationX: -source.minX, y: -source.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
            .transformed(by: CGAffineTransform(translationX: target.minX - (source.width * scale - target.width) / 2,
                                               y: target.minY - (source.height * scale - target.height) / 2))
            .cropped(to: target)
        // Masked over the plate, not blended with it: at the opening's fractional edges the
        // screen only partly covers a pixel, and the body behind must show through, not alpha.
        var image = filled.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: plate.mask,
        ]).composited(over: plate.back)
        if let front = plate.front { image = front.composited(over: image) }
        return image.cropped(to: rect)
    }

    /// Renders `image` once so later frames read pixels instead of re-running its filters.
    private static func bitmap(_ image: CIImage, _ rect: CGRect) -> CIImage? {
        guard let cgImage = context.createCGImage(image, from: rect, format: .RGBA8, colorSpace: colorSpace) else { return nil }
        return CIImage(cgImage: cgImage).transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
    }

    /// Output size of a View recording: the canvas at Retina resolution, times the video size.
    static func viewCanvasSize(points: CGSize, scale: CGFloat) -> CGSize {
        func even(_ value: CGFloat) -> CGFloat { max(2, (value * 2 * scale / 2).rounded() * 2) }
        return CGSize(width: even(points.width), height: even(points.height))
    }

    static func exportCanvasSize(for layers: DeviceLayers, padding: Double, output: OutputSize = .device,
                                 scale: CGFloat = 1) -> CGSize {
        func even(_ value: CGFloat) -> CGFloat { max(2, (value * scale / 2).rounded() * 2) }
        let device = layers.layout.canvasSize
        if let fixed = output.pixelSize(deviceIsLandscape: device.width > device.height) {
            return CGSize(width: even(fixed.width), height: even(fixed.height))
        }
        return CGSize(width: even(layers.layout.canvasSize.width + 2 * padding),
                      height: even(layers.layout.canvasSize.height + 2 * padding))
    }

    /// A framed PNG of one screen image, showing the whole device or, given `view`, exactly what
    /// the canvas shows. Safe to call off the main thread.
    static func png(screen: CIImage, settings: RenderSettings, view: ViewTransform? = nil) -> Data? {
        let landscape = screen.extent.width > screen.extent.height
        guard let layers = makeLayers(settings, landscape: landscape) else { return nil }
        let canvas = view.map { ViewShot.size(canvasPoints: $0.canvasSize, pointsPerUnit: Double($0.pointsPerUnit)) }
            ?? exportCanvasSize(for: layers, padding: settings.padding, output: settings.outputSize)
        guard canvas.width * canvas.height <= 120_000_000 else { return nil }
        let device = composeDevice(screen: screen, layers: layers)
        let image: CIImage
        if let view {
            image = composeViewport(device: device, deviceSize: layers.layout.canvasSize, transform: view,
                                    output: canvas, background: settings.background)
        } else {
            image = composeCanvas(device: device, deviceSize: layers.layout.canvasSize, canvas: canvas,
                                  padding: settings.padding, background: settings.background)
        }
        guard let cgImage = context.createCGImage(image, from: CGRect(origin: .zero, size: canvas),
                                                  format: .RGBA8, colorSpace: colorSpace) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// The frame around a plain dark screen, for previews of a model being edited.
    static func preview(_ settings: RenderSettings) -> CGImage? {
        guard let layers = makeLayers(settings, landscape: false) else { return nil }
        let size = layers.layout.screen.rect.size
        let screen = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: size.height),
            "inputPoint1": CIVector(x: size.width, y: 0),
            "inputColor0": CIColor(red: 0.16, green: 0.2, blue: 0.3),
            "inputColor1": CIColor(red: 0.05, green: 0.06, blue: 0.09),
        ])?.outputImage?.cropped(to: CGRect(origin: .zero, size: size)) ?? CIImage(color: .black)
        let image = composeDevice(screen: screen, layers: layers)
        return context.createCGImage(image, from: CGRect(origin: .zero, size: layers.layout.canvasSize),
                                     format: .RGBA8, colorSpace: colorSpace)
    }

    /// `preview` at a small size, for lists and galleries of models. The model is shrunk before it
    /// is drawn, which costs far less than drawing a full-size frame and scaling that down.
    static func thumbnail(of profile: DeviceProfile, finish: DeviceFinish, screenHeight: Int) -> CGImage? {
        var small = profile
        let factor = Double(screenHeight) / Double(max(1, profile.pixelHeight))
        if factor < 1 {
            small.setPixelSize(width: max(1, Int((Double(profile.pixelWidth) * factor).rounded())), height: screenHeight)
            small.scale = profile.scale * factor
        }
        return preview(RenderSettings(profile: small, customFrame: nil,
                                      appearance: FrameAppearance(style: .device, finish: finish, showCutout: true),
                                      backdrop: .transparent, padding: 0))
    }

    // MARK: Drawing

    private static func drawBody(_ layout: FrameLayout, _ appearance: FrameAppearance, in context: CGContext) {
        guard let body = layout.body, let glass = layout.glass else {
            // Screen and Clean styles: a soft shadow under the screen shape only.
            context.saveGState()
            let scale = appearance.shadow.scale
            if appearance.style == .screen && scale > 0 {
                context.setShadow(offset: CGSize(width: 0, height: -layout.canvasSize.height * 0.01 * scale),
                                  blur: layout.canvasSize.width * 0.035 * min(scale, 1.2),
                                  color: CGColor(gray: 0, alpha: min(0.6, 0.3 * scale)))
            }
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.addPath(continuous(layout.screen.rect, layout.screen.radius))
            context.fillPath()
            context.restoreGState()
            return
        }
        let base = appearance.finish.nsColor.usingColorSpace(.sRGB) ?? appearance.finish.nsColor
        func shade(_ amount: CGFloat) -> CGColor {
            (amount >= 0 ? base.blended(withFraction: amount, of: .white) : base.blended(withFraction: -amount, of: .black))?.cgColor ?? base.cgColor
        }
        let unit = Double(min(layout.canvasSize.width, layout.canvasSize.height))

        // Body and buttons cast one shared shadow.
        context.saveGState()
        let shadowScale = appearance.shadow.scale
        if shadowScale > 0 {
            // Blur grows less than opacity so a strong shadow still fits inside the canvas margin.
            context.setShadow(offset: CGSize(width: 0, height: -unit * 0.022 * shadowScale),
                              blur: unit * 0.075 * min(shadowScale, 1.2),
                              color: CGColor(gray: 0, alpha: min(0.75, 0.42 * shadowScale)))
        }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(shade(-0.12))
        for button in layout.buttons {
            context.addPath(continuous(button.rect, button.radius))
        }
        context.fillPath()
        context.addPath(continuous(body.rect, body.radius))
        context.fillPath()
        context.endTransparencyLayer()
        context.restoreGState()

        // Brushed metal band: light catches both long edges.
        context.saveGState()
        context.addPath(continuous(body.rect, body.radius))
        context.clip()
        let vertical = layout.isLandscape
        let colors = [shade(0.32), shade(0.04), shade(-0.14), shade(0.0), shade(0.26)] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 0.05, 0.5, 0.95, 1]) {
            let start = vertical ? CGPoint(x: body.rect.minX, y: body.rect.minY) : CGPoint(x: body.rect.minX, y: body.rect.minY)
            let end = vertical ? CGPoint(x: body.rect.minX, y: body.rect.maxY) : CGPoint(x: body.rect.maxX, y: body.rect.minY)
            context.drawLinearGradient(gradient, start: start, end: end, options: [])
        }
        context.restoreGState()

        let bandWidth = Double(glass.rect.minX - body.rect.minX)
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.28))
        context.setLineWidth(max(1, bandWidth * 0.16))
        let rim = body.rect.insetBy(dx: bandWidth * 0.3, dy: bandWidth * 0.3)
        context.addPath(continuous(rim, max(0, body.radius - bandWidth * 0.3)))
        context.strokePath()
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.4))
        context.setLineWidth(max(1, bandWidth * 0.08))
        context.addPath(continuous(body.rect.insetBy(dx: 0.5, dy: 0.5), body.radius))
        context.strokePath()

        // Front glass.
        context.setFillColor(CGColor(srgbRed: 0.02, green: 0.02, blue: 0.025, alpha: 1))
        context.addPath(continuous(glass.rect, glass.radius))
        context.fillPath()
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.07))
        context.setLineWidth(max(1, bandWidth * 0.12))
        context.addPath(continuous(glass.rect.insetBy(dx: bandWidth * 0.1, dy: bandWidth * 0.1), glass.radius))
        context.strokePath()
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.addPath(continuous(layout.screen.rect, layout.screen.radius))
        context.fillPath()

        if let home = layout.homeButton {
            context.setFillColor(CGColor(gray: 0.06, alpha: 1))
            context.fillEllipse(in: home)
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
            context.setLineWidth(max(1, home.width * 0.025))
            context.strokeEllipse(in: home.insetBy(dx: home.width * 0.02, dy: home.width * 0.02))
        }
        if let earpiece = layout.earpiece {
            context.setFillColor(CGColor(gray: 0.13, alpha: 1))
            context.addPath(continuous(earpiece.rect, earpiece.radius))
            context.fillPath()
        }
        if let camera = layout.camera {
            context.setFillColor(CGColor(srgbRed: 0.06, green: 0.07, blue: 0.11, alpha: 1))
            context.fillEllipse(in: camera)
            context.setFillColor(CGColor(gray: 1, alpha: 0.12))
            context.fillEllipse(in: camera.insetBy(dx: camera.width * 0.3, dy: camera.height * 0.3)
                .offsetBy(dx: -camera.width * 0.1, dy: -camera.height * 0.1))
        }
    }

    /// A bitmap context with a top-left origin so layout rects can be used directly.
    private static func draw(_ size: CGSize, _ body: (CGContext) -> Void) -> CGImage? {
        let width = Int(size.width.rounded(.up)), height = Int(size.height.rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        body(context)
        return context.makeImage()
    }

    /// Draws upright in a flipped (top-left origin) context.
    private static func drawImage(_ image: CGImage, in rect: CGRect, _ context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: rect)
        context.restoreGState()
    }

    /// Apple-style continuous corners, matching SwiftUI's preview shapes.
    private static func continuous(_ rect: CGRect, _ radius: Double) -> CGPath {
        RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
    }

    private static func rotatedCounterClockwise(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: height, height: width, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: CGFloat(height), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func flipped(_ rect: CGRect, in height: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}
