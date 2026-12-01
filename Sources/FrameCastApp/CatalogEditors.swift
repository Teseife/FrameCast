import AppKit
import SwiftUI

/// What the model editor sheet starts from.
struct ModelEditorRequest: Identifiable {
    var model: DeviceProfile
    /// New models get a fresh ID when saved; otherwise the model with this ID is replaced.
    var isNew: Bool
    var id: String { (isNew ? "new-" : "edit-") + model.id }

    /// A new custom model that starts as a copy of `model` and can be reset to it.
    static func copy(of model: DeviceProfile) -> ModelEditorRequest {
        var copy = model
        copy.name = model.isGeneric ? "My \(model.family.rawValue)" : model.name
        copy.basedOn = model.isGeneric ? nil : model.id
        return ModelEditorRequest(model: copy, isNew: true)
    }
}

/// One measurement the model editor can explain by pointing at it on the preview.
enum FramePart: String {
    case resolution, scale, density, screenCorner, border, band, chin
    case cutout, cutoutTop, cutoutCorner, buttons, actionButton, cameraControl

    var title: String {
        switch self {
        case .resolution: return "Resolution"
        case .scale: return "Scale"
        case .density: return "Pixel density"
        case .screenCorner: return "Display corner radius"
        case .border: return "Border"
        case .band: return "Metal band"
        case .chin: return "Chin"
        case .cutout: return "Dynamic Island or notch"
        case .cutoutTop: return "Distance from top"
        case .cutoutCorner: return "Island or notch corner radius"
        case .buttons: return "Buttons"
        case .actionButton: return "Action button"
        case .cameraControl: return "Camera Control"
        }
    }

    var detail: String {
        switch self {
        case .resolution: return "The display's size in pixels, as in Apple's tech specs. FrameCast uses it to recognise the device automatically."
        case .scale: return "How many pixels make one point: 3 on recent iPhones, 2 on iPads and older iPhones. Every other size here is in points."
        case .density: return "Pixels per inch of the real display. Only True size uses it, to show the device life-size on your screen."
        case .screenCorner: return "How rounded the display's corners are. 0 for square-cornered home-button screens."
        case .border: return "From the edge of the display to the outside of the body, including the metal band."
        case .band: return "The coloured edge around the body, drawn in the finish. It is part of the border."
        case .chin: return "Extra space above and below the display on home-button devices. 0 on Face ID models."
        case .cutout: return "The black shape at the top of the display. Width and height are in points."
        case .cutoutTop: return "The gap between the top of the display and the Dynamic Island. A notch always touches the top."
        case .cutoutCorner: return "How round its corners are. Leave it empty for a full pill or the usual notch curve."
        case .buttons: return "Which buttons are drawn on the sides of the body."
        case .actionButton: return "The short button above the volume buttons that replaced the mute switch."
        case .cameraControl: return "The button low on the right side of iPhone 16 and later."
        }
    }
}

