import Foundation
import PostHog

/// Anonymous usage counts through PostHog, sent only while Settings > Privacy > Share
/// anonymous usage data is on.
///
/// Everything FrameCast sends is in `Analytics.Event` below, so the privacy policy can quote it.
/// Each event carries a random ID made on this Mac (no account, no person profile), the app
/// version and build, the macOS version, the Mac model, screen size, locale and time zone.
/// Never sent or stored: recordings, screenshots, file names or paths, device names, the IP
/// address or a location from it, clicks, screen views or session recordings.
enum Analytics {
    /// The FrameCast PostHog project. A project token only lets an app send events, so it is
    /// safe to ship in the binary.
    private static let projectToken = "phc_iO6hDyYnyF7mVSC90RAbMYURVgGtqfBRRJRWKgcmBEq"
    private static let host = "https://us.i.posthog.com"

    /// Every event FrameCast sends, and the only properties each one has.
    enum Event {
        /// Once per launch.
        case appOpened
        /// The first launch on this Mac.
        case appInstalled
        /// The first launch after an update. `previous_version`.
        case appUpdated(previousVersion: String)
        /// The welcome tour ended. `skipped`: true if Skip was pressed.
        case onboardingFinished(skipped: Bool)
        /// The first picture arrived from a device. `source`: usb or mirroring. `kind`: iphone or ipad.
        case deviceConnected(source: Source, kind: DeviceKind)
        /// `format`: mov, mp4, webm or gif. `area`: device or view. `source`, `kind`.
        case recordingStarted(RecordingInfo)
        /// The file was saved. Also `duration`: a range such as `10-30s`, never the exact length.
        case recordingSaved(RecordingInfo, seconds: TimeInterval)
        /// The save panel was cancelled.
        case recordingDiscarded(RecordingInfo)
        /// `stage`: start, finish, convert or save. Never the error text, which can hold paths.
        case recordingFailed(RecordingInfo?, stage: FailureStage)
        /// A framed PNG was saved or copied. `action`: save or copy. `from`: live or image.
        case screenshotExported(action: String, fromImportedImage: Bool)

        var name: String {
            switch self {
            case .appOpened: "app_opened"
            case .appInstalled: "app_installed"
            case .appUpdated: "app_updated"
            case .onboardingFinished: "onboarding_finished"
            case .deviceConnected: "device_connected"
            case .recordingStarted: "recording_started"
            case .recordingSaved: "recording_saved"
            case .recordingDiscarded: "recording_discarded"
            case .recordingFailed: "recording_failed"
            case .screenshotExported: "screenshot_exported"
            }
        }

        var properties: [String: Any] {
            switch self {
            case .appOpened, .appInstalled:
                [:]
            case .appUpdated(let previous):
                ["previous_version": previous]
            case .onboardingFinished(let skipped):
                ["skipped": skipped]
            case .deviceConnected(let source, let kind):
                ["source": source.rawValue, "kind": kind.analyticsName]
            case .recordingStarted(let info), .recordingDiscarded(let info):
                info.properties
            case .recordingSaved(let info, let seconds):
                info.properties.merging(["duration": Analytics.durationBucket(seconds)]) { $1 }
            case .recordingFailed(let info, let stage):
                (info?.properties ?? [:]).merging(["stage": stage.rawValue]) { $1 }
            case .screenshotExported(let action, let imported):
                ["action": action, "from": imported ? "image" : "live"]
            }
        }
    }

    enum Source: String { case usb, mirroring }
    enum FailureStage: String { case start, finish, convert, save }

    struct RecordingInfo {
        var format: RecordingFormat
        var area: CaptureArea
        var source: Source
        var kind: DeviceKind

        var properties: [String: Any] {
            ["format": format.fileExtension, "area": area == .view ? "view" : "device",
             "source": source.rawValue, "kind": kind.analyticsName]
        }
    }

    // MARK: Switch

    /// The Settings switch. On unless the person turned it off.
    static var isAllowed: Bool {
        let defaults = UserDefaults.standard
        // bool(forKey:) also reads "NO" from a `-shareUsageData NO` launch argument.
        return defaults.object(forKey: PrivacyKeys.shareUsageData) == nil
            || defaults.bool(forKey: PrivacyKeys.shareUsageData)
    }

    /// Debug builds stay out of the numbers unless launched with `-analyticsInDebug YES`.
    private static var buildMaySend: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "analyticsInDebug")
        #else
        true
        #endif
    }

    private static var isRunning = false

    /// Starts or stops sending to match the switch. Call at launch and whenever it changes.
    static func apply() {
        if isAllowed && buildMaySend {
            guard !isRunning else { return }
            PostHogSDK.shared.setup(configuration())
            isRunning = true
        } else if isRunning {
            PostHogSDK.shared.close()
            isRunning = false
        }
    }

    static func track(_ event: Event) {
        guard isRunning, isAllowed else { return }
        // PostHog stores the connection's IP address unless the event brings its own, and the
        // project (shared with the website) keeps IPs, so every app event brings a placeholder.
        PostHogSDK.shared.capture(event.name, properties: event.properties.merging(["$ip": "0.0.0.0"]) { $1 })
    }

    /// At launch, after `apply()`: app_opened, plus app_installed or app_updated when the build is new.
    static func trackLaunch() {
        let defaults = UserDefaults.standard
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let current = "\(version) (\(build))"
        // Remembered whether or not sending is on, so turning it on later doesn't count an install.
        let previous = defaults.string(forKey: "analyticsLastVersion")
        defaults.set(current, forKey: "analyticsLastVersion")
        if previous == nil { track(.appInstalled) }
        else if previous != current { track(.appUpdated(previousVersion: previous!)) }
        track(.appOpened)
    }

    private static func configuration() -> PostHogConfig {
        let config = PostHogConfig(projectToken: projectToken, host: host)
        // Anonymous: a random ID, never a person profile.
        config.personProfiles = .never
        // Only the events above. The lifecycle events would fire on every switch to the app.
        config.captureApplicationLifecycleEvents = false
        config.captureScreenViews = false
        // Swizzling powers click capture and session replay, which FrameCast doesn't use. Surveys
        // are iOS-only.
        config.enableSwizzling = false
        config.errorTrackingConfig.autoCapture = false   // Sentry reports crashes (CrashReporting.swift).
        config.preloadFeatureFlags = false
        config.sendFeatureFlagEvent = false
        // No location from the IP address.
        config.disableGeoIp = true
        return config
    }

    // MARK: Helpers

    static func durationBucket(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<10: "0-10s"
        case ..<30: "10-30s"
        case ..<60: "30-60s"
        case ..<180: "1-3m"
        case ..<600: "3-10m"
        default: "10m+"
        }
    }
}

private extension DeviceKind {
    var analyticsName: String { self == .iPad ? "ipad" : "iphone" }
}
