import Foundation
import Testing

@testable import EIDSignStamp

@Suite struct TemplateStoreHardeningTests {
    @Test func saveImageNeedsTemplateFolder() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        let id = UUID()
        #expect(throws: TemplateStoreError.templateNotFound) {
            try store.saveImage(StampTestEnv.imageData(png: true), preferredName: "sig.png", templateID: id)
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(id.uuidString).path))
        // Nothing was left behind, so the library still counts as empty.
        #expect(try store.seedIfNeeded())
    }

    @Test func folderNameMismatchIsReported() throws {
        let dir = StampTestEnv.tmpDir()
        let t = StampTestEnv.template(name: "t")
        let folderName = UUID().uuidString
        let folder = dir.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder.stamp.encode(t).write(to: folder.appendingPathComponent("template.json"))
        let r = TemplateStore(directory: dir).load()
        #expect(r.templates.isEmpty)
        #expect(r.skipped == [SkippedTemplate(directoryName: folderName, reason: .idMismatch)])
    }

    @Test func unreadableIndexIsNotOverwritten() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        let t = StampTestEnv.template(name: "t")
        try store.save(t)
        #expect(!store.load().indexUnreadable)
        let index = dir.appendingPathComponent("library.json")
        let broken = Data("{".utf8)
        try broken.write(to: index)

        let r = store.load()
        #expect(r.indexUnreadable)
        #expect(r.templates.map(\.template.id) == [t.id])
        let other = StampTestEnv.template(name: "other")
        #expect(throws: TemplateStoreError.unreadableIndex) { try store.save(other) }
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(other.id.uuidString).path))
        #expect(throws: TemplateStoreError.unreadableIndex) { try store.delete(id: t.id) }
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(t.id.uuidString).path))
        #expect(throws: TemplateStoreError.unreadableIndex) {
            try store.saveIndex(TemplateLibraryIndex(defaultID: t.id, order: [t.id]))
        }
        #expect(throws: TemplateStoreError.unreadableIndex) { try store.duplicate(id: t.id, newName: "copy") }
        #expect(try Data(contentsOf: index) == broken)
        #expect(store.load().templates.map(\.template.id) == [t.id])
    }

    @Test func restoreDefaultsRepairsAnUnreadableIndex() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        try store.seedIfNeeded()
        let seeded = store.load()
        let moldSign = try #require(seeded.templates.first).template
        let ru = try #require(seeded.templates.first { $0.template.seedID == "default-ru" }).template
        try store.delete(id: ru.id)
        let mine = StampTestEnv.template(name: "A mine")
        try store.save(mine)
        let index = dir.appendingPathComponent("library.json")
        let broken = Data("{ not json".utf8)
        try broken.write(to: index)
        #expect(store.load().indexUnreadable)

        let created = try store.restoreDefaults()
        #expect(created.count == 1)
        // The bad bytes survive next to the new index.
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let aside = try #require(names.first { $0.hasPrefix("library.json.unreadable-") })
        #expect(try Data(contentsOf: dir.appendingPathComponent(aside)) == broken)
        // MoldSign first, then the language defaults in seed order (ru re-created at the end), then the rest by name.
        let after = store.load()
        #expect(!after.indexUnreadable)
        #expect(after.templates.map(\.template.seedID) == ["default-moldsign", "default-ro", "default-en", nil, "default-ru"])
        #expect(after.templates[3].template.id == mine.id)
        #expect(after.index.defaultID == moldSign.id)
        // Writes work again.
        let other = StampTestEnv.template(name: "other")
        try store.save(other)
        try store.saveIndex(TemplateLibraryIndex(defaultID: other.id, order: store.load().index.order))
        #expect(store.load().defaultID == other.id)
        _ = try store.duplicate(id: mine.id, newName: "copy")
    }

    @Test func restoredMoldSignGoesFirst() throws {
        let store = TemplateStore(directory: StampTestEnv.tmpDir())
        try store.seedIfNeeded()
        let moldSign = try #require(store.load().templates.first)
        try store.delete(id: moldSign.template.id)
        try store.restoreDefaults()
        let after = store.load()
        let restored = try #require(after.templates.first { $0.template.seedID == DefaultTemplates.moldSignSeedID })
        #expect(after.index.order.first == restored.template.id)
        #expect(after.templates.map(\.template.seedID) == ["default-moldsign", "default-ro", "default-ru", "default-en"])
    }
}
