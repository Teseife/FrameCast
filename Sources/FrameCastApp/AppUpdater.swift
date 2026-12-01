import Combine
import Foundation
import Sparkle
import SwiftUI

/// In-app updates through Sparkle. It reads the feed named by SUFeedURL in FrameCast-Info.plist,
/// installs only updates signed with the key matching SUPublicEDKey, and relaunches.
///
/// Updates found in the background never open a window on their own, because one could land in
/// the middle of a recording. The toolbar's Update button shows them instead, and clicking it
/// brings up Sparkle's update window.
@MainActor
final class AppUpdater: NSObject, ObservableObject {
    static let shared = AppUpdater()

    /// False while a check or an install is already under way.
    @Published private(set) var canCheckForUpdates = false
    /// The version waiting to be installed, such as "1.0.1". Nil when FrameCast is up to date
    /// or the user skipped that version.
    @Published private(set) var availableVersion: String?

    /// When the feed was last checked, for Settings. Nil before the first check.
    @Published private(set) var lastCheck: Date?

    private var controller: SPUStandardUpdaterController?
    private var subscriptions: Set<AnyCancellable> = []

    private override init() {
        super.init()
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
            .store(in: &subscriptions)
        controller.updater.publisher(for: \.lastUpdateCheckDate)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.lastCheck = $0 }
            .store(in: &subscriptions)
        #if DEBUG
        // A test feed is checked right away, the way a release checks on its daily schedule.
        if Self.testFeedURL != nil { controller.updater.checkForUpdatesInBackground() }
        #endif
    }

    var updater: SPUUpdater? { controller?.updater }

    /// The "Check for updates automatically" setting. Sparkle stores it in user defaults.
    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            objectWillChange.send()
            controller?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    /// Checks now and shows the result, including "you're up to date". When an update was already
    /// found in the background, this brings its window to the front.
    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    #if DEBUG
    /// Set FRAMECAST_FEED_URL to point a development build at a test feed.
    nonisolated static var testFeedURL: String? { ProcessInfo.processInfo.environment["FRAMECAST_FEED_URL"] }
    #endif
}

extension AppUpdater: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        MainActor.assumeIsolated { availableVersion = version }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { availableVersion = nil }
    }

    /// "Skip This Version" hides the button until a newer version comes out. "Remind Me Later"
    /// keeps it, so the update stays one click away.
    nonisolated func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
                             forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        guard choice == .skip else { return }
        MainActor.assumeIsolated { availableVersion = nil }
    }

    #if DEBUG
    /// Development builds share the release's bundle ID and version, so a background check would
    /// offer to replace the dev build with the public release. They only check when asked to,
    /// unless they're pointed at a test feed.
    nonisolated func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard updateCheck != .updatesInBackground || AppUpdater.testFeedURL != nil else {
            throw NSError(domain: "dev.framecast.app", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Development builds don't check for updates in the background."
            ])
        }
    }

    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        AppUpdater.testFeedURL
    }
    #endif
}

extension AppUpdater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// Scheduled checks never open Sparkle's window by themselves. The toolbar button shows them.
    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        false
    }
}

/// FrameCast > Check for Updates…
struct CheckForUpdatesButton: View {
    @ObservedObject var updater: AppUpdater

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}

/// The toolbar's "Update available" pill, shown only while an update is waiting. It's small
/// and drawn in the accent colour so it's noticeable without competing with the toolbar.
struct UpdateAvailableButton: View {
    let version: String
    let install: () -> Void

    var body: some View {
        Button(action: install) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle.fill")
                Text("Update available")
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.accentColor, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("FrameCast \(version) is ready. Click to see what's new and install it.")
        .accessibilityLabel("Update available: FrameCast \(version)")
    }
}
