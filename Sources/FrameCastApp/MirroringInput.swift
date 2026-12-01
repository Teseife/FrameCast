import AppKit
import CoreGraphics
import Foundation

/// Finds and raises Apple's iPhone Mirroring window, which is what stands between FrameCast and
/// a wireless iPhone. It has no public API, so it is handled as an ordinary Mac window.
/// Controlling it relies on undocumented behaviour (including undocumented scroll event fields)
/// that a macOS update can break.
enum MirroringWindow {
    static let bundleID = "com.apple.ScreenContinuity"
    private static let appURL = URL(fileURLWithPath: "/System/Applications/iPhone Mirroring.app")

    struct Info: Equatable {
        var id: CGWindowID
        var frame: CGRect
    }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: appURL.path) }
    static var isFrontmost: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID }

    static var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.processIdentifier
    }

    private static let lock = NSLock()
    private static var rememberedFullFrame: CGRect?

    /// The last frame seen at full size, kept for when Stage Manager shrinks the window.
    static var fullFrame: CGRect? { lock.withLock { rememberedFullFrame } }

    /// The phone window at full size. The window stays put when the app loses focus, but Stage
    /// Manager shrinks it into its strip, and the app also owns menu-bar-sized phantom windows.
    /// Accessibility gives the exact window id; the window list is the fallback.
    static func current() -> Info? {
        guard let found = accessibilityWindow() ?? listedWindow() else { return nil }
        lock.withLock { rememberedFullFrame = found.frame }
        return found
    }

    /// The window's size as the window server lists it right now, which shows a Stage Manager
    /// thumbnail even when Accessibility still reports full size.
    static func listedShortSide(of id: CGWindowID) -> CGFloat? {
        let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[CFString: Any]] ?? []
        guard let bounds = list.first?[kCGWindowBounds] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return min(frame.width, frame.height)
    }

    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let getWindow: GetWindow? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafeBitCast($0, to: GetWindow.self) }

    private static func accessibilityWindow() -> Info? {
        guard let pid, let getWindow else { return nil }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(AXUIElementCreateApplication(pid), kAXChildrenAttribute as CFString,
                                            &children) == .success,
              let windows = children as? [AXUIElement] else { return nil }
        for window in windows {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role)
            var id: CGWindowID = 0
            guard role as? String == kAXWindowRole, getWindow(window, &id) == .success, id != 0,
                  let frame = axFrame(window), min(frame.width, frame.height) >= 250 else { continue }
            return Info(id: id, frame: frame)
        }
        return nil
    }

    private static func axFrame(_ element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size,
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    private static func listedWindow() -> Info? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
        return windows.lazy.compactMap { window -> Info? in
            guard window[kCGWindowOwnerName] as? String == "iPhone Mirroring",
                  window[kCGWindowLayer] as? Int == 0,
                  let id = window[kCGWindowNumber] as? CGWindowID,
                  let bounds = window[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  min(frame.width, frame.height) >= 250 else { return nil }
            return Info(id: id, frame: frame)
        }.first
    }

    /// Opens or raises the app and waits for the window. The unhide animation throws input
    /// away while it plays, so a window that just came back gets a moment to settle.
    @discardableResult
    static func bringForward(timeout: TimeInterval = 6) -> Info? {
        if isFrontmost, let window = current() { return window }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isFrontmost, let window = current() {
                Thread.sleep(forTimeInterval: 1.6)
                return current() ?? window
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return nil
    }
}

enum MirroringInputError: LocalizedError {
    case notDelivered, noEvents
    var errorDescription: String? {
        switch self {
        case .notDelivered: return "macOS did not deliver the cursor movement. Check FrameCast's Accessibility permission."
        case .noEvents: return "macOS would not create input events. Check FrameCast's Accessibility permission."
        }
    }
}

/// Input for the iPhone Mirroring window. It only accepts events at the HID level with the app
/// in front, so this moves the real cursor; nothing here can run behind the user's back.
///
/// The recipe was worked out by iphone-mirror-mcp (MIT, see docs/THIRD-PARTY.md): the app follows
/// the pointer from movement deltas rather than positions, ignores a first approach from outside
/// the window, and needs a small wiggle at the destination before it accepts a click.
enum MirroringInput {
    private static let settle: TimeInterval = 0.5
    private static let marchSteps = 25
    private static let clickHold: TimeInterval = 0.06

    private static func post(_ event: CGEvent) { event.post(tap: .cghidEventTap) }

    private static var cursor: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    private static let isContinuous = CGEventField(rawValue: 88)!
    private static let pointDeltaAxis1 = CGEventField(rawValue: 96)!
    private static let scrollPhase = CGEventField(rawValue: 99)!
    private static let momentumPhase = CGEventField(rawValue: 123)!
    /// A scroll leaves the app ignoring the next click until the pointer enters again. Only
    /// touched from the agent's queue.
    private static var needsReentry = false

    private static func mouse(_ type: CGEventType, at point: CGPoint) -> CGEvent? {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    }

    private static func move(_ type: CGEventType, to point: CGPoint, from previous: CGPoint) {
        guard let event = mouse(type, at: point) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64((point.x - previous.x).rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64((point.y - previous.y).rounded()))
        post(event)
    }

    private static func march(to target: CGPoint) -> Bool {
        let start = cursor
        var previous = start
        for step in 1...marchSteps {
            let progress = CGFloat(step) / CGFloat(marchSteps)
            let next = CGPoint(x: start.x + (target.x - start.x) * progress,
                               y: start.y + (target.y - start.y) * progress)
            move(.mouseMoved, to: next, from: previous)
            previous = next
            usleep(8_000)
        }
        // Rounded deltas drift by a few points. Read this before the warp below, which would
        // hide events that were never delivered.
        let reached = cursor
        let delivered = abs(reached.x - target.x) <= 20 && abs(reached.y - target.y) <= 20
        if let event = mouse(.mouseMoved, at: target) { post(event) }
        CGWarpMouseCursorPosition(target)
        return delivered
    }

    private static func wiggle(around point: CGPoint) {
        var previous = cursor
        for index in 0..<12 {
            let angle = Double(index) * 0.6
            let next = CGPoint(x: point.x + CGFloat(cos(angle) * 15), y: point.y + CGFloat(sin(angle) * 15))
            move(.mouseMoved, to: next, from: previous)
            previous = next
            usleep(12_000)
        }
        if let event = mouse(.mouseMoved, at: point) { post(event) }
        CGWarpMouseCursorPosition(point)
    }

    /// Puts the cursor on `point`, going through the middle of the window first when arriving
    /// from outside it: the app discards movement while it plays its pointer transition.
    private static func place(at point: CGPoint, window: CGRect, forClick: Bool = true) throws {
        if needsReentry && forClick {
            _ = march(to: CGPoint(x: window.maxX + 40, y: window.midY))
            Thread.sleep(forTimeInterval: 0.2)
            needsReentry = false
        }
        for attempt in 0..<3 {
            if !window.insetBy(dx: 8, dy: 8).contains(cursor) {
                _ = march(to: CGPoint(x: window.midX, y: window.midY))
                Thread.sleep(forTimeInterval: settle)
            }
            let delivered = march(to: point)
            wiggle(around: point)
            Thread.sleep(forTimeInterval: settle)
            if delivered, abs(cursor.x - point.x) <= 3, abs(cursor.y - point.y) <= 3 { return }
            if attempt < 2 { Thread.sleep(forTimeInterval: 0.25) }
        }
        throw MirroringInputError.notDelivered
    }

    /// Holds the cursor still and out of sight, so a nudge of the real mouse cannot derail a
    /// gesture that is already on its way to the phone.
    private static func holdingCursor(_ body: () -> Void) {
        CGDisplayHideCursor(CGMainDisplayID())
        CGAssociateMouseAndMouseCursorPosition(0)
        defer {
            CGAssociateMouseAndMouseCursorPosition(1)
            CGDisplayShowCursor(CGMainDisplayID())
        }
        body()
    }

    static func tap(_ point: CGPoint, window: CGRect) throws {
        try longPress(point, seconds: clickHold, window: window)
    }

    static func longPress(_ point: CGPoint, seconds: TimeInterval, window: CGRect) throws {
        guard let down = mouse(.leftMouseDown, at: point), let up = mouse(.leftMouseUp, at: point) else {
            throw MirroringInputError.noEvents
        }
        try place(at: point, window: window)
        holdingCursor {
            post(down)
            Thread.sleep(forTimeInterval: seconds)
            post(up)
        }
    }

    /// A touch moving across the screen, which pages sideways and moves sliders and cards.
    /// Lists ignore it: to iOS a pressed pointer isn't a scroll, so they need `scroll`.
    static func drag(from start: CGPoint, to end: CGPoint, seconds: TimeInterval, window: CGRect) throws {
        guard let down = mouse(.leftMouseDown, at: start), let up = mouse(.leftMouseUp, at: end) else {
            throw MirroringInputError.noEvents
        }
        try place(at: start, window: window)
        holdingCursor {
            post(down)
            let steps = max(10, Int(seconds / 0.016))
            var previous = start
            for step in 1...steps {
                let progress = CGFloat(step) / CGFloat(steps)
                let next = CGPoint(x: start.x + (end.x - start.x) * progress,
                                   y: start.y + (end.y - start.y) * progress)
                move(.leftMouseDragged, to: next, from: previous)
                previous = next
                Thread.sleep(forTimeInterval: seconds / Double(steps))
            }
            post(up)
        }
    }

    /// Scrolls a list. Every event is created before the first one is posted.
    static func scroll(deltaY: CGFloat, at point: CGPoint, seconds: TimeInterval, window: CGRect) throws {
        let plan = ScrollPlan.events(deltaY: deltaY, seconds: seconds)
        let events = try plan.map { step -> CGEvent in
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: step.vertical, wheel2: 0, wheel3: 0) else {
                throw MirroringInputError.noEvents
            }
            event.location = point
            event.setIntegerValueField(isContinuous, value: 1)
            event.setIntegerValueField(pointDeltaAxis1, value: Int64(step.vertical))
            event.setIntegerValueField(scrollPhase, value: step.scrollPhase)
            event.setIntegerValueField(momentumPhase, value: step.momentumPhase)
            return event
        }
        try place(at: point, window: window, forClick: false)
        holdingCursor {
            for (event, step) in zip(events, plan) {
                post(event)
                Thread.sleep(forTimeInterval: step.scrollPhase == ScrollPlan.phaseMayBegin ? 0.1 : ScrollPlan.frameSeconds)
            }
        }
        needsReentry = true
    }

    // MARK: Keyboard

    private static let modifierKeys: [(flag: CGEventFlags, code: CGKeyCode)] = [(.maskShift, 0x38), (.maskCommand, 0x37)]

    /// Modifiers have to arrive as their own events, like a physical keyboard's: the app tracks
    /// them separately and ignores the flag bits on key events.
    private static func modifiers(_ flags: CGEventFlags, down: Bool) {
        var held = down ? CGEventFlags() : flags
        for (flag, code) in modifierKeys where flags.contains(flag) {
            if down { held.insert(flag) } else { held.remove(flag) }
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { continue }
            event.type = .flagsChanged
            event.flags = held
            post(event)
            usleep(8_000)
        }
    }

    static func press(code: CGKeyCode, flags: CGEventFlags = []) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false) else {
            throw MirroringInputError.noEvents
        }
        modifiers(flags, down: true)
        down.flags = flags
        up.flags = flags
        post(down)
        usleep(8_000)
        post(up)
        usleep(8_000)
        modifiers(flags, down: false)
    }

    /// Types what the keyboard can express and returns anything it could not, such as emoji.
    static func type(_ text: String, secondsPerKey: TimeInterval = 0.05) throws -> String {
        var skipped = ""
        for character in text {
            guard let key = KeyMap.press(for: character) else {
                skipped.append(character)
                continue
            }
            try press(code: key.code, flags: key.shift ? .maskShift : [])
            Thread.sleep(forTimeInterval: secondsPerKey)
        }
        return skipped
    }

    // ⌘1, ⌘2 and ⌘3 are iPhone Mirroring's own menu commands.
    static func home() throws { try press(code: 18, flags: .maskCommand) }
    static func appSwitcher() throws { try press(code: 19, flags: .maskCommand) }
    static func spotlight() throws { try press(code: 20, flags: .maskCommand) }
}
