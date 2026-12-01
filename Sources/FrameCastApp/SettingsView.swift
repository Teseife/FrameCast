import AppKit
import SwiftUI

/// FrameCast > Settings… (⌘,). App-wide choices; per-recording style lives in the inspector.
struct SettingsView: View {
    @AppStorage(SettingsTab.storageKey) private var tab: SettingsTab = .general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .frame(width: 460)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            // Wider than the rest: it shows the frames themselves.
            DeviceLibrarySettings()
                .tabItem { Label("Devices", systemImage: "iphone") }
                .tag(SettingsTab.devices)
            UpdateSettings()
                .frame(width: 460)
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
                .tag(SettingsTab.updates)
            PrivacySettings()
                .frame(width: 460)
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
                .tag(SettingsTab.privacy)
        }
    }
}

/// The Settings tabs. The open one is remembered, and the studio can ask for one by setting it
/// before opening Settings.
enum SettingsTab: String {
    case general, devices, updates, privacy

    static let storageKey = "settingsTab"
}

// MARK: Feedback

/// The public UserJot board where people suggest features, report problems and vote.
enum Feedback {
    static let boardURL = URL(string: "https://framecast.userjot.com/")!

    static func open() { NSWorkspace.shared.open(boardURL) }
}

// MARK: General

/// Light or dark for every FrameCast window, or whatever macOS is set to.
enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "appearance"

    var id: Self { self }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// Nil follows macOS.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// Applies to the whole app, including Sparkle's update window and system panels.
    func apply() { NSApp.appearance = nsAppearance }
}

private struct GeneralSettings: View {
    @AppStorage(AppearanceChoice.storageKey) private var appearance: AppearanceChoice = .system

    var body: some View {
        Form {
            Picker("Appearance", selection: $appearance) {
                ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Section {
                LabeledContent {
                    Button("Send Feedback…") { Feedback.open() }
                } label: {
                    Text("Feedback")
                    Text("Suggest a feature, report a problem, or vote on other people's ideas.")
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Also applied here so the choice takes effect when the studio window is closed.
        .onChange(of: appearance) { _, choice in choice.apply() }
    }
}

// MARK: Updates

private struct UpdateSettings: View {
    @ObservedObject private var updater = AppUpdater.shared

    private var installedVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    var body: some View {
        Form {
            Section {
                if let version = updater.availableVersion {
                    LabeledContent {
                        Button("Install…") { updater.checkForUpdates() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    } label: {
                        Label {
                            Text("FrameCast \(version) is available")
                        } icon: {
                            Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                        }
                    }
                }
                LabeledContent("Installed", value: installedVersion)
                LabeledContent("Last checked") {
                    if let date = updater.lastCheck {
                        Text(date, format: .relative(presentation: .named))
                    } else {
                        Text("Never")
                    }
                }
            }
            Section {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.automaticallyChecksForUpdates = $0 }
                ))
                LabeledContent {
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                } label: {
                    Text("FrameCast checks about once a day. When an update is ready, an Update available button appears in the toolbar.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Privacy

/// Opt-out switches for what FrameCast sends. Crash reports (CrashReporting.swift) and usage
/// counts (Analytics.swift) read these before sending anything.
enum PrivacyKeys {
    static let sendCrashReports = "sendCrashReports"
    static let shareUsageData = "shareUsageData"
    static let policyURL = URL(string: "https://teseife.github.io/FrameCast-releases/privacy")!
}

private struct PrivacySettings: View {
    @AppStorage(PrivacyKeys.sendCrashReports) private var sendCrashReports = true
    @AppStorage(PrivacyKeys.shareUsageData) private var shareUsageData = true

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $sendCrashReports) {
                    Text("Send crash reports")
                    Text("If FrameCast crashes, send a report of where it happened so it can be fixed.")
                }
                .onChange(of: sendCrashReports) { CrashReporting.apply() }
                Toggle(isOn: $shareUsageData) {
                    Text("Share anonymous usage data")
                    Text("Counts of which features are used, like recordings and exports.")
                }
                .onChange(of: shareUsageData) { Analytics.apply() }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recordings, screenshots, file names and device names never leave your Mac.")
                        .foregroundStyle(.secondary)
                    Link("Privacy Policy", destination: PrivacyKeys.policyURL)
                }
                .font(.callout)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
