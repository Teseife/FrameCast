import AppKit
import CoreImage
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

private enum StudioMode: String, CaseIterable {
    case live = "Live"
    case still = "Screenshot"
}

/// The inspector's pages. Recording settings only apply to live capture.
private enum InspectorPage: String, CaseIterable {
    case style = "Style"
    case record = "Record"
}

private enum ImportPurpose { case screenshot, frame, background }

/// Built frame layers are memoised so SwiftUI body updates stay cheap.
private final class LayerCache {
    private var entries: [FrameCompositor.LayerKey: DeviceLayers] = [:]

    func layers(for settings: RenderSettings, landscape: Bool) -> DeviceLayers? {
        let key = FrameCompositor.key(for: settings, landscape: landscape)
        if let cached = entries[key] { return cached }
        guard let layers = FrameCompositor.makeLayers(settings, landscape: landscape) else { return nil }
        if entries.count >= 6 { entries.removeAll() }
        entries[key] = layers
        return layers
    }
}

private enum DisplayMetrics {
    /// Backing scale and points per millimetre of the display showing the studio.
    static func current() -> (backingScale: Double, pointsPerMM: Double) {
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let backing = Double(screen?.backingScaleFactor ?? 2)
        guard let screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return (backing, 0)
        }
        let millimetres = CGDisplayScreenSize(CGDirectDisplayID(number.uint32Value))
        return (backing, millimetres.width > 0 ? Double(screen.frame.width / millimetres.width) : 0)
    }
}

