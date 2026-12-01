import AppKit
import SwiftUI

/// What the focused studio window can do, so the menu bar can offer it with shortcuts.
/// A nil action is shown disabled.
struct StudioActions {
    var importScreenshot: () -> Void
    var pasteScreenshot: () -> Void
    var exportPNG: (() -> Void)?
    var copyPNG: (() -> Void)?
    var toggleRecording: (() -> Void)?
    var isRecording: Bool
    var inspectorShown: Bool
    var toggleInspector: () -> Void
    var keepOnTop: Bool
    var toggleKeepOnTop: () -> Void
    var refreshDevices: () -> Void
}

private struct StudioActionsKey: FocusedValueKey {
    typealias Value = StudioActions
}

extension FocusedValues {
    var studioActions: StudioActions? {
        get { self[StudioActionsKey.self] }
        set { self[StudioActionsKey.self] = newValue }
    }
}

struct StudioCommands: Commands {
    @FocusedValue(\.studioActions) private var actions

    /// Sends an editing command to whatever has focus. False when nothing there takes it.
    @discardableResult private func send(_ action: Selector) -> Bool {
        NSApp.sendAction(action, to: nil, from: nil)
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import Screenshot…") { actions?.importScreenshot() }
                .keyboardShortcut("o")
                .disabled(actions == nil)
        }
        // Text fields keep their usual editing. Anywhere else, Paste brings in a screenshot.
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { send(#selector(NSText.cut(_:))) }
                .keyboardShortcut("x")
            Button("Copy") { send(#selector(NSText.copy(_:))) }
                .keyboardShortcut("c")
            Button("Paste") {
                if !send(#selector(NSText.paste(_:))) { actions?.pasteScreenshot() }
            }
            .keyboardShortcut("v")
            Button("Select All") { send(#selector(NSText.selectAll(_:))) }
                .keyboardShortcut("a")
        }
        CommandGroup(replacing: .importExport) {
            Button("Export Framed PNG…") { actions?.exportPNG?() }
                .keyboardShortcut("e")
                .disabled(actions?.exportPNG == nil)
            Button("Copy Framed Image") { actions?.copyPNG?() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(actions?.copyPNG == nil)
        }
        CommandMenu("Capture") {
            Button(actions?.isRecording == true ? "Stop Recording" : "Start Recording") { actions?.toggleRecording?() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(actions?.toggleRecording == nil)
            Divider()
            Button("Refresh Devices") { actions?.refreshDevices() }
                .keyboardShortcut("r")
                .disabled(actions == nil)
        }
        CommandGroup(after: .toolbar) {
            Button(actions?.inspectorShown == false ? "Show Inspector" : "Hide Inspector") { actions?.toggleInspector() }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(actions == nil)
            Toggle("Keep Window on Top", isOn: Binding(
                get: { actions?.keepOnTop ?? false },
                set: { _ in actions?.toggleKeepOnTop() }
            ))
            .disabled(actions == nil)
            Divider()
        }
        CommandGroup(replacing: .help) {
            Button("Show Welcome Tour") { OnboardingController.shared.startTour() }
            Button("Show Tips Again") { OnboardingController.shared.showTipsAgain() }
                .help("Show each first-time tip again the next time its control is on screen")
            Divider()
            Button("Send Feedback…") { Feedback.open() }
                .help("Suggest a feature or report a problem on the FrameCast feedback board")
        }
    }
}
