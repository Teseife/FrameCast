import AppKit
import SwiftUI

/// Runs the welcome tour and the first-time tips for the studio window.
///
/// Controls are found in window coordinates: inspector rows by an AppKit marker view
/// (`.onboardingAnchor(_:)`), the map by its SwiftUI frame, and toolbar items through the
/// window's `NSToolbar`. The tour draws in a transparent child window that covers
/// the studio window, toolbar included.
@MainActor
final class OnboardingController: ObservableObject {
    static let shared = OnboardingController()

    /// The tour's current step, or nil when the tour isn't showing.
    @Published private(set) var progress: TourProgress?
    /// The tip whose popover is showing.
    @Published private(set) var activeTip: OnboardingTip?
    /// The lit-up control in the overlay's top-left-origin coordinates, if it is on screen.
    let spotlight = TourSpotlight()
    /// Tips wait while this is true, such as during a recording.
    var tipsSuppressed = false
    /// Called as the tour starts, so the studio can show what the tour points at.
    var prepareForTour: (() -> Void)?
    /// Opens Settings at the Privacy tab. Set by the studio, which can reach SwiftUI's Settings
    /// scene; the tour's own window can't.
    var openPrivacySettings: (() -> Void)?

    private let store = OnboardingStore()
    private let scheduler = TipScheduler()
    private var quietSince: Date?
    private weak var window: NSWindow?
    private weak var capture: CaptureCoordinator?
    private var overlay: TourOverlayWindow?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var anchors: [OnboardingAnchor: [WeakView]] = [:]
    /// Anchors reported by SwiftUI geometry, in the content view's top-left coordinates.
    private var measured: [OnboardingAnchor: CGRect] = [:]

    private init() {}

    var isTourShowing: Bool { progress != nil }

    // MARK: Window

    func attach(to window: NSWindow, capture: CaptureCoordinator) {
        guard self.window !== window else { return }
        self.window = window
        self.capture = capture
        updateTimer()
    }

    // MARK: Tour

    /// Shows the tour on first launch, or picks it up where it was left. macOS asks to quit and
    /// reopen FrameCast after some grants, and the setup step should still be there afterwards.
    func showTourIfNeeded() {
        guard !store.tourDone, progress == nil else { return }
        startTour(at: store.savedStep)
    }

    /// From the Help menu the tour starts from the beginning.
    func startTour(at step: TourStep? = nil) {
        guard let window, let capture else { return }
        activeTip = nil
        prepareForTour?()
        let progress = TourProgress(resumingAt: step)
        self.progress = progress
        store.savedStep = progress.step
        presentOverlay(over: window, capture: capture)
        // The studio may have just switched workspace for the tour; read anchors once it has laid out.
        refreshSpotlight()
        DispatchQueue.main.async { self.refreshSpotlight() }
        updateTimer()
    }

    func next() {
        guard var progress else { return }
        guard progress.advance() else { return finishTour() }
        self.progress = progress
        store.savedStep = progress.step
        refreshSpotlight()
    }

    func back() {
        guard var progress, progress.goBack() else { return }
        self.progress = progress
        store.savedStep = progress.step
        refreshSpotlight()
    }

    /// Skipping counts as done: the tour stays in the Help menu.
    func finishTour(skipped: Bool = false) {
        if progress != nil { Analytics.track(.onboardingFinished(skipped: skipped)) }
        // The last step already says where feedback goes, so the tip would only repeat it.
        if progress?.step == .setup { store.markSeen(.feedback) }
        store.tourDone = true
        store.savedStep = nil
        progress = nil
        quietSince = Date()
        dismissOverlay()
        window?.makeKeyAndOrderFront(nil)
        updateTimer()
    }

    // MARK: Tips

    func dismissTip(_ tip: OnboardingTip) {
        store.markSeen(tip)
        if activeTip == tip { activeTip = nil }
        quietSince = Date()
        updateTimer()
    }

    func showTipsAgain() {
        store.resetTips()
        quietSince = Date()
        updateTimer()
    }

    // MARK: Anchors

    func register(_ view: NSView, for anchor: OnboardingAnchor) {
        var views = anchors[anchor, default: []].filter { $0.view != nil && $0.view !== view }
        views.append(WeakView(view: view))
        anchors[anchor] = views
    }

    func measure(_ rect: CGRect?, for anchor: OnboardingAnchor) {
        measured[anchor] = rect
    }

