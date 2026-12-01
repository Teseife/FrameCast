import AppKit
import SwiftUI

/// Small pictures of frames for the device library, drawn once each.
private final class FrameThumbnails {
    static let shared = FrameThumbnails()

    private struct Key: Hashable {
        var profile: DeviceProfile
        var finish: DeviceFinish
        var screenHeight: Int
    }

    private var images: [Key: CGImage] = [:]

    func image(of profile: DeviceProfile, finish: DeviceFinish, screenHeight: Int) -> CGImage? {
        let key = Key(profile: profile, finish: finish, screenHeight: screenHeight)
        if let cached = images[key] { return cached }
        guard profile.problems.isEmpty,
              let image = FrameCompositor.thumbnail(of: profile, finish: finish, screenHeight: screenHeight) else { return nil }
        if images.count >= 200 { images.removeAll() }
        images[key] = image
        return image
    }
}

/// Settings > Devices: every frame FrameCast can draw, shown as the frame itself, with the model
/// and colour tools that the inspector keeps in its ⋯ menu.
struct DeviceLibrarySettings: View {
    @ObservedObject private var store = DeviceCatalogStore.shared
    @AppStorage("deviceLibraryKind") private var kind: DeviceKind = .iPhone
    @State private var selectedID: String?
    /// The colour shown on the big frame. It is only a preview; each device keeps its own in the inspector.
    @State private var shownFinishID: String?
    @State private var editor: ModelEditorRequest?
    @State private var modelToRemove: DeviceProfile?
    @State private var addingFinish = false
    @State private var notice: String?

