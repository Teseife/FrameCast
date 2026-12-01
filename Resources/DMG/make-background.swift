// Draws the DMG window's background into this folder: background.png (1x), background@2x.png
// (Retina) and background.tiff, which holds both and is what the DMG uses. Run it again after
// changing anything here, and commit all three:
//
//   swift Resources/DMG/make-background.swift
//
// Warm paper with the app icon's coral sweep along the bottom and a quiet arrow from the app to
// Applications. Finder draws icon labels in black over a background picture, even in dark mode,
// so the art stays light whatever the appearance. The icon positions must match tools/make-dmg.sh.
import AppKit

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

// The window shows 640 x 400 points of this on macOS 26, and a few more on older systems, whose
// title bars are shorter, so the art runs on below. Finder positions are icon centres.
let size = CGSize(width: 640, height: 420)
let visibleHeight: CGFloat = 400
let appCentre = CGPoint(x: 170, y: 190)
let applicationsCentre = CGPoint(x: 470, y: 190)
let iconSize: CGFloat = 128

func hex(_ v: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255,
            blue: CGFloat(v & 255) / 255, alpha: alpha)
}
// From the app icon (Resources/AppIcon.icon): a dimmed cream of the frame mark, the coral sweep's
// gradient and the charcoal fill.
let paper = hex(0xF4F1EC)
let coral = [hex(0xFF9176), hex(0xF76E54), hex(0xD64D39)]
let charcoal = hex(0x292B2C, 0.55)

// Draws in top-left-origin points, like Finder's coordinates.
func draw(in ctx: CGContext) {
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)

    ctx.setFillColor(paper)
    ctx.fill(CGRect(origin: .zero, size: size))

    // The icon's coral sweep (coral.svg, in a 1024 box), stretched along the bottom edge, below the
    // labels.
    let top: CGFloat = 318
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x * size.width / 1024, y: top + (y - 235) * (visibleHeight - top) / (1024 - 235))
    }
    let sweep = CGMutablePath()
    sweep.move(to: p(0, 915))
    sweep.addCurve(to: p(357, 769), control1: p(92, 842), control2: p(221, 804))
    sweep.addCurve(to: p(754, 538), control1: p(559, 717), control2: p(675, 660))
    sweep.addCurve(to: p(1024, 235), control1: p(819, 438), control2: p(855, 293))
    sweep.addLine(to: CGPoint(x: size.width, y: size.height))
    sweep.addLine(to: CGPoint(x: 0, y: size.height))
    sweep.closeSubpath()
    ctx.saveGState()
    ctx.addPath(sweep)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: coral as CFArray, locations: [0, 0.48, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: top),
                           end: CGPoint(x: size.width, y: visibleHeight), options: [])
    ctx.restoreGState()

    // The arrow from the app to Applications: a plain line with an open head.
    let gap: CGFloat = 26, head: CGFloat = 9
    let x0 = appCentre.x + iconSize / 2 + gap, x1 = applicationsCentre.x - iconSize / 2 - gap
    let y = appCentre.y
    let arrow = CGMutablePath()
    arrow.move(to: CGPoint(x: x0, y: y))
    arrow.addLine(to: CGPoint(x: x1, y: y))
    arrow.move(to: CGPoint(x: x1 - head, y: y - head))
    arrow.addLine(to: CGPoint(x: x1, y: y))
    arrow.addLine(to: CGPoint(x: x1 - head, y: y + head))
    ctx.addPath(arrow)
    ctx.setLineWidth(2)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(charcoal)
    ctx.strokePath()
}

func png(scale: CGFloat) -> Data {
    let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.scaleBy(x: scale, y: scale)
    draw(in: ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    rep.size = size   // 72 dpi at 1x, 144 at 2x, so Finder shows both at 640 x 420 points
    return rep.representation(using: .png, properties: [:])!
}

let one = folder.appendingPathComponent("background.png")
let two = folder.appendingPathComponent("background@2x.png")
let tiff = folder.appendingPathComponent("background.tiff")
try png(scale: 1).write(to: one)
try png(scale: 2).write(to: two)

let tiffutil = Process()
tiffutil.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
tiffutil.arguments = ["-cathidpicheck", one.path, two.path, "-out", tiff.path]
try tiffutil.run()
tiffutil.waitUntilExit()
guard tiffutil.terminationStatus == 0 else { fatalError("tiffutil failed") }
print("Wrote background.png, background@2x.png and background.tiff in \(folder.path)")
