import SwiftUI

@main
struct FrameCastApp: App {
    @StateObject private var capture = CaptureCoordinator()
    /// Starts Sparkle as the app launches, so the daily check runs even before a window opens.
    @StateObject private var updater = AppUpdater.shared
    @AppStorage(AppearanceChoice.storageKey) private var appearance: AppearanceChoice = .system

    init() {
        // First, so a crash anywhere after this is reported. Does nothing if the person turned
        // Settings > Privacy > Send crash reports off.
        CrashReporting.apply()
        // Anonymous usage counts, if Settings > Privacy > Share anonymous usage data is on.
        Analytics.apply()
        Analytics.trackLaunch()
        // A failed ffmpeg conversion must surface as a write error, not terminate the app.
        signal(SIGPIPE, SIG_IGN)
        // One studio window; window tabs would only add empty menu items.
        NSWindow.allowsAutomaticWindowTabbing = false
        // `-resetOnboarding YES` brings back the welcome tour and every tip, for testing.
        OnboardingStore().resetIfRequested(arguments: ProcessInfo.processInfo.arguments)
    }

    var body: some Scene {
        WindowGroup {
            StudioView()
                .environmentObject(capture)
                .frame(minWidth: 760, minHeight: 640)
                // Follows Settings > General > Appearance, including changes made while it's open.
                .onChange(of: appearance, initial: true) { _, choice in choice.apply() }
                .onAppear {
                    capture.refreshDevices()
                    PhoneAgent.start(capture: capture)
                }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1240, height: 800)
        .commands {
            StudioCommands()
            CommandGroup(replacing: .appInfo) {
                Button("About FrameCast") { AboutPanel.show() }
            }
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: updater)
            }
        }
        Settings {
            SettingsView()
        }
    }
}