    /// The anchor's visible part in window coordinates (bottom-left origin), if it is in the
    /// studio window and not scrolled out of view or hidden.
    /// - Parameter whole: only count it when all of it is in view.
    func windowRect(for anchor: OnboardingAnchor, whole: Bool = false) -> CGRect? {
        guard let window else { return nil }
        if let toolbarItem = ToolbarControl(anchor) { return toolbarRect(for: toolbarItem, in: window) }
        if let rect = measured[anchor], let content = window.contentView, rect.width > 1, rect.height > 1 {
            let visible = rect.intersection(content.bounds)
            guard !visible.isEmpty, !whole || visible.size == rect.size else { return nil }
            return content.convert(visible, to: nil)
        }
        for view in (anchors[anchor] ?? []).compactMap(\.view).reversed()
        where view.window === window && !view.isHiddenOrHasHiddenAncestor {
            let visible = view.visibleRect
            guard visible.width > 1, visible.height > 1 else { continue }
            if whole && (visible.width < view.bounds.width - 1 || visible.height < view.bounds.height - 1) { continue }
            let rect = view.convert(visible, to: nil)
            // A marker that ended up somewhere odd reports the whole window; lighting that up is worse than none.
            guard rect.width * rect.height < window.frame.width * window.frame.height / 2 else { continue }
            return rect
        }
        return nil
    }

    /// SwiftUI hosts toolbar items in AppKit's toolbar, outside the content view, and a marker view
    /// put on them lands somewhere else. So they are looked up in the window's `NSToolbar`, whose
    /// items carry their label and the view that shows them.
    private enum ToolbarControl {
        case record, workspace, settings

        init?(_ anchor: OnboardingAnchor) {
            switch anchor {
            case .recordButton: self = .record
            case .workspacePicker: self = .workspace
            case .settingsButton: self = .settings
            default: return nil
            }
        }

        func matches(_ item: NSToolbarItem) -> Bool {
            switch self {
            case .record:
                // The Record button reads Stop while recording.
                return item.label == "Record" || item.label == "Stop"
            case .settings:
                return item.label == "Settings"
            case .workspace:
                // The principal item has no label; it is the segmented control offering Live and Screenshot.
                guard let view = item.view else { return false }
                return Self.segmentedControls(in: view).contains { control in
                    let labels = (0..<control.segmentCount).compactMap { control.label(forSegment: $0) }
                    return labels.contains("Live") && labels.contains("Screenshot")
                }
            }
        }

        private static func segmentedControls(in view: NSView) -> [NSSegmentedControl] {
            (view as? NSSegmentedControl).map { [$0] } ?? view.subviews.flatMap(segmentedControls(in:))
        }
    }

    private func toolbarRect(for control: ToolbarControl, in window: NSWindow) -> CGRect? {
        // An item that overflowed into the toolbar's menu has no view in the window.
        guard let item = window.toolbar?.items.first(where: control.matches),
              let view = item.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return nil }
        let rect = view.convert(view.bounds, to: nil)
        return rect.width > 1 && rect.height > 1 ? rect : nil
    }

    // MARK: Private

    private func refreshSpotlight() {
        guard let window, let anchor = progress?.step.anchor, let rect = windowRect(for: anchor) else {
            spotlight.update(nil)
            return
        }
        let height = window.frame.height
        spotlight.update(CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height))
    }

    /// One timer serves both: following the spotlight while the window changes, and looking for
    /// tips coming into view. It stops once the tour is done and every tip has been seen.
    private func updateTimer() {
        let needed = window != nil && (progress != nil || store.seenTips.count < OnboardingTip.allCases.count)
        if needed, timer == nil {
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !needed {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        if progress != nil {
            refreshSpotlight()
            return
        }
        guard activeTip == nil, let window, window.isKeyWindow, window.attachedSheet == nil,
              NSApp.isActive, NSApp.modalWindow == nil else { return }
        let visible = Set(OnboardingTip.allCases.filter { windowRect(for: $0.anchor, whole: true) != nil })
        activeTip = scheduler.dueTip(visible: visible, seen: store.seenTips, tourDone: store.tourDone,
                                     tourRunning: false, suppressed: tipsSuppressed,
                                     quietSince: quietSince, now: Date())
    }

    private func presentOverlay(over window: NSWindow, capture: CaptureCoordinator) {
        dismissOverlay()
        let overlay = TourOverlayWindow(contentRect: window.frame, styleMask: .borderless, backing: .buffered, defer: false)
        overlay.isOpaque = false
        overlay.backgroundColor = .clear
        overlay.hasShadow = false
        overlay.isReleasedWhenClosed = false
        overlay.animationBehavior = .none
        overlay.contentView = FirstClickHostingView(rootView: AnyView(TourOverlay(controller: self, spotlight: spotlight)
            .environmentObject(capture)))
        window.addChildWindow(overlay, ordered: .above)
        overlay.setFrame(window.frame, display: true)
        overlay.makeKeyAndOrderFront(nil)
        self.overlay = overlay

        let center = NotificationCenter.default
        let follow: (Notification) -> Void = { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window, let overlay = self.overlay else { return }
                overlay.setFrame(window.frame, display: true)
                self.refreshSpotlight()
            }
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification,
                     NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            observers.append(center.addObserver(forName: name, object: window, queue: .main, using: follow))
        }
        // Closing the window mid-tour leaves it for next time.
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.progress = nil
                self?.dismissOverlay()
            }
        })
    }

    private func dismissOverlay() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        guard let overlay else { return }
        overlay.parent?.removeChildWindow(overlay)
        overlay.orderOut(nil)
        self.overlay = nil
    }
}

