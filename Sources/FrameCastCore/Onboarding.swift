import CoreGraphics
import Foundation

/// Controls the welcome tour points at, and the controls first-time tips are attached to.
public enum OnboardingAnchor: String, CaseIterable, Sendable {
    case recordButton, workspacePicker, minimap
    case deviceKind, finishColours, padding, modelMenu
    case settingsButton
}

/// The welcome tour, in the order it is shown.
public enum TourStep: String, CaseIterable, Sendable {
    case welcome, record, screenshots, pickYourShot, setup

    public var title: String {
        switch self {
        case .welcome: return "Welcome to FrameCast"
        case .record: return "Record your device in a frame"
        case .screenshots: return "Screenshots work the same way"
        case .pickYourShot: return "Pick your shot"
        case .setup: return "Let's get you connected"
        }
    }

    public var message: String {
        switch self {
        case .welcome:
            return "Mirror or record your iPhone or iPad inside a realistic frame, ready to share."
        case .record:
            return "Pick a background, then hit Record (⇧⌘R). Stop saves the framed video."
        case .screenshots:
            return "Switch to Screenshot, take a picture of your phone or drop in an image, then save a PNG."
        case .pickYourShot:
            return "Zoom, move and reshape the frame on the map. Whole keeps everything; View keeps just your shot."
        case .setup:
            return "Allow capture access, then plug in your device or start iPhone Mirroring. FrameCast asks for anything else the first time you use it."
        }
    }

    /// A small line under the message. The welcome step says what FrameCast sends, so
    /// everyone sees it, even if they skip the rest of the tour.
    public var footnote: String? {
        switch self {
        case .welcome:
            return "FrameCast sends anonymous crash reports and usage counts. Your recordings and screenshots never leave your Mac."
        case .record, .screenshots, .pickYourShot, .setup:
            return nil
        }
    }

    /// The looping clip shown on top of the bubble, by file name without extension.
    public var clip: String? {
        switch self {
        case .welcome: return "00-result-sample"
        case .record: return "01-record-and-background"
        case .screenshots: return "02-screenshots"
        case .pickYourShot: return "03-pick-your-shot"
        case .setup: return nil
        }
    }

    /// The control lit up for this step. With none, or when it isn't on screen, the bubble is centred.
    public var anchor: OnboardingAnchor? {
        switch self {
        case .welcome, .setup: return nil
        case .record: return .recordButton
        case .screenshots: return .workspacePicker
        case .pickYourShot: return .minimap
        }
    }
}

/// Where the user is in the tour.
public struct TourProgress: Equatable, Sendable {
    public let steps: [TourStep]
    public private(set) var index: Int

    /// Starts at `step`, or at the beginning when it is nil or not in the tour.
    public init(steps: [TourStep] = TourStep.allCases, resumingAt step: TourStep?) {
        self.init(steps: steps, index: step.flatMap { steps.firstIndex(of: $0) } ?? 0)
    }

    public init(steps: [TourStep] = TourStep.allCases, index: Int = 0) {
        precondition(!steps.isEmpty, "A tour needs at least one step")
        self.steps = steps
        self.index = min(max(0, index), steps.count - 1)
    }

    public var step: TourStep { steps[index] }
    public var isFirst: Bool { index == 0 }
    public var isLast: Bool { index == steps.count - 1 }
    /// "2 of 5".
    public var position: String { "\(index + 1) of \(steps.count)" }

    /// Moves on, or returns false at the last step.
    @discardableResult public mutating func advance() -> Bool {
        guard !isLast else { return false }
        index += 1
        return true
    }

    @discardableResult public mutating func goBack() -> Bool {
        guard !isFirst else { return false }
        index -= 1
        return true
    }
}

/// Tips shown once, the first time their part of the inspector is on screen.
public enum OnboardingTip: String, CaseIterable, Sendable {
    // Earlier cases win when several are on screen at once.
    case deviceKind, finishColours, padding, customModel
    /// For people who finished the tour before it mentioned feedback, such as 1.0.0 users after
    /// they update. Finishing today's tour marks it seen, since its last step says the same.
    case feedback

