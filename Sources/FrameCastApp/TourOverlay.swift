import AVFoundation
import AppKit
import SwiftUI

/// The welcome tour: the studio dimmed, the step's control lit up, and a bubble beside it.
struct TourOverlay: View {
    @ObservedObject var controller: OnboardingController
    @ObservedObject var spotlight: TourSpotlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bubbleSize: CGSize = .zero

    private static let ring: CGFloat = 6

    var body: some View {
        GeometryReader { geometry in
            if let progress = controller.progress {
                let bounds = CGRect(origin: .zero, size: geometry.size)
                let hole = spotlight.rect?.insetBy(dx: -Self.ring, dy: -Self.ring)
                let placement = BubblePlacement.place(size: bubbleSize, around: hole, in: bounds)
                ZStack(alignment: .topLeading) {
                    Dimming(hole: hole)
                        .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
                        // Clicks on the dimmed studio do nothing; the lit control stays usable.
                        .contentShape(Dimming(hole: hole), eoFill: true)
                        .onTapGesture {}
                    if let hole {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                            .shadow(color: Color.accentColor.opacity(0.6), radius: 8)
                            .frame(width: hole.width, height: hole.height)
                            .offset(x: hole.minX, y: hole.minY)
                            .allowsHitTesting(false)
                    }
                    TourBubble(progress: progress, controller: controller,
                               edge: placement.edge, arrowAt: arrowPosition(placement, target: hole))
                        .fixedSize()
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: BubbleSizeKey.self, value: proxy.size)
                        })
                        .offset(x: placement.frame.minX, y: placement.frame.minY)
                        .opacity(bubbleSize == .zero ? 0 : 1)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: progress.index)
            }
        }
        .ignoresSafeArea()
        .onPreferenceChange(BubbleSizeKey.self) { bubbleSize = $0 }
    }

    /// Where the bubble's arrow meets its edge, in the bubble's own coordinates.
    private func arrowPosition(_ placement: BubblePlacement.Result, target: CGRect?) -> CGFloat {
        guard let target else { return 0 }
        switch placement.edge {
        case .below, .above: return target.midX - placement.frame.minX
        case .leading, .trailing: return target.midY - placement.frame.minY
        case .centered: return 0
        }
    }
}

private struct BubbleSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// The whole overlay with a rounded hole for the spotlight, filled even-odd.
private struct Dimming: Shape {
    var hole: CGRect?

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if let hole { path.addRoundedRect(in: hole, cornerSize: CGSize(width: 10, height: 10), style: .continuous) }
        return path
    }
}

/// A rounded rectangle with an arrow on the side that faces the spotlight.
private struct BubbleShape: Shape {
    /// The side of the target the bubble is on, so the arrow is on the bubble's opposite side.
    var edge: BubblePlacement.Edge
    var arrowAt: CGFloat
    var radius: CGFloat = 16
    private let arrow: CGFloat = 9

    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
        func along(_ length: CGFloat) -> CGFloat {
            min(max(arrowAt, radius + arrow), length - radius - arrow)
        }
        var triangle = Path()
        switch edge {
        case .below:
            let x = rect.minX + along(rect.width)
            triangle.addLines([CGPoint(x: x - arrow, y: rect.minY + 1), CGPoint(x: x, y: rect.minY - arrow),
                               CGPoint(x: x + arrow, y: rect.minY + 1)])
        case .above:
            let x = rect.minX + along(rect.width)
            triangle.addLines([CGPoint(x: x - arrow, y: rect.maxY - 1), CGPoint(x: x, y: rect.maxY + arrow),
                               CGPoint(x: x + arrow, y: rect.maxY - 1)])
        case .leading:
            let y = rect.minY + along(rect.height)
            triangle.addLines([CGPoint(x: rect.maxX - 1, y: y - arrow), CGPoint(x: rect.maxX + arrow, y: y),
                               CGPoint(x: rect.maxX - 1, y: y + arrow)])
        case .trailing:
            let y = rect.minY + along(rect.height)
            triangle.addLines([CGPoint(x: rect.minX + 1, y: y - arrow), CGPoint(x: rect.minX - arrow, y: y),
                               CGPoint(x: rect.minX + 1, y: y + arrow)])
        case .centered:
            return path
        }
        triangle.closeSubpath()
        path.addPath(triangle)
        return path
    }
}