/// The spotlight is published on its own, so following a window resize only redraws the overlay.
@MainActor
final class TourSpotlight: ObservableObject {
    @Published private(set) var rect: CGRect?

    func update(_ rect: CGRect?) {
        if rect != self.rect { self.rect = rect }
    }
}

struct WeakView {
    weak var view: NSView?
}

/// Takes the first click even while FrameCast is in the background, so Next works the first time
/// instead of only bringing the window forward.
final class FirstClickHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Borderless, so it can't be key on its own; the tour needs keys for Return and Esc.
final class TourOverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Anchors and tips in the studio

extension View {
    /// Marks a control the tour or a tip can point at.
    func onboardingAnchor(_ anchor: OnboardingAnchor) -> some View {
        background(AnchorMarker(anchor: anchor))
    }

    /// Marks a control by its SwiftUI frame, for places an AppKit marker can't reach, such as
    /// inside a Liquid Glass container.
    func onboardingMeasuredAnchor(_ anchor: OnboardingAnchor) -> some View {
        background(GeometryReader { proxy in
            Color.clear
                .onChange(of: proxy.frame(in: .global), initial: true) { _, frame in
                    OnboardingController.shared.measure(frame, for: anchor)
                }
                .onDisappear { OnboardingController.shared.measure(nil, for: anchor) }
        })
    }

    /// Shows `tip` beside this control once, the first time it is fully in view.
    func onboardingTip(_ tip: OnboardingTip, arrowEdge: Edge = .leading) -> some View {
        modifier(OnboardingTipModifier(tip: tip, arrowEdge: arrowEdge))
    }
}

private struct AnchorMarker: NSViewRepresentable {
    let anchor: OnboardingAnchor

    func makeNSView(context: Context) -> AnchorNSView { AnchorNSView(anchor: anchor) }
    func updateNSView(_ view: AnchorNSView, context: Context) {}
}

private final class AnchorNSView: NSView {
    let anchor: OnboardingAnchor

    init(anchor: OnboardingAnchor) {
        self.anchor = anchor
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        MainActor.assumeIsolated { OnboardingController.shared.register(self, for: anchor) }
    }
}

private struct OnboardingTipModifier: ViewModifier {
    let tip: OnboardingTip
    let arrowEdge: Edge
    @ObservedObject private var controller = OnboardingController.shared

    func body(content: Content) -> some View {
        content
            .onboardingAnchor(tip.anchor)
            .popover(isPresented: Binding(
                get: { controller.activeTip == tip },
                set: { if !$0 { controller.dismissTip(tip) } }
            ), arrowEdge: arrowEdge) {
                TipBubble(tip: tip) { controller.dismissTip(tip) }
            }
    }
}

private struct TipBubble: View {
    let tip: OnboardingTip
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let clip = tip.clip {
                LoopingClip(name: clip, cornerRadius: 8)
                    .frame(width: 300)
                    .padding(.bottom, 12)
            }
            Text(tip.title)
                .font(.system(size: 14, weight: .bold))
            Text(tip.message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)
            HStack {
                Spacer()
                if tip == .feedback {
                    Button("Not Now", action: dismiss)
                        .controlSize(.small)
                    Button("Send Feedback") {
                        Feedback.open()
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
                } else {
                    Button("Got it", action: dismiss)
                        .keyboardShortcut(.defaultAction)
                        .controlSize(.small)
                }
            }
            .padding(.top, 10)
        }
        .frame(width: 300, alignment: .leading)
        .padding(14)
    }
}

/// Hands the studio's window to whoever needs it, once it has one.
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReaderNSView { ReaderNSView(onWindow: onWindow) }
    func updateNSView(_ view: ReaderNSView, context: Context) { view.onWindow = onWindow }

    final class ReaderNSView: NSView {
        var onWindow: (NSWindow) -> Void

        init(onWindow: @escaping (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}