/// Edits the numbers a code-drawn frame is built from, with a live preview. The ? next to a value
/// points at that part of the preview while hovered, or until clicked again.
struct ModelEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = DeviceCatalogStore.shared
    let request: ModelEditorRequest
    let finish: DeviceFinish
    let onSave: (DeviceProfile) -> Void

    @State private var model: DeviceProfile
    @State private var pixelWidth: Double
    @State private var pixelHeight: Double
    @State private var error: String?
    @State private var hoveredPart: FramePart?
    @State private var pinnedPart: FramePart?

    init(request: ModelEditorRequest, finish: DeviceFinish, onSave: @escaping (DeviceProfile) -> Void) {
        self.request = request
        self.finish = finish
        self.onSave = onSave
        _model = State(initialValue: request.model)
        _pixelWidth = State(initialValue: Double(request.model.pixelWidth))
        _pixelHeight = State(initialValue: Double(request.model.pixelHeight))
    }

    private var draft: DeviceProfile {
        var draft = model
        draft.setPixelSize(width: Int(pixelWidth.rounded()), height: Int(pixelHeight.rounded()))
        return draft
    }

    private var title: String { request.isNew ? "New Custom Model" : "Edit Custom Model" }
    private var base: DeviceProfile? { store.baseModel(for: draft) }
    private var shownPart: FramePart? { hoveredPart ?? pinnedPart }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                FramePreview(profile: draft, finish: finish, part: shownPart)
                    .frame(width: 270)
                    .frame(maxHeight: .infinity)
                    .background(.quaternary.opacity(0.5))
                form
            }
            Divider()
            HStack {
                if let base {
                    Button("Reset to \(base.name)") { reset(to: base) }
                        .help("Put every measurement back to \(base.name)'s. Your name for the model stays.")
                }
                if let error {
                    Text(error).foregroundStyle(.red).font(.callout).lineLimit(2)
                } else if let problem = draft.problems.first {
                    Text(problem).foregroundStyle(.secondary).font(.callout).lineLimit(2)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.problems.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 800, height: 680)
    }

    private var form: some View {
        Form {
            Section {
                TextField("Name", text: $model.name)
                Picker("Family", selection: $model.family) {
                    ForEach(DeviceProfile.Family.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                HStack(spacing: 6) {
                    Text(title)
                    Text("Custom")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.2), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
            }

            Section {
                LabeledContent {
                    HStack(spacing: 6) {
                        NumberField(title: "Width", value: $pixelWidth, step: 1, unit: nil, wholeNumbers: true)
                        Text("×").foregroundStyle(.secondary)
                        NumberField(title: "Height", value: $pixelHeight, step: 1, unit: "px", wholeNumbers: true)
                    }
                } label: { label("Resolution", .resolution) }
                number("Scale", .scale, $model.scale, step: 1, unit: "×")
                number("Pixel density", .density, $model.ppi, step: 1, unit: "ppi")
                number("Corner radius", .screenCorner, $model.cornerRadius, step: 0.5, unit: "pt")
            } header: {
                Text("Display")
            }

            Section {
                number("Border", .border, $model.border, step: 0.1, unit: "pt")
                number("Metal band", .band, $model.band, step: 0.1, unit: "pt")
                number("Chin", .chin, $model.chin, step: 0.5, unit: "pt")
            } header: {
                Text("Body")
            }

            Section {
                Picker(selection: cutoutShape) {
                    Text("None").tag(DeviceProfile.Cutout.Shape?.none)
                    Text("Dynamic Island").tag(DeviceProfile.Cutout.Shape?.some(.island))
                    Text("Notch").tag(DeviceProfile.Cutout.Shape?.some(.notch))
                } label: { label("Shape", .cutout) }
                if let shape = model.cutout?.shape {
                    number("Width", .cutout, cutoutValue(\.width), step: 0.5, unit: "pt")
                    number("Height", .cutout, cutoutValue(\.height), step: 0.5, unit: "pt")
                    if shape == .island {
                        number("Distance from top", .cutoutTop, cutoutValue(\.top), step: 0.1, unit: "pt")
                    }
                    LabeledContent {
                        HStack(spacing: 4) {
                            TextField("Corner radius", value: cutoutRadius, format: .number, prompt: Text("Auto"))
                                .labelsHidden()
                                .multilineTextAlignment(.trailing)
                                .frame(width: 70)
                            Text("pt").foregroundStyle(.secondary).frame(width: 26, alignment: .leading)
                        }
                    } label: { label("Corner radius", .cutoutCorner) }
                }
            } header: {
                Text("Dynamic Island or notch")
            } footer: {
                Text("Sizes are in points, like Apple's specifications: pixels divided by the scale. Use the arrow keys or the steppers to nudge a value; hold Shift for bigger steps.")
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker(selection: buttonLayout) {
                    Text("Face ID iPhone").tag(0)
                    Text("Home-button iPhone").tag(1)
                    Text("iPad").tag(2)
                } label: { label("Layout", .buttons) }
                if case let .phone(actionButton, cameraControl) = model.buttons {
                    Toggle(isOn: Binding(
                        get: { actionButton },
                        set: { model.buttons = .phone(actionButton: $0, cameraControl: cameraControl) })) {
                        label("Action button", .actionButton)
                    }
                    Toggle(isOn: Binding(
                        get: { cameraControl },
                        set: { model.buttons = .phone(actionButton: actionButton, cameraControl: $0) })) {
                        label("Camera Control", .cameraControl)
                    }
                }
            } header: {
                Text("Buttons")
            }
        }
        .formStyle(.grouped)
    }

    private func label(_ title: String, _ part: FramePart) -> some View {
        HStack(spacing: 5) {
            Text(title)
            Button {
                pinnedPart = pinnedPart == part ? nil : part
            } label: {
                Image(systemName: pinnedPart == part ? "questionmark.circle.fill" : "questionmark.circle")
                    .foregroundStyle(shownPart == part ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .onHover { inside in
                if inside { hoveredPart = part } else if hoveredPart == part { hoveredPart = nil }
            }
            .help("Show \(part.title.lowercased()) on the preview")
            .accessibilityLabel("Explain \(part.title)")
        }
    }

    private func number(_ title: String, _ part: FramePart, _ value: Binding<Double>, step: Double,
                        unit: String) -> some View {
        LabeledContent {
            NumberField(title: title, value: value, step: step, unit: unit)
        } label: { label(title, part) }
    }

    private var cutoutShape: Binding<DeviceProfile.Cutout.Shape?> {
        Binding(get: { model.cutout?.shape }, set: { shape in
            switch shape {
            case nil: model.cutout = nil
            case .some(let shape) where model.cutout != nil: model.cutout?.shape = shape
            case .some(.island): model.cutout = .init(shape: .island, width: 125, height: 37, top: 14)
            case .some(.notch): model.cutout = .init(shape: .notch, width: 162, height: 33)
            }
        })
    }

    private func cutoutValue(_ key: WritableKeyPath<DeviceProfile.Cutout, Double>) -> Binding<Double> {
        Binding(get: { model.cutout?[keyPath: key] ?? 0 }, set: { model.cutout?[keyPath: key] = $0 })
    }

    private var cutoutRadius: Binding<Double?> {
        Binding(get: { model.cutout?.cornerRadius }, set: { model.cutout?.cornerRadius = $0 })
    }

    private var buttonLayout: Binding<Int> {
        Binding(get: {
            switch model.buttons {
            case .phone: return 0
            case .classicPhone: return 1
            case .tablet: return 2
            }
        }, set: { layout in
            model.buttons = layout == 0 ? .phone(actionButton: true, cameraControl: false)
                : layout == 1 ? .classicPhone : .tablet
        })
    }

    /// Every measurement from `base`; the name and identity stay this model's.
    private func reset(to base: DeviceProfile) {
        var next = base
        next.id = model.id
        next.name = model.name
        next.basedOn = model.basedOn ?? base.id
        model = next
        pixelWidth = Double(base.pixelWidth)
        pixelHeight = Double(base.pixelHeight)
    }

    private func save() {
        var saved = draft
        saved.name = saved.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if request.isNew { saved.id = store.newModelID(for: saved.name) }
        do {
            try store.save(saved)
            onSave(saved)
            dismiss()
        } catch {
            self.error = "Could not save: \(error.localizedDescription)"
        }
    }
}

/// A number with small up and down buttons. They and the arrow keys nudge it by `step`;
/// with Shift, by ten steps.
private struct NumberField: View {
    let title: String
    @Binding var value: Double
    let step: Double
    let unit: String?
    var wholeNumbers = false

    var body: some View {
        HStack(spacing: 2) {
            TextField(title, value: rounded, format: .number.grouping(.never).precision(.fractionLength(0...2)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: wholeNumbers ? 58 : 60)
                .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                    let steps: Double = press.modifiers.contains(.shift) ? 10 : 1
                    nudge(press.key == .upArrow ? steps : -steps)
                    return .handled
                }
            VStack(spacing: 0) {
                nudgeButton("chevron.up", "Increase \(title)", 1)
                nudgeButton("chevron.down", "Decrease \(title)", -1)
            }
            if let unit {
                Text(unit).foregroundStyle(.secondary).frame(width: 26, alignment: .leading)
            }
        }
    }

    /// Keeps stepper arithmetic from saving values like 14.299999.
    private var rounded: Binding<Double> {
        Binding(get: { value }, set: { value = wholeNumbers ? $0.rounded() : ($0 * 100).rounded() / 100 })
    }

    private func nudgeButton(_ symbol: String, _ label: String, _ direction: Double) -> some View {
        Button {
            nudge(NSEvent.modifierFlags.contains(.shift) ? direction * 10 : direction)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .bold))
                .frame(width: 16, height: 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }

    private func nudge(_ steps: Double) {
        rounded.wrappedValue = max(0, value + steps * step)
    }
}

/// The frame being edited, with an optional pointer to one part and its explanation underneath.
private struct FramePreview: View {
    let profile: DeviceProfile
    let finish: DeviceFinish
    let part: FramePart?

    var body: some View {
        let valid = profile.problems.isEmpty
        let layout = FrameLayout(profile: profile, style: .device)
        let settings = RenderSettings(profile: profile, customFrame: nil,
                                      appearance: FrameAppearance(style: .device, finish: finish, showCutout: true),
                                      backdrop: .transparent, padding: 0)
        let image = valid ? FrameCompositor.preview(settings) : nil
        GeometryReader { geometry in
            let captionHeight: CGFloat = part == nil ? 0 : 84
            let area = CGRect(x: 18, y: 18, width: geometry.size.width - 36,
                              height: geometry.size.height - 36 - captionHeight)
            let canvas = layout.canvasSize
            let scale = min(area.width / canvas.width, area.height / canvas.height)
            let origin = CGPoint(x: area.midX - canvas.width * scale / 2, y: area.midY - canvas.height * scale / 2)
            let map = { (rect: CGRect) in
                CGRect(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale,
                       width: rect.width * scale, height: rect.height * scale)
            }
            ZStack(alignment: .topLeading) {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: canvas.width * scale, height: canvas.height * scale)
                        .offset(x: origin.x, y: origin.y)
                } else {
                    Image(systemName: "iphone.slash")
                        .font(.system(size: 40))
                        .foregroundStyle(.tertiary)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                if let part, valid {
                    let callout = Self.callout(for: part, layout: layout, profile: profile, map: map)
                    let caption = CGRect(x: 14, y: geometry.size.height - captionHeight - 6,
                                         width: geometry.size.width - 28, height: captionHeight)
                    callout.shape
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .shadow(color: .black.opacity(0.5), radius: 2)
                    let tag = Self.tagCentre(for: callout.anchor, in: geometry.size, avoiding: caption)
                    Self.arrow(from: tag, to: callout.anchor)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .shadow(color: .black.opacity(0.5), radius: 1.5)
                    Text(part.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor, in: Capsule())
                        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                        .position(tag)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(callout.note ?? part.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(width: caption.width, alignment: .topLeading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.6)))
                    .offset(x: caption.minX, y: caption.minY)
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: part)
    }

    /// Where the name tag goes: about 70 points from the part, towards the middle of the preview,
    /// kept inside the view and clear of the explanation.
    private static func tagCentre(for anchor: CGPoint, in size: CGSize, avoiding caption: CGRect) -> CGPoint {
        let centre = CGPoint(x: size.width / 2, y: (size.height - caption.height) / 2)
        var dx = centre.x - anchor.x, dy = centre.y - anchor.y
        let length = max(1, (dx * dx + dy * dy).squareRoot())
        dx /= length
        dy /= length
        // Mostly vertical offsets read better on a tall phone.
        let point = CGPoint(x: anchor.x + dx * 40, y: anchor.y + (dy >= 0 ? 1 : -1) * 64)
        return CGPoint(x: min(max(point.x, 70), size.width - 70),
                       y: min(max(point.y, 16), caption.minY - 16))
    }

    /// A line from the tag to the part, with an arrowhead at the part.
    private static func arrow(from start: CGPoint, to end: CGPoint) -> Path {
        var path = Path()
        let dx = end.x - start.x, dy = end.y - start.y
        let length = max(1, (dx * dx + dy * dy).squareRoot())
        // Start at the tag's edge rather than under the text.
        let from = CGPoint(x: start.x + dx / length * 11, y: start.y + dy / length * 11)
        path.move(to: from)
        path.addLine(to: end)
        let angle = atan2(dy, dx)
        for side in [-1.0, 1.0] {
            let wing = angle + .pi + side * .pi / 7
            path.move(to: end)
            path.addLine(to: CGPoint(x: end.x + cos(wing) * 7, y: end.y + sin(wing) * 7))
        }
        return path
    }

    private struct Callout {
        var shape: Path
        var anchor: CGPoint
        /// Replaces the usual explanation when the part isn't on this model.
        var note: String?
    }

    /// Outlines or measurement lines for `part`, in view coordinates.
    private static func callout(for part: FramePart, layout: FrameLayout, profile: DeviceProfile,
                                map: (CGRect) -> CGRect) -> Callout {
        let screen = map(layout.screen.rect)
        let body = layout.body.map { map($0.rect) } ?? screen
        let glass = layout.glass.map { map($0.rect) } ?? screen
        let unit = screen.width / max(1, layout.screen.rect.width)
        func outline(_ rect: CGRect, radius: Double) -> Path {
            Path(roundedRect: rect, cornerRadius: min(radius * unit, min(rect.width, rect.height) / 2), style: .continuous)
        }
        /// A dimension line with end ticks.
        func measure(_ from: CGPoint, _ to: CGPoint) -> Path {
            var path = Path()
            path.move(to: from)
            path.addLine(to: to)
            let horizontal = abs(to.x - from.x) > abs(to.y - from.y)
            for end in [from, to] {
                path.move(to: horizontal ? CGPoint(x: end.x, y: end.y - 5) : CGPoint(x: end.x - 5, y: end.y))
                path.addLine(to: horizontal ? CGPoint(x: end.x, y: end.y + 5) : CGPoint(x: end.x + 5, y: end.y))
            }
            return path
        }
        let middle = CGPoint(x: screen.midX, y: screen.midY)

        switch part {
        case .resolution, .scale, .density:
            let note: String?
            switch part {
            case .scale:
                note = "\(part.detail) Here: \(Int(layout.screen.rect.width)) px ÷ \(profile.scale.formatted()) = \((Double(profile.pixelWidth) / profile.scale).formatted(.number.precision(.fractionLength(0...1)))) pt wide."
            case .resolution:
                note = "\(part.detail) Here: \(profile.pixelWidth) × \(profile.pixelHeight) px."
            default:
                note = nil
            }
            return Callout(shape: outline(screen, radius: layout.screen.radius), anchor: middle, note: note)
        case .screenCorner:
            let size = max(14, layout.screen.radius * unit * 1.4)
            let corner = CGRect(x: screen.minX, y: screen.minY, width: size, height: size)
            var path = Path()
            let r = layout.screen.radius * unit
            path.move(to: CGPoint(x: screen.minX, y: screen.minY + size))
            path.addLine(to: CGPoint(x: screen.minX, y: screen.minY + r))
            path.addQuadCurve(to: CGPoint(x: screen.minX + r, y: screen.minY), control: CGPoint(x: screen.minX, y: screen.minY))
            path.addLine(to: CGPoint(x: screen.minX + size, y: screen.minY))
            return Callout(shape: path, anchor: CGPoint(x: corner.minX + r * 0.3, y: corner.minY + r * 0.3))
        case .border:
            let y = screen.midY
            return Callout(shape: measure(CGPoint(x: body.minX, y: y), CGPoint(x: screen.minX, y: y)),
                           anchor: CGPoint(x: (body.minX + screen.minX) / 2, y: y))
        case .band:
            var path = outline(body, radius: layout.body?.radius ?? 0)
            path.addPath(outline(glass, radius: layout.glass?.radius ?? 0))
            return Callout(shape: path, anchor: CGPoint(x: body.maxX - (glass.minX - body.minX) / 2, y: body.midY))
        case .chin:
            guard profile.chin > 0 else {
                return Callout(shape: Path(), anchor: CGPoint(x: screen.midX, y: screen.maxY),
                               note: "\(part.detail) This model has none.")
            }
            let x = screen.midX + screen.width * 0.3
            return Callout(shape: measure(CGPoint(x: x, y: screen.maxY), CGPoint(x: x, y: screen.maxY + profile.chin * profile.scale * unit)),
                           anchor: CGPoint(x: x, y: screen.maxY + profile.chin * profile.scale * unit / 2))
        case .cutout, .cutoutTop, .cutoutCorner:
            guard let box = layout.cutout else {
                return Callout(shape: Path(), anchor: CGPoint(x: screen.midX, y: screen.minY),
                               note: "\(part.detail) This model has none.")
            }
            // A notch extends above the display; only the part over the screen is visible.
            let rect = map(box.rect).intersection(screen)
            switch part {
            case .cutoutTop:
                let x = rect.maxX + 8
                return Callout(shape: measure(CGPoint(x: x, y: screen.minY), CGPoint(x: x, y: rect.minY)),
                               anchor: CGPoint(x: x, y: (screen.minY + rect.minY) / 2),
                               note: profile.cutout?.shape == .notch ? "A notch always touches the top of the display." : nil)
            case .cutoutCorner:
                let r = box.radius * unit
                var path = Path()
                path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r + 3,
                            startAngle: .degrees(-10), endAngle: .degrees(100), clockwise: false)
                return Callout(shape: path, anchor: CGPoint(x: rect.maxX - r * 0.3, y: rect.maxY - r * 0.3))
            default:
                let padded = rect.insetBy(dx: -3, dy: -3)
                return Callout(shape: Path(roundedRect: padded, cornerRadius: min(padded.height / 2, box.radius * unit + 3)),
                               anchor: CGPoint(x: padded.midX, y: padded.maxY))
            }
        case .buttons, .actionButton, .cameraControl:
            let all = layout.buttons.map { map($0.rect).insetBy(dx: -2, dy: -2) }
            var chosen = all
            var note: String?
            if case let .phone(actionButton, cameraControl) = profile.buttons {
                if part == .actionButton {
                    chosen = Array(all.prefix(1))
                    if !actionButton { note = "Off: a mute switch is drawn in its place." }
                } else if part == .cameraControl {
                    chosen = cameraControl ? Array(all.suffix(1)) : []
                    if !cameraControl { note = "\(part.detail) Turned off for this model." }
                }
            }
            var path = Path()
            for rect in chosen { path.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2)) }
            let anchor = chosen.first.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: body.maxX, y: body.midY)
            return Callout(shape: path, anchor: anchor, note: note.map { part == .actionButton ? "\(part.detail) \($0)" : $0 })
        }
    }
}

