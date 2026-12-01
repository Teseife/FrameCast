import SwiftUI

/// "Thomas's iPad connected · Open · ✕", shown on the canvas when a device is plugged in while
/// another source is in use. It fades on its own after a few seconds.
struct DeviceArrivalToast: View {
    let entry: ScreenEntry
    let canOpen: Bool
    let open: () -> Void
    let dismiss: () -> Void

    static let lifetime: Duration = .seconds(6)

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "cable.connector")
                .foregroundStyle(.secondary)
            (Text(entry.name).fontWeight(.semibold) + Text(" connected"))
                .lineLimit(1)
                .truncationMode(.middle)
            Button("Open", action: open)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canOpen)
                .help(canOpen ? "Switch to \(entry.name)" : "Stop recording first")
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
        }
        .font(.callout)
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .glassSurface(Capsule())
        .fixedSize()
        .task(id: entry.id) {
            try? await Task.sleep(for: Self.lifetime)
            if !Task.isCancelled { dismiss() }
        }
    }
}