private struct TourBubble: View {
    let progress: TourProgress
    @ObservedObject var controller: OnboardingController
    let edge: BubblePlacement.Edge
    let arrowAt: CGFloat

    private var step: TourStep { progress.step }

    private var width: CGFloat {
        switch step {
        case .welcome: return 460
        case .setup: return 440
        default: return 360
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let clip = step.clip {
                LoopingClip(name: clip)
                    .id(clip)
                    .padding(.bottom, 14)
            }
            Text(step.title)
                .font(.system(size: step == .welcome ? 19 : 16, weight: .bold))
            Text(step.message)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            if let footnote = step.footnote {
                PrivacyNote(text: footnote, openSettings: controller.openPrivacySettings)
                    .padding(.top, 12)
            }
            if step == .setup {
                SetupChecklist()
                    .padding(.top, 14)
                FeedbackNote()
                    .padding(.top, 12)
            }
            HStack(spacing: 10) {
                Text(progress.position)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                if !progress.isLast {
                    Button("Skip") { controller.finishTour(skipped: true) }
                        .buttonStyle(.borderless)
                        .keyboardShortcut(.cancelAction)
                        .help("Close the tour. It's in the Help menu if you want it again.")
                } else {
                    // Esc still closes the tour on the last step.
                    Button("") { controller.finishTour() }
                        .keyboardShortcut(.cancelAction)
                        .hidden()
                        .accessibilityHidden(true)
                }
                if !progress.isFirst {
                    Button("Back") { controller.back() }
                }
                Button(progress.isLast ? "Done" : "Next") { controller.next() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 16)
        }
        .padding(12)
        .padding(.horizontal, 2)
        .frame(width: width, alignment: .leading)
        .background {
            BubbleShape(edge: edge, arrowAt: arrowAt)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.35), radius: 24, y: 10)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome tour, step \(progress.position)")
    }
}

// MARK: - Privacy line

/// What FrameCast sends, under the welcome message, with the policy and the switches a click away.
private struct PrivacyNote: View {
    let text: String
    let openSettings: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "hand.raised")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Link("Privacy Policy", destination: PrivacyKeys.policyURL)
                    if let openSettings {
                        Button("Turn Off in Settings…", action: openSettings)
                            .buttonStyle(.link)
                            .help("Settings > Privacy has a switch for each")
                    }
                }
            }
        }
        .font(.system(size: 11))
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Feedback line

/// Where to send bugs and ideas, at the end of the tour. Finishing the tour marks the feedback
/// tip seen, so this line is the only time it comes up for new users.
private struct FeedbackNote: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "bubble.left")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Found a bug or missing a feature?")
                .foregroundStyle(.secondary)
            Button("Send Feedback") { Feedback.open() }
                .buttonStyle(.link)
                .help("Opens the FrameCast feedback board. It's also under Help > Send Feedback.")
        }
        .font(.system(size: 11))
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Setup step

/// The one permission FrameCast needs up front, with live status, and the device. Camera access
/// shows a USB device. Everything else is asked the first time it's used: Screen Recording when
/// iPhone Mirroring is picked, and the microphone (device sound) when a recording wants sound.
private struct SetupChecklist: View {
    @EnvironmentObject private var capture: CaptureCoordinator
    @State private var status = SetupChecklist.read(capture: nil)
    @AppStorage(OnboardingStore.askedScreenRecordingKey) private var askedScreenRecording = false

