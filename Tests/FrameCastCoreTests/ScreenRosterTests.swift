import XCTest
@testable import FrameCastCore

final class ScreenRosterTests: XCTestCase {
    func testUnpluggedPhoneMakesWayForTheNewOne() {
        var roster = ScreenRoster()
        let usable = roster.usableScreens(listed: ["old", "new"], pluggedIn: 1, selected: "old", selectedIsLive: false)
        XCTAssertEqual(usable, ["new"])
    }

    func testUnpluggedPhoneIsDroppedWithNothingToReplaceIt() {
        var roster = ScreenRoster()
        XCTAssertEqual(roster.usableScreens(listed: ["old"], pluggedIn: 0, selected: "old", selectedIsLive: false), [])
    }

    func testUnpluggedPhoneStaysHiddenOnceItIsNoLongerSelected() {
        var roster = ScreenRoster()
        _ = roster.usableScreens(listed: ["old"], pluggedIn: 0, selected: "old", selectedIsLive: false)
        XCTAssertEqual(roster.usableScreens(listed: ["old"], pluggedIn: 0, selected: nil, selectedIsLive: false), [])
        XCTAssertEqual(roster.usableScreens(listed: ["old", "new"], pluggedIn: 1, selected: "new", selectedIsLive: false), ["new"])
    }

    func testSleepingPhoneThatIsStillPluggedInIsKept() {
        var roster = ScreenRoster()
        let usable = roster.usableScreens(listed: ["asleep", "other"], pluggedIn: 2, selected: "asleep", selectedIsLive: false)
        XCTAssertEqual(usable, ["asleep", "other"])
    }

    func testPhoneSendingVideoIsNeverDropped() {
        var roster = ScreenRoster()
        XCTAssertEqual(roster.usableScreens(listed: ["live"], pluggedIn: 0, selected: "live", selectedIsLive: true), ["live"])
    }

    func testPhonePluggedBackInReturnsWhileStillListed() {
        var roster = ScreenRoster()
        _ = roster.usableScreens(listed: ["old"], pluggedIn: 0, selected: "old", selectedIsLive: false)
        XCTAssertEqual(roster.usableScreens(listed: ["old"], pluggedIn: 1, selected: nil, selectedIsLive: false), ["old"])
    }

    func testPhonePluggedBackInReturnsAfterLeavingTheList() {
        var roster = ScreenRoster()
        _ = roster.usableScreens(listed: ["old", "new"], pluggedIn: 1, selected: "old", selectedIsLive: false)
        XCTAssertEqual(roster.usableScreens(listed: ["new"], pluggedIn: 1, selected: "new", selectedIsLive: true), ["new"])
        XCTAssertEqual(roster.usableScreens(listed: ["old", "new"], pluggedIn: 2, selected: "new", selectedIsLive: true), ["old", "new"])
    }

    func testSelectedCameraLeavesScreensAlone() {
        var roster = ScreenRoster()
        XCTAssertEqual(roster.usableScreens(listed: ["phone"], pluggedIn: 0, selected: "camera", selectedIsLive: false), ["phone"])
    }

    func testUSBProductIDsMapToKinds() {
        XCTAssertEqual(DeviceKind.forUSB(productID: 0x12A8, productName: nil), .iPhone)
        XCTAssertEqual(DeviceKind.forUSB(productID: 0x12AB, productName: nil), .iPad)
        XCTAssertEqual(DeviceKind.forUSB(productID: 0x1234, productName: "iPad"), .iPad)
        XCTAssertNil(DeviceKind.forUSB(productID: 0x1234, productName: "Keyboard"))
    }

    func testScreensAreSortedIntoKinds() {
        // Remembered kinds win, then the device's name, then what the USB bus says is left over.
        XCTAssertEqual(DeviceKind.classify(names: ["a": "Project-AYO"], remembered: ["a": .iPad], usbCounts: [.iPhone: 1]),
                       ["a": .iPad])
        XCTAssertEqual(DeviceKind.classify(names: ["a": "Thomas's iPad", "b": "Thomas's iPhone"], remembered: [:], usbCounts: [:]),
                       ["a": .iPad, "b": .iPhone])
        XCTAssertEqual(DeviceKind.classify(names: ["a": "Project-AYO"], remembered: [:], usbCounts: [.iPad: 1]),
                       ["a": .iPad])
        XCTAssertEqual(DeviceKind.classify(names: ["a": "Work", "b": "Thomas's iPhone"], remembered: [:],
                                           usbCounts: [.iPhone: 1, .iPad: 1]),
                       ["a": .iPad, "b": .iPhone])
        // Two unknowns with one of each plugged in can't be told apart until they send video.
        XCTAssertEqual(DeviceKind.classify(names: ["a": "Work", "b": "Home"], remembered: [:],
                                           usbCounts: [.iPhone: 1, .iPad: 1]),
                       ["a": .iPhone, "b": .iPhone])
    }
}
