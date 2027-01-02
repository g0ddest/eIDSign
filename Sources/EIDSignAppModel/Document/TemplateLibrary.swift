import Foundation
import EIDSignStamp
import Observation

/// The observable template library over a `TemplateStore`. `revision` grows with every change, so caches can key on it.
@MainActor @Observable
public final class TemplateLibrary {
    public private(set) var templates: [LoadedTemplate] = []
    public private(set) var skipped: [SkippedTemplate] = []
    public private(set) var defaultID: UUID?
    /// `library.json` cannot be read: order and default are lost and saving, deleting, duplicating and setting the
    /// default fail until `restoreDefaults()` repairs it.
    public private(set) var indexUnreadable = false
    public private(set) var revision = 0

    @ObservationIgnored private let store: TemplateStore

    public init(store: TemplateStore) {
        self.store = store
        reload()
    }

    public func reload() {
        let result = store.load()
        templates = result.templates
        skipped = result.skipped
        defaultID = result.defaultID
        indexUnreadable = result.indexUnreadable
        revision += 1
    }

    /// nil or an unknown id → the default template (nil when the library has none).
    public func template(_ id: UUID?) -> LoadedTemplate? {
        if let id, let found = templates.first(where: { $0.template.id == id }) { return found }
        guard let defaultID else { return nil }
        return templates.first { $0.template.id == defaultID }
    }

    public func save(_ template: StampTemplate) throws {
        defer { reload() }
        try store.save(template)
    }

    public func delete(_ id: UUID) throws {
        defer { reload() }
        try store.delete(id: id)
    }

    /// A copy of the template `id` under a new id and `name`, right after the original; returns the copy's id.
    @discardableResult
    public func duplicate(_ id: UUID, named name: String) throws -> UUID {
        defer { reload() }
        return try store.duplicate(id: id, newName: name).id
    }

    public func setDefault(_ id: UUID) throws {
        defer { reload() }
        try store.saveIndex(TemplateLibraryIndex(defaultID: id, order: templates.map(\.template.id)))
    }

    @discardableResult
    public func restoreDefaults() throws -> [UUID] {
        defer { reload() }
        return try store.restoreDefaults()
    }

    /// Writes the saved template `id` and its images to `url` as one `.eidstamp` file; the library does not change.
    public func exportArchive(_ id: UUID, to url: URL) throws {
        try store.exportArchive(id: id, to: url)
    }

    /// Adds the template in the `.eidstamp` file at `url` under a new id, last in the order; returns that id.
    @discardableResult
    public func importArchive(from url: URL) throws -> UUID {
        defer { reload() }
        return try store.importArchive(from: url).id
    }

    public func saveImage(_ data: Data, preferredName: String, templateID: UUID) throws -> String {
        defer { reload() }
        return try store.saveImage(data, preferredName: preferredName, templateID: templateID)
    }
}
