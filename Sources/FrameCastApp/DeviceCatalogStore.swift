import AppKit
import Foundation

/// The built-in catalog merged with the user's own, which lives in
/// `~/Library/Application Support/FrameCast/DeviceCatalog.json`. Models and finishes added in the
/// app are saved there, and people can edit the file by hand to add a device or colour.
final class DeviceCatalogStore: ObservableObject {
    static let shared = DeviceCatalogStore()

    /// Built-in plus user entries. Use this for everything that draws or matches a model.
    @Published private(set) var catalog: DeviceCatalog
    /// Only what the user file holds.
    @Published private(set) var user = DeviceCatalog()
    /// Why the user file could not be read, if it couldn't. The built-in catalog is used meanwhile.
    @Published private(set) var loadError: String?

    let bundled: DeviceCatalog
    let fileURL: URL

    init(bundled: DeviceCatalog = .bundled, fileURL: URL = DeviceCatalogStore.defaultFileURL) {
        self.bundled = bundled
        self.fileURL = fileURL
        catalog = bundled
        reload()
    }

    static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("FrameCast/DeviceCatalog.json")
    }

    func reload() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            apply(DeviceCatalog(), error: nil)
            return
        }
        do {
            apply(try DeviceCatalog.decode(Data(contentsOf: fileURL)), error: nil)
        } catch {
            apply(DeviceCatalog(), error: Self.describe(error))
        }
    }

    // MARK: Models

    func isUserModel(_ id: String) -> Bool { user.models.contains { $0.id == id } }
    func isBuiltIn(_ id: String) -> Bool { bundled.model(id: id) != nil }
    /// Models the user added, as opposed to built-in ones they changed.
    var addedModels: [DeviceProfile] { user.models.filter { !isBuiltIn($0.id) } }

    /// Adds the model, or replaces the user's or built-in model with the same ID.
    func save(_ model: DeviceProfile) throws {
        var next = user
        if let index = next.models.firstIndex(where: { $0.id == model.id }) {
            next.models[index] = model
        } else {
            next.models.insert(model, at: 0)
        }
        try write(next)
    }

    /// What a custom model resets to: the model it was made from, or for models saved before that
    /// was recorded, the built-in model with the same screen.
    func baseModel(for model: DeviceProfile) -> DeviceProfile? {
        let base = model.basedOn.flatMap { catalog.model(id: $0) }
            ?? bundled.match(width: model.pixelWidth, height: model.pixelHeight)
        return base?.id == model.id ? nil : base
    }

    /// Deletes an added model, or puts a changed built-in model back the way it shipped.
    func removeModel(id: String) throws {
        var next = user
        next.models.removeAll { $0.id == id }
        try write(next)
    }

    /// A fresh ID based on `name`, unique in the merged catalog.
    func newModelID(for name: String) -> String {
        uniqueID(base: "custom-" + Self.slug(name, fallback: "model")) { catalog.model(id: $0) != nil }
    }

    // MARK: Finishes

    /// Colours the user added, offered for every model.
    var addedFinishes: [DeviceFinish] {
        user.finishes.filter { finish in !bundled.finishes.contains { $0.id == finish.id } }
    }

    /// Saves a new colour and returns it with its ID.
    @discardableResult
    func addFinish(name: String, color: NSColor) throws -> DeviceFinish {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmed.isEmpty ? "Custom" : trimmed
        let id = uniqueID(base: "custom-" + Self.slug(title, fallback: "colour")) { catalog.finish(id: $0) != nil }
        let finish = DeviceFinish(id: id, name: title, color: color)
        var next = user
        next.finishes.append(finish)
        try write(next)
        return finish
    }

    func removeFinish(id: String) throws {
        var next = user
        next.finishes.removeAll { $0.id == id }
        try write(next)
    }

    /// The finishes to offer for `profile`: its own colours, then the user's.
    func finishes(for profile: DeviceProfile) -> [DeviceFinish] {
        let own = catalog.finishes(for: profile)
        return own + addedFinishes.filter { added in !own.contains { $0.id == added.id } }
    }

    /// The saved finish, or the default one when nothing is saved or it was deleted.
    func finish(saved id: String?) -> DeviceFinish {
        if let id, let finish = catalog.finish(id: id) { return finish }
        return catalog.finish(id: DeviceCatalog.defaultFinishID)
            ?? DeviceFinish(id: DeviceCatalog.defaultFinishID, name: "Black", red: 0.2, green: 0.2, blue: 0.215)
    }

    // MARK: File

    /// Shows the user file in Finder, creating an empty one first so there is something to edit.
    func revealFile() {
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? write(user)
        }
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    private func write(_ next: DeviceCatalog) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A file that failed to load holds someone's hand edits; keep it rather than overwrite it.
        if loadError != nil, FileManager.default.fileExists(atPath: fileURL.path) {
            let backup = fileURL.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? FileManager.default.removeItem(at: backup)
            try FileManager.default.moveItem(at: fileURL, to: backup)
        }
        try next.encoded().write(to: fileURL, options: .atomic)
        apply(next, error: nil)
    }

    private func apply(_ next: DeviceCatalog, error: String?) {
        user = next
        catalog = bundled.merging(next)
        loadError = error
    }

    private func uniqueID(base: String, taken: (String) -> Bool) -> String {
        var candidate = base, number = 2
        while taken(candidate) {
            candidate = "\(base)-\(number)"
            number += 1
        }
        return candidate
    }

    private static func slug(_ text: String, fallback: String) -> String {
        let parts = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return parts.isEmpty ? fallback : parts.joined(separator: "-")
    }

    private static func describe(_ error: Error) -> String {
        switch error {
        case let DecodingError.dataCorrupted(context), let DecodingError.typeMismatch(_, context),
             let DecodingError.valueNotFound(_, context):
            return "\(context.debugDescription) \(path(context))"
        case let DecodingError.keyNotFound(key, context):
            return "Missing \"\(key.stringValue)\" \(path(context))"
        default:
            return error.localizedDescription
        }
    }

    private static func path(_ context: DecodingError.Context) -> String {
        let keys = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
        return keys.isEmpty ? "" : "at " + keys.joined(separator: ".")
    }
}
