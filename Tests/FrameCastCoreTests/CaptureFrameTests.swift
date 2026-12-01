import XCTest
@testable import FrameCastCore

final class CaptureFrameTests: XCTestCase {
    private let canvas = CGSize(width: 1000, height: 800)

    func testNoShapeUsesTheWholeCanvas() {
        XCTAssertEqual(CaptureFrame.size(aspect: nil, in: canvas), canvas)
    }

    func testShapeFitsInsideTheCanvasMargin() {
        let wide = CaptureFrame.size(aspect: 2, in: canvas)
        XCTAssertEqual(wide.width, 1000 - 2 * CaptureFrame.margin, accuracy: 0.01)
        XCTAssertEqual(wide.height, wide.width / 2, accuracy: 0.01)
        let tall = CaptureFrame.size(aspect: 0.5, in: canvas)
        XCTAssertEqual(tall.height, 800 - 2 * CaptureFrame.margin, accuracy: 0.01)
        XCTAssertEqual(tall.width, tall.height / 2, accuracy: 0.01)
    }

    func testShowingARectZoomsItToFillTheFrameAndCentresIt() {
        let rect = CGRect(x: -50, y: 100, width: 200, height: 100)
        let placement = CaptureFrame.placement(showing: rect, in: canvas, zoomRange: 0.25...8)
        XCTAssertEqual(placement.aspect, 2, accuracy: 0.001)
        XCTAssertEqual(placement.zoom, (1000 - 2 * CaptureFrame.margin) / 200, accuracy: 0.001)
        XCTAssertEqual(placement.pan.width, -50 * placement.zoom, accuracy: 0.01)
        XCTAssertEqual(placement.pan.height, -150 * placement.zoom, accuracy: 0.01)
    }

    func testZoomStaysInRange() {
        let tiny = CGRect(x: 0, y: 0, width: 1, height: 1)
        XCTAssertEqual(CaptureFrame.placement(showing: tiny, in: canvas, zoomRange: 0.25...8).zoom, 8)
    }

    func testDraggingACornerKeepsTheOppositeCornerStill() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let dragged = CaptureFrame.dragged(start, corner: .bottomRight, to: CGPoint(x: 160, y: 50),
                                           aspect: nil, minimumSide: 10)
        XCTAssertEqual(dragged, CGRect(x: 0, y: 0, width: 160, height: 50))
    }

    func testDraggingTheTopLeftCornerMovesTheOrigin() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let dragged = CaptureFrame.dragged(start, corner: .topLeft, to: CGPoint(x: 40, y: 30),
                                           aspect: nil, minimumSide: 10)
        XCTAssertEqual(dragged, CGRect(x: 40, y: 30, width: 60, height: 70))
    }

    func testDraggingStopsAtTheMinimumSize() {
        let start = CGRect(x: 0, y: 0, width: 100, height: 100)
        let dragged = CaptureFrame.dragged(start, corner: .bottomRight, to: CGPoint(x: -500, y: 2),
                                           aspect: nil, minimumSide: 10)
        XCTAssertEqual(dragged, CGRect(x: 0, y: 0, width: 10, height: 10))
    }

    func testDraggingKeepsALockedShape() {
        let start = CGRect(x: 0, y: 0, width: 160, height: 90)
        let dragged = CaptureFrame.dragged(start, corner: .bottomRight, to: CGPoint(x: 320, y: 90),
                                           aspect: 16.0 / 9, minimumSide: 10)
        XCTAssertEqual(dragged.width, 320, accuracy: 0.01)
        XCTAssertEqual(dragged.height, 180, accuracy: 0.01)
        XCTAssertEqual(dragged.origin, .zero)
    }

    func testReshapingKeepsTheCentreAndArea() {
        let rect = CGRect(x: 10, y: 20, width: 200, height: 50)
        let square = CaptureFrame.reshaped(rect, aspect: 1)
        XCTAssertEqual(square.width, 100, accuracy: 0.01)
        XCTAssertEqual(square.height, 100, accuracy: 0.01)
        XCTAssertEqual(square.midX, rect.midX, accuracy: 0.01)
        XCTAssertEqual(square.midY, rect.midY, accuracy: 0.01)
    }

    func testCornerNearAPointIsFoundWithinReach() {
        let rect = CGRect(x: 10, y: 10, width: 100, height: 50)
        XCTAssertEqual(CaptureFrame.corner(of: rect, near: CGPoint(x: 108, y: 58), reach: 8), .bottomRight)
        XCTAssertEqual(CaptureFrame.corner(of: rect, near: CGPoint(x: 12, y: 12), reach: 8), .topLeft)
        XCTAssertNil(CaptureFrame.corner(of: rect, near: CGPoint(x: 60, y: 35), reach: 8))
    }
}