/// Adds a named body colour. Paste the maker's hex code, or use the system colour panel's eyedropper to
/// pick one from any photo on screen; the two stay in step.
struct FinishEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = DeviceCatalogStore.shared
    let onAdd: (DeviceFinish) -> Void

    @State private var name = ""
    @State private var color: Color
    @State private var hexText: String
    @State private var error: String?

    init(startingWith finish: DeviceFinish, onAdd: @escaping (DeviceFinish) -> Void) {
        self.onAdd = onAdd
        _color = State(initialValue: Color(nsColor: finish.nsColor))
        _hexText = State(initialValue: finish.hex)
    }

    private var pickedHex: String { DeviceFinish(id: "", name: "", color: NSColor(color)).hex }
    private var typedHex: String? { DeviceFinish.normalizedHex(hexText) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Colour").font(.headline)
            Form {
                TextField("Name", text: $name, prompt: Text("Sunset orange"))
                ColorPicker("Colour", selection: $color, supportsOpacity: false)
                TextField("Hex", text: $hexText, prompt: Text("#1F2A44"))
                    .font(.body.monospaced())
                    .autocorrectionDisabled()
                    .onSubmit { if let typedHex { hexText = typedHex } }
            }
            .onChange(of: hexText) { _, _ in
                guard let typedHex, typedHex != pickedHex,
                      let finish = DeviceFinish(id: "", name: "", hex: typedHex) else { return }
                color = Color(nsColor: finish.nsColor)
            }
            .onChange(of: color) { _, _ in
                if typedHex != pickedHex { hexText = pickedHex }
            }
            Group {
                if typedHex == nil {
                    Text("Enter six hex digits, like #1F2A44.")
                        .foregroundStyle(.red)
                } else {
                    Text("Paste the hex code from the maker's colour spec, or use the eyedropper in the colour window to pick it from a product photo. The colour is offered for every model.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(typedHex == nil)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onDisappear { NSColorPanel.shared.close() }
    }

    private func add() {
        do {
            let finish = try store.addFinish(name: name, color: NSColor(color))
            onAdd(finish)
            dismiss()
        } catch {
            self.error = "Could not save: \(error.localizedDescription)"
        }
    }
}

/// Lays its children out in rows that wrap to the offered width, aligned to the trailing edge.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(fitting: proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(fitting: bounds.width, subviews) {
            var x = bounds.maxX - row.width
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(fitting width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width && !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
