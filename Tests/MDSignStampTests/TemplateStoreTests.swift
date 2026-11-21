import Foundation
import Testing

@testable import MDSignStamp

@Suite struct TemplateStoreTests {
    func writeRaw(_ dir: URL, _ folder: String, _ json: String) throws {
        let d = dir.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: d.appendingPathComponent("template.json"))
    }

    @Test func seedsThreeDefaultsOnce() throws {
        let store = TemplateStore(directory: StampTestEnv.tmpDir())
        #expect(try store.seedIfNeeded(language: .ru))
        #expect(try !store.seedIfNeeded(language: .ro))
        let r = store.load()
        #expect(r.templates.map(\.template.seedID) == ["default-ro", "default-ru", "default-en"])
        #expect(r.defaultID == r.templates[1].template.id)
    }

    @Test func loadOfMissingDirectoryIsEmpty() {
        let r = TemplateStore(directory: StampTestEnv.tmpDir().appendingPathComponent("nope")).load()
        #expect(r.templates.isEmpty && r.skipped.isEmpty && r.defaultID == nil)
    }

    @Test func saveLoadRoundTrip() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        let t = DefaultTemplates.make(.ro)
        try store.save(t)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(t.id.uuidString)/template.json").path))
        let r = store.load()
        #expect(r.templates.map(\.template) == [t])
        #expect(r.index.order == [t.id])
        // Saving again does not duplicate the order entry.
        try store.save(t)
        #expect(store.load().index.order == [t.id])
    }

    @Test func imagesLoadAndProblemsAreReported() throws {
        let store = TemplateStore(directory: StampTestEnv.tmpDir())
        let good = StampTestEnv.template(name: "good", elements: [StampTestEnv.imageElement("sig.png")])
        try store.save(good)
        let name = try store.saveImage(StampTestEnv.imageData(png: true), preferredName: "sig.png", templateID: good.id)
        #expect(name == "sig.png")
        let loaded = try #require(store.load().templates.first)
        #expect(loaded.problems.isEmpty)
        #expect(loaded.images["sig.png"] != nil)
    }

    @Test func missingImageIsAProblem() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        let t = StampTestEnv.template(name: "t", elements: [StampTestEnv.imageElement("sig.png")])
        try store.save(t)
        #expect(store.load().templates.first?.problems == [.missingImage("sig.png")])
        try Data("not an image".utf8).write(to: dir.appendingPathComponent("\(t.id.uuidString)/sig.png"))
        let again = try #require(store.load().templates.first)
        #expect(again.problems == [.unreadableImage("sig.png")])
        #expect(again.images.isEmpty)
    }

    @Test func hostileImageFileNamesAreProblemsNotReads() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        try Data("secret".utf8).write(to: dir.appendingPathComponent("outside.png"))
        let t = StampTestEnv.template(name: "t", elements: [StampTestEnv.imageElement("../outside.png")])
        try store.save(t)
        let loaded = try #require(store.load().templates.first)
        #expect(loaded.images.isEmpty)
        #expect(loaded.problems == [.missingImage("../outside.png")])
    }

    @Test func corruptTemplateIsSkipped() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        let ok = StampTestEnv.template(name: "ok")
        try store.save(ok)
        let bad = UUID().uuidString
        try writeRaw(dir, bad, "{")
        let r = store.load()
        #expect(r.skipped == [SkippedTemplate(directoryName: bad, reason: .unreadable)])
        #expect(r.templates.map(\.template.id) == [ok.id])
    }

    @Test func newerVersionIsSkipped() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        let t = StampTestEnv.template(name: "future")
        let json = try #require(String(data: JSONEncoder.stamp.encode(t), encoding: .utf8))
            .replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 2")
        try writeRaw(dir, t.id.uuidString, json)
        let r = store.load()
        #expect(r.skipped == [SkippedTemplate(directoryName: t.id.uuidString, reason: .unsupportedVersion(2))])
        #expect(r.templates.isEmpty)
    }

    @Test func versionTwoWithUnknownShapeIsStillUnsupportedVersion() throws {
        let dir = StampTestEnv.tmpDir()
        try writeRaw(dir, "x", #"{"version": 3, "somethingNew": true}"#)
        #expect(TemplateStore(directory: dir).load().skipped == [SkippedTemplate(directoryName: "x", reason: .unsupportedVersion(3))])
    }

    @Test func restoreDefaultsAddsOnlyMissing() throws {
        let store = TemplateStore(directory: StampTestEnv.tmpDir())
        try store.seedIfNeeded(language: .ru)
        let before = store.load()
        let ru = try #require(before.templates.first { $0.template.seedID == "default-ru" })
        var ro = try #require(before.templates.first { $0.template.seedID == "default-ro" }).template
        try store.delete(id: ru.template.id)
        ro.name = "Моя копия"
        try store.save(ro)
        let defaultBefore = store.load().defaultID
        let created = try store.restoreDefaults()
        #expect(created.count == 1)
        let after = store.load()
        #expect(after.templates.count == 3)
        #expect(after.templates.contains { $0.template.id == ro.id && $0.template.name == "Моя копия" })
        #expect(after.templates.contains { $0.template.seedID == "default-ru" })
        #expect(after.defaultID == defaultBefore)
    }

    @Test func deletingDefaultFallsBackToFirst() throws {
        let store = TemplateStore(directory: StampTestEnv.tmpDir())
        try store.seedIfNeeded(language: .ru)
        let r = store.load()
        let defaultID = try #require(r.defaultID)
        try store.delete(id: defaultID)
        let after = store.load()
        #expect(after.index.defaultID == nil)
        #expect(!after.index.order.contains(defaultID))
        #expect(after.defaultID == after.templates.first?.template.id)
        #expect(after.templates.count == 2)
    }

    @Test func saveImageValidatesAndDeduplicates() throws {
        let store = TemplateStore(directory: StampTestEnv.tmpDir())
        let t = StampTestEnv.template(name: "t")
        try store.save(t)
        let png = StampTestEnv.imageData(png: true)
        #expect(try store.saveImage(png, preferredName: "Подпись.png", templateID: t.id) == "Подпись.png")
        #expect(try store.saveImage(png, preferredName: "Подпись.png", templateID: t.id) == "Подпись-2.png")
        #expect(try store.saveImage(StampTestEnv.imageData(png: false), preferredName: "a/b:c.jpg", templateID: t.id) == "bc.jpg")
        // The extension follows the real type, not the preferred name.
        #expect(try store.saveImage(png, preferredName: "x.jpg", templateID: t.id) == "x.png")
        #expect(throws: TemplateStoreError.unsupportedImage) {
            try store.saveImage(Data("hello".utf8), preferredName: "t.png", templateID: t.id)
        }
        #expect(throws: TemplateStoreError.imageTooLarge) {
            try store.saveImage(Data(count: TemplateStore.maxImageBytes + 1), preferredName: "big.png", templateID: t.id)
        }
    }

    @Test func orderFollowsIndexThenName() throws {
        let store = TemplateStore(directory: StampTestEnv.tmpDir())
        let b = StampTestEnv.template(name: "B")
        let a10 = StampTestEnv.template(name: "Шаблон 10")
        let a2 = StampTestEnv.template(name: "Шаблон 2")
        let z = StampTestEnv.template(name: "Z")
        for t in [b, a10, a2, z] { try store.save(t) }
        // Explicit order wins for z and b; the rest follow by name, numerically aware.
        try store.saveIndex(TemplateLibraryIndex(defaultID: nil, order: [z.id, b.id]))
        #expect(store.load().templates.map(\.template.id) == [z.id, b.id, a2.id, a10.id])
    }

    @Test func equalNamesTieBreakByDirectoryName() throws {
        let store = TemplateStore(directory: StampTestEnv.tmpDir())
        let x = StampTestEnv.template(name: "Same")
        let y = StampTestEnv.template(name: "Same")
        try store.save(x)
        try store.save(y)
        try store.saveIndex(TemplateLibraryIndex(defaultID: nil, order: []))
        let expected = [x.id, y.id].sorted { $0.uuidString < $1.uuidString }
        #expect(store.load().templates.map(\.template.id) == expected)
    }

    @Test func unreadableIndexIsIgnored() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        try store.save(StampTestEnv.template(name: "t"))
        try Data("garbage".utf8).write(to: dir.appendingPathComponent("library.json"))
        let r = store.load()
        #expect(r.templates.count == 1)
    }
}