    public var title: String {
        switch self {
        case .deviceKind: return "iPhone or iPad"
        case .finishColours: return "Add any colour"
        case .padding: return "Room around your device"
        case .customModel: return "Add or adjust a phone"
        case .feedback: return "Tell us what to build"
        }
    }

    public var message: String {
        switch self {
        case .deviceKind:
            return "Switch here to record an iPad instead. The numbers show how many are plugged in."
        case .finishColours:
            return "Click + to add a frame colour: give it a name and paste its hex code."
        case .padding:
            return "Padding is the space around your device in exported images and Whole recordings."
        case .customModel:
            return "Use ⋯ to make a custom model from this one, or edit the measurements of one you made."
        case .feedback:
            return "Found a bug or missing a feature? Send it our way. It's always under Help > Send Feedback."
        }
    }

    /// No clip has been made for padding or the model editor yet; they are text-only until one is.
    public var clip: String? {
        switch self {
        case .deviceKind: return "05-tip-devices"
        case .finishColours: return "04-tip-colour"
        case .padding, .customModel, .feedback: return nil
        }
    }

    public var anchor: OnboardingAnchor {
        switch self {
        case .deviceKind: return .deviceKind
        case .finishColours: return .finishColours
        case .padding: return .padding
        case .customModel: return .modelMenu
        case .feedback: return .settingsButton
        }
    }
}

/// Whether the tour has been seen and which tips have been, kept in user defaults.
public struct OnboardingStore {
    public static let tourDoneKey = "onboarding.tourDone"
    public static let seenTipsKey = "onboarding.seenTips"
    /// The step the tour was on, so it can carry on after FrameCast is quit and reopened.
    public static let tourStepKey = "onboarding.tourStep"
    /// Set once the setup step has asked macOS for Screen Recording. macOS only shows that prompt
    /// once, so afterwards the step offers System Settings instead.
    public static let askedScreenRecordingKey = "onboarding.askedScreenRecording"
    /// Launch with `-resetOnboarding YES` to see the tour and every tip again.
    public static let resetArgument = "-resetOnboarding"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var tourDone: Bool {
        get { defaults.bool(forKey: Self.tourDoneKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.tourDoneKey) }
    }

    public var savedStep: TourStep? {
        get { defaults.string(forKey: Self.tourStepKey).flatMap(TourStep.init(rawValue:)) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: Self.tourStepKey) }
    }

    public var seenTips: Set<OnboardingTip> {
        Set((defaults.stringArray(forKey: Self.seenTipsKey) ?? []).compactMap(OnboardingTip.init(rawValue:)))
    }

    public func hasSeen(_ tip: OnboardingTip) -> Bool { seenTips.contains(tip) }

    public func markSeen(_ tip: OnboardingTip) {
        let names = Set(defaults.stringArray(forKey: Self.seenTipsKey) ?? []).union([tip.rawValue])
        defaults.set(names.sorted(), forKey: Self.seenTipsKey)
    }

    /// Forgets the tips only, so they come back without replaying the tour.
    public func resetTips() {
        defaults.removeObject(forKey: Self.seenTipsKey)
    }

    public func reset() {
        defaults.removeObject(forKey: Self.tourDoneKey)
        defaults.removeObject(forKey: Self.tourStepKey)
        defaults.removeObject(forKey: Self.askedScreenRecordingKey)
        resetTips()
    }

    /// True for `-resetOnboarding YES` (or 1, true), the usual form of a defaults launch argument.
    public static func resetRequested(in arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: resetArgument) else { return false }
        let value = arguments.indices.contains(flag + 1) ? arguments[flag + 1].lowercased() : ""
        return ["yes", "1", "true"].contains(value)
    }

    /// Resets when the launch arguments ask for it, and says whether it did.
    @discardableResult public func resetIfRequested(arguments: [String]) -> Bool {
        guard Self.resetRequested(in: arguments) else { return false }
        reset()
        return true
    }
}

/// Picks the tip to show, so they come one at a time and never on top of the tour.
public struct TipScheduler: Sendable {
    /// Quiet time after the tour or a tip closes, so tips don't follow each other in a rush.
    public var quietPeriod: TimeInterval

    public init(quietPeriod: TimeInterval = 4) {
        self.quietPeriod = quietPeriod
    }

