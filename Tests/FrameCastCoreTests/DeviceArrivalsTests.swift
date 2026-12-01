import XCTest
@testable import FrameCastCore

final class DeviceArrivalsTests: XCTestCase {
    private let phone = ScreenEntry(id: "p", name: "Thomas's iPhone", kind: .iPhone)
    private let pad = ScreenEntry(id: "t", name: "Thomas's iPad", kind: .iPad)

    func testLaunchPrefersRememberedKind() {
        XCTAssertEqual(DeviceArrivals.launchChoice(screens: [phone, pad], rememberedKind: .iPad), pad)
        XCTAssertEqual(DeviceArrivals.launchChoice(screens: [phone, pad], rememberedKind: nil), phone)
        XCTAssertNil(DeviceArrivals.launchChoice(screens: [], rememberedKind: .iPad))
    }

    func testNewDeviceConnectsWhenNothingIsLive() {
        var arrivals = DeviceArrivals()
        XCTAssertEqual(arrivals.update(screens: [], liveID: nil), .none)
        XCTAssertEqual(arrivals.update(screens: [pad], liveID: nil), .connect(pad))
        XCTAssertTrue(arrivals.pending.isEmpty)
    }

    func testNewDeviceIsAnnouncedWhileAnotherIsLive() {
        var arrivals = DeviceArrivals()
        _ = arrivals.update(screens: [phone], liveID: "p")
        XCTAssertEqual(arrivals.update(screens: [phone, pad], liveID: "p"), .announce([pad]))
        XCTAssertEqual(arrivals.pending, [pad])
        arrivals.dismiss("t")
        XCTAssertTrue(arrivals.pending.isEmpty)
    }

    func testArrivalIsDroppedWhenItsDeviceLeaves() {
        var arrivals = DeviceArrivals()
        _ = arrivals.update(screens: [phone], liveID: "p")
        _ = arrivals.update(screens: [phone, pad], liveID: "p")
        _ = arrivals.update(screens: [phone], liveID: "p")
        XCTAssertTrue(arrivals.pending.isEmpty)
    }

    func testDevicesPresentAtLaunchAreNotAnnounced() {
        var arrivals = DeviceArrivals()
        XCTAssertEqual(arrivals.update(screens: [phone, pad], liveID: nil), .none)
    }

    func testTheLiveDeviceIsNeverAnnounced() {
        var arrivals = DeviceArrivals()
        _ = arrivals.update(screens: [], liveID: nil)
        XCTAssertEqual(arrivals.update(screens: [phone], liveID: "p"), .none)
    }

    func testLateScreensConnectTheRememberedKind() {
        var arrivals = DeviceArrivals()
        _ = arrivals.update(screens: [], liveID: nil)
        XCTAssertEqual(arrivals.update(screens: [phone, pad], liveID: nil, preferredKind: .iPad), .connect(pad))
    }

    func testLaunchWaitsForAPluggedInDeviceOfTheRememberedKind() {
        XCTAssertTrue(DeviceArrivals.waitsForPreferred(.iPad, screens: [phone], usbCounts: [.iPhone: 1, .iPad: 1]))
        XCTAssertFalse(DeviceArrivals.waitsForPreferred(.iPad, screens: [phone, pad], usbCounts: [.iPhone: 1, .iPad: 1]))
        XCTAssertFalse(DeviceArrivals.waitsForPreferred(.iPad, screens: [phone], usbCounts: [.iPhone: 1]))
    }
}
