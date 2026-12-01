import AppKit
import AVFoundation
import CoreImage
import CoreMediaIO
import Foundation
import UniformTypeIdentifiers

/// USB iPhone/iPad capture through the same macOS capture APIs used by QuickTime.
/// This class uses public APIs only: no private frameworks, network relay, account, licensing
/// checks or SDK dependencies. iPhone Mirroring control lives elsewhere (`MirroringInput`) and
/// relies on undocumented behaviour; keep it out of this class so this claim stays true.
final class CaptureCoordinator: NSObject, ObservableObject {
    @Published private(set) var devices: [AVCaptureDevice] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var isConnected = false
    @Published private(set) var isReceivingFrames = false
    @Published private(set) var isRecording = false
    @Published private(set) var recordingStarted: Date?
    /// The display is off or asleep: video stopped arriving, or the latest picture is entirely black.
    @Published private(set) var isScreenOff = false
    @Published private(set) var isSuspended = false
    /// Progress of a WebM conversion, 0...1, or nil when idle.
    @Published private(set) var exportProgress: Double?
    @Published private(set) var message = "Connect an unlocked iPhone or iPad with a data-capable USB cable."
    /// Pixel size of the latest frame. Width and height swap when the device rotates.
    @Published private(set) var sourceSize = CGSize(width: 1179, height: 2556)
    /// Whether the iPhone Mirroring picture is full size, judged from its pixels and window size.
    @Published private(set) var mirroringHealth: CaptureHealth = .live

    /// What to tell the user about the Mirroring picture, or nil while it is live.
    var mirroringAdvice: String? { Self.advice(for: mirroringHealth) }

    static func advice(for health: CaptureHealth) -> String? {
        switch health {
        case .live: return nil
        case .thumbnail:
            return "Stage Manager moved iPhone Mirroring to its strip. Turn Stage Manager off or click iPhone Mirroring."
        case .blank: return "iPhone Mirroring isn't drawing a picture. Click it to bring it back."
        }
    }

