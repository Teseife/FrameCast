import SwiftUI

/// iPhone · iPad, each with how many of that kind are plugged in. Without counts, as for an
/// imported picture, it is the two names alone.
struct DeviceKindSwitch: View {
    let selection: DeviceKind
    var counts: [DeviceKind: Int]?
    let choose: (DeviceKind) -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 2) {
            ForEach(DeviceKind.allCases) { kind in
                let selected = kind == selection
                Button { choose(kind) } label: {
                    VStack(spacing: 0) {
                        Text(kind.title)
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                        if counts != nil {
                            Text(countText(for: kind))
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, counts == nil ? 5 : 3)
                    .contentShape(Rectangle())
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .controlColor))
                                .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel(for: kind))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary))
        .opacity(isEnabled ? 1 : 0.5)
    }

    /// A count only for plugged-in devices. A space keeps the height.
    private func countText(for kind: DeviceKind) -> String {
        guard let count = counts?[kind], count > 0 else { return " " }
        return "\(count)"
    }

    private func accessibilityLabel(for kind: DeviceKind) -> String {
        guard let count = counts?[kind], count > 0 else { return kind.title }
        return "\(kind.title), \(count) connected"
    }
}
