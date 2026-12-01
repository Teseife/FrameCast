import XCTest
@testable import FrameCastCore

final class CaptureHealthTests: XCTestCase {
    private let width = 108
    private let height = 234

    /// A BGRA buffer where `opaque` decides each pixel's alpha.
    private func thumbnail(colour: UInt8, opaque: (Int, Int) -> Bool) -> FrameThumbnail {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width where opaque(x, y) {
                let index = (y * width + x) * 4
                pixels[index] = colour
                pixels[index + 1] = colour
                pixels[index + 2] = colour
                pixels[index + 3] = 255
            }
        }
        return pixels.withUnsafeBufferPointer {
            FrameThumbnail(bgra: $0.baseAddress!, width: width, height: height, bytesPerRow: width * 4)
        }
    }

    private func judge(_ thumbnail: FrameThumbnail, listedShortSide: Double = 326) -> CaptureHealth {
        CaptureHealth.judge(fillWidth: thumbnail.fillWidth, fillHeight: thumbnail.fillHeight,
                            referenceFill: (1, 1), listedShortSide: listedShortSide)
    }

    func testOpaqueFullBufferIsLive() {
        let full = thumbnail(colour: 200) { _, _ in true }
        XCTAssertEqual(full.fillWidth, 1)
        XCTAssertEqual(full.fillHeight, 1)
        XCTAssertEqual(judge(full), .live)
    }

    func testOpaqueBlackFullBufferIsLive() {
        XCTAssertEqual(judge(thumbnail(colour: 0) { _, _ in true }), .live)
    }

    func testSmallOpaqueCornerIsThumbnail() {
        XCTAssertEqual(judge(thumbnail(colour: 200) { x, y in x < 12 && y < 26 }), .thumbnail)
    }

    func testTransparentBufferIsBlank() {
        XCTAssertEqual(judge(thumbnail(colour: 200) { _, _ in false }), .blank)
    }

    func testFullFillInASmallListedWindowIsThumbnail() {
        XCTAssertEqual(judge(thumbnail(colour: 200) { _, _ in true }, listedShortSide: 127), .thumbnail)
    }
}