struct StudioView: View {
    @EnvironmentObject private var capture: CaptureCoordinator
    @State private var mode: StudioMode = .live
    @AppStorage("screenshotSource") private var screenshotSource: ScreenshotSource = .image
    @AppStorage("style") private var style: FrameStyle = .device
    @AppStorage("backdrop") private var backdrop: Backdrop = .ink
    @AppStorage("padding") private var padding: Double = 110
    @AppStorage("outputSize") private var outputSize: OutputSize = .device
    @AppStorage("shadow") private var shadow: ShadowStrength = .medium
    @AppStorage("backgroundColor") private var backgroundColor: RGBColor = .defaultBackground
    @AppStorage("showCutout") private var showCutout = true
    @AppStorage("sizing") private var sizing: SizingMode = .fit
    @AppStorage("playAudio") private var playAudio = true
    @AppStorage("volume") private var volume: Double = 0.8
    @AppStorage("recordAudio") private var recordAudio = true
    @AppStorage("recordingFormat") private var recordingFormat: RecordingFormat = .mov
    @AppStorage("videoSize") private var videoSize: VideoSize = .full
    @AppStorage("captureArea") private var captureArea: CaptureArea = .device
    @AppStorage("showMinimap") private var showMinimap = true
    @AppStorage(PhoneAgent.accessKey) private var agentAccess = false
    @ObservedObject private var updater = AppUpdater.shared
    @State private var accessibilityAllowed = AXIsProcessTrusted()
    @AppStorage("showInspector") private var showInspector = true
    @AppStorage("inspectorPage") private var inspectorPage: InspectorPage = .style
    @State private var deviceSettings = DeviceSettings()
    @ObservedObject private var catalogStore = DeviceCatalogStore.shared
    @State private var modelEditor: ModelEditorRequest?
    @State private var addingFinish = false
    @State private var modelToRemove: DeviceProfile?
    @State private var frameRevision = 0
    @State private var backgroundRevision = 0
    @State private var importedImage: CGImage?
    @State private var importedName: String?
    @State private var importPurpose: ImportPurpose?
    @State private var isDropTarget = false
    @State private var pinned = false
    @State private var notification = ""
    @State private var layerCache = LayerCache()
    @StateObject private var navigator = CanvasNavigator()
    @State private var dragOrigin: CGSize?
    @State private var search = DeviceSearch.idle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsTab.storageKey) private var settingsTab: SettingsTab = .general

    /// The Screenshot workspace is using an imported picture, not a connected device.
    private var showsImage: Bool { mode == .still && screenshotSource == .image }
    private var deviceKey: String { showsImage ? DeviceSettings.pictureKey : (capture.selectedID ?? "none") }
    private var finish: DeviceFinish { catalogStore.finish(saved: deviceSettings.finish) }
    private var sourcePixelSize: CGSize {
        if showsImage, let importedImage { return CGSize(width: importedImage.width, height: importedImage.height) }
        return capture.sourceSize
    }
    private var isLandscape: Bool { sourcePixelSize.width > sourcePixelSize.height }
    private var detectedProfile: DeviceProfile {
        let width = Int(sourcePixelSize.width), height = Int(sourcePixelSize.height)
        if showsImage {
            return catalogStore.catalog.resolve(width: width, height: height, choosing: deviceSettings.kind)
        }
        return catalogStore.catalog.resolve(width: width, height: height, kind: capture.kind)
    }
    /// What an imported picture is by its size alone, before any iPhone or iPad choice.
    private var pictureProfile: DeviceProfile {
        catalogStore.catalog.resolve(width: Int(sourcePixelSize.width), height: Int(sourcePixelSize.height))
    }
    /// Which frames the Model menu offers: the switch's kind for a live source, and for an
    /// imported picture the kind chosen for it, or failing that whatever it looks like.
    private var modelKind: DeviceKind {
        showsImage ? DeviceKind(detectedProfile.family) : capture.kind
    }
    private var profile: DeviceProfile {
        // Without a frame a picture keeps its own shape, whatever device was picked for it.
        if showsImage && style != .device { return pictureProfile }
        return chosenModel ?? detectedProfile
    }
    /// The model picked for this source, unless it belongs to another kind of device.
    private var chosenModel: DeviceProfile? {
        deviceSettings.modelID.flatMap(catalogStore.catalog.model(id:))
            .flatMap { DeviceKind($0.family) == modelKind ? $0 : nil }
    }
    private var customFrame: CustomFrame? {
        _ = frameRevision
        return FrameLibrary.frame(forModel: profile.id)
    }
    private var backgroundImage: BackgroundImage? {
        _ = backgroundRevision
        return BackgroundLibrary.current
    }
    private var renderSettings: RenderSettings {
        RenderSettings(profile: profile, customFrame: customFrame,
                       appearance: FrameAppearance(style: style, finish: finish, showCutout: showCutout, shadow: shadow),
                       backdrop: backdrop, backgroundImage: backgroundImage, backgroundColor: backgroundColor,
                       padding: padding, outputSize: outputSize)
    }
    private var recordingOptions: RecordingOptions {
        RecordingOptions(format: recordingFormat, size: videoSize, includeAudio: recordAudio, area: captureArea)
    }
    private var canvasForeground: Color {
        let light = backdrop == .image ? backgroundImage?.isLight ?? false
            : backdrop == .color ? backgroundColor.isLight : backdrop.isLight
        return light ? Color(red: 0.15, green: 0.17, blue: 0.20) : .white
    }
    /// A View recording captures the canvas itself, so it is outlined while recording.
    private var recordingView: Bool { capture.isRecording && captureArea == .view && mode == .live }
    private var hasSource: Bool {
        showsImage ? importedImage != nil : capture.isReceivingFrames
    }
    private var canToggleRecording: Bool {
        mode == .live && (capture.isReceivingFrames || capture.isRecording) && capture.exportProgress == nil
    }

    var body: some View {
        canvasArea
            .navigationTitle("FrameCast")
            .navigationSubtitle(subtitle)
            .toolbar { toolbarContent }
            .inspector(isPresented: $showInspector) {
                inspector.inspectorColumnWidth(min: 280, ideal: 310, max: 420)
            }
            .focusedSceneValue(\.studioActions, studioActions)
            .fileImporter(isPresented: Binding(get: { importPurpose != nil }, set: { if !$0 { importPurpose = nil } }),
                          allowedContentTypes: importPurpose == .frame ? [.png, .tiff] : [.png, .jpeg, .heic, .tiff]) { result in
                let purpose = importPurpose
                importPurpose = nil
                switch result {
                case .success(let url):
                    switch purpose {
                    case .frame: loadFrame(url)
                    case .background: loadBackground(url)
                    default: loadImage(url)
                    }
                case .failure(let error): notification = "Could not import: \(error.localizedDescription)"
                }
            }
            .onChange(of: deviceKey, initial: true) { _, key in deviceSettings = DeviceSettings.load(for: key) }
            .onChange(of: deviceSettings) { _, settings in settings.save(for: deviceKey) }
            .onChange(of: renderSettings, initial: true) { _, settings in
                if !showsImage { capture.renderSettings = settings }
            }
            .onChange(of: showsImage) { _, showsImage in
                navigator.reset()
                if !showsImage { capture.renderSettings = renderSettings }
            }
            .onChange(of: recordingOptions, initial: true) { _, options in capture.recordingOptions = options }
            .onChange(of: playAudio, initial: true) { _, _ in capture.setAudioMonitoring(enabled: playAudio, volume: Float(volume)) }
            .onChange(of: volume) { _, _ in capture.setAudioMonitoring(enabled: playAudio, volume: Float(volume)) }
            // The map is where a View shot is set, so choosing View brings it back if it was hidden.
            .onChange(of: captureArea) { _, area in
                if area == .view { withAnimation(.snappy(duration: 0.2)) { showMinimap = true } }
            }
            .onChange(of: sizing) { _, _ in navigator.reset() }
            .onChange(of: mode) { _, _ in navigator.reset() }
            // With no source the empty canvas already explains the capture state, and capture
            // news is noise while framing a screenshot.
            .onChange(of: capture.message) { _, message in
                if !showsImage && (hasSource || capture.isRecording) { notification = message }
            }
            // News about a source that is gone, such as "Mirroring live", would contradict it.
            .onChange(of: hasSource) { _, live in
                if !live && !capture.isRecording { notification = "" }
            }
            .task(id: notification) {
                guard !notification.isEmpty else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { notification = "" }
            }
            // Access can be taken away while FrameCast runs, and macOS doesn't say so.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                accessibilityAllowed = AXIsProcessTrusted()
            }
            .onAppear { navigator.startMonitoring() }
            .background(WindowReader { window in
                let onboarding = OnboardingController.shared
                onboarding.prepareForTour = {
                    // The tour points at Live's Record button and the inspector's sections.
                    if !capture.isRecording { mode = .live }
                    if !showInspector { showInspector = true }
                }
                onboarding.openPrivacySettings = {
                    settingsTab = .privacy
                    openSettings()
                }
                onboarding.attach(to: window, capture: capture)
                // A moment for the window to settle, so the first spotlight lands where the control is.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { onboarding.showTourIfNeeded() }
            })
            .onChange(of: capture.isRecording, initial: true) { _, recording in
                OnboardingController.shared.tipsSuppressed = recording
            }
    }

    private var subtitle: String {
        switch mode {
        case .still:
            return hasSource && style == .device ? "Screenshot · \(profile.name)" : "Screenshot"
        case .live:
            if capture.isReceivingFrames { return "Live · \(profile.name)" }
            return capture.devices.isEmpty ? "No device connected" : "Not mirroring"
        }
    }

    private var studioActions: StudioActions {
        StudioActions(
            importScreenshot: { importPurpose = .screenshot },
            pasteScreenshot: { pasteScreenshot() },
            exportPNG: hasSource ? { exportPNG() } : nil,
            copyPNG: hasSource ? { copyPNG() } : nil,
            toggleRecording: canToggleRecording ? { toggleRecording() } : nil,
            isRecording: capture.isRecording,
            inspectorShown: showInspector,
            toggleInspector: { withAnimation { showInspector.toggle() } },
            keepOnTop: pinned,
            toggleKeepOnTop: {
                pinned.toggle()
                NSApp.keyWindow?.level = pinned ? .floating : .normal
            },
            refreshDevices: { lookForDevices() })
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notification = "Copied"
    }

    /// Scans for devices and shows the outcome on the empty canvas. The search is held for a
    /// moment so it registers even when the scan is instant, and a device that appears meanwhile counts.
    private func lookForDevices() {
        guard search != .searching else { return }
        withAnimation(searchAnimation) { search = .searching }
        capture.lookForDevices()
        Task {
            try? await Task.sleep(for: .seconds(1.1))
            let screen = capture.screens.first { $0.uniqueID == capture.selectedID } ?? capture.screens.first
            let result = screen.map { DeviceSearch.found($0.localizedName) } ?? .notFound
            withAnimation(searchAnimation) { search = result }
            try? await Task.sleep(for: .seconds(result == .notFound ? 2.4 : 1.8))
            if search == result { withAnimation(.easeInOut(duration: 0.4)) { search = .idle } }
        }
    }

    /// Reduce Motion keeps the result fades but drops the button's resizing spring.
    private var searchAnimation: Animation { reduceMotion ? .easeInOut(duration: 0.2) : .snappy }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Workspace", selection: $mode) {
                ForEach(StudioMode.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(capture.isRecording)
            .help("Mirror a connected device, or frame a screenshot")
        }
        // A waiting update gets its own small pill at the right end of the main toolbar, just
        // before the inspector, so it's seen without being buried in a menu.
        if let version = updater.availableVersion {
            if #available(macOS 26, *) {
                ToolbarItem(placement: .automatic) {
                    UpdateAvailableButton(version: version) { updater.checkForUpdates() }
                }
                // The pill draws its own capsule, so it skips the glass that toolbar items share.
                .sharedBackgroundVisibility(.hidden)
                // Keeps it clear of the inspector's Share and Record buttons.
                ToolbarSpacer(.flexible, placement: .automatic)
            } else {
                ToolbarItem(placement: .automatic) {
                    UpdateAvailableButton(version: version) { updater.checkForUpdates() }
                }
            }
        }
        // Settings sits first in the inspector's toolbar, ahead of export and recording.
        ToolbarItem(placement: .primaryAction) {
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Settings (⌘,)")
            // Points out Send Feedback once, to people who finished the tour before it said so.
            .onboardingTip(.feedback, arrowEdge: .top)
        }
        // In Live the export menu sits right after it, so a gap keeps the two from crowding.
        if mode == .live, #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if mode == .still {
                Button { importPurpose = .screenshot } label: {
                    Label("Import Screenshot", systemImage: "photo.badge.plus")
                }
                .help("Import a screenshot (⌘O)")
                // Saving is the point of this workspace, so it sits up front like Record does in Live.
                Button(action: copyPNG) {
                    Label("Copy Framed Image", systemImage: "doc.on.doc")
                }
                .disabled(!hasSource)
                .help("Copy the framed image (⇧⌘C)")
                Button(action: exportPNG) {
                    Label("Save PNG", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon)
                }
                .disabled(!hasSource)
                .help("Save the framed screenshot as a PNG (⌘E)")
            } else {
                Menu {
                    Button("Export Framed PNG…", action: exportPNG)
                    Button("Copy Framed Image", action: copyPNG)
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                } primaryAction: {
                    exportPNG()
                }
                .disabled(!hasSource)
                .help("Export a framed PNG (⌘E). Use the arrow to copy it instead (⇧⌘C).")
                recordButton
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { withAnimation { showInspector.toggle() } } label: {
                Label(showInspector ? "Hide Inspector" : "Show Inspector", systemImage: "sidebar.trailing")
            }
            .help(showInspector ? "Hide inspector (⌥⌘S)" : "Show inspector (⌥⌘S)")
        }
    }

    @ViewBuilder private var recordButton: some View {
        if capture.isRecording {
            Button(action: toggleRecording) {
                Label("Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon)
            }
            .tint(.red)
            .glassButton(prominent: true)
            .disabled(!canToggleRecording)
            .help("Stop recording (⇧⌘R)")
        } else {
            Button(action: toggleRecording) {
                Label {
                    Text("Record")
                } icon: {
                    Image(systemName: "record.circle").foregroundStyle(.red)
                }
                .labelStyle(.titleAndIcon)
            }
            .disabled(!canToggleRecording)
            .help("Record the framed device with its background and sound (⇧⌘R)")
        }
    }

    // MARK: Canvas

    private var canvasArea: some View {
        GeometryReader { container in
            ZStack {
                canvasBackground
                if hasSource, let layers = layerCache.layers(for: renderSettings, landscape: isLandscape) {
                    deviceStage(layers, available: container.size)
                } else {
                    emptyWorkspace
                }
            }
            // An exact size: a device larger than the canvas must overflow evenly and be clipped,
            // not grow the canvas, or the view drifts from what View recordings compute.
            .frame(width: container.size.width, height: container.size.height)
            .clipped()
            .overlay {
                if isDropTarget || (recordingView && navigator.frameAspect == nil) {
                    Rectangle()
                        .strokeBorder(isDropTarget ? Color.accentColor : Color.red, lineWidth: 3)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) { toast }
            .overlay(alignment: .top) { arrivalStack }
            .overlay(alignment: .topTrailing) {
                if capture.isRecording, let started = capture.recordingStarted { recordingPill(since: started) }
            }
            .overlay(alignment: .bottomTrailing) {
                if hasSource, let layers = layerCache.layers(for: renderSettings, landscape: isLandscape) {
                    navigatorPanel(layers)
                }
            }
            .animation(.snappy(duration: 0.25), value: notification)
            .animation(.snappy(duration: 0.25), value: capture.exportProgress == nil)
            .onChange(of: container.frame(in: .global), initial: true) { _, frame in navigator.canvasFrame = frame }
            .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTarget) { providers in
                guard let provider = providers.first else { return false }
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        url = item as? URL
                    }
                    if let url { DispatchQueue.main.async { loadImage(url) } }
                }
                return true
            }
        }
    }

    /// Short-lived messages and export progress, floating under the toolbar.
    @ViewBuilder private var toast: some View {
        Group {
            if let progress = capture.exportProgress {
                HStack(spacing: 10) {
                    ProgressView(value: progress).controlSize(.small).frame(width: 110)
                    Text("Saving video…")
                }
            } else if !notification.isEmpty {
                Text(notification)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassSurface(Capsule())
        .padding(.top, 14)
        .padding(.horizontal, 120)
        .opacity(capture.exportProgress == nil && notification.isEmpty ? 0 : 1)
        .offset(y: capture.exportProgress == nil && notification.isEmpty ? -8 : 0)
        .allowsHitTesting(false)
    }

    /// Devices plugged in while another source is in use, newest last.
    private var arrivalStack: some View {
        VStack(spacing: 8) {
            ForEach(capture.arrivals, id: \.id) { entry in
                DeviceArrivalToast(entry: entry, canOpen: !capture.isRecording,
                                   open: { capture.openArrival(entry.id) },
                                   dismiss: { capture.dismissArrival(entry.id) })
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, notification.isEmpty && capture.exportProgress == nil ? 14 : 58)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: capture.arrivals)
    }

    private func recordingPill(since start: Date) -> some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            let seconds = max(0, Int(context.date.timeIntervalSince(start)))
            HStack(spacing: 7) {
                Circle().fill(Color.red).frame(width: 8, height: 8)
                Text(String(format: "%02d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .glassSurface(Capsule())
            .padding(14)
            .accessibilityLabel("Recording, \(seconds) seconds")
        }
    }

    @ViewBuilder private var canvasBackground: some View {
        switch backdrop {
        case .aurora, .sunset, .ocean, .blossom:
            if let wash = Wallpaper.preview(of: backdrop) {
                Image(decorative: wash, scale: 1).resizable()
            }
        case .color:
            Color(nsColor: backgroundColor.nsColor)
        case .image:
            if let backgroundImage {
                Image(decorative: backgroundImage.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else {
                LinearGradient(colors: [Color(nsColor: backdrop.colors.0), Color(nsColor: backdrop.colors.1)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        case .transparent:
            Color(red: 0.18, green: 0.19, blue: 0.2)
                .overlay {
                    Canvas { ctx, size in
                        let step: Double = 24
                        for row in 0...Int(size.height / step) {
                            for col in 0...Int(size.width / step) where (row + col).isMultiple(of: 2) {
                                ctx.fill(Path(CGRect(x: Double(col) * step, y: Double(row) * step,
                                                     width: step, height: step)),
                                         with: .color(.white.opacity(0.055)))
                            }
                        }
                    }
                }
        default:
            LinearGradient(colors: [Color(nsColor: backdrop.colors.0), Color(nsColor: backdrop.colors.1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    /// One view structure for every sizing mode and zoom level, so changes resize the live
    /// preview instead of rebuilding it. Zoom and pan sit on top of the sizing mode.
    private func deviceStage(_ layers: DeviceLayers, available size: CGSize) -> some View {
        let canvas = layers.layout.canvasSize
        // With an output shape, fit the whole shape so its guide stays in view.
        let output = outputFrame(layers)
        let bounds = output ?? canvas
        let fit = max(0.01, min((size.width - 60) / bounds.width, (size.height - 60) / bounds.height))
        let metrics = DisplayMetrics.current()
        let fixed = sizing.pointsPerUnit(layout: layers.layout, profile: profile,
                                         backingScale: metrics.backingScale,
                                         displayPointsPerMM: metrics.pointsPerMM).map { CGFloat($0) }
        let base = fixed ?? fit
        // The screen-off banner floats just above the phone, kept inside the canvas when the
        // phone reaches past its top.
        let deviceTop = size.height / 2 + navigator.pan.height - canvas.height * base * navigator.zoom / 2
        let bannerBottom = max(deviceTop - 10, 48)
        return DeviceCanvas(layers: layers, scale: base * navigator.zoom) { screenContent }
            .accessibilityLabel("Framed \(showsImage ? "screenshot" : "device capture") preview")
            .offset(navigator.pan)
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .top) {
                ZStack {
                    if screenAsleep {
                        screenOffBanner
                            .offset(x: navigator.pan.width)
                            .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 6)))
                    }
                }
                .frame(height: bannerBottom, alignment: .bottom)
                .animation(.snappy(duration: 0.25), value: screenAsleep)
            }
            .overlay {
                if captureArea == .view {
                    if navigator.frameAspect != nil {
                        OutputGuide(size: navigator.frameSize, offset: .zero, recording: recordingView)
                    }
                } else if let output {
                    OutputGuide(size: CGSize(width: output.width * base * navigator.zoom,
                                             height: output.height * base * navigator.zoom),
                                offset: navigator.pan)
                }
            }
            .contentShape(Rectangle())
            .onHover { inside in inside ? NSCursor.openHand.push() : NSCursor.pop() }
            .onTapGesture(count: 2) { withAnimation(.easeOut(duration: 0.2)) { navigator.reset() } }
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if dragOrigin == nil { NSCursor.closedHand.push() }
                    let origin = dragOrigin ?? navigator.pan
                    dragOrigin = origin
                    navigator.pan(to: CGSize(width: origin.width + value.translation.width,
                                             height: origin.height + value.translation.height))
                }
                .onEnded { _ in
                    dragOrigin = nil
                    NSCursor.pop()
                })
            .onChange(of: CGSize(width: canvas.width * base, height: canvas.height * base), initial: true) { _, size in
                navigator.contentSize = size
            }
            .onChange(of: ViewTransform(canvasSize: navigator.frameSize, pointsPerUnit: base * navigator.zoom,
                                        pan: navigator.pan),
                      initial: true) { _, transform in
                capture.viewTransform = transform
            }
    }

    /// The chosen output shape in device layout units, matching how exports fit the device
    /// inside it, or nil when the output wraps the device.
    private func outputFrame(_ layers: DeviceLayers) -> CGSize? {
        let device = layers.layout.canvasSize
        guard let pixels = outputSize.pixelSize(deviceIsLandscape: device.width > device.height) else { return nil }
        let fit = min((pixels.width - 2 * padding) / device.width, (pixels.height - 2 * padding) / device.height)
        guard fit > 0 else { return nil }
        return CGSize(width: pixels.width / fit, height: pixels.height / fit)
    }

    /// Sizing, zoom and the map float over the canvas on glass, legible on any background.
    private func navigatorPanel(_ layers: DeviceLayers) -> some View {
        GlassGroup(spacing: 8) {
            VStack(alignment: .trailing, spacing: 8) {
                if showMinimap {
                    VStack(spacing: 6) {
                        Minimap(navigator: navigator, layers: layers, recording: recordingView,
                                framing: captureArea == .view)
                        if captureArea == .view { frameControls(layers) }
                    }
                    .padding(6)
                    .glassSurface(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onboardingMeasuredAnchor(.minimap)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing)))
                }
                HStack(spacing: 4) {
                    Menu {
                        Picker("Sizing", selection: $sizing) {
                            ForEach(SizingMode.allCases) { item in Text(item.rawValue).tag(item) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } label: {
                        Text(sizing.rawValue).font(.system(size: 12, weight: .medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help(sizing == .fit ? "Fit: fills the window"
                          : sizing == .actualPixels ? "Pixels: one device pixel per Mac pixel"
                          : "True size: the real device's physical size on this display")
                    Divider().frame(height: 14).padding(.horizontal, 4)
                    Button { navigator.zoomOut() } label: { Image(systemName: "minus").frame(width: 20, height: 20) }
                        .keyboardShortcut("-", modifiers: .command)
                        .help("Zoom out (⌘−)")
                    Button { navigator.reset() } label: {
                        Text("\(Int((navigator.zoom * 100).rounded()))%")
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .frame(minWidth: 40)
                    }
                    .keyboardShortcut("0", modifiers: .command)
                    .help("Reset zoom and position (⌘0)")
                    Button { navigator.zoomIn() } label: { Image(systemName: "plus").frame(width: 20, height: 20) }
                        .keyboardShortcut("=", modifiers: .command)
                        .help("Zoom in (⌘+). Pinch or ⌘-scroll to zoom at the pointer. Drag, middle-drag or scroll to move; double-click to reset.")
                    Divider().frame(height: 14).padding(.horizontal, 4)
                    Button { withAnimation(.snappy(duration: 0.2)) { showMinimap.toggle() } } label: {
                        Image(systemName: showMinimap ? "map.fill" : "map").frame(width: 20, height: 20)
                    }
                    .help(showMinimap ? "Hide map" : "Show map")
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassSurface(Capsule())
            }
        }
        .padding(14)
    }

    /// Shapes for the View capture frame, and the size of the picture it makes.
    private func frameControls(_ layers: DeviceLayers) -> some View {
        let pointsPerUnit = navigator.contentSize.width / max(1, layers.layout.canvasSize.width) * navigator.zoom
        let pixels = ViewShot.size(canvasPoints: navigator.frameSize, pointsPerUnit: Double(pointsPerUnit))
        return VStack(spacing: 4) {
            HStack(spacing: 2) {
                ForEach(FrameShape.allCases) { item in
                    let selected = navigator.frameShape == item
                    Button { navigator.setFrameShape(item) } label: {
                        Text(item.rawValue)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity, minHeight: 20)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(selected ? Color.accentColor : Color.clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .disabled(capture.isRecording)
            .help("Lock your shot to a shape, or choose Free to drag any shape on the map.")
            Text("PNG \(Int(pixels.width)) × \(Int(pixels.height))")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(width: Minimap.framingSize.width)
    }

    @ViewBuilder private var screenContent: some View {
        if showsImage, let importedImage {
            Image(decorative: importedImage, scale: 1)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
        } else {
            // While the device sleeps its screen shows black, like the real one, rather than
            // the dim last picture it sent.
            LivePreview(previewLayer: capture.previewLayer)
                .overlay {
                    if screenAsleep { Color.black.transition(.opacity) }
                }
                .animation(.easeOut(duration: 0.2), value: screenAsleep)
        }
    }

    private var screenAsleep: Bool {
        !showsImage && capture.isReceivingFrames && (capture.isScreenOff || capture.isSuspended)
    }

    private var screenOffBanner: some View {
        Label("Your screen is off. Wake your device to keep mirroring.", systemImage: "moon.zzz.fill")
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .glassSurface(Capsule())
            .fixedSize()
            .allowsHitTesting(false)
    }

    private var emptyWorkspace: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 23, style: .continuous)
                    .fill(.black.opacity(0.17))
                    .frame(width: 101, height: 173)
                    .overlay {
                        RoundedRectangle(cornerRadius: 23, style: .continuous)
                            .strokeBorder(foundDevice ? Color.green.opacity(0.85) : canvasForeground.opacity(0.3),
                                          lineWidth: 2)
                    }
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(canvasForeground.opacity(0.2), lineWidth: 1)
                    .frame(width: 81, height: 145)
                Image(systemName: showsImage ? "photo" : foundDevice ? "checkmark" : "cable.connector")
                    .font(.system(size: 26, weight: .ultraLight))
                    .foregroundStyle(foundDevice ? Color.green : canvasForeground.opacity(0.75))
                    .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
                    .symbolEffect(.pulse, isActive: !showsImage && search == .searching && !reduceMotion)
            }
            .padding(.bottom, 28)
            Text(showsImage ? "Give a screenshot some space."
                 : "Your \(capture.kind == .iPhone ? "phone" : capture.kind.title), front and center.")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(canvasForeground)
            Text(showsImage
                 ? "Drop an image here, paste one, or choose one from your Mac."
                 : capture.message)
                .font(.system(size: 13))
                .foregroundStyle(canvasForeground.opacity(0.67))
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 340)
                .padding(.top, 10)
                .padding(.bottom, 24)
            Button {
                if showsImage { importPurpose = .screenshot }
                else { lookForDevices() }
            } label: {
                Group {
                    if showsImage { Label("Choose image", systemImage: "plus") } else { searchLabel }
                }
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: 300)
                .padding(.horizontal, 6).padding(.vertical, 3)
            }
            .glassButton()
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var foundDevice: Bool {
        if !showsImage, case .found = search { return true }
        return false
    }

    @ViewBuilder private var searchLabel: some View {
        switch search {
        case .idle:
            Label("Look for devices", systemImage: "arrow.clockwise")
        case .searching:
            Label {
                Text("Looking…")
            } icon: {
                ProgressView().controlSize(.small)
            }
        case .found(let name):
            Label("\(name) connected", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .notFound:
            Label("No devices found", systemImage: "iphone.slash")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Inspector

    private var inspector: some View {
        Form {
            if mode == .live && inspectorPage == .record {
                videoSection
                soundSection
            } else {
                deviceSection
                frameSection
                backgroundSection
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .top, spacing: 0) {
            if mode == .live {
                Picker("Inspector page", selection: $inspectorPage) {
                    ForEach(InspectorPage.allCases, id: \.self) { page in Text(page.rawValue).tag(page) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .modifier(InspectorPageBar())
            }
        }
        .modifier(HardTopScrollEdge())
    }

    @ViewBuilder private var deviceSection: some View {
        Section {
            if mode == .still {
                Picker("Source", selection: $screenshotSource) {
                    ForEach(ScreenshotSource.allCases) { item in Text(item.rawValue).tag(item) }
                }
                .pickerStyle(.segmented)
                .help("Use an image from your Mac, or take a picture of a connected phone.")
            }
            if showsImage {
                LabeledContent {
                    HStack(spacing: 6) {
                        Button("Paste") { pasteScreenshot() }
                            .help("Use the image on the clipboard (⌘V)")
                        Button(importedImage == nil ? "Choose…" : "Replace…") { importPurpose = .screenshot }
                    }
                    .controlSize(.small)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Image")
                        Text(importedName ?? "None")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                if usesModel {
                    // Choosing the kind the picture already has goes back to following the picture.
                    DeviceKindSwitch(selection: modelKind) { kind in
                        deviceSettings.kind = kind == DeviceKind(pictureProfile.family) ? nil : kind
                    }
                    .help("Frame the picture as an iPhone or an iPad.")
                }
            } else {
                DeviceKindSwitch(selection: capture.kind, counts: capture.counts) { capture.select(kind: $0) }
                    .disabled(capture.isRecording)
                    .help("Record an iPhone or an iPad.")
                    .onboardingTip(.deviceKind)
                let kindScreens = capture.screens(of: capture.kind)
                let cameras = capture.devices.filter { !$0.hasMediaType(.muxed) }
                let offersMirroring = capture.kind == .iPhone && MirroringWindow.isInstalled
                if kindScreens.isEmpty && cameras.isEmpty && !offersMirroring {
                    LabeledContent("Device") {
                        HStack(spacing: 8) {
                            Text("No \(capture.kind.title) connected")
                                .foregroundStyle(.secondary)
                            Button("Refresh") { lookForDevices() }
                                .controlSize(.small)
                        }
                    }
                } else {
                    HStack(spacing: 6) {
                        Picker("Device", selection: Binding(
                            get: { capture.selectedID ?? "" },
                            set: { capture.connect(to: $0) }
                        )) {
                            if capture.selectedID == nil { Text("None").tag("") }
                            ForEach(kindScreens, id: \.uniqueID) { device in
                                Text(device.localizedName).tag(device.uniqueID)
                            }
                            if offersMirroring {
                                if !kindScreens.isEmpty { Divider() }
                                Label("iPhone Mirroring (wireless)", systemImage: "wifi")
                                    .tag(CaptureCoordinator.mirroringID)
                            }
                            if !cameras.isEmpty && (!kindScreens.isEmpty || offersMirroring) { Divider() }
                            ForEach(cameras, id: \.uniqueID) { device in
                                Label(device.localizedName, systemImage: "video").tag(device.uniqueID)
                            }
                        }
                        Button { lookForDevices() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .help("Look for devices")
                            .accessibilityLabel("Look for devices")
                    }
                    .disabled(capture.isRecording)
                }
                Toggle("Include cameras", isOn: $capture.showsCameras)
                    .disabled(capture.isRecording)
                    .help("List Continuity Camera, webcams and capture cards as devices. FrameCast only turns one on when you pick it.")
                if FeatureFlags.agentControl {
                    Toggle("Let coding agents use iPhone", isOn: $agentAccess)
                        .onChange(of: agentAccess) { _, allowed in
                            if allowed {
                                PhoneAgent.requestPermissions()
                                accessibilityAllowed = AXIsProcessTrusted()
                            }
                        }
                        .help("Lets Claude Code or Codex drive iPhone Mirroring and record it through FrameCast's MCP server. Press Esc to stop a take.")
                    if agentAccess {
                        if !accessibilityAllowed {
                            LabeledContent {
                                Button("Open Settings") { PhoneAgent.openAccessibilitySettings() }
                                    .controlSize(.small)
                            } label: {
                                Label("Accessibility is off", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                            .help("Agents move the cursor to control iPhone Mirroring, and macOS only allows that with Accessibility.")
                            // macOS doesn't announce a grant, and the user is in System Settings when it
                            // happens, so this keeps looking while FrameCast is in the background.
                            .task {
                                while !Task.isCancelled {
                                    if AXIsProcessTrusted() {
                                        accessibilityAllowed = true
                                        return
                                    }
                                    try? await Task.sleep(for: .seconds(1))
                                }
                            }
                        }
                        HStack(spacing: 6) {
                            Button("Copy Claude Code setup") { copyToPasteboard(PhoneAgent.claudeSetupCommand) }
                            Button("Copy Codex setup") { copyToPasteboard(PhoneAgent.codexSetupCommand) }
                        }
                        .controlSize(.small)
                    }
                }
            }
            if usesModel {
                HStack(spacing: 6) {
                    Picker("Model", selection: Binding(
                        get: { chosenModel?.id ?? "auto" },
                        set: { deviceSettings.modelID = $0 == "auto" ? nil : $0 }
                    )) {
                        Text("Automatic · \(detectedProfile.name)").tag("auto")
                        Divider()
                        let added = catalogStore.addedModels.filter { DeviceKind($0.family) == modelKind }
                        if !added.isEmpty {
                            Section("Custom") {
                                ForEach(added) { item in Text(item.name).tag(item.id) }
                            }
                        }
                        Section(added.isEmpty ? "" : "Built-in") {
                            ForEach(catalogStore.catalog.models(of: modelKind).filter { catalogStore.isBuiltIn($0.id) }) { item in
                                Text(catalogStore.isUserModel(item.id) ? "\(item.name) · edited" : item.name).tag(item.id)
                            }
                        }
                    }
                    modelMenu
                }
                .sheet(item: $modelEditor) { request in
                    ModelEditor(request: request, finish: finish) { saved in deviceSettings.modelID = saved.id }
                }
                .confirmationDialog(modelToRemove.map { removeTitle(for: $0) } ?? "", isPresented: Binding(
                    get: { modelToRemove != nil }, set: { if !$0 { modelToRemove = nil } }
                ), presenting: modelToRemove) { model in
                    Button(catalogStore.isBuiltIn(model.id) ? "Revert" : "Delete", role: .destructive) { removeModel(model) }
                } message: { model in
                    Text(catalogStore.isBuiltIn(model.id)
                         ? "Your changes to this model are discarded."
                         : "The model is removed from your catalog. This can't be undone.")
                }
            }
        } header: {
            Text(mode == .live ? "Device" : "Screenshot")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if isCustomModel {
                    HStack(spacing: 6) {
                        Text("Custom")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.2), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                        Text(catalogStore.baseModel(for: profile).map { "Made from \($0.name)." } ?? "Made by you.")
                            .foregroundStyle(.secondary)
                    }
                }
                if usesModel {
                    Text(showsImage
                         ? "The device is detected from the picture's size. If the frame looks off, pick iPhone or iPad and then your model."
                         : "The model is detected from the screen size. If the frame looks off, pick yours; it's remembered for this device.")
                        .foregroundStyle(.secondary)
                }
                if let error = catalogStore.loadError {
                    Text("Your device catalog file could not be read, so only the built-in models are shown. \(error)")
                        .foregroundStyle(.red)
                }
            }
        }
    }

    /// Adding, editing and removing models, and the catalog file they are kept in.
    private var modelMenu: some View {
        Menu {
            Button("New Custom Model Based on \(profile.name)…") { modelEditor = .copy(of: profile) }
            // Built-in models match real devices, so only custom ones can be changed.
            if isCustomModel {
                Button("Edit \(profile.name)…") { modelEditor = ModelEditorRequest(model: profile, isNew: false) }
            }
            if catalogStore.isUserModel(profile.id) {
                Button(removeTitle(for: profile) + "…") { modelToRemove = profile }
            }
            Divider()
            Button("Manage Devices in Settings…") {
                settingsTab = .devices
                openSettings()
            }
            Button("Show Catalog File in Finder") { catalogStore.revealFile() }
            Button("Reload Catalog File") {
                catalogStore.reload()
                notification = catalogStore.loadError == nil ? "Device catalog reloaded" : "Device catalog file has a problem"
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Add a model, adjust this one's measurements, or open the catalog file")
        .accessibilityLabel("Model options")
        .onboardingTip(.customModel)
    }

    /// An imported picture without a frame needs no model: it keeps its own shape.
    private var usesModel: Bool { !showsImage || style == .device }

    private var isCustomModel: Bool { catalogStore.isUserModel(profile.id) && !catalogStore.isBuiltIn(profile.id) }

    private func removeTitle(for model: DeviceProfile) -> String {
        catalogStore.isBuiltIn(model.id) ? "Revert \(model.name) to Built-in" : "Delete \(model.name)"
    }

    private func removeModel(_ model: DeviceProfile) {
        do {
            try catalogStore.removeModel(id: model.id)
            if !catalogStore.isBuiltIn(model.id) && deviceSettings.modelID == model.id { deviceSettings.modelID = nil }
        } catch {
            notification = "Could not change the catalog: \(error.localizedDescription)"
        }
    }

    /// The model's own colours and the user's, plus the current one if it is from elsewhere.
    private var offeredFinishes: [DeviceFinish] {
        let offered = catalogStore.finishes(for: profile)
        return offered.contains { $0.id == finish.id } ? offered : [finish] + offered
    }

    @ViewBuilder private var frameSection: some View {
        Section {
            Picker("Style", selection: $style) {
                ForEach(FrameStyle.allCases) { item in Text(item.title).tag(item) }
            }
            .pickerStyle(.segmented)
            .help("Frame: the device around your picture. Rounded: no device, just soft corners and a shadow. Plain: the picture alone.")
            if style != .clean {
                Picker("Shadow", selection: $shadow) {
                    ForEach(ShadowStrength.allCases) { item in Text(item.rawValue).tag(item) }
                }
                .pickerStyle(.segmented)
            }
            if style == .device {
                if customFrame == nil {
                    LabeledContent("Finish") {
                        FlowLayout(spacing: 4) {
                            ForEach(offeredFinishes) { item in finishSwatch(item) }
                            Button { addingFinish = true } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                                    .padding(3)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.3),
                                                                   style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Add a colour")
                            .accessibilityLabel("Add a colour")
                            .onboardingTip(.finishColours)
                        }
                    }
                    .sheet(isPresented: $addingFinish) {
                        FinishEditor(startingWith: finish) { added in deviceSettings.finish = added.id }
                    }
                    if profile.cutout != nil {
                        Toggle(isIsland ? "Dynamic Island" : "Notch", isOn: $showCutout)
                            .toggleStyle(.switch)
                    }
                }
                LabeledContent {
                    HStack(spacing: 6) {
                        if customFrame != nil {
                            Button {
                                FrameLibrary.removeFrame(forModel: profile.id)
                                frameRevision += 1
                            } label: { Image(systemName: "xmark") }
                            .help("Go back to the drawn frame")
                        }
                        Button(customFrame == nil ? "Load…" : "Replace…") { importPurpose = .frame }
                            .help("Use a PNG frame with a transparent screen, such as Apple's product bezels. It is used for every \(profile.family.rawValue) of this model.")
                    }
                    .controlSize(.small)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Artwork")
                        Text(customFrame?.name ?? "Drawn by FrameCast")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
        } header: {
            Text("Frame")
        } footer: {
            if style == .device {
                Link(destination: URL(string: "https://developer.apple.com/design/resources/#product-bezels")!) {
                    Label("Get Apple's product bezels for an exact match", systemImage: "arrow.up.right.square")
                }
            }
        }
    }

    private var isIsland: Bool { profile.cutout?.shape == .island }

    private func finishSwatch(_ item: DeviceFinish) -> some View {
        let selected = finish.id == item.id
        let added = catalogStore.addedFinishes.contains { $0.id == item.id }
        return Button { deviceSettings.finish = item.id } label: {
            Circle()
                .fill(Color(nsColor: item.nsColor).gradient)
                .frame(width: 16, height: 16)
                .padding(3)
                .overlay(Circle().strokeBorder(selected ? Color.primary : Color.primary.opacity(0.15),
                                               lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .help(item.name)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if added {
                Button("Delete \(item.name)") {
                    do {
                        try catalogStore.removeFinish(id: item.id)
                        if selected { deviceSettings.finish = nil }
                    } catch {
                        notification = "Could not change the catalog: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    @ViewBuilder private var backgroundSection: some View {
        Section {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 10) {
                ForEach(Backdrop.allCases) { item in
                    Button {
                        // With no picture yet, the Image tile asks for one first.
                        if item == .image && backgroundImage == nil { importPurpose = .background }
                        else { backdrop = item }
                    } label: {
                        VStack(spacing: 5) {
                            backdropSwatch(item)
                                .frame(height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(backdrop == item ? Color.primary : Color.primary.opacity(0.12),
                                                      lineWidth: backdrop == item ? 2 : 1)
                                }
                            Text(item == .image && backgroundImage == nil ? "Add…" : item.rawValue)
                                .font(.caption)
                                .foregroundStyle(backdrop == item ? .primary : .secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(item == .image ? "Use your own picture. Any size works: it fills the canvas and the edges are cropped." : item.rawValue)
                    .accessibilityLabel(item == .image ? "Custom image" : item.rawValue)
                    .accessibilityAddTraits(backdrop == item ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)
            if backdrop == .image, let backgroundImage {
                LabeledContent {
                    HStack(spacing: 6) {
                        Button {
                            BackgroundLibrary.remove()
                            backgroundRevision += 1
                            backdrop = .ink
                        } label: { Image(systemName: "xmark") }
                        .help("Remove this picture")
                        Button("Replace…") { importPurpose = .background }
                    }
                    .controlSize(.small)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Picture")
                        Text(backgroundImage.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            if backdrop == .color {
                ColorPicker("Colour", selection: Binding(
                    get: { Color(nsColor: backgroundColor.nsColor) },
                    set: { backgroundColor = RGBColor(NSColor($0)) }
                ), supportsOpacity: false)
            }
        } header: {
            Text("Background")
        } footer: {
            if backdrop == .image {
                Text("Your picture fills the canvas; edges that don't fit are cropped.")
                    .foregroundStyle(.secondary)
            }
        }
        outputSection
    }

    @ViewBuilder private var outputSection: some View {
        Section {
            capturePicker
            Group {
                Picker("Size", selection: $outputSize) {
                    ForEach(OutputSize.allCases) { item in
                        Text(item == .device && showsImage ? "Fit to screenshot" : item.title).tag(item)
                    }
                }
                LabeledContent("Padding") {
                    HStack(spacing: 8) {
                        Slider(value: $padding, in: 0...300, step: 10).labelsHidden()
                        Text("\(Int(padding)) px")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
                .onboardingTip(.padding)
            }
            .disabled(captureArea == .view)
        } header: {
            Text("Output")
        } footer: {
            Text(captureArea == .view
                 ? "Exactly what's in your shot. Drag the corners of the frame on the map to resize it, or lock it to a shape below the map."
                 : outputSize == .device
                 ? "For exported images and Whole recordings: the picture with this much space around it."
                 : "For exported images and Whole recordings. The dashed outline on the canvas shows what's included; padding is the least space around the picture.")
                .foregroundStyle(.secondary)
        }
    }

    private var capturePicker: some View {
        Picker("Capture", selection: $captureArea) {
            ForEach(CaptureArea.allCases) { item in Text(item.title).tag(item) }
        }
        .pickerStyle(.segmented)
        .help(captureArea == .device
              ? "Whole: everything in the Output size, whatever the zoom."
              : "View: exactly the frame on the map. Its shape is locked during a recording, but you can still move it.")
    }

    @ViewBuilder private var videoSection: some View {
        Section {
            Picker("Format", selection: $recordingFormat) {
                ForEach(RecordingFormat.allCases) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
            capturePicker
            Picker("Size", selection: $videoSize) {
                ForEach(VideoSize.allCases) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Video")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(recordingFormat.summary)
                if recordingFormat == .webm && !WebMConverter.isAvailable {
                    Label("ffmpeg was not found. Install it with: brew install ffmpeg",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if let dimensions = videoDimensions { Text(dimensions) }
            }
            .foregroundStyle(.secondary)
        }
        .disabled(capture.isRecording)
    }

    @ViewBuilder private var soundSection: some View {
        Section {
            Toggle("Play on this Mac", isOn: $playAudio)
                .toggleStyle(.switch)
            LabeledContent("Volume") {
                HStack(spacing: 8) {
                    Image(systemName: "speaker.fill").font(.caption).foregroundStyle(.secondary)
                    Slider(value: $volume, in: 0...1).labelsHidden()
                    Image(systemName: "speaker.wave.3.fill").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!playAudio)
            Toggle("Include in recordings", isOn: $recordAudio)
                .toggleStyle(.switch)
                .disabled(capture.isRecording)
        } header: {
            Text("Sound")
        } footer: {
            deviceSoundNote
        }
    }

    /// A USB device's sound needs the microphone permission, which is asked when it's first
    /// wanted: here, or by the first recording that includes sound.
    @ViewBuilder private var deviceSoundNote: some View {
        if capture.deviceSoundUndecided && capture.selectedID != nil {
            HStack(alignment: .firstTextBaseline) {
                Text("FrameCast needs microphone access to hear your device.")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Button("Allow…") { capture.askForDeviceSound() }
                    .controlSize(.small)
                    .disabled(capture.isAskingForSound)
            }
        } else if capture.deviceSoundDenied && !capture.isMirroringSelected && capture.selectedID != nil {
            HStack(alignment: .firstTextBaseline) {
                Text("Microphone access is off, so your device's sound isn't captured.")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
    }

    /// Output resolution at each video size. Size changes resolution only, not what is framed.
    private var videoDimensions: String? {
        func dimensions(_ size: VideoSize) -> String? {
            let pixels: CGSize
            if captureArea == .view {
                guard navigator.canvasFrame.width > 0 else { return nil }
                pixels = FrameCompositor.viewCanvasSize(points: navigator.frameSize, scale: size.scale)
            } else {
                guard let layers = layerCache.layers(for: renderSettings, landscape: isLandscape) else { return nil }
                pixels = FrameCompositor.exportCanvasSize(for: layers, padding: padding, output: outputSize,
                                                          scale: outputSize.scale(for: size))
            }
            return "\(Int(pixels.width)) × \(Int(pixels.height))"
        }
        guard let full = dimensions(.full), let half = dimensions(.half) else { return nil }
        return "Full \(full) · Half \(half)"
    }

    @ViewBuilder private func backdropSwatch(_ item: Backdrop) -> some View {
        if item == .image {
            if let backgroundImage {
                Image(decorative: backgroundImage.image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color.primary.opacity(0.06)
                    Image(systemName: "photo.badge.plus").foregroundStyle(.secondary)
                }
            }
        } else if let wash = Wallpaper.preview(of: item) {
            Image(decorative: wash, scale: 1).resizable()
        } else if item == .color {
            Color(nsColor: backgroundColor.nsColor)
        } else if item == .transparent {
            ZStack {
                Color(white: 0.28)
                HStack(spacing: 0) {
                    ForEach(0..<10, id: \.self) { index in
                        Rectangle().fill(Color.white.opacity(index.isMultiple(of: 2) ? 0.11 : 0.01))
                    }
                }
            }
        } else {
            LinearGradient(colors: [Color(nsColor: item.colors.0), Color(nsColor: item.colors.1)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    // MARK: Actions

    private func toggleRecording() {
        notification = ""
        capture.toggleRecording()
    }

    private func loadImage(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            notification = "Unable to read this image. Choose PNG, JPEG, HEIC or TIFF."
            return
        }
        show(image, named: url.lastPathComponent)
    }

    /// Brings in an image from the clipboard: a copied screenshot, or an image file copied in Finder.
    private func pasteScreenshot() {
        guard !capture.isRecording else { return }
        let pasteboard = NSPasteboard.general
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        if let file = files?.first {
            loadImage(file)
            return
        }
        guard let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            notification = "There's no image on the clipboard."
            return
        }
        show(image, named: "Pasted image")
    }

    private func show(_ image: CGImage, named name: String) {
        // The iPhone or iPad choice carries over unless this picture is plainly the other kind.
        // The picture's settings may not be the loaded ones, so they are changed where they are kept.
        var settings = showsImage ? deviceSettings : DeviceSettings.load(for: DeviceSettings.pictureKey)
        let kept = catalogStore.catalog.kind(settings.kind, keptForPictureWidth: image.width, height: image.height)
        if kept != settings.kind {
            settings.kind = kept
            if showsImage { deviceSettings = settings } else { settings.save(for: DeviceSettings.pictureKey) }
        }
        importedImage = image
        importedName = name
        screenshotSource = .image
        mode = .still
        notification = "Imported \(name)"
    }

    private func loadBackground(_ url: URL) {
        BackgroundLibrary.importImage(from: url) { result in
            switch result {
            case .success:
                backgroundRevision += 1
                backdrop = .image
            case .failure:
                notification = "Unable to read this image. Choose PNG, JPEG, HEIC or TIFF."
            }
        }
    }

    private func loadFrame(_ url: URL) {
        let model = profile
        notification = "Reading frame…"
        FrameLibrary.importFrame(from: url, forModel: model.id) { result in
            switch result {
            case .success(let frame):
                frameRevision += 1
                notification = "Using \(frame.name) for \(model.name)"
            case .failure(let error):
                notification = error.localizedDescription
            }
        }
    }

    /// Image composition runs off the main thread so large exports do not freeze the studio.
    private func requestRenderedPNG(_ completion: @escaping (Data?) -> Void) {
        let settings = renderSettings
        let view = captureArea == .view ? capture.viewTransform : nil
        func render(_ image: CIImage) {
            DispatchQueue.global(qos: .userInitiated).async {
                let data = FrameCompositor.png(screen: image, settings: settings, view: view)
                DispatchQueue.main.async { completion(data) }
            }
        }
        if showsImage {
            if let importedImage { render(CIImage(cgImage: importedImage)) }
            else { completion(nil) }
        } else {
            capture.latestFrame { buffer in
                if let buffer { render(CIImage(cvPixelBuffer: buffer)) }
                else { completion(nil) }
            }
        }
    }

    private func exportPNG() {
        requestRenderedPNG { data in
            guard let data else { notification = "No video frame available to export."; return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "FrameCast-\(CaptureCoordinator.fileStamp()).png"
            panel.begin { result in
                guard result == .OK, let target = panel.url else { return }
                do {
                    try data.write(to: target, options: .atomic)
                    notification = "Saved \(target.lastPathComponent)"
                    Analytics.track(.screenshotExported(action: "save", fromImportedImage: showsImage))
                } catch { notification = "Export failed: \(error.localizedDescription)" }
            }
        }
    }

    private func copyPNG() {
        requestRenderedPNG { data in
            guard let data else { notification = "No video frame available to copy."; return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            if pasteboard.setData(data, forType: .png) {
                notification = "Framed image copied to clipboard."
                Analytics.track(.screenshotExported(action: "copy", fromImportedImage: showsImage))
            } else {
                notification = "Could not copy the image."
            }
        }
    }
}

/// Dims the canvas outside the chosen output shape and outlines it, so the framing of exports
/// and Device recordings is visible while you work.
private struct OutputGuide: View {
    /// The output shape on screen, in points, centred on the device.
    let size: CGSize
    let offset: CGSize
    var recording = false

    var body: some View {
        Canvas { context, canvas in
            let rect = CGRect(x: (canvas.width - size.width) / 2 + offset.width,
                              y: (canvas.height - size.height) / 2 + offset.height,
                              width: size.width, height: size.height)
            var outside = Path(CGRect(origin: .zero, size: canvas))
            outside.addRect(rect)
            context.fill(outside, with: .color(.black.opacity(0.35)), style: FillStyle(eoFill: true))
            context.stroke(Path(rect), with: .color(recording ? .red : .white.opacity(0.75)),
                           style: recording ? StrokeStyle(lineWidth: 2) : StrokeStyle(lineWidth: 1, dash: [6, 4]))
        }
        .allowsHitTesting(false)
    }
}

/// The device artwork with the screen content placed and clipped inside it.
private struct DeviceCanvas<Screen: View>: View {
    let layers: DeviceLayers
    let scale: CGFloat
    @ViewBuilder var screen: () -> Screen

    var body: some View {
        let layout = layers.layout
        let rect = layout.screen.rect
        ZStack(alignment: .topLeading) {
            Image(decorative: layers.underlay, scale: 1).resizable().interpolation(.high)
            screen()
                .frame(width: rect.width * scale, height: rect.height * scale)
                .clipped()
                .mask { Image(decorative: layers.mask, scale: 1).resizable() }
                .padding(.leading, rect.minX * scale)
                .padding(.top, rect.minY * scale)
            if let overlay = layers.overlay {
                Image(decorative: overlay, scale: 1).resizable().interpolation(.high)
            }
        }
        .frame(width: layout.canvasSize.width * scale, height: layout.canvasSize.height * scale)
    }
}

/// Keeps the Style / Record switcher readable over the settings that scroll under it. macOS 26 cuts
/// the list off with a hard scroll edge behind it; earlier versions get a bar material and a divider.
private struct InspectorPageBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content
        } else {
            content
                .background(.bar)
                .overlay(alignment: .bottom) { Divider() }
        }
    }
}

private struct HardTopScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            content
        }
    }
}
