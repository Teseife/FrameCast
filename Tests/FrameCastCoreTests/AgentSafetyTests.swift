import XCTest
@testable import FrameCastCore

final class AgentSafetyTests: XCTestCase {
    func testToolsOnlyActOnTheIPhone() {
        XCTAssertNil(AgentRouting.problem(tool: "phone_tap", kind: .iPhone))
        XCTAssertNil(AgentRouting.problem(tool: "read_screen", kind: .iPhone))
        XCTAssertNil(AgentRouting.problem(tool: "film_shot", kind: .iPhone))
        XCTAssertNil(AgentRouting.problem(tool: "phone_status", kind: .iPad))
        XCTAssertNil(AgentRouting.problem(tool: "review_video", kind: .iPad))
        XCTAssertNil(AgentRouting.problem(tool: "set_scene", kind: .iPad))
        // An iPad over USB can't be driven, and tools must not fall back to iPhone Mirroring.
        XCTAssertNotNil(AgentRouting.problem(tool: "film_shot", kind: .iPad))
        XCTAssertNotNil(AgentRouting.problem(tool: "phone_tap", kind: .iPad))
        XCTAssertNotNil(AgentRouting.problem(tool: "read_screen", kind: .iPad))
    }
}