    static var stageManagerOn: Bool {
        UserDefaults(suiteName: "com.apple.WindowManager")?.bool(forKey: "GloballyEnabled") ?? false
    }
    /// The kind picked in the iPhone · iPad switch. It follows whatever source goes live.
    @Published private(set) var kind = DeviceKind(rawValue: UserDefaults.standard.string(forKey: "deviceKind") ?? "") ?? .iPhone {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: "deviceKind") }
    }
    /// Devices plugged in while another source was in use, waiting in the plug-in popup.
    @Published private(set) var arrivals: [ScreenEntry] = []
    /// The kind of each listed USB screen, by capture ID.
    @Published private(set) var screenKinds: [String: DeviceKind] = [:]
    private var arrivalPolicy = DeviceArrivals()
    /// Set once any source has been connected; until then FrameCast is still choosing at launch.
    private var hasConnectedOnce = false
    private let launchedAt = Date()
    private static let launchWait: TimeInterval = 5
    /// Kinds learned from each screen's first frame, since macOS gives no other link to the device.
    private var rememberedKinds: [String: DeviceKind] {
        get {
            (UserDefaults.standard.dictionary(forKey: "screenKinds") as? [String: String] ?? [:])
                .compactMapValues(DeviceKind.init(rawValue:))
        }
        set { UserDefaults.standard.set(newValue.mapValues(\.rawValue), forKey: "screenKinds") }
    }

    let session = AVCaptureSession()
    /// The live preview shows the same frames the app records and exports, enqueued from the
    /// video output. A separate AVCaptureVideoPreviewLayer could stay black after the session
    /// was reconfigured (for example switching sources at launch) while frames kept arriving.
    /// One layer lives for the app's lifetime; views borrow it rather than creating their own.
    let previewLayer: AVSampleBufferDisplayLayer = {
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspectFill
        return layer
    }()
    private let sessionQueue = DispatchQueue(label: "dev.framecast.capture.session")
    private let sampleQueue = DispatchQueue(label: "dev.framecast.capture.sample")
    /// Composes and encodes recorded frames, so a large or slow recording never holds up the
    /// preview and device audio, which arrive on `sampleQueue`.
    private let recordQueue = DispatchQueue(label: "dev.framecast.capture.record", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private let audioPreview = AVCaptureAudioPreviewOutput()
    private var suspendedObservation: NSKeyValueObservation?
    private var screenRoster = ScreenRoster()
    private var usbWatcher: USBPhoneWatcher?
    private let mirroring = MirroringStream()
    /// Kept in defaults, shared with the tour: macOS shows the Screen Recording prompt only once,
    /// so after that FrameCast opens System Settings instead.
    private var askedForScreenRecording: Bool {
        get { UserDefaults.standard.bool(forKey: OnboardingStore.askedScreenRecordingKey) }
        set { UserDefaults.standard.set(newValue, forKey: OnboardingStore.askedScreenRecordingKey) }
    }
    /// macOS is showing the microphone prompt for device sound; Record waits for the answer.
    @Published private(set) var isAskingForSound = false
    private var pendingRefresh: DispatchWorkItem?
    /// Set on the main thread once iOS screen capture is turned on, which happens off it at launch.
    private var screenCaptureReady = false

    // Written on the main thread, read on sampleQueue.
    private let lock = NSLock()
    private var sharedRenderSettings: RenderSettings?
    var renderSettings: RenderSettings? {
        get { lock.withLock { sharedRenderSettings } }
        set { lock.withLock { sharedRenderSettings = newValue } }
    }
    private var sharedViewTransform: ViewTransform?
    /// The canvas zoom and position, followed by View recordings and View pictures.
    var viewTransform: ViewTransform? {
        get { lock.withLock { sharedViewTransform } }
        set { lock.withLock { sharedViewTransform = newValue } }
    }
    var recordingOptions = RecordingOptions()
    /// The recording in progress, for the usage counts in Analytics.swift. Main thread only.
    private var analyticsRecording: Analytics.RecordingInfo?
    private var analyticsRecordingSeconds: TimeInterval = 0
    private var analyticsSource: Analytics.Source { isMirroringSelected ? .mirroring : .usb }

    // Written on the main thread, read on recordQueue. Guarded by `lock`.
    private var sharedCamera = ShotCamera()
    private var sharedTaps: [FrameCompositor.TapMark] = []
    /// Where a recording goes when the user is not there to answer a save panel.
    private var recordingDestination: URL?
    private var recordingFinished: ((Result<URL, Error>) -> Void)?

    /// A captured picture waiting to be recorded. View frames carry the canvas zoom and position.
    private struct PendingFrame {
        var buffer: CVPixelBuffer
        var time: CMTime
        var transform: ViewTransform?
    }
    // Guarded by `lock`: the newest frame waiting for recordQueue, and whether a drain is queued.
    private var pendingFrame: PendingFrame?
    private var drainScheduled = false

    // Accessed only from sampleQueue.
    private var latestPixelBuffer: CVPixelBuffer?
    private var latestAudioFormat: AudioStreamBasicDescription?
    /// What is being recorded, or nil when frames are not passed to the recorder.
    private var recordingArea: CaptureArea?
    private var viewTimer: DispatchSourceTimer?
    private var lastViewBuffer: CVPixelBuffer?
    private var lastViewTransform: ViewTransform?

    // Accessed only from recordQueue.
    private var recorder: MovieRecorder?
    private var recorderPadding: CGFloat = 0
    private var layerCache: [FrameCompositor.LayerKey: DeviceLayers] = [:]
    private var plate: CanvasPlate?
    private var plateLayers: DeviceLayers?
    private var plateKey: PlateKey?
    private var lastComposedTransform: ViewTransform?

    /// What a plate was drawn for; any change means drawing it again.
    private struct PlateKey: Equatable {
        var settings: RenderSettings
        var transform: ViewTransform?
        var output: CGSize
    }

    // Accessed only from sampleQueue.
    private var usesMirroring = false
    private var announcedFirstFrame = false
    private var seenSize = CGSize.zero
    private var screenCheckPending = false
    private var lastScreenOff = false
    private var latestIsBlack = false
    /// When the latest video frame arrived. An awake device streams continuously, even while
    /// its picture holds still, so a pause means the screen went off.
    private var lastFrameTime: CFTimeInterval = 0
    private var isStalled = false
    private var stallTimer: DispatchSourceTimer?
    private static let stallInterval: CFTimeInterval = 0.75
    /// When the preview renderer last started refusing frames, or nil while it takes them.
    private var previewBlockedSince: CFTimeInterval?
    private static let previewBlockedLimit: CFTimeInterval = 0.5

    override init() {
        super.init()
        // Turning on iOS screen capture loads Apple's iOSScreenCapture plug-in, which can take
        // seconds. On the main thread that froze the window at launch (Sentry FRAMECAST-4), so it
        // runs in the background and device scans wait for it.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            Self.allowIOSScreenCaptureDevices()
            DispatchQueue.main.async {
                guard let self else { return }
                self.screenCaptureReady = true
                self.refreshDevices()
            }
        }
        audioPreview.volume = 0
        NotificationCenter.default.addObserver(self, selector: #selector(devicesChanged),
                                               name: AVCaptureDevice.wasConnectedNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(devicesChanged),
                                               name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sessionFailed),
                                               name: AVCaptureSession.runtimeErrorNotification, object: session)
        usbWatcher = USBPhoneWatcher { [weak self] in self?.usbChanged() }
        configureMirroring()
        startStallTimer()
    }

    deinit {
        stallTimer?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    private static func allowIOSScreenCaptureDevices() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var enabled: UInt32 = 1
        let result = CMIOObjectSetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil,
            UInt32(MemoryLayout<UInt32>.size), &enabled
        )
        if result != noErr {
            NSLog("FrameCast: CoreMediaIO capture device enable failed: %d", result)
        }
    }

    @objc private func devicesChanged(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.refreshDevices() }
    }

    /// A runtime error stops the capture session for good. USB screens hit one now and then
    /// (a cable or CoreMediaIO hiccup); left alone the picture stopped and FrameCast reported
    /// the screen as off until the user pressed Refresh. Start it again instead.
    @objc private func sessionFailed(_ notification: Notification) {
        let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
        NSLog("FrameCast: capture session error: %@", error?.localizedDescription ?? "unknown")
        DispatchQueue.main.async { [weak self] in self?.recoverSession() }
    }

    /// When the latest automatic restarts happened, so a device that keeps failing is left alone.
    private var recoveries: [Date] = []
    private static let recoveryLimit = 3
    private static let recoveryWindow: TimeInterval = 30

    /// Restarts the stopped session, and rebuilds the connection if that is not enough.
    private func recoverSession() {
        guard let id = selectedID, !isMirroringSelected, devices.contains(where: { $0.uniqueID == id }) else { return }
        let now = Date()
        recoveries.removeAll { now.timeIntervalSince($0) > Self.recoveryWindow }
        guard recoveries.count < Self.recoveryLimit else {
            message = "Capture keeps stopping. Unplug the cable, plug it back in, then refresh."
            return
        }
        recoveries.append(now)
        sessionQueue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            // No inputs means the source was let go meanwhile; there is nothing to restart.
            if !self.session.isRunning, !self.session.inputs.isEmpty { self.session.startRunning() }
            let running = self.session.isRunning || self.session.inputs.isEmpty
            DispatchQueue.main.async {
                guard !running, self.selectedID == id else { return }
                if self.isRecording {
                    // Keep what was recorded, then reconnect once the recording is closed.
                    self.stopRecording()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.recoverSession() }
                } else {
                    self.connect(to: id)
                }
            }
        }
    }

    /// Waits for the stall timer, which has to notice that an unplugged phone stopped sending video.
    private func usbChanged() {
        pendingRefresh?.cancel()
        let refresh = DispatchWorkItem { [weak self] in self?.refreshDevices() }
        pendingRefresh = refresh
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: refresh)
    }

    /// USB screens of iPhones and iPads, the only sources FrameCast connects to on its own.
    var screens: [AVCaptureDevice] { devices.filter { $0.hasMediaType(.muxed) } }

    /// Also list cameras and other video inputs: Continuity Camera, webcams and capture cards.
    /// They are only used when picked, since connecting turns a camera on.
    @Published var showsCameras = UserDefaults.standard.bool(forKey: "showsCameras") {
        didSet {
            UserDefaults.standard.set(showsCameras, forKey: "showsCameras")
            refreshDevices()
        }
    }

    func refreshDevices() {
        // Until iOS screen capture is on, a scan would list no USB screens and report that none
        // is plugged in. init scans once it is on.
        guard screenCaptureReady else { return }
        // The iPhone screen appears as a muxed (video + audio) external device.
        // Continuity Camera also shows up as an external video device, often before the screen
        // does, so video-only devices are left out unless asked for and never picked automatically.
        let byName: (AVCaptureDevice, AVCaptureDevice) -> Bool = {
            $0.localizedName.localizedStandardCompare($1.localizedName) == .orderedAscending
        }
        var seen = Set<String>()
        let muxed = AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed,
                                                     position: .unspecified).devices
        let listed = (muxed + Self.legacyMuxedDevices())
            .filter { $0.deviceType != .continuityCamera && seen.insert($0.uniqueID).inserted }
        let usable = screenRoster.usableScreens(listed: listed.map(\.uniqueID), pluggedIn: USBPhoneWatcher.phoneCount,
                                                selected: selectedID, selectedIsLive: isSourceLive)
        let screens = listed.filter { usable.contains($0.uniqueID) }.sorted(by: byName)
        let cameras = !showsCameras ? [] : AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .continuityCamera], mediaType: .video, position: .unspecified
        ).devices
            .filter { seen.insert($0.uniqueID).inserted }
            .sorted(by: byName)
        let wasScreen = devices.first { $0.uniqueID == selectedID }?.hasMediaType(.muxed) ?? true
        screenKinds = DeviceKind.classify(names: Dictionary(uniqueKeysWithValues: screens.map { ($0.uniqueID, $0.localizedName) }),
                                          remembered: rememberedKinds, usbCounts: USBPhoneWatcher.connectedKinds)
        devices = screens + cameras
        if !isMirroringSelected, let selectedID, !devices.contains(where: { $0.uniqueID == selectedID }) {
            self.selectedID = nil
            isConnected = false
            isReceivingFrames = false
            isSuspended = false
            isScreenOff = false
            suspendedObservation = nil
            if isRecording { stopRecording() }
            message = wasScreen ? "Device disconnected. Reconnect your cable to resume." : Self.noDeviceMessage
            sessionQueue.async { [weak self] in
                guard let self else { return }
                // macOS keeps listing an unplugged phone for as long as the session holds its input.
                self.session.stopRunning()
                self.session.beginConfiguration()
                for input in self.session.inputs { self.session.removeInput(input) }
                self.session.commitConfiguration()
            }
        }
        let entries = screens.map { ScreenEntry(id: $0.uniqueID, name: $0.localizedName, kind: kind(of: $0)) }
        let decision = arrivalPolicy.update(screens: entries, liveID: selectedID, preferredKind: kind)
        arrivals = arrivalPolicy.pending
        guard selectedID == nil else { return }
        // Nothing is in use. At launch take the kind used last, waiting a few seconds for its
        // screen if that device is plugged in but not listed yet, then fall back to any screen.
        // Later a newly plugged-in device switches to its own kind; otherwise stay on the chosen kind.
        let launching = !hasConnectedOnce && Date().timeIntervalSince(launchedAt) < Self.launchWait
        if launching, DeviceArrivals.waitsForPreferred(kind, screens: entries, usbCounts: USBPhoneWatcher.connectedKinds) {
            message = "Looking for your \(kind.title)…"
            let remaining = Self.launchWait - Date().timeIntervalSince(launchedAt) + 0.2
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in self?.refreshDevices() }
            return
        }
        let choice: ScreenEntry?
        if case .connect(let entry) = decision {
            choice = entry
        } else if !hasConnectedOnce {
            choice = DeviceArrivals.launchChoice(screens: entries, rememberedKind: kind)
        } else {
            choice = entries.first { $0.kind == kind }
        }
        if let choice {
            kind = choice.kind
            connect(to: choice.id)
        } else if !message.contains("disconnected") {
            message = Self.noDeviceMessage
        }
    }

    /// iPhone or iPad, for USB screens; cameras belong to whichever kind is showing.
    func kind(of device: AVCaptureDevice) -> DeviceKind {
        device.hasMediaType(.muxed) ? screenKinds[device.uniqueID] ?? .iPhone : kind
    }

    func screens(of kind: DeviceKind) -> [AVCaptureDevice] {
        screens.filter { self.kind(of: $0) == kind }
    }

    /// Plugged-in screens of each kind, for the switch.
    var counts: [DeviceKind: Int] {
        screens.reduce(into: [:]) { counts, device in counts[kind(of: device), default: 0] += 1 }
    }

    /// The iPhone · iPad switch. Connects to a device of that kind when one is there;
    /// otherwise lets go of the current source, so a device plugged in next connects on its own.
    func select(kind newKind: DeviceKind) {
        guard !isRecording, newKind != kind || selectedID == nil else { return }
        kind = newKind
        if let first = screens(of: newKind).first {
            connect(to: first.uniqueID)
        } else if newKind == .iPhone, MirroringWindow.isInstalled, UserDefaults.standard.bool(forKey: "usedMirroringLast") {
            connect(to: Self.mirroringID)
        } else {
            releaseSource(message: "No \(newKind.title) connected.")
        }
    }

    /// Opens a device from the plug-in popup.
    func openArrival(_ id: String) {
        guard !isRecording, let entry = arrivals.first(where: { $0.id == id }) else { return }
        dismissArrival(id)
        kind = entry.kind
        connect(to: id)
    }

    func dismissArrival(_ id: String) {
        arrivalPolicy.dismiss(id)
        arrivals = arrivalPolicy.pending
    }

    /// Stops whatever is showing and selects nothing.
    private func releaseSource(message: String) {
        if isMirroringSelected { stopMirroring() }
        selectedID = nil
        isConnected = false
        isReceivingFrames = false
        isSuspended = false
        isScreenOff = false
        suspendedObservation = nil
        self.message = message
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.stopRunning()
            self.forgetFrames(mirroring: false)
            self.session.beginConfiguration()
            for input in self.session.inputs { self.session.removeInput(input) }
            for output in self.session.outputs { self.session.removeOutput(output) }
            self.session.commitConfiguration()
        }
    }

    /// Clears what the last source left on sampleQueue. Call it on sessionQueue right after
    /// `session.stopRunning()`: frames the old session already queued then run before it, so
    /// none of them can pass for the next source's first frame and switch the canvas back on.
    private func forgetFrames(mirroring: Bool) {
        sampleQueue.async { [weak self] in
            guard let self else { return }
            self.usesMirroring = mirroring
            self.announcedFirstFrame = false
            self.latestPixelBuffer = nil
            self.lastScreenOff = false
            self.latestIsBlack = false
            self.isStalled = false
            self.previewBlockedSince = nil
            self.seenSize = .zero
            self.previewLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }

    /// The first frame says what a screen is: remember it, and show its kind.
    private func learnKind(from size: CGSize) {
        guard let id = selectedID, !isMirroringSelected, screens.contains(where: { $0.uniqueID == id }) else { return }
        let learned = DeviceKind(DeviceProfile.resolve(width: Int(size.width), height: Int(size.height)).family)
        rememberedKinds[id] = learned
        screenKinds[id] = learned
        kind = learned
    }

    /// Scans again and restarts a source that has gone quiet, in case its cable was replugged.
    func lookForDevices() {
        let previous = selectedID
        refreshDevices()
        if let selectedID, selectedID == previous, !isSourceLive { connect(to: selectedID) }
    }

    private var isSourceLive: Bool { isReceivingFrames && !isScreenOff }

    private static let noDeviceMessage = "No USB device found. Unlock your phone, tap Trust, then refresh."

    /// Discovery sessions have not always listed iOS screens; keep the older lookup as a fallback.
    @available(macOS, deprecated: 10.15)
    private static func legacyMuxedDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.devices(for: .muxed)
    }

    func connect(to id: String) {
        if id == Self.mirroringID {
            if isRecording {
                message = "Stop recording before changing capture sources."
            } else {
                connectToMirroring()
            }
            return
        }
        guard let device = devices.first(where: { $0.uniqueID == id }) else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            message = "Allow camera/capture permission when macOS prompts."
            AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                DispatchQueue.main.async {
                    if allowed { self?.connect(to: id) }
                    else { self?.message = "Camera access denied. Enable FrameCast in Privacy & Security." }
                }
            }
            return
        case .denied, .restricted:
            message = "Capture access denied. Check System Settings → Privacy & Security → Camera."
            return
        default:
            break
        }
        // Device audio arrives through the microphone permission, which isn't asked here: video
        // works without it, and the first recording that wants sound asks (`askForDeviceSound`).
        guard !isRecording else {
            message = "Stop recording before changing capture sources."
            return
        }
        if isMirroringSelected { stopMirroring() }
        if let screenKind = screenKinds[id] { kind = screenKind }
        UserDefaults.standard.set(false, forKey: "usedMirroringLast")
        hasConnectedOnce = true
        selectedID = id
        isConnected = false
        isReceivingFrames = false
        isScreenOff = false
        message = "Connecting to \(device.localizedName)…"
        suspendedObservation = device.observe(\.isSuspended, options: [.initial, .new]) { [weak self] device, _ in
            let suspended = device.isSuspended
            DispatchQueue.main.async { self?.isSuspended = suspended }
        }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.stopRunning()
            self.forgetFrames(mirroring: false)
            self.session.beginConfiguration()
            self.session.sessionPreset = .high
            for input in self.session.inputs { self.session.removeInput(input) }
            for output in self.session.outputs { self.session.removeOutput(output) }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                guard self.session.canAddInput(input) else { throw CaptureError.inputUnavailable }
                self.session.addInput(input)
                Self.selectLargestFormat(of: device)

                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.setSampleBufferDelegate(self, queue: self.sampleQueue)
                guard self.session.canAddOutput(self.videoOutput) else { throw CaptureError.videoUnavailable }
                self.session.addOutput(self.videoOutput)
                if self.session.canAddOutput(self.audioOutput) {
                    self.audioOutput.setSampleBufferDelegate(self, queue: self.sampleQueue)
                    self.session.addOutput(self.audioOutput)
                }
                if self.session.canAddOutput(self.audioPreview) { self.session.addOutput(self.audioPreview) }
                self.session.commitConfiguration()
                self.session.startRunning()
                DispatchQueue.main.async {
                    self.isConnected = self.session.isRunning
                    self.message = self.session.isRunning
                        ? (self.isReceivingFrames ? "Mirroring live · \(device.localizedName)" : "Waiting for video from \(device.localizedName)…")
                        : "Unable to start capture. Check permissions and reconnect."
                }
            } catch {
                self.session.commitConfiguration()
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.isReceivingFrames = false
                    self.message = "Connection error: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Prefer the sharpest picture the device offers rather than a preset-scaled one.
    private static func selectLargestFormat(of device: AVCaptureDevice) {
        let best = device.formats.max { lhs, rhs in
            let a = CMVideoFormatDescriptionGetDimensions(lhs.formatDescription)
            let b = CMVideoFormatDescriptionGetDimensions(rhs.formatDescription)
            return Int(a.width) * Int(a.height) < Int(b.width) * Int(b.height)
        }
        guard let best, best != device.activeFormat else { return }
        do {
            try device.lockForConfiguration()
            device.activeFormat = best
            device.unlockForConfiguration()
        } catch {
            NSLog("FrameCast: keeping default capture format: %@", error.localizedDescription)
        }
    }

    // MARK: Device sound

    /// A USB device's sound needs the microphone permission, and it hasn't been asked yet.
    /// iPhone Mirroring's sound comes with Screen Recording, so it never needs this.
    var deviceSoundUndecided: Bool {
        !isMirroringSelected && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
    }

    /// The microphone permission is off, so a USB device's sound isn't captured.
    var deviceSoundDenied: Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .denied, .restricted: return true
        default: return false
        }
    }

    /// Asks macOS for the microphone permission, which brings in a USB device's sound. Once it's
    /// allowed the device is connected again, because a capture session built without the
    /// permission doesn't start passing sound on its own. `then` runs on the main thread when
    /// the device is live again (or right away if the answer was no).
    func askForDeviceSound(then: (() -> Void)? = nil) {
        guard deviceSoundUndecided, !isAskingForSound else { then?(); return }
        isAskingForSound = true
        message = "Allow microphone access when macOS asks, so recordings include your device's sound."
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] allowed in
            DispatchQueue.main.async {
                guard let self else { return }
                guard allowed, let id = self.selectedID, !self.isMirroringSelected else {
                    self.isAskingForSound = false
                    if !allowed { self.message = "Recording without device sound. Turn it on in System Settings → Privacy & Security → Microphone." }
                    then?()
                    return
                }
                self.connect(to: id)
                self.waitForSound(deadline: Date().addingTimeInterval(4), then: then)
            }
        }
    }

    /// After reconnecting for sound: waits for the picture, then briefly for the first sound, so
    /// the recording that asked starts with both. It goes ahead without sound at the deadline.
    private func waitForSound(deadline: Date, then: (() -> Void)?) {
        sampleQueue.async { [weak self] in
            let hasSound = self?.latestAudioFormat != nil
            DispatchQueue.main.async {
                guard let self else { return }
                let live = self.isReceivingFrames && !self.isScreenOff
                if (live && hasSound) || Date() >= deadline {
                    self.isAskingForSound = false
                    then?()
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        self.waitForSound(deadline: deadline, then: then)
                    }
                }
            }
        }
    }

    /// Plays the device's sound through the Mac while mirroring.
    func setAudioMonitoring(enabled: Bool, volume: Float) {
        sessionQueue.async { [weak self] in self?.audioPreview.volume = enabled ? max(0, min(1, volume)) : 0 }
    }

    /// The most recent frame, delivered on the main thread. Works on a still screen too.
    func latestFrame(_ completion: @escaping (CVPixelBuffer?) -> Void) {
        sampleQueue.async { [weak self] in
            let buffer = self?.latestPixelBuffer
            DispatchQueue.main.async { completion(buffer) }
        }
    }

    // MARK: Recording

    func toggleRecording() {
        if isRecording { stopRecording(); return }
        beginRecording(recordingOptions)
    }

    /// Records straight to `url` without a save panel, whole-device only. `finished` runs on the
    /// main thread once the file is in place.
    func record(format: RecordingFormat, to url: URL, finished: @escaping (Result<URL, Error>) -> Void) {
        guard !isRecording else { return finished(.failure(CaptureError.alreadyRecording)) }
        guard isReceivingFrames, renderSettings != nil else { return finished(.failure(CaptureError.noFrame)) }
        recordingDestination = url
        recordingFinished = finished
        var options = recordingOptions
        options.format = format
        options.area = .device
        beginRecording(options)
    }

    private func beginRecording(_ options: RecordingOptions) {
        guard isReceivingFrames, renderSettings != nil, !isAskingForSound else { return }
        // The first recording that wants sound asks for it, then starts once macOS has an answer.
        if options.includeAudio && options.format != .gif && deviceSoundUndecided {
            askForDeviceSound { [weak self] in self?.beginRecording(options) }
            return
        }
        let info = Analytics.RecordingInfo(format: options.format, area: options.area,
                                           source: analyticsSource, kind: kind)
        analyticsRecording = info
        if options.format == .webm && !WebMConverter.isAvailable {
            message = WebMConverter.ConversionError.missingFFmpeg.localizedDescription
            Analytics.track(.recordingFailed(info, stage: .start))
            finishDelivery(.failure(WebMConverter.ConversionError.missingFFmpeg))
            return
        }
        Analytics.track(.recordingStarted(info))
        isRecording = true
        recordingStarted = Date()
        message = "Recording framed \(options.format.rawValue)…"
        sampleQueue.async { [weak self] in self?.startRecording(options) }
    }

    /// On sampleQueue: takes the picture on screen now and starts passing frames to the recorder.
    private func startRecording(_ options: RecordingOptions) {
        guard let buffer = latestPixelBuffer else {
            DispatchQueue.main.async { self.recordingFailed(CaptureError.noFrame.localizedDescription) }
            return
        }
        let transform = viewTransform
        if options.area == .view && transform == nil {
            DispatchQueue.main.async { self.recordingFailed(CaptureError.viewNotReady.localizedDescription) }
            return
        }
        let audioFormat = options.includeAudio && options.format != .gif ? latestAudioFormat : nil
        // Start from the picture on screen now, even if it never changes.
        let first = PendingFrame(buffer: buffer, time: clockTime(), transform: options.area == .view ? transform : nil)
        recordingArea = options.area
        recordQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.startRecorder(options, first: first, audioFormat: audioFormat)
            } catch {
                self.sampleQueue.async { self.recordingArea = nil; self.stopViewTimer() }
                DispatchQueue.main.async { self.recordingFailed(error.localizedDescription) }
            }
        }
        if options.area == .view {
            lastViewBuffer = buffer
            lastViewTransform = transform
            startViewTimer()
        }
    }

    /// On recordQueue.
    private func startRecorder(_ options: RecordingOptions, first: PendingFrame,
                               audioFormat: AudioStreamBasicDescription?) throws {
        guard let settings = renderSettings, let layers = layers(for: settings, buffer: first.buffer) else {
            throw CaptureError.noFrame
        }
        // View recordings follow the canvas; only Device recordings use the output shape.
        let scale = options.area == .view ? options.size.scale : settings.outputSize.scale(for: options.size)
        let canvas: CGSize
        if let transform = first.transform {
            canvas = FrameCompositor.viewCanvasSize(points: transform.canvasSize, scale: scale)
        } else {
            canvas = FrameCompositor.exportCanvasSize(for: layers, padding: settings.padding,
                                                      output: settings.outputSize, scale: scale)
        }
        recorder = try MovieRecorder(canvasSize: canvas, format: options.format,
                                     transparent: settings.backdrop == .transparent, audioFormat: audioFormat)
        recorderPadding = CGFloat(settings.padding) * scale
        appendToRecorder(first)
    }

    private func recordingFailed(_ reason: String) {
        isRecording = false
        recordingStarted = nil
        message = "Recording failed: \(reason)"
        Analytics.track(.recordingFailed(analyticsRecording, stage: .start))
        finishDelivery(.failure(CaptureError.failed(reason)))
    }

    private func finishDelivery(_ result: Result<URL, Error>) {
        let finished = recordingFinished
        recordingDestination = nil
        recordingFinished = nil
        finished?(result)
    }

    func stopRecording() {
        sampleQueue.async { [weak self] in
            guard let self else { return }
            self.recordingArea = nil
            self.stopViewTimer()
            let end = self.clockTime()
            self.recordQueue.async { self.finishRecorder(at: end) }
        }
    }

    /// On recordQueue.
    private func finishRecorder(at end: CMTime) {
        guard let recorder else {
            DispatchQueue.main.async { self.isRecording = false; self.recordingStarted = nil }
            return
        }
        // A frame that arrived just before Stop is still part of the recording.
        if let last = lock.withLock({ () -> PendingFrame? in
            defer { pendingFrame = nil }
            return pendingFrame
        }) {
            appendToRecorder(last)
        }
        self.recorder = nil
        plate = nil
        plateLayers = nil
        plateKey = nil
        lastComposedTransform = nil
        recorder.finish(at: end) { result in
            DispatchQueue.main.async {
                self.analyticsRecordingSeconds = self.recordingStarted.map { Date().timeIntervalSince($0) } ?? 0
                self.isRecording = false
                self.recordingStarted = nil
                switch result {
                case .success(let url):
                    if let target = self.recordingDestination {
                        self.write(recordingAt: url, format: recorder.format, to: target)
                    } else {
                        self.save(recordingAt: url, format: recorder.format)
                    }
                case .failure(let error):
                    self.message = "Recording error: \(error.localizedDescription)"
                    Analytics.track(.recordingFailed(self.analyticsRecording, stage: .finish))
                    self.finishDelivery(.failure(error))
                }
            }
        }
    }

    private func clockTime() -> CMTime {
        CMClockGetTime(usesMirroring ? CMClockGetHostTimeClock() : session.synchronizationClock ?? CMClockGetHostTimeClock())
    }

    /// On sampleQueue: hands a frame to recordQueue. While it is still busy, a newer frame
    /// replaces the waiting one, so the recording keeps up and always ends on the latest picture.
    private func submit(_ frame: PendingFrame) {
        let needsDrain = lock.withLock { () -> Bool in
            pendingFrame = frame
            guard !drainScheduled else { return false }
            drainScheduled = true
            return true
        }
        if needsDrain { recordQueue.async { [weak self] in self?.drainPendingFrame() } }
    }

    /// On recordQueue.
    private func drainPendingFrame() {
        let frame = lock.withLock { () -> PendingFrame? in
            let frame = pendingFrame
            pendingFrame = nil
            if frame == nil { drainScheduled = false }
            return frame
        }
        guard let frame else { return }
        appendToRecorder(frame)
        // Queue the next look rather than looping, so device audio waiting behind it goes first.
        recordQueue.async { [weak self] in self?.drainPendingFrame() }
    }

    /// On recordQueue.
    private func appendToRecorder(_ frame: PendingFrame) {
        guard let recorder, let settings = renderSettings,
              let layers = layers(for: settings, buffer: frame.buffer) else { return }
        let screen = CIImage(cvPixelBuffer: frame.buffer)
        let image: CIImage
        if let plate = plate(for: frame, settings: settings, layers: layers, output: recorder.canvasSize) {
            image = FrameCompositor.compose(screen: screen, on: plate)
        } else {
            let device = FrameCompositor.composeDevice(screen: screen, layers: layers)
            if let transform = frame.transform {
                image = FrameCompositor.composeViewport(device: device, deviceSize: layers.layout.canvasSize,
                                                        transform: transform, output: recorder.canvasSize,
                                                        background: settings.background)
            } else {
                image = FrameCompositor.composeCanvas(device: device, deviceSize: layers.layout.canvasSize,
                                                      canvas: recorder.canvasSize, padding: recorderPadding,
                                                      background: settings.background)
            }
        }
        recorder.appendVideo(directed(image, at: frame.time, canvas: recorder.canvasSize), at: frame.time)
    }

    /// On recordQueue: applies the camera and touches. Agent takes are the only thing that sets them.
    private func directed(_ image: CIImage, at time: CMTime, canvas: CGSize) -> CIImage {
        guard let screen = plate?.screenRect else { return image }
        let seconds = time.seconds
        let (camera, taps) = lock.withLock { (sharedCamera.state(at: seconds), sharedTaps) }
        return FrameCompositor.direct(image, canvas: canvas, screen: screen, camera: camera, taps: taps, at: seconds)
    }

    /// On recordQueue: the plate for this frame, drawn again only when the look or placement
    /// changes. While the view is being zoomed or moved, frames are composed directly instead of
    /// drawing a new plate for each one; the plate is drawn once the view holds still.
    private func plate(for frame: PendingFrame, settings: RenderSettings, layers: DeviceLayers,
                       output: CGSize) -> CanvasPlate? {
        let key = PlateKey(settings: settings, transform: frame.transform, output: output)
        if key == plateKey && layers === plateLayers { return plate }
        if let transform = frame.transform, transform != lastComposedTransform {
            lastComposedTransform = transform
            return nil
        }
        let deviceSize = layers.layout.canvasSize
        let placement = frame.transform.map {
            FrameCompositor.viewportPlacement(deviceSize: deviceSize, transform: $0, output: output)
        } ?? FrameCompositor.canvasPlacement(deviceSize: deviceSize, canvas: output, padding: recorderPadding)
        plate = placement.flatMap {
            FrameCompositor.makePlate(layers: layers, placement: $0, output: output, background: settings.background)
        }
        plateKey = key
        plateLayers = layers
        return plate
    }

    /// View recordings redraw at up to 60 fps whenever the picture or the canvas zoom and
    /// position change, so moving around a still screen is recorded too.
    private func startViewTimer() {
        let timer = DispatchSource.makeTimerSource(queue: sampleQueue)
        timer.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            guard let self, self.recordingArea == .view, let buffer = self.latestPixelBuffer else { return }
            let transform = self.viewTransform
            guard buffer !== self.lastViewBuffer || transform != self.lastViewTransform else { return }
            self.lastViewBuffer = buffer
            self.lastViewTransform = transform
            self.submit(PendingFrame(buffer: buffer, time: self.clockTime(), transform: transform))
        }
        viewTimer = timer
        timer.resume()
    }

    private func stopViewTimer() {
        viewTimer?.cancel()
        viewTimer = nil
        lastViewBuffer = nil
        lastViewTransform = nil
    }

    private func layers(for settings: RenderSettings, buffer: CVPixelBuffer) -> DeviceLayers? {
        let landscape = CVPixelBufferGetWidth(buffer) > CVPixelBufferGetHeight(buffer)
        let key = FrameCompositor.key(for: settings, landscape: landscape)
        if let cached = layerCache[key] { return cached }
        guard let layers = FrameCompositor.makeLayers(settings, landscape: landscape) else { return nil }
        if layerCache.count >= 4 { layerCache.removeAll() }
        layerCache[key] = layers
        return layers
    }

    private func save(recordingAt source: URL, format: RecordingFormat) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .mov ? .quickTimeMovie
                                     : format == .mp4 ? .mpeg4Movie
                                     : format == .gif ? .gif
                                     : UTType(filenameExtension: "webm") ?? .movie]
        panel.nameFieldStringValue = "FrameCast-\(Self.fileStamp()).\(format.fileExtension)"
        panel.begin { [weak self] result in
            guard let self else { return }
            guard result == .OK, let target = panel.url else {
                try? FileManager.default.removeItem(at: source)
                self.message = "Recording discarded."
                if let info = self.analyticsRecording { Analytics.track(.recordingDiscarded(info)) }
                return
            }
            self.write(recordingAt: source, format: format, to: target)
        }
    }

    /// Converts if the format needs it and moves the recording to `target`.
    private func write(recordingAt source: URL, format: RecordingFormat, to target: URL) {
        if format == .webm || format == .gif {
            exportProgress = 0
            message = "Converting to \(format.rawValue)…"
            let convert: (URL, URL, @escaping (Double) -> Void, @escaping (Result<Void, Error>) -> Void) -> Void
                = format == .gif ? { GIFConverter.convert($0, to: $1, progress: $2, completion: $3) }
                                 : { WebMConverter.convert($0, to: $1, progress: $2, completion: $3) }
            convert(source, target, { value in
                DispatchQueue.main.async { self.exportProgress = value }
            }, { result in
                try? FileManager.default.removeItem(at: source)
                self.exportProgress = nil
                switch result {
                case .success:
                    self.message = "Video saved to \(target.lastPathComponent)"
                    self.trackSaved()
                    self.finishDelivery(.success(target))
                case .failure(let error):
                    self.message = error.localizedDescription
                    Analytics.track(.recordingFailed(self.analyticsRecording, stage: .convert))
                    self.finishDelivery(.failure(error))
                }
            })
            return
        }
        do {
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.moveItem(at: source, to: target)
            message = "Video saved to \(target.lastPathComponent)"
            trackSaved()
            finishDelivery(.success(target))
        } catch {
            message = "Could not save video: \(error.localizedDescription)"
            Analytics.track(.recordingFailed(analyticsRecording, stage: .save))
            finishDelivery(.failure(error))
        }
    }

    private func trackSaved() {
        guard let info = analyticsRecording else { return }
        Analytics.track(.recordingSaved(info, seconds: analyticsRecordingSeconds))
    }

    // MARK: iPhone Mirroring

    /// The wireless source, listed next to the USB devices. It needs no cable, but the phone
    /// stays locked and the Mirroring window has to stay in front while it is used.
    static let mirroringID = "iphone-mirroring"
    private static let screenRecordingSettings =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    var isMirroringSelected: Bool { selectedID == Self.mirroringID }

    private func connectToMirroring() {
        // Without permission, starting a stream only brings up the system's prompt again.
        guard CGPreflightScreenCaptureAccess() else {
            if askedForScreenRecording, let settings = Self.screenRecordingSettings {
                NSWorkspace.shared.open(settings)
            } else {
                askedForScreenRecording = true
                CGRequestScreenCaptureAccess()
            }
            message = "Allow FrameCast under Screen Recording in System Settings, then reopen it."
            return
        }
        selectedID = Self.mirroringID
        kind = .iPhone
        UserDefaults.standard.set(true, forKey: "usedMirroringLast")
        hasConnectedOnce = true
        isConnected = false
        isReceivingFrames = false
        isScreenOff = false
        isSuspended = false
        message = "Opening iPhone Mirroring…"
        suspendedObservation = nil
        sessionQueue.async { [weak self] in
            guard let self else { return }
            // A running USB capture has no reason to compete with Mirroring for the phone.
            self.session.stopRunning()
            self.forgetFrames(mirroring: true)
            self.session.beginConfiguration()
            for input in self.session.inputs { self.session.removeInput(input) }
            for output in self.session.outputs { self.session.removeOutput(output) }
            self.session.commitConfiguration()
            let window = MirroringWindow.bringForward()
            Task {
                do {
                    guard window != nil else { throw MirroringStream.StreamError.noWindow }
                    try await self.mirroring.start(on: self.sampleQueue)
                    await MainActor.run {
                        self.isConnected = true
                        self.mirroringHealth = .live
                        self.message = "Waiting for video from iPhone Mirroring…"
                    }
                } catch {
                    await MainActor.run {
                        self.isConnected = false
                        self.message = error.localizedDescription
                    }
                }
            }
        }
    }

    private func stopMirroring() {
        mirroring.stop()
        mirroringHealth = .live
        sampleQueue.async { [weak self] in self?.usesMirroring = false }
    }

    private func configureMirroring() {
        mirroring.onVideo = { [weak self] in self?.ingestVideo($0) }
        mirroring.onAudio = { [weak self] in self?.ingestAudio($0) }
        mirroring.onHealthChange = { [weak self] health in
            guard let self, self.isMirroringSelected else { return }
            self.mirroringHealth = health
            if let advice = Self.advice(for: health) {
                self.message = advice
            } else if self.isReceivingFrames {
                self.message = "Mirroring live · iPhone Mirroring"
            }
        }
        mirroring.onStop = { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.isMirroringSelected else { return }
                self.isConnected = false
                self.isReceivingFrames = false
                self.message = "iPhone Mirroring closed."
                if self.isRecording { self.stopRecording() }
            }
        }
    }

    // MARK: Direction

    /// Eases the recording's virtual camera to a new position.
    func moveCamera(to state: ShotCameraState, seconds: TimeInterval) {
        let now = CACurrentMediaTime()
        lock.withLock { sharedCamera.move(to: state, at: now, seconds: seconds) }
    }

    /// Shows a touch at this spot of the screen in the recording.
    func markTap(at point: CGPoint) {
        let now = CACurrentMediaTime()
        lock.withLock {
            sharedTaps.removeAll { now - $0.time > FrameCompositor.TapMark.lifetime }
            sharedTaps.append(FrameCompositor.TapMark(point: point, time: now))
        }
    }


    /// Hands a captured frame to the preview, shown as soon as it arrives.
    private func showInPreview(_ sampleBuffer: CMSampleBuffer) {
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let first = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        let renderer = previewLayer.sampleBufferRenderer
        // A renderer the system stopped (display sleep, a GPU or screen change) shows nothing
        // more until it is flushed, even though it does not always report itself as failed.
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            NSLog("FrameCast: preview renderer stopped, resetting: %@", renderer.error?.localizedDescription ?? "needs flush")
            renderer.flush()
        }
        // The renderer can stop asking for frames and never ask again, with its queue empty and
        // no error. Skipping every frame while it said it was busy froze the picture for good
        // while video kept arriving. A short busy spell is normal; a long one gets a flush.
        guard renderer.isReadyForMoreMediaData else {
            let now = CACurrentMediaTime()
            guard let since = previewBlockedSince else { previewBlockedSince = now; return }
            guard now - since > Self.previewBlockedLimit else { return }
            NSLog("FrameCast: preview renderer stopped taking frames for %.1f s, flushing", now - since)
            previewBlockedSince = nil
            renderer.flush(removingDisplayedImage: false, completionHandler: nil)
            renderer.enqueue(sampleBuffer)
            return
        }
        previewBlockedSince = nil
        renderer.enqueue(sampleBuffer)
    }

    // MARK: Screen state

    /// Checks the newest frame shortly after frames arrive, so the final frame before the
    /// device stops sending (sleep, lock) is always examined.
    private func scheduleScreenCheck() {
        guard !screenCheckPending else { return }
        screenCheckPending = true
        sampleQueue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.screenCheckPending = false
            guard let buffer = self.latestPixelBuffer else { return }
            self.latestIsBlack = Self.isBlack(buffer)
            self.publishScreenState()
        }
    }

    /// Notices video stopping. iOS does not always send a black frame when the screen turns
    /// off, so without this the last picture would stay up as if the device were still awake.
    private func startStallTimer() {
        let timer = DispatchSource.makeTimerSource(queue: sampleQueue)
        timer.schedule(deadline: .now() + 0.2, repeating: .milliseconds(200), leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            // A frozen Mirroring picture only means the window lost focus, and that is reported apart.
            guard let self, self.announcedFirstFrame, !self.isStalled, !self.usesMirroring,
                  CACurrentMediaTime() - self.lastFrameTime > Self.stallInterval else { return }
            self.isStalled = true
            self.publishScreenState()
        }
        stallTimer = timer
        timer.resume()
    }

    /// On sampleQueue.
    private func publishScreenState() {
        let off = isStalled || latestIsBlack
        guard off != lastScreenOff else { return }
        lastScreenOff = off
        DispatchQueue.main.async { self.isScreenOff = off }
    }

    private static func isBlack(_ buffer: CVPixelBuffer) -> Bool {
        let image = CIImage(cvPixelBuffer: buffer)
        let longest = max(image.extent.width, image.extent.height)
        guard longest > 0 else { return false }
        let small = image.transformed(by: CGAffineTransform(scaleX: 64 / longest, y: 64 / longest))
        let brightest = small.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: small.extent)])
        var pixel = [UInt8](repeating: 0, count: 4)
        FrameCompositor.context.render(brightest, toBitmap: &pixel, rowBytes: 4,
                                       bounds: CGRect(x: brightest.extent.minX, y: brightest.extent.minY, width: 1, height: 1),
                                       format: .RGBA8, colorSpace: nil)
        return max(pixel[0], pixel[1], pixel[2]) < 12
    }

    private enum CaptureError: LocalizedError {
        case inputUnavailable, videoUnavailable, noFrame, viewNotReady, alreadyRecording
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .inputUnavailable: return "macOS cannot attach to this video source"
            case .videoUnavailable: return "macOS cannot retrieve frames from this video source"
            case .noFrame: return "No video frame is available yet."
            case .viewNotReady: return "The live view is not ready yet."
            case .alreadyRecording: return "A recording is already running."
            case .failed(let reason): return reason
            }
        }
    }

    static func fileStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: Date())
    }
}