    private static let cameraSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(title: "Capture access", detail: "Shows an iPhone or iPad plugged in with USB.",
                state: status.capture, settings: Self.cameraSettings) { request(.video) }
            Divider()
            deviceRow
            if status.isReady {
                Label("You're ready to record.", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
                    .padding(.top, 8)
            }
            if FeatureFlags.agentControl {
                Text("Accessibility is only needed if you let coding agents use your iPhone, under Device in the inspector.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        // macOS doesn't announce grants or devices, and the user is often in System Settings.
        .task {
            while !Task.isCancelled {
                status = Self.read(capture: capture, askedScreenRecording: askedScreenRecording)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func row(title: String, detail: String, state: SetupStatus.Access, settings: URL?,
                     allow: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            stateIcon(state)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch state {
            case .allowed:
                Text("Allowed").font(.system(size: 12)).foregroundStyle(.secondary)
            case .notAsked:
                Button("Allow…", action: allow).controlSize(.small)
            case .denied:
                Button("Open Settings") { if let settings { NSWorkspace.shared.open(settings) } }
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var deviceRow: some View {
        HStack(alignment: .center, spacing: 10) {
            switch status.device {
            case .live: icon("checkmark.circle.fill", .green)
            case .found, .waiting: icon("circle.dotted.circle", .orange)
            case .none: icon("cable.connector", .secondary)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text("Device").font(.system(size: 13, weight: .semibold))
                Text(deviceDetail).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch status.device {
            case .live:
                Text("Connected").font(.system(size: 12)).foregroundStyle(.secondary)
            case .found:
                // Without capture access connecting only fails, so the row above is the next step.
                if status.capture == .allowed, let id = capture.screens.first?.uniqueID {
                    Button("Connect") { capture.connect(to: id) }.controlSize(.small)
                }
            case .waiting:
                Button("Look Again") { capture.lookForDevices() }.controlSize(.small)
            case .none:
                HStack(spacing: 6) {
                    // Picking Mirroring asks for Screen Recording the first time.
                    if status.screenRecording != nil {
                        Button("Use Mirroring") { capture.connect(to: CaptureCoordinator.mirroringID) }
                            .controlSize(.small)
                            .help("Mirror your iPhone wirelessly with iPhone Mirroring")
                    }
                    Button("Look Again") { capture.lookForDevices() }
                        .controlSize(.small)
                }
                // The detail text wraps instead of the buttons cutting their titles short.
                .fixedSize()
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private var deviceDetail: String {
        switch status.device {
        case .live(let name): return "\(name) is live."
        case .found(let name):
            return status.capture == .allowed ? "\(name) is plugged in."
                : "\(name) is plugged in. Allow capture access above to show it."
        case .waiting(let name):
            return status.capture == .allowed || capture.isMirroringSelected
                ? "Waiting for \(name). Unlock it and keep its screen on."
                : "\(name) is plugged in. Allow capture access above to show it."
        case .none:
            switch status.screenRecording {
            case nil: return "Plug in an unlocked iPhone or iPad with a USB cable, and tap Trust."
            case .denied?:
                return "Plug in an unlocked iPhone or iPad with a USB cable. For iPhone Mirroring, allow FrameCast under Screen Recording in System Settings, then reopen it."
            default: return "Plug in an unlocked iPhone or iPad with a USB cable, or use iPhone Mirroring."
            }
        }
    }

    private func stateIcon(_ state: SetupStatus.Access) -> some View {
        switch state {
        case .allowed: return icon("checkmark.circle.fill", .green)
        case .notAsked: return icon("circle", .secondary)
        case .denied: return icon("exclamationmark.circle.fill", .orange)
        }
    }

    private func icon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 16))
            .foregroundStyle(color)
            .frame(width: 20)
    }

    private func request(_ type: AVMediaType) {
        AVCaptureDevice.requestAccess(for: type) { _ in
            DispatchQueue.main.async {
                status = Self.read(capture: capture, askedScreenRecording: askedScreenRecording)
                if type == .video { capture.lookForDevices() }
            }
        }
    }

    private static func access(_ type: AVMediaType) -> SetupStatus.Access {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return .allowed
        case .notDetermined: return .notAsked
        default: return .denied
        }
    }

    private static func read(capture: CaptureCoordinator?, askedScreenRecording: Bool = false) -> SetupStatus {
        let screenRecording: SetupStatus.Access? = !MirroringWindow.isInstalled ? nil
            : CGPreflightScreenCaptureAccess() ? .allowed : askedScreenRecording ? .denied : .notAsked
        var device = SetupStatus.Device.none
        if let capture {
            let name = capture.isMirroringSelected ? "iPhone Mirroring"
                : capture.devices.first { $0.uniqueID == capture.selectedID }?.localizedName ?? "your device"
            if capture.isReceivingFrames && !capture.isScreenOff && !capture.isSuspended {
                device = .live(name)
            } else if capture.selectedID != nil {
                device = .waiting(name)
            } else if let screen = capture.screens.first {
                device = .found(screen.localizedName)
            }
        }
        return SetupStatus(capture: access(.video), screenRecording: screenRecording, device: device)
    }
}
