import XCTest
@testable import FrameCastCore

final class MCPServerTests: XCTestCase {
    private let server = MCPServer(
        name: "framecast", version: "1", instructions: "Hi",
        tools: [MCPTool("echo", "Echoes", properties: ["text": .object(["type": .string("string")])], required: ["text"])],
        call: { _, arguments in .text(arguments["text"]?.string ?? "") })

    private func send(_ text: String) async throws -> JSONValue? {
        guard let reply = await server.respond(to: Data(text.utf8)) else { return nil }
        return try JSONDecoder().decode(JSONValue.self, from: reply)
    }

    func testInitializeEchoesTheClientVersionAndAdvertisesTools() async throws {
        let reply = try await send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        XCTAssertEqual(reply?["result"]?["protocolVersion"]?.string, "2025-03-26")
        XCTAssertNotNil(reply?["result"]?["capabilities"]?["tools"])
        XCTAssertEqual(reply?["result"]?["instructions"]?.string, "Hi")
    }

    func testNumericIDsComeBackWhole() async throws {
        let raw = await server.respond(to: Data(#"{"jsonrpc":"2.0","id":7,"method":"ping"}"#.utf8))
        XCTAssertTrue(String(data: try XCTUnwrap(raw), encoding: .utf8)!.contains("\"id\":7"))
    }

    func testNotificationsGetNoReply() async throws {
        let reply = try await send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(reply)
    }

    func testListsToolsWithASchema() async throws {
        let reply = try await send(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#)
        let tool = reply?["result"]?["tools"]?.array?.first
        XCTAssertEqual(tool?["name"]?.string, "echo")
        XCTAssertEqual(tool?["inputSchema"]?["type"]?.string, "object")
        XCTAssertEqual(tool?["inputSchema"]?["required"]?.array, [.string("text")])
    }

    func testCallsATool() async throws {
        let reply = try await send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hello"}}}"#)
        XCTAssertEqual(reply?["result"]?["content"]?.array?.first?["text"]?.string, "hello")
        XCTAssertEqual(reply?["result"]?["isError"]?.bool, false)
    }

    func testRejectsUnknownToolsMethodsAndBadJSON() async throws {
        let tool = try await send(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"nope"}}"#)
        XCTAssertEqual(tool?["error"]?["code"]?.number, -32602)
        let method = try await send(#"{"jsonrpc":"2.0","id":4,"method":"nope"}"#)
        XCTAssertEqual(method?["error"]?["code"]?.number, -32601)
        let parse = try await send("not json")
        XCTAssertEqual(parse?["error"]?["code"]?.number, -32700)
    }
}

final class ShotScriptTests: XCTestCase {
    private func script(_ text: String) throws -> ShotScript {
        try ShotScript(json: JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))
    }

    func testParsesEveryKindOfStep() throws {
        let parsed = try script(#"""
        {"autoZoom": 1.8, "steps": [
          {"open": "Calculator"},
          {"tap": "Done"},
          {"tap": {"text": "Next", "occurrence": 2}},
          {"tap": {"x": 0.5, "y": 0.25}},
          {"longPress": {"text": "Photo", "seconds": 2}},
          {"swipe": "up"},
          {"swipe": {"direction": "left", "distance": 0.7, "seconds": 0.3}},
          {"type": "hello"},
          {"key": "return"},
          {"home": true},
          {"appSwitcher": true},
          {"hold": 1.5},
          {"waitFor": {"text": "Loading", "gone": true, "timeout": 5}},
          {"camera": {"zoom": 2, "x": 0.5, "y": 0.8, "seconds": 1}},
          {"camera": "fit"}
        ]}
        """#)
        XCTAssertEqual(parsed.autoZoom, 1.8)
        XCTAssertEqual(parsed.steps, [
            .open("Calculator"),
            .tap(.text("Done", occurrence: 1)),
            .tap(.text("Next", occurrence: 2)),
            .tap(.point(CGPoint(x: 0.5, y: 0.25))),
            .longPress(.text("Photo", occurrence: 1), seconds: 2),
            .swipe(.up, distance: 0.5, seconds: 0.5),
            .swipe(.left, distance: 0.7, seconds: 0.3),
            .type("hello"),
            .key("return"),
            .home,
            .appSwitcher,
            .hold(seconds: 1.5),
            .waitFor(text: "Loading", gone: true, timeout: 5),
            .camera(ShotCameraState(zoom: 2, focus: CGPoint(x: 0.5, y: 0.8)), seconds: 1),
            .camera(.fit, seconds: 0.6),
        ])
    }

    func testErrorsNameTheStep() {
        XCTAssertThrowsError(try script(#"{"steps": [{"home": true}, {"fly": true}]}"#)) { error in
            XCTAssertEqual((error as? ShotScriptError)?.message, "Step 2: unknown action \"fly\".")
        }
    }

    func testRejectsBadInput() {
        for text in [#"{"steps": []}"#, #"{"steps": [{"tap": {"x": 2, "y": 0}}]}"#,
                     #"{"steps": [{"swipe": "sideways"}]}"#, #"{"steps": [{"key": "banana"}]}"#,
                     #"{"steps": [{"camera": {"zoom": 9}}]}"#, #"{"autoZoom": 9, "steps": [{"home": true}]}"#,
                     #"{"steps": [{"home": true, "hold": 1}]}"#] {
            XCTAssertThrowsError(try script(text), text)
        }
    }
}

final class ShotCameraTests: XCTestCase {
    func testMovesEaseFromStartToEnd() {
        var camera = ShotCamera()
        let target = ShotCameraState(zoom: 3, focus: CGPoint(x: 0.2, y: 0.8))
        camera.move(to: target, at: 10, seconds: 2)
        XCTAssertEqual(camera.state(at: 9), .fit)
        XCTAssertEqual(camera.state(at: 10), .fit)
        XCTAssertEqual(camera.state(at: 11).zoom, 2, accuracy: 0.001)
        XCTAssertLessThan(camera.state(at: 10.5).zoom, 1.5)
        XCTAssertEqual(camera.state(at: 12), target)
        XCTAssertEqual(camera.state(at: 50), target)
    }

    func testANewMoveStartsFromWhereTheCameraIs() {
        var camera = ShotCamera()
        camera.move(to: ShotCameraState(zoom: 3, focus: CGPoint(x: 0.5, y: 0.5)), at: 0, seconds: 2)
        let midway = camera.state(at: 1)
        camera.move(to: .fit, at: 1, seconds: 2)
        XCTAssertEqual(camera.state(at: 1), midway)
    }

    func testCropStaysInsideTheCanvas() {
        let canvas = CGSize(width: 1000, height: 500)
        XCTAssertEqual(ShotCamera.crop(canvas: canvas, centre: CGPoint(x: 500, y: 250), zoom: 2),
                       CGRect(x: 250, y: 125, width: 500, height: 250))
        XCTAssertEqual(ShotCamera.crop(canvas: canvas, centre: CGPoint(x: 0, y: 500), zoom: 2),
                       CGRect(x: 0, y: 250, width: 500, height: 250))
        XCTAssertEqual(ShotCamera.crop(canvas: canvas, centre: CGPoint(x: 3, y: 9), zoom: 1),
                       CGRect(origin: .zero, size: canvas))
    }
}

final class ScreenTextTests: XCTestCase {
    private let items = [
        ScreenText(text: "Settings", frame: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1)),
        ScreenText(text: "Open Settings", frame: CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.1)),
        ScreenText(text: "Done", frame: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.1)),
        ScreenText(text: "done", frame: CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.1)),
    ]

    func testPrefersAnExactMatch() {
        XCTAssertEqual(ScreenText.find("settings", in: items)?.text, "Settings")
    }

    func testFallsBackToPartialMatches() {
        XCTAssertEqual(ScreenText.find("Open", in: items)?.text, "Open Settings")
    }

    func testPicksAnOccurrence() {
        XCTAssertEqual(ScreenText.find("Done", in: items, occurrence: 2)?.frame.minY, 0.7)
        XCTAssertNil(ScreenText.find("Done", in: items, occurrence: 3))
        XCTAssertNil(ScreenText.find("Nothing", in: items))
    }

    func testCentreIsTheMiddleOfTheFrame() {
        XCTAssertEqual(items[0].centre.x, 0.2, accuracy: 0.0001)
        XCTAssertEqual(items[0].centre.y, 0.15, accuracy: 0.0001)
    }
}

final class MirroringGeometryTests: XCTestCase {
    private let window = CGRect(x: 813, y: 173, width: 326, height: 720)

    func testScreenAreaMatchesTheLiveWindow() {
        XCTAssertEqual(MirroringGeometry.screenRect(window: window.size), CGRect(x: 8, y: 38, width: 310, height: 674))
    }

    func testScreenAreaHasAPhoneShape() {
        let rect = MirroringGeometry.screenRect(window: window.size)
        XCTAssertEqual(rect.width / rect.height, 1206.0 / 2622.0, accuracy: 0.002)
    }

    func testMapsNormalisedPointsToTheDisplay() {
        XCTAssertEqual(MirroringGeometry.displayPoint(.zero, window: window), CGPoint(x: 821, y: 211))
        XCTAssertEqual(MirroringGeometry.displayPoint(CGPoint(x: 1, y: 1), window: window), CGPoint(x: 1131, y: 885))
    }

    func testCaptureSizeIsEvenAndNearNative() {
        let size = MirroringGeometry.captureSize(window: window.size)
        XCTAssertEqual(size.width.truncatingRemainder(dividingBy: 2), 0)
        XCTAssertEqual(size.height.truncatingRemainder(dividingBy: 2), 0)
        XCTAssertEqual(size.width, 1206, accuracy: 40)
    }

    func testAMatchingModelIsFoundFromTheCaptureSize() {
        let size = MirroringGeometry.captureSize(window: window.size)
        XCTAssertNotNil(DeviceProfile.match(width: Int(size.width), height: Int(size.height)))
    }
}

final class PhoneGestureTests: XCTestCase {
    func testScrollsConserveDistanceAndClose() {
        for (delta, seconds) in [(-300.0, 1.0), (200.0, 0.5), (800.0, 0.2)] {
            let events = ScrollPlan.events(deltaY: delta, seconds: seconds)
            XCTAssertEqual(Double(events.map { Int($0.vertical) }.reduce(0, +)), delta * 3, accuracy: 1)
            XCTAssertEqual(events.first?.scrollPhase, ScrollPlan.phaseMayBegin)
            XCTAssertTrue(events.contains { $0.scrollPhase == 4 }, "the finger has to lift")
        }
    }

    func testOnlyFlicksCoast() {
        XCTAssertFalse(ScrollPlan.events(deltaY: 100, seconds: 1).contains { $0.momentumPhase != 0 })
        XCTAssertEqual(ScrollPlan.events(deltaY: 800, seconds: 0.2).last?.momentumPhase, 3)
    }

    func testPathsAreCentred() {
        let path = SwipeDirection.up.path(distance: 0.5)
        XCTAssertEqual(path.from, CGPoint(x: 0.5, y: 0.75))
        XCTAssertEqual(path.to, CGPoint(x: 0.5, y: 0.25))
    }

    func testMapsCharactersToKeys() {
        XCTAssertEqual(KeyMap.press(for: "a"), KeyMap.Press(code: 0, shift: false))
        XCTAssertEqual(KeyMap.press(for: "A"), KeyMap.Press(code: 0, shift: true))
        XCTAssertEqual(KeyMap.press(for: "!"), KeyMap.Press(code: 18, shift: true))
        XCTAssertNil(KeyMap.press(for: "é"))
        XCTAssertNil(KeyMap.press(for: "😀"))
    }
}