extension CaptureCoordinator: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if output === audioOutput {
            ingestAudio(sampleBuffer)
        } else {
            ingestVideo(sampleBuffer)
        }
    }

    /// On sampleQueue, from either source.
    private func ingestAudio(_ sampleBuffer: CMSampleBuffer) {
        if let format = CMSampleBufferGetFormatDescription(sampleBuffer),
           let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) {
            latestAudioFormat = description.pointee
        }
        if recordingArea != nil {
            recordQueue.async { [weak self] in self?.recorder?.appendAudio(sampleBuffer) }
        }
    }

    /// On sampleQueue, from either source.
    private func ingestVideo(_ sampleBuffer: CMSampleBuffer) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // Frames close together again mean the screen is back on. A lone frame, such as an
        // occasional Always-On display update, is not enough.
        let now = CACurrentMediaTime()
        if isStalled && now - lastFrameTime < 0.25 {
            isStalled = false
            publishScreenState()
        }
        lastFrameTime = now
        showInPreview(sampleBuffer)
        latestPixelBuffer = buffer
        let size = CGSize(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        if size != seenSize, size.width > 0, size.height > 0 {
            seenSize = size
            DispatchQueue.main.async { [weak self] in self?.sourceSize = size }
        }
        if !announcedFirstFrame {
            announcedFirstFrame = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isReceivingFrames = true
                self.learnKind(from: size)
                Analytics.track(.deviceConnected(source: self.analyticsSource, kind: self.kind))
                self.message = "Mirroring live · \(self.isMirroringSelected ? "iPhone Mirroring" : self.devices.first(where: { $0.uniqueID == self.selectedID })?.localizedName ?? "Device")"
            }
        }
        scheduleScreenCheck()
        // View recordings are paced by their own timer.
        if recordingArea == .device {
            submit(PendingFrame(buffer: buffer, time: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
        }
    }
}
