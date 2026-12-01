import AppKit
import AVFoundation
import Foundation
import Vision

/// Reads the phone screen. iPhone Mirroring is only video, so on-screen text stands in for the
/// element tree a test framework would have.
enum PhoneReader {
    static func read(_ buffer: CVPixelBuffer) throws -> [ScreenText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cvPixelBuffer: buffer, options: [:]).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox
            return ScreenText(text: text, frame: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }
    }
}

enum AgentError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}

/// What Claude Code and Codex can do through FrameCast. Everything runs in turn on one queue,
/// because a tap and a capture both need the same cursor and the same window.
final class PhoneAgent: @unchecked Sendable {
    static let accessKey = "agentAccess"
    static let blockedAppsKey = "agentBlockedApps"
    private static var shared: PhoneAgent?

    static var helperPath: String { Bundle.main.bundlePath + "/Contents/MacOS/framecast-mcp" }
    static var claudeSetupCommand: String { "claude mcp add framecast -- '\(helperPath)'" }
    static var codexSetupCommand: String { "codex mcp add framecast -- '\(helperPath)'" }

    /// Starts listening. The tools refuse to work until access is turned on in the app.
    /// Builds without agent control never listen, so no socket or Esc monitor exists.
    static func start(capture: CaptureCoordinator) {
        guard FeatureFlags.agentControl, shared == nil else { return }
        let agent = PhoneAgent(capture: capture)
        shared = agent
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let server = MCPServer(name: "framecast", version: version, instructions: PhoneAgentTools.instructions,
                               tools: PhoneAgentTools.all) { name, arguments in
            await agent.call(name, arguments)
        }
        agent.socket = AgentSocket { await server.respond(to: $0) }
        agent.socket?.start()
    }

    private let capture: CaptureCoordinator
    private let queue = DispatchQueue(label: "dev.framecast.agent", qos: .userInitiated)
    private let lock = NSLock()
    private var cancelled = false
    private var isFilming = false
    private var socket: AgentSocket?
    private var hud = AgentHUD()
    private var escapeMonitor: Any?
    private var activeRecording: (done: DispatchSemaphore, result: UnsafeMutablePointer<Result<URL, Error>?>)?

