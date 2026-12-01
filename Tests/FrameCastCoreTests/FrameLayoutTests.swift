import XCTest
@testable import FrameCastCore

final class FrameLayoutTests: XCTestCase {
    private let iPhone15 = DeviceProfile.profile(id: "iphone-15-pro")!

    func testFramelessScreenshotKeepsItsOwnShape() {
        let profile = DeviceProfile.resolve(width: 3024, height: 1964)
        for style in [FrameStyle.screen, .clean] {
            let layout = FrameLayout(profile: profile, style: style, landscape: true)
            XCTAssertEqual(layout.screen.rect.size, CGSize(width: 3024, height: 1964))
            XCTAssertGreaterThan(layout.canvasSize.width, layout.canvasSize.height)
        }
    }

    func testViewShotIsAtLeastRetina() {
        XCTAssertEqual(ViewShot.size(canvasPoints: CGSize(width: 1000, height: 700), pointsPerUnit: 2),
                       CGSize(width: 2000, height: 1400))
    }

    func testViewShotKeepsTheSourcesFullSharpness() {
        XCTAssertEqual(ViewShot.size(canvasPoints: CGSize(width: 1000, height: 700), pointsPerUnit: 0.25),
                       CGSize(width: 4000, height: 2800))
    }

    func testViewShotStaysAReasonableSize() {
        let size = ViewShot.size(canvasPoints: CGSize(width: 2000, height: 1000), pointsPerUnit: 0.1)
        XCTAssertEqual(size.width, 8192)
        XCTAssertEqual(size.height, 4096)
    }

    func testViewShotHasEvenDimensions() {
        let size = ViewShot.size(canvasPoints: CGSize(width: 1001.3, height: 700.6), pointsPerUnit: 3)
        XCTAssertEqual(size.width.truncatingRemainder(dividingBy: 2), 0)
        XCTAssertEqual(size.height.truncatingRemainder(dividingBy: 2), 0)
    }

    func testDeviceFrameWrapsScreenConcentrically() {
        let layout = FrameLayout(profile: iPhone15, style: .device)
        let body = try! XCTUnwrap(layout.body), glass = try! XCTUnwrap(layout.glass)
        XCTAssertEqual(layout.screen.rect.size, CGSize(width: 1179, height: 2556))
        XCTAssertTrue(glass.rect.contains(layout.screen.rect))
        XCTAssertTrue(body.rect.contains(glass.rect))
        XCTAssertEqual(glass.radius, layout.screen.radius + Double(layout.screen.rect.minX - glass.rect.minX), accuracy: 0.01)
        XCTAssertEqual(body.radius - glass.radius, iPhone15.band * iPhone15.scale, accuracy: 0.01)
        XCTAssertNotNil(layout.cutout)
        XCTAssertEqual(layout.buttons.count, 4)
    }

    func testEverythingFitsInsideAnEvenCanvas() {
        for profile in DeviceProfile.catalog {
            for style in FrameStyle.allCases {
                for landscape in [false, true] {
                    let layout = FrameLayout(profile: profile, style: style, landscape: landscape)
                    let canvas = CGRect(origin: .zero, size: layout.canvasSize)
                    XCTAssertEqual(layout.canvasSize.width.truncatingRemainder(dividingBy: 2), 0, profile.id)
                    XCTAssertEqual(layout.canvasSize.height.truncatingRemainder(dividingBy: 2), 0, profile.id)
                    XCTAssertTrue(canvas.contains(layout.screen.rect), "\(profile.id) \(style)")
                    for button in layout.buttons { XCTAssertTrue(canvas.contains(button.rect), profile.id) }
                }
            }
        }
    }

    func testLandscapeRotatesTopToTheLeft() {
        let portrait = FrameLayout(profile: iPhone15, style: .device)
        let landscape = FrameLayout(profile: iPhone15, style: .device, landscape: true)
        XCTAssertTrue(landscape.isLandscape)
        XCTAssertEqual(landscape.canvasSize, CGSize(width: portrait.canvasSize.height, height: portrait.canvasSize.width))
        XCTAssertEqual(landscape.screen.rect.size, CGSize(width: 2556, height: 1179))
        let island = try! XCTUnwrap(landscape.cutout)
        XCTAssertLessThan(island.rect.midX, landscape.screen.rect.midX, "Dynamic Island should sit on the left")
        XCTAssertEqual(island.rect.midY, landscape.screen.rect.midY, accuracy: 0.5)
    }

