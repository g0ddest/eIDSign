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
        #expect(throws: TemplateStoreError.unreadableIndex) { try store.restoreDefaults() }
        #expect(try Data(contentsOf: index) == broken)
        #expect(store.load().templates.map(\.template.id) == [t.id])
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