    private var customModels: [DeviceProfile] {
        store.addedModels.filter { DeviceKind($0.family) == kind }
    }
    private var builtInModels: [DeviceProfile] {
        store.catalog.models(of: kind).filter { store.isBuiltIn($0.id) }
    }
    private var selected: DeviceProfile? {
        selectedID.flatMap(store.catalog.model(id:)).flatMap { DeviceKind($0.family) == kind ? $0 : nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                modelList
                    .frame(width: 240)
                Divider()
                if let selected {
                    detail(for: selected)
                } else {
                    Text("Choose a model")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            catalogBar
        }
        .frame(width: 740, height: 560)
        .onAppear { selectFirstIfNeeded() }
        .onChange(of: kind) { _, _ in selectFirstIfNeeded() }
        .onChange(of: store.catalog) { _, _ in selectFirstIfNeeded() }
        .onChange(of: selectedID) { _, _ in shownFinishID = nil }
        .sheet(item: $editor) { request in
            ModelEditor(request: request, finish: finish(for: request.model)) { saved in
                kind = DeviceKind(saved.family)
                selectedID = saved.id
            }
        }
        .sheet(isPresented: $addingFinish) {
            FinishEditor(startingWith: selected.map(finish(for:)) ?? store.finish(saved: nil)) { added in
                shownFinishID = added.id
            }
        }
        .confirmationDialog(modelToRemove.map(removeTitle(for:)) ?? "", isPresented: Binding(
            get: { modelToRemove != nil }, set: { if !$0 { modelToRemove = nil } }
        ), presenting: modelToRemove) { model in
            Button(store.isBuiltIn(model.id) ? "Revert" : "Delete", role: .destructive) { remove(model) }
        } message: { model in
            Text(store.isBuiltIn(model.id)
                 ? "Your changes to this model are discarded."
                 : "The model is removed from your catalog. This can't be undone.")
        }
    }

    // MARK: List

    private var modelList: some View {
        VStack(spacing: 0) {
            DeviceKindSwitch(selection: kind) { kind = $0 }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 6)
            List(selection: $selectedID) {
                Section("Your models") {
                    if customModels.isEmpty {
                        // New Custom Model… below says how to make one.
                        Text("None yet")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                    ForEach(customModels) { model in row(model).tag(model.id) }
                }
                Section("Built-in") {
                    ForEach(builtInModels) { model in row(model).tag(model.id) }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            Divider()
            Button {
                if let selected { editor = .copy(of: selected) }
            } label: {
                Label("New Custom Model…", systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .disabled(selected == nil)
            .help(selected.map { "Make a model of your own, starting from \($0.name)" } ?? "")
            .padding(10)
        }
    }

    private func row(_ model: DeviceProfile) -> some View {
        HStack(spacing: 9) {
            Group {
                if let image = FrameThumbnails.shared.image(of: model, finish: finish(for: model), screenHeight: 96) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "iphone.slash").foregroundStyle(.tertiary)
                }
            }
            .frame(width: 26, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                // Catalog names can be long ("iPad Pro 11-inch / iPad Air 11-inch (M2)"), so they wrap.
                Text(model.name)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                // A built-in model the catalog file changes still sits with the built-in ones.
                if store.isBuiltIn(model.id) && store.isUserModel(model.id) {
                    Text("Edited").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 1)
    }

    // MARK: Detail

    private func detail(for model: DeviceProfile) -> some View {
        let finish = shownFinish(for: model)
        return HStack(spacing: 0) {
            Group {
                if let image = FrameThumbnails.shared.image(of: model, finish: finish, screenHeight: 860) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .accessibilityLabel("\(model.name) frame in \(finish.name)")
                } else {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 40))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(10)
            .frame(width: 200)
            .frame(maxHeight: .infinity)
            .background(.quaternary.opacity(0.5))
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heading(for: model)
                    colours(for: model, shown: finish)
                    Divider()
                    actions(for: model)
                    if let notice {
                        Text(notice).font(.callout).foregroundStyle(.red)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func heading(for model: DeviceProfile) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Text(model.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                if isCustom(model) { badge("Custom", tinted: true) }
                else if store.isUserModel(model.id) { badge("Edited", tinted: true) }
                else { badge("Built-in", tinted: false) }
            }
            Text(facts(for: model).joined(separator: "  ·  "))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func badge(_ text: String, tinted: Bool) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(tinted ? AnyShapeStyle(Color.accentColor.opacity(0.2)) : AnyShapeStyle(.quaternary), in: Capsule())
            .foregroundStyle(tinted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
    }

    /// The numbers a frame is recognised and drawn by, in the words Apple's tech specs use.
    private func facts(for model: DeviceProfile) -> [String] {
        var facts = ["\(model.pixelWidth) × \(model.pixelHeight) px",
                     "\(model.ppi.formatted(.number.precision(.fractionLength(0...1)))) ppi"]
        switch (model.cutout?.shape, model.buttons) {
        case (.island?, _): facts.append("Dynamic Island")
        case (.notch?, _): facts.append("Notch")
        case (nil, .classicPhone): facts.append("Home button")
        case (nil, _): break
        }
        return facts
    }

    private func colours(for model: DeviceProfile, shown: DeviceFinish) -> some View {
        let added = store.addedFinishes
        return VStack(alignment: .leading, spacing: 8) {
            Text("Colours").font(.headline)
            LeadingFlow(spacing: 5) {
                ForEach(store.finishes(for: model)) { item in swatch(item, selected: item.id == shown.id) }
                Button { addingFinish = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .padding(3)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.3),
                                                       style: StrokeStyle(lineWidth: 1, dash: [2, 2])))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Add a colour")
                .accessibilityLabel("Add a colour")
            }
            HStack(spacing: 8) {
                Text(shown.name)
                Text(shown.hex).font(.callout.monospaced()).foregroundStyle(.secondary)
                if added.contains(where: { $0.id == shown.id }) {
                    Button("Delete Colour") { removeFinish(shown) }
                        .controlSize(.small)
                }
            }
            Text("Click a colour to see it on the frame. Use + to add your own from a hex code; it's then offered for every model.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func swatch(_ item: DeviceFinish, selected: Bool) -> some View {
        Button { shownFinishID = item.id } label: {
            Circle()
                .fill(Color(nsColor: item.nsColor).gradient)
                .frame(width: 20, height: 20)
                .padding(3)
                .overlay(Circle().strokeBorder(selected ? Color.primary : Color.primary.opacity(0.15),
                                               lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .help(item.name)
        .accessibilityLabel(item.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func actions(for model: DeviceProfile) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if isCustom(model) {
                Text("\(store.baseModel(for: model).map { "Made from \($0.name)." } ?? "Made by you.") Pick it from the Model menu in the inspector, under Custom.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Edit Measurements…") { editor = ModelEditorRequest(model: model, isNew: false) }
                        .buttonStyle(.borderedProminent)
                    Button("Delete…") { modelToRemove = model }
                }
            } else {
                Text(store.isUserModel(model.id)
                     ? "Your catalog file changes this built-in model. Revert it to get Apple's measurements back."
                     : "Built-in models match the real device, so their measurements stay as they are. To change the border, corners, Dynamic Island or buttons, or to add a device FrameCast doesn't have, make a custom copy.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Make a Custom Copy…") { editor = .copy(of: model) }
                        .buttonStyle(.borderedProminent)
                    if store.isUserModel(model.id) {
                        Button("Revert to Built-in…") { modelToRemove = model }
                    }
                }
            }
        }
    }

    // MARK: Catalog file

    private var catalogBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text")
                .font(.title3)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                if let error = store.loadError {
                    Text("Your catalog file could not be read, so only built-in models are shown.")
                    Text(error).font(.callout).foregroundStyle(.red).lineLimit(2)
                } else {
                    Text("Your models and colours are saved in DeviceCatalog.json.")
                    Text("It's plain text, so you can edit it by hand or share it.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button("Show in Finder") { store.revealFile() }
            Button("Reload") { store.reload() }
                .help("Read the file again after editing it by hand")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Helpers

    private func isCustom(_ model: DeviceProfile) -> Bool {
        store.isUserModel(model.id) && !store.isBuiltIn(model.id)
    }

    /// A model's lead colour, which is how the list shows it.
    private func finish(for model: DeviceProfile) -> DeviceFinish {
        store.finishes(for: model).first ?? store.finish(saved: nil)
    }

    private func shownFinish(for model: DeviceProfile) -> DeviceFinish {
        store.finishes(for: model).first { $0.id == shownFinishID } ?? finish(for: model)
    }

    private func selectFirstIfNeeded() {
        if selected == nil { selectedID = (customModels + builtInModels).first?.id }
    }

    private func removeTitle(for model: DeviceProfile) -> String {
        store.isBuiltIn(model.id) ? "Revert \(model.name) to Built-in" : "Delete \(model.name)"
    }

    private func remove(_ model: DeviceProfile) {
        do {
            try store.removeModel(id: model.id)
            notice = nil
        } catch {
            notice = "Could not change the catalog: \(error.localizedDescription)"
        }
    }

    private func removeFinish(_ finish: DeviceFinish) {
        do {
            try store.removeFinish(id: finish.id)
            shownFinishID = nil
            notice = nil
        } catch {
            notice = "Could not change the catalog: \(error.localizedDescription)"
        }
    }
}

/// Rows that wrap to the offered width, starting from the leading edge.
private struct LeadingFlow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(fitting: proposal.width ?? .infinity, subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(fitting: bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(fitting width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return frames
    }
}
