import Foundation
import Sentry

/// Crash reports through Sentry, sent only while Settings > Privacy > Send crash reports is on.
///
/// A report says where FrameCast crashed or hung: the stack, the app version and build, and the macOS
/// version and Mac model. Recordings, screenshots, file names and device names are never attached:
/// no screenshots, no view hierarchy, no tracing (which would record file paths), no network
/// breadcrumbs, no IP address, and the user's home folder is cut out of every path in a report.
enum CrashReporting {
    /// Where reports go: the `framecast` project in the Sidwell Labs Sentry organization. A DSN only
    /// lets an app send reports, never read them, so it is safe to ship in the binary.
    private static let dsn = "https://725ca992cd71d9de92b5a15ec6726562@o4512404183973888.ingest.us.sentry.io/4512432838541312"

    /// The Settings switch. On unless the person turned it off.
    static var isAllowed: Bool {
        let defaults = UserDefaults.standard
        // bool(forKey:) also reads "NO" from a `-sendCrashReports NO` launch argument.
        return defaults.object(forKey: PrivacyKeys.sendCrashReports) == nil
            || defaults.bool(forKey: PrivacyKeys.sendCrashReports)
    }

    /// Debug builds, which is what anyone building from source gets, stay out of the reports unless
    /// launched with `-crashReportsInDebug YES`.
    private static var buildMaySend: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "crashReportsInDebug")
        #else
        true
        #endif
    }

    /// Starts or stops reporting to match the switch. Call at launch and whenever it changes.
    static func apply() {
        if isAllowed && buildMaySend {
            guard !SentrySDK.isEnabled else { return }
            SentrySDK.start(configureOptions: configure)
        } else if SentrySDK.isEnabled {
            SentrySDK.close()
        }
    }

    private static func configure(_ options: Options) {
        options.dsn = dsn
        #if DEBUG
        options.environment = "development"
        #else
        options.environment = "production"
        #endif
        // The release defaults to dev.framecast.app@<version>+<build>, matching the uploaded dSYMs.

        // Errors, crashes and hangs only. Screenshots and the view hierarchy are iOS-only options,
        // so a Mac report never has them.
        options.sendDefaultPii = false
        options.tracesSampleRate = 0
        options.enableAutoPerformanceTracing = false
        options.enableNetworkBreadcrumbs = false
        options.enableCaptureFailedRequests = false

        options.beforeSend = { event in
            // A report saved before the switch went off is dropped rather than sent.
            guard isAllowed else { return nil }
            return scrub(event)
        }
        options.beforeBreadcrumb = { crumb in
            crumb.message = crumb.message.map(scrub)
            return crumb
        }
    }

    // MARK: Scrubbing

    private static let home = NSHomeDirectory()

    /// Replaces the home folder, which holds the account name, with `~`.
    static func scrub(_ text: String) -> String {
        guard !home.isEmpty, home != "/" else { return text }
        return text.replacingOccurrences(of: home, with: "~")
    }

    private static func scrub(_ event: Event) -> Event {
        event.serverName = nil
        // Without an address here, Sentry looks up the connection's IP and stores the city it's
        // in, even with IP storage off. A placeholder leaves it nothing to look up.
        let user = event.user ?? User()
        user.ipAddress = "0.0.0.0"
        event.user = user
        if let message = event.message {
            event.message = SentryMessage(formatted: scrub(message.formatted))
        }
        event.exceptions?.forEach { exception in
            exception.value = exception.value.map(scrub)
            exception.stacktrace?.frames.forEach(scrub)
        }
        event.threads?.forEach { thread in thread.stacktrace?.frames.forEach(scrub) }
        event.debugMeta?.forEach { image in image.codeFile = image.codeFile.map(scrub) }
        event.breadcrumbs?.forEach { crumb in crumb.message = crumb.message.map(scrub) }
        return event
    }

    private static func scrub(_ frame: Frame) {
        frame.package = frame.package.map(scrub)
        frame.fileName = frame.fileName.map(scrub)
    }
}