    func testCleanHasNoDecoration() {
        let layout = FrameLayout(profile: iPhone15, style: .clean)
        XCTAssertNil(layout.body)
        XCTAssertNil(layout.cutout)
        XCTAssertEqual(layout.screen.radius, 0)
        XCTAssertEqual(layout.canvasSize, CGSize(width: 1180, height: 2556))
    }

    func testHomeButtonDevicesGetChinAndButton() {
        let layout = FrameLayout(profile: DeviceProfile.profile(id: "iphone-se")!, style: .device)
        let home = try! XCTUnwrap(layout.homeButton)
        XCTAssertGreaterThan(home.minY, layout.screen.rect.maxY)
        XCTAssertNotNil(layout.earpiece)
        XCTAssertNil(layout.cutout)
    }

    func testImportedFrameMapsHoleToNativePixels() {
        let hole = CGRect(x: 120, y: 110, width: 1179, height: 2556)
        let layout = FrameLayout(frameImageSize: CGSize(width: 1419, height: 2796), hole: hole,
                                 nativeScreenShortSide: 1179)
        XCTAssertEqual(layout.nativePixelsPerUnit, 1, accuracy: 0.0001)
        XCTAssertEqual(layout.screen.rect.size, hole.size)
        XCTAssertTrue(CGRect(origin: .zero, size: layout.canvasSize).contains(try! XCTUnwrap(layout.frameImage)))
    }

    func testProfileMatching() {
        XCTAssertEqual(DeviceProfile.match(width: 1179, height: 2556)?.id, "iphone-16")
        XCTAssertEqual(DeviceProfile.match(width: 2556, height: 1179)?.id, "iphone-16", "landscape input")
        XCTAssertEqual(DeviceProfile.match(width: 750, height: 1334)?.id, "iphone-se")
        XCTAssertEqual(DeviceProfile.match(width: 1488, height: 2266)?.family, .iPad)
        // Downscaled capture streams still find a model with the same shape.
        XCTAssertEqual(DeviceProfile.match(width: 603, height: 1311)?.id, "iphone-17-pro")
        XCTAssertNil(DeviceProfile.match(width: 1000, height: 1000))
        XCTAssertEqual(DeviceProfile.resolve(width: 1000, height: 1000).id, "generic-tablet")
        XCTAssertEqual(DeviceProfile.resolve(width: 0, height: 0).pixelWidth, 1)
    }

    func testSizingModes() {
        let layout = FrameLayout(profile: iPhone15, style: .device)
        XCTAssertNil(SizingMode.fit.pointsPerUnit(layout: layout, profile: iPhone15, backingScale: 2, displayPointsPerMM: 4))
        XCTAssertEqual(SizingMode.actualPixels.pointsPerUnit(layout: layout, profile: iPhone15,
                                                             backingScale: 2, displayPointsPerMM: 4)!, 0.5)
        let ppu = SizingMode.trueSize.pointsPerUnit(layout: layout, profile: iPhone15, backingScale: 2,
                                                    displayPointsPerMM: 4)!
        // 1179 px at 460 ppi is about 65.1 mm, which is about 260 points at 4 points/mm.
        XCTAssertEqual(ppu * 1179, 65.1 * 4, accuracy: 1)
    }

    func testPreviewSizeFitsWithoutDistortion() {
        let size = PreviewSize.fitted(aspectRatio: 0.5, maxWidth: 600, maxHeight: 600)
        XCTAssertEqual(size.width, 300)
        XCTAssertEqual(size.height, 600)
        XCTAssertEqual(PreviewSize.fitted(aspectRatio: .nan, maxWidth: 10, maxHeight: 10).width, 0)
    }
}
