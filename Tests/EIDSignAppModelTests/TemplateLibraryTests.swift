import Foundation
import EIDSignStamp
import Testing
@testable import EIDSignAppModel

@MainActor @Suite struct TemplateLibraryTests {
    private func seeded() throws -> (TemplateLibrary, TemplateStore, URL) {
        let dir = try AppTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        try store.seedIfNeeded()
        return (TemplateLibrary(store: store), store, dir)
    }

    @Test func loadsSeededTemplates() throws {
        let (library, _, dir) = try seeded()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(library.templates.count == 4)
        #expect(library.templates.first?.template.seedID == "default-moldsign")
        #expect(library.template(nil)?.template.seedID == "default-moldsign")
        #expect(library.template(UUID())?.template.seedID == "default-moldsign")
    }

    @Test func libraryChangeBumpsRevision() throws {
        let (library, _, dir) = try seeded()
        defer { try? FileManager.default.removeItem(at: dir) }
        var edited = try #require(library.template(nil)).template
        edited.name = "Renamed"
        let before = library.revision
        try library.save(edited)
        #expect(library.revision == before + 1)
        #expect(library.template(edited.id)?.template.name == "Renamed")
    }

    @Test func setDefaultAndDelete() throws {
        let (library, _, dir) = try seeded()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = try #require(library.templates.first { $0.template.seedID == "default-en" }).template.id
        let before = library.revision
        try library.setDefault(other)
        #expect(library.defaultID == other)
        #expect(library.revision == before + 1)
        try library.delete(other)
        #expect(library.templates.count == 3)
        #expect(library.template(other)?.template.id != other)
        #expect(library.defaultID != other)
    }

    @Test func restoreDefaultsRecreatesDeleted() throws {
        let (library, _, dir) = try seeded()
        defer { try? FileManager.default.removeItem(at: dir) }
        let ru = try #require(library.templates.first { $0.template.seedID == "default-ru" }).template.id
        try library.delete(ru)
        let created = try library.restoreDefaults()
        #expect(created.count == 1)
        #expect(library.templates.count == 4)
    }

    @Test func emptyLibraryHasNoTemplate() throws {
        let dir = try AppTestEnv.tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let library = TemplateLibrary(store: TemplateStore(directory: dir))
        #expect(library.template(nil) == nil)
    }
}