    private init(capture: CaptureCoordinator) {
        self.capture = capture
        // Works while another app is in front, which is always the case during a take.
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.cancel() }
        }
    }

    private func cancel() { lock.withLock { cancelled = true } }

    private func call(_ name: String, _ arguments: JSONValue) async -> MCPResult {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.run(name, arguments)) }
        }
    }

    /// Asks macOS for what agents need. It shows its own prompts, and only once per permission.
    static func requestPermissions() {
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        askForAccessibility()
    }

    private static let accessibilitySettings =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

    /// Asking comes first because it's what lists FrameCast in that pane, and a reset removes it.
    static func openAccessibilitySettings() {
        askForAccessibility()
        if let accessibilitySettings { NSWorkspace.shared.open(accessibilitySettings) }
    }

    private static func askForAccessibility() {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    private func run(_ name: String, _ arguments: JSONValue) -> MCPResult {
        // Status stays readable with access off, so an agent can say what is missing.
        guard name == "phone_status" || UserDefaults.standard.bool(forKey: Self.accessKey) else {
            return .failure("Agent access is off. Ask the user to turn on \"Let coding agents use iPhone\" in FrameCast.")
        }
        if let problem = AgentRouting.problem(tool: name, kind: onMain({ capture.kind })) {
            return .failure(problem)
        }
        lock.withLock { cancelled = false }
        do {
            return try PhoneAgentTools.perform(name, arguments, on: self)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: Phone

    private func onMain<T>(_ body: () -> T) -> T { DispatchQueue.main.sync(execute: body) }

    /// Makes iPhone Mirroring the live source, waiting for its first frame.
    func connect() throws {
        guard MirroringWindow.isInstalled else {
            throw AgentError.message("iPhone Mirroring isn't on this Mac. It needs macOS 15 or later and isn't offered in the EU.")
        }
        guard CGPreflightScreenCaptureAccess() else {
            throw AgentError.message("FrameCast needs Screen Recording. Ask the user to allow it in System Settings → Privacy & Security, then reopen FrameCast.")
        }
        guard AXIsProcessTrusted() else {
            throw AgentError.message("FrameCast needs Accessibility. Ask the user to allow it in System Settings → Privacy & Security.")
        }
        guard !onMain({ capture.isMirroringSelected && capture.isReceivingFrames }) else { return }
        onMain { capture.connect(to: CaptureCoordinator.mirroringID) }
        let deadline = Date().addingTimeInterval(14)
        while Date() < deadline {
            if onMain({ capture.isReceivingFrames }) { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        throw AgentError.message(onMain { capture.message })
    }

    /// The window, in front, with a phone that can take input.
    func ready() throws -> CGRect {
        let wasLive = onMain { capture.isMirroringSelected && capture.isReceivingFrames }
        try connect()
        guard let window = MirroringWindow.bringForward() else {
            throw AgentError.message("iPhone Mirroring would not come to the front.")
        }
        // The first frames of a session can come before its lock screen has been drawn.
        if !wasLive { Thread.sleep(forTimeInterval: 1.5) }
        try requireUnlocked()
        return window.frame
    }

    /// Runs right before any typing too: on a locked session the keys would land in the
    /// user's Mac login field.
    private func requireUnlocked() throws {
        if let problem = try sessionProblem() { throw AgentError.message(problem) }
    }

    /// Why the session can't be used, if the window says so. Unlocking takes the user's Mac
    /// login, which is theirs to type: an agent should stop here, not try to get past it.
    private func sessionProblem() throws -> String? {
        let text = try readScreen().map { $0.text.lowercased() }.joined(separator: " ")
        if text.contains("mirroring is locked") || text.contains("mac login") {
            return "iPhone Mirroring is locked. Stop and ask the user to enter their Mac login in the Mirroring window. Never try to enter it."
        }
        if text.contains("iphone in use") {
            return "The iPhone is in use. Ask the user to lock it, then click Connect in the Mirroring window."
        }
        return nil
    }

    func latestFrame() throws -> CVPixelBuffer {
        let done = DispatchSemaphore(value: 0)
        var frame: CVPixelBuffer?
        capture.latestFrame { buffer in
            frame = buffer
            done.signal()
        }
        done.wait()
        guard let frame else { throw AgentError.message("No picture from the phone yet.") }
        return frame
    }

    func readScreen() throws -> [ScreenText] { try PhoneReader.read(latestFrame()) }

    private func point(for target: ShotTarget, waiting timeout: TimeInterval = 4) throws -> CGPoint {
        switch target {
        case .point(let point):
            return point
        case .text(let text, let occurrence):
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                try checkpoint()
                let items = try readScreen()
                if let match = ScreenText.find(text, in: items, occurrence: occurrence) { return match.centre }
                if Date() >= deadline {
                    let seen = items.prefix(30).map(\.text).joined(separator: " | ")
                    throw AgentError.message("\"\(text)\" isn't on screen. Visible text: \(seen)")
                }
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
    }

    private func checkpoint() throws {
        if lock.withLock({ cancelled }) { throw AgentError.message("Stopped by the user with Esc.") }
        // Losing focus alone is fine, but Stage Manager can shrink the window into its strip, and
        // the rest of the take would then be a thumbnail or nothing at all.
        guard isFilming else { return }
        let advice = onMain { capture.mirroringAdvice }
        if let advice {
            throw AgentError.message("The phone picture stopped being full size, so the take stopped. \(advice)")
        }
    }

    private func pause(_ seconds: TimeInterval) throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            try checkpoint()
            Thread.sleep(forTimeInterval: min(0.05, max(0, end.timeIntervalSinceNow)))
        }
    }

    /// One action, at a pace a viewer can follow.
    func perform(_ step: ShotStep, in window: CGRect, autoZoom: Double? = nil) throws {
        try checkpoint()
        func display(_ point: CGPoint) -> CGPoint { MirroringGeometry.displayPoint(point, window: window) }
        func pushIn(on point: CGPoint) throws {
            guard let autoZoom else { return }
            capture.moveCamera(to: ShotCameraState(zoom: autoZoom, focus: point), seconds: 0.5)
            try pause(0.55)
        }
        func pullOut() throws {
            guard autoZoom != nil else { return }
            capture.moveCamera(to: .fit, seconds: 0.5)
            try pause(0.55)
        }
        switch step {
        case .tap(let target):
            let spot = try point(for: target)
            try pushIn(on: spot)
            try MirroringInput.tap(display(spot), window: window)
            capture.markTap(at: spot)
            try pause(0.6)
        case .longPress(let target, let seconds):
            let spot = try point(for: target)
            try pushIn(on: spot)
            capture.markTap(at: spot)
            try MirroringInput.longPress(display(spot), seconds: seconds, window: window)
            try pause(0.5)
        case .swipe(let direction, let distance, let seconds):
            try pullOut()
            let path = direction.path(distance: distance)
            if direction == .up || direction == .down {
                let middle = CGPoint(x: (path.from.x + path.to.x) / 2, y: (path.from.y + path.to.y) / 2)
                try MirroringInput.scroll(deltaY: display(path.to).y - display(path.from).y, at: display(middle),
                                          seconds: seconds, window: window)
            } else {
                try MirroringInput.drag(from: display(path.from), to: display(path.to), seconds: seconds, window: window)
            }
            try pause(0.5)
        case .type(let text):
            try requireUnlocked()
            let skipped = try MirroringInput.type(text, secondsPerKey: 0.07)
            if !skipped.isEmpty { throw AgentError.message("These characters can't be typed: \(skipped)") }
            try pause(0.4)
        case .key(let name):
            guard let code = KeyMap.named[name] else { throw AgentError.message("Unknown key \(name).") }
            try requireUnlocked()
            try MirroringInput.press(code: code)
            try pause(0.4)
        case .open(let name):
            try open(app: name, in: window)
        case .home:
            try pullOut()
            try MirroringInput.home()
            try pause(0.9)
        case .appSwitcher:
            try pullOut()
            try MirroringInput.appSwitcher()
            try pause(0.9)
        case .hold(let seconds):
            try pause(seconds)
        case .waitFor(let text, let gone, let timeout):
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                try checkpoint()
                let found = ScreenText.find(text, in: try readScreen()) != nil
                if found != gone { return }
                if Date() >= deadline {
                    throw AgentError.message("Waited \(Int(timeout))s for \"\(text)\" to \(gone ? "disappear" : "appear").")
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
        case .camera(let state, let seconds):
            capture.moveCamera(to: state, seconds: seconds)
            try pause(seconds)
        }
    }

    /// Spotlight is the one way in that needs no hunting through pages of icons.
    private func open(app name: String, in window: CGRect) throws {
        if Self.blockedApps.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            throw AgentError.message("\(name) is on FrameCast's blocked list, so agents can't open it.")
        }
        try requireUnlocked()
        try MirroringInput.home()
        try pause(0.9)
        if let icon = ScreenText.find(name, in: try readScreen().filter { $0.frame.minY > Self.spotlightBand }),
           icon.text.caseInsensitiveCompare(name) == .orderedSame {
            try MirroringInput.tap(MirroringGeometry.displayPoint(icon.centre, window: window), window: window)
            capture.markTap(at: icon.centre)
            try pause(1.4)
            return
        }
        do {
            try searchAndOpen(name)
        } catch {
            // After a launch iOS can keep Spotlight deaf to keys while taps still work.
            if Self.showsSpotlight(try readScreen()) {
                try MirroringInput.spotlight()
                try pause(0.9)
            }
            throw error
        }
    }

    private func searchAndOpen(_ name: String) throws {
        try openSpotlight()
        try requireUnlocked()
        let skipped = try MirroringInput.type(name, secondsPerKey: 0.06)
        if !skipped.isEmpty { throw AgentError.message("These characters can't be typed: \(skipped)") }
        // Return launches whatever is the top hit, so it has to be seen first.
        try awaitScreen(seconds: 3, failing: "Spotlight didn't show \(name). Open it by tapping its icon instead: phone_swipe through the Home Screen and phone_tap its name.") { items in
            ScreenText.find(name, in: items.filter { $0.frame.minY < Self.spotlightBand }) != nil
        }
        try MirroringInput.press(code: KeyMap.named["return"] ?? 36)
        try awaitScreen(seconds: 4, failing: "\(name) didn't open.") { !Self.showsSpotlight($0) }
        try pause(1.2)
    }

    private static let spotlightBand: CGFloat = 0.14

    private static func showsSpotlight(_ items: [ScreenText]) -> Bool {
        items.contains { $0.frame.minY < spotlightBand && $0.text.lowercased().contains("search") }
    }

    /// ⌘3 toggles Spotlight, so its field has to be looked for rather than assumed.
    private func openSpotlight() throws {
        for _ in 0..<3 {
            if Self.showsSpotlight(try readScreen()) { return }
            try MirroringInput.spotlight()
            try pause(1.1)
        }
        if !Self.showsSpotlight(try readScreen()) { throw AgentError.message("Spotlight didn't open.") }
    }

    private func awaitScreen(seconds: TimeInterval, failing message: String,
                             until condition: ([ScreenText]) -> Bool) throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(try readScreen()) {
            guard Date() < deadline else { throw AgentError.message(message) }
            try pause(0.2)
        }
    }

    static var blockedApps: [String] {
        UserDefaults.standard.stringArray(forKey: blockedAppsKey) ?? ["Wallet", "Passwords"]
    }

    // MARK: Recording

    func startRecording(format: RecordingFormat, to url: URL) throws {
        guard activeRecording == nil else { throw AgentError.message("A recording is already running.") }
        let done = DispatchSemaphore(value: 0)
        let result = UnsafeMutablePointer<Result<URL, Error>?>.allocate(capacity: 1)
        result.initialize(to: nil)
        onMain {
            capture.moveCamera(to: .fit, seconds: 0)
            capture.record(format: format, to: url) { outcome in
                result.pointee = outcome
                done.signal()
            }
        }
        activeRecording = (done, result)
    }

    /// Waits for the file, including any WebM or GIF conversion.
    func stopRecording() throws -> URL {
        guard let (done, result) = activeRecording else { throw AgentError.message("Nothing is being recorded.") }
        activeRecording = nil
        defer {
            result.deinitialize(count: 1)
            result.deallocate()
        }
        onMain { if capture.isRecording { capture.stopRecording() } }
        guard done.wait(timeout: .now() + 180) == .success, let outcome = result.pointee else {
            throw AgentError.message("The recording did not finish in time.")
        }
        return try outcome.get()
    }

    /// Plays a script while recording it. A take that fails is thrown away, since the camera
    /// stopped wherever the failure happened.
    func film(_ script: ShotScript, format: RecordingFormat, to url: URL) throws -> (url: URL, seconds: Double) {
        var window = try ready()
        try startRecording(format: format, to: url)
        onMain { hud.show("Agent is recording your iPhone · Esc stops") }
        defer { onMain { hud.hide() } }
        let started = Date()
        var failure: Error?
        isFilming = true
        defer { isFilming = false }
        do {
            try pause(0.8)
            for (index, step) in script.steps.enumerated() {
                try checkpoint()
                window = MirroringWindow.current()?.frame ?? window
                do {
                    try perform(step, in: window, autoZoom: script.autoZoom)
                } catch {
                    throw AgentError.message("Step \(index + 1): \(error.localizedDescription)")
                }
            }
            if script.autoZoom != nil {
                capture.moveCamera(to: .fit, seconds: 0.6)
                try pause(0.7)
            }
            try pause(0.8)
        } catch {
            failure = error
        }
        let result = Result { try stopRecording() }
        if let failure {
            if case .success(let file) = result { try? FileManager.default.removeItem(at: file) }
            throw failure
        }
        return (try result.get(), Date().timeIntervalSince(started))
    }

    func applyScene(_ changes: [String: Any]) {
        for (key, value) in changes { UserDefaults.standard.set(value, forKey: key) }
        Thread.sleep(forTimeInterval: 0.3)
    }

    func framedPNG() throws -> Data {
        let frame = try latestFrame()
        guard let settings = capture.renderSettings,
              let data = FrameCompositor.png(screen: CIImage(cvPixelBuffer: frame), settings: settings) else {
            throw AgentError.message("FrameCast could not draw the frame.")
        }
        return data
    }

    var status: [String: JSONValue] {
        onMain {
            [
                "agentAccess": .bool(UserDefaults.standard.bool(forKey: Self.accessKey)),
                "screenRecordingAllowed": .bool(CGPreflightScreenCaptureAccess()),
                "accessibilityAllowed": .bool(AXIsProcessTrusted()),
                "source": .string(capture.isMirroringSelected ? "iphone-mirroring" : capture.selectedID ?? "none"),
                "live": .bool(capture.isReceivingFrames),
                "frame": .string("\(Int(capture.sourceSize.width))x\(Int(capture.sourceSize.height))"),
                "mirroringInFront": .bool(MirroringWindow.isFrontmost),
                "captureHealth": .string(capture.mirroringHealth.rawValue),
                "stageManager": .bool(CaptureCoordinator.stageManagerOn),
                "displays": .number(Double(NSScreen.screens.count)),
                "advice": .string(capture.mirroringAdvice ?? ""),
                "recording": .bool(capture.isRecording),
                "message": .string(capture.message),
            ]
        }
    }
}

/// A small notice above everything else that never takes focus, since losing focus would hide
/// the Mirroring window. It isn't in the recording, which only captures that window.
private final class AgentHUD {
    private var panel: NSPanel?

    func show(_ text: String) {
        hide()
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.sizeToFit()
        let size = CGSize(width: label.frame.width + 36, height: 34)
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let panel = NSPanel(contentRect: CGRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 12,
                                                width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let background = NSVisualEffectView(frame: CGRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.state = .active
        background.blendingMode = .behindWindow
        background.wantsLayer = true
        background.layer?.cornerRadius = size.height / 2
        background.layer?.masksToBounds = true
        label.frame.origin = CGPoint(x: 18, y: (size.height - label.frame.height) / 2)
        background.addSubview(label)
        panel.contentView = background
        panel.orderFrontRegardless()
        self.panel = panel
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}
