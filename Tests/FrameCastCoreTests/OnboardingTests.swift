import XCTest
@testable import FrameCastCore

final class OnboardingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "OnboardingTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: Tour

    func testTourOrderAndClips() {
        XCTAssertEqual(TourStep.allCases, [.welcome, .record, .screenshots, .pickYourShot, .setup])
        XCTAssertEqual(TourStep.allCases.map(\.clip),
                       ["00-result-sample", "01-record-and-background", "02-screenshots", "03-pick-your-shot", nil])
        XCTAssertEqual(TourStep.allCases.map(\.anchor), [nil, .recordButton, .workspacePicker, .minimap, nil])
    }

    /// The privacy line is on the first step, which people see even when they skip the tour.
    func testOnlyTheWelcomeStepHasThePrivacyLine() {
        XCTAssertEqual(TourStep.allCases.filter { $0.footnote != nil }, [.welcome])
        XCTAssertTrue(TourStep.welcome.footnote?.contains("never leave your Mac") ?? false)
    }

    func testProgressAdvancesAndStopsAtTheEnd() {
        var progress = TourProgress()
        XCTAssertTrue(progress.isFirst)
        XCTAssertEqual(progress.position, "1 of 5")
        XCTAssertFalse(progress.goBack())
        for _ in 0..<4 { XCTAssertTrue(progress.advance()) }
        XCTAssertTrue(progress.isLast)
        XCTAssertEqual(progress.step, .setup)
        XCTAssertEqual(progress.position, "5 of 5")
        XCTAssertFalse(progress.advance())
        XCTAssertEqual(progress.step, .setup)
        XCTAssertTrue(progress.goBack())
        XCTAssertEqual(progress.step, .pickYourShot)
    }

    func testProgressResumesAtASavedStep() {
        XCTAssertEqual(TourProgress(resumingAt: .setup).step, .setup)
        XCTAssertEqual(TourProgress(resumingAt: .setup).position, "5 of 5")
        XCTAssertEqual(TourProgress(resumingAt: nil).step, .welcome)
        XCTAssertEqual(TourProgress(steps: [.welcome, .record], resumingAt: .setup).step, .welcome)
    }

    func testStoreRemembersTheStepUntilReset() {
        let store = OnboardingStore(defaults: defaults)
        XCTAssertNil(store.savedStep)
        store.savedStep = .setup
        XCTAssertEqual(OnboardingStore(defaults: defaults).savedStep, .setup)
        store.savedStep = nil
        XCTAssertNil(store.savedStep)
        store.savedStep = .record
        store.reset()
        XCTAssertNil(store.savedStep)
    }

    func testProgressClampsItsStart() {
        XCTAssertEqual(TourProgress(index: 99).step, .setup)
        XCTAssertEqual(TourProgress(index: -3).step, .welcome)
    }

    // MARK: Store and reset flag

    func testStorePersistsTourAndTips() {
        let store = OnboardingStore(defaults: defaults)
        XCTAssertFalse(store.tourDone)
        XCTAssertTrue(store.seenTips.isEmpty)
        store.tourDone = true
        store.markSeen(.padding)
        store.markSeen(.padding)
        store.markSeen(.deviceKind)
        let reopened = OnboardingStore(defaults: defaults)
        XCTAssertTrue(reopened.tourDone)
        XCTAssertEqual(reopened.seenTips, [.padding, .deviceKind])
        XCTAssertTrue(reopened.hasSeen(.padding))
        XCTAssertFalse(reopened.hasSeen(.finishColours))
    }

    func testResetClearsEverythingAndTipResetKeepsTheTour() {
        let store = OnboardingStore(defaults: defaults)
        store.tourDone = true
        store.markSeen(.customModel)
        store.resetTips()
        XCTAssertTrue(store.tourDone)
        XCTAssertTrue(store.seenTips.isEmpty)
        store.markSeen(.customModel)
        defaults.set(true, forKey: OnboardingStore.askedScreenRecordingKey)
        store.reset()
        XCTAssertFalse(store.tourDone)
        XCTAssertTrue(store.seenTips.isEmpty)
        XCTAssertFalse(defaults.bool(forKey: OnboardingStore.askedScreenRecordingKey))
    }

    func testResetArgument() {
        XCTAssertTrue(OnboardingStore.resetRequested(in: ["FrameCast", "-resetOnboarding", "YES"]))
        XCTAssertTrue(OnboardingStore.resetRequested(in: ["FrameCast", "-resetOnboarding", "1"]))
        XCTAssertFalse(OnboardingStore.resetRequested(in: ["FrameCast", "-resetOnboarding", "NO"]))
        XCTAssertFalse(OnboardingStore.resetRequested(in: ["FrameCast", "-resetOnboarding"]))
        XCTAssertFalse(OnboardingStore.resetRequested(in: ["FrameCast"]))

        let store = OnboardingStore(defaults: defaults)
        store.tourDone = true
        store.markSeen(.finishColours)
        XCTAssertFalse(store.resetIfRequested(arguments: ["FrameCast"]))
        XCTAssertTrue(store.tourDone)
        XCTAssertTrue(store.resetIfRequested(arguments: ["FrameCast", "-resetOnboarding", "YES"]))
        XCTAssertFalse(store.tourDone)
        XCTAssertTrue(store.seenTips.isEmpty)
    }

    // MARK: Tips

    private let now = Date(timeIntervalSinceReferenceDate: 1_000)

    func testTipsWaitForTheTour() {
        let scheduler = TipScheduler(quietPeriod: 4)
        XCTAssertNil(scheduler.dueTip(visible: [.padding], seen: [], tourDone: false, tourRunning: false,
                                      suppressed: false, quietSince: nil, now: now))
        XCTAssertNil(scheduler.dueTip(visible: [.padding], seen: [], tourDone: true, tourRunning: true,
                                      suppressed: false, quietSince: nil, now: now))
        XCTAssertNil(scheduler.dueTip(visible: [.padding], seen: [], tourDone: true, tourRunning: false,
                                      suppressed: true, quietSince: nil, now: now))
        XCTAssertEqual(scheduler.dueTip(visible: [.padding], seen: [], tourDone: true, tourRunning: false,
                                        suppressed: false, quietSince: nil, now: now), .padding)
    }

    func testTipsKeepAQuietPeriod() {
        let scheduler = TipScheduler(quietPeriod: 4)
        XCTAssertNil(scheduler.dueTip(visible: [.padding], seen: [], tourDone: true, tourRunning: false,
                                      suppressed: false, quietSince: now.addingTimeInterval(-3), now: now))
        XCTAssertEqual(scheduler.dueTip(visible: [.padding], seen: [], tourDone: true, tourRunning: false,
                                        suppressed: false, quietSince: now.addingTimeInterval(-5), now: now), .padding)
    }

    func testOnlyVisibleUnseenTipsAreDueInOrder() {
        let scheduler = TipScheduler()
        let all = Set(OnboardingTip.allCases)
        XCTAssertEqual(scheduler.dueTip(visible: all, seen: [], tourDone: true, tourRunning: false,
                                        suppressed: false, quietSince: nil, now: now), .deviceKind)
        XCTAssertEqual(scheduler.dueTip(visible: all, seen: [.deviceKind], tourDone: true, tourRunning: false,
                                        suppressed: false, quietSince: nil, now: now), .finishColours)
        XCTAssertNil(scheduler.dueTip(visible: [.padding], seen: [.padding], tourDone: true, tourRunning: false,
                                      suppressed: false, quietSince: nil, now: now))
        XCTAssertNil(scheduler.dueTip(visible: [], seen: [], tourDone: true, tourRunning: false,
                                      suppressed: false, quietSince: nil, now: now))
        // The feedback tip waits for the inspector tips, so it never jumps the queue.
        XCTAssertEqual(scheduler.dueTip(visible: all, seen: [.deviceKind, .finishColours, .padding, .customModel],
                                        tourDone: true, tourRunning: false, suppressed: false,
                                        quietSince: nil, now: now), .feedback)
    }

    func testTipClipsAndAnchors() {
        XCTAssertEqual(OnboardingTip.finishColours.clip, "04-tip-colour")
        XCTAssertEqual(OnboardingTip.deviceKind.clip, "05-tip-devices")
        XCTAssertNil(OnboardingTip.padding.clip)
        XCTAssertNil(OnboardingTip.customModel.clip)
        XCTAssertEqual(OnboardingTip.feedback.anchor, .settingsButton)
        XCTAssertEqual(Set(OnboardingTip.allCases.map(\.anchor)).count, OnboardingTip.allCases.count)
    }

    // MARK: Bubble placement

    private let window = CGRect(x: 0, y: 0, width: 1240, height: 800)
    private let bubble = CGSize(width: 360, height: 320)

    func testBubbleGoesBelowAToolbarButton() {
        let record = CGRect(x: 1050, y: 10, width: 90, height: 30)
        let placed = BubblePlacement.place(size: bubble, around: record, in: window)
        XCTAssertEqual(placed.edge, .below)
        XCTAssertEqual(placed.frame.minY, record.maxY + 14)
        // Centred on the button, but slid left to stay in the window.
        XCTAssertEqual(placed.frame.maxX, window.maxX - 12)
    }

    func testBubbleGoesAboveAControlNearTheBottom() {
        let map = CGRect(x: 700, y: 600, width: 190, height: 150)
        let placed = BubblePlacement.place(size: bubble, around: map, in: window)
        XCTAssertEqual(placed.edge, .above)
        XCTAssertEqual(placed.frame.maxY, map.minY - 14)
        XCTAssertEqual(placed.frame.midX, map.midX)
    }

    func testBubbleGoesBesideATallControl() {
        let tall = CGRect(x: 900, y: 100, width: 200, height: 600)
        let placed = BubblePlacement.place(size: bubble, around: tall, in: window)
        XCTAssertEqual(placed.edge, .leading)
        XCTAssertEqual(placed.frame.maxX, tall.minX - 14)
    }

    func testBubbleIsCentredWithoutATarget() {
        let placed = BubblePlacement.place(size: bubble, around: nil, in: window)
        XCTAssertEqual(placed.edge, .centered)
        XCTAssertEqual(placed.frame.midX, window.midX)
        XCTAssertEqual(placed.frame.midY, window.midY)
        let offscreen = BubblePlacement.place(size: bubble, around: CGRect(x: 2000, y: 0, width: 10, height: 10), in: window)
        XCTAssertEqual(offscreen.edge, .centered)
    }

    func testBubbleStaysInsideASmallWindow() {
        let small = CGRect(x: 0, y: 0, width: 300, height: 200)
        let placed = BubblePlacement.place(size: bubble, around: nil, in: small)
        XCTAssertEqual(placed.frame.origin, CGPoint(x: 12, y: 12))
    }

    // MARK: Setup

    func testSetupIsReadyOnlyOnceADeviceIsLive() {
        XCTAssertTrue(SetupStatus(capture: .allowed, screenRecording: nil,
                                  device: .live("iPhone")).isReady)
        XCTAssertFalse(SetupStatus(capture: .allowed, screenRecording: .allowed,
                                   device: .found("iPhone")).isReady)
        XCTAssertFalse(SetupStatus(capture: .allowed, screenRecording: nil,
                                   device: .waiting("iPad")).isReady)
        XCTAssertFalse(SetupStatus(capture: .allowed, screenRecording: .allowed,
                                   device: .none).isReady)
    }
}