    /// The tip to show now, given which tip anchors are fully on screen.
    /// - Parameter quietSince: when the tour or the last tip closed, if it did.
    public func dueTip(visible: Set<OnboardingTip>, seen: Set<OnboardingTip>, tourDone: Bool,
                       tourRunning: Bool, suppressed: Bool, quietSince: Date?, now: Date) -> OnboardingTip? {
        guard tourDone, !tourRunning, !suppressed else { return nil }
        if let quietSince, now.timeIntervalSince(quietSince) < quietPeriod { return nil }
        return OnboardingTip.allCases.first { visible.contains($0) && !seen.contains($0) }
    }
}

/// Where a tour bubble goes relative to the control it points at.
public enum BubblePlacement {
    /// The side of the target the bubble sits on.
    public enum Edge: Equatable, Sendable { case below, above, leading, trailing, centered }

    public struct Result: Equatable, Sendable {
        public var frame: CGRect
        public var edge: Edge
    }

    /// Places a bubble of `size` next to `target` inside `bounds`, both in top-left-origin
    /// coordinates. Below is preferred, then above, then left and right; a missing target, or
    /// one with no room on any side, centres the bubble.
    public static func place(size: CGSize, around target: CGRect?, in bounds: CGRect,
                             gap: CGFloat = 14, margin: CGFloat = 12) -> Result {
        let inner = bounds.insetBy(dx: margin, dy: margin)
        let centred = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                             width: size.width, height: size.height)
        guard let target, !target.isEmpty, bounds.intersects(target) else {
            return Result(frame: clamp(centred, to: inner), edge: .centered)
        }
        func horizontallyCentred(y: CGFloat) -> CGRect {
            clamp(CGRect(x: target.midX - size.width / 2, y: y, width: size.width, height: size.height), to: inner)
        }
        func verticallyCentred(x: CGFloat) -> CGRect {
            clamp(CGRect(x: x, y: target.midY - size.height / 2, width: size.width, height: size.height), to: inner)
        }
        if target.maxY + gap + size.height <= inner.maxY {
            return Result(frame: horizontallyCentred(y: target.maxY + gap), edge: .below)
        }
        if target.minY - gap - size.height >= inner.minY {
            return Result(frame: horizontallyCentred(y: target.minY - gap - size.height), edge: .above)
        }
        if target.minX - gap - size.width >= inner.minX {
            return Result(frame: verticallyCentred(x: target.minX - gap - size.width), edge: .leading)
        }
        if target.maxX + gap + size.width <= inner.maxX {
            return Result(frame: verticallyCentred(x: target.maxX + gap), edge: .trailing)
        }
        return Result(frame: clamp(centred, to: inner), edge: .centered)
    }

    /// Slides `rect` inside `bounds`, keeping its top-left in view when it is larger.
    static func clamp(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        var result = rect
        result.origin.x = max(bounds.minX, min(rect.minX, bounds.maxX - rect.width))
        result.origin.y = max(bounds.minY, min(rect.minY, bounds.maxY - rect.height))
        return result
    }
}

/// What the setup step shows, from the live state of permissions and devices.
public struct SetupStatus: Equatable, Sendable {
    public enum Access: Equatable, Sendable {
        case allowed, notAsked, denied
    }

    public enum Device: Equatable, Sendable {
        case none
        /// Plugged in but not picked.
        case found(String)
        /// Picked, but no picture yet: usually locked, asleep or not trusted.
        case waiting(String)
        case live(String)
    }

    /// Camera access: macOS treats a USB iPhone or iPad screen as a camera. It's the only
    /// permission the tour asks for. The microphone (device sound) is asked the first time a
    /// recording wants sound, and Screen Recording when iPhone Mirroring is picked.
    public var capture: Access
    /// Only for iPhone Mirroring; nil when this Mac doesn't have it.
    public var screenRecording: Access?
    public var device: Device

    public init(capture: Access, screenRecording: Access?, device: Device) {
        self.capture = capture
        self.screenRecording = screenRecording
        self.device = device
    }

    /// Ready once a device is sending its picture.
    public var isReady: Bool {
        if case .live = device { return true }
        return false
    }
}
