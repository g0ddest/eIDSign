import Foundation
import Testing
import ZIPFoundation

@testable import EIDSignStamp

@Suite struct TemplateArchiveTests {
    /// One entry of a hand-made archive: a file, a directory or a symbolic link (its data is the destination).
    struct ZipEntry {
        var path: String
        var type: Entry.EntryType = .file
        var data = Data()
    }

    /// A library in `<root>/lib` and a folder for archives in `<root>/files`, so a test can see that nothing
    /// was written outside the library.
    struct Fixture {
        let root: URL
        let library: URL
        let files: URL
        let store: TemplateStore

        init() throws {
            root = StampTestEnv.tmpDir()
            library = root.appendingPathComponent("lib", isDirectory: true)
            files = root.appendingPathComponent("files", isDirectory: true)
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            store = TemplateStore(directory: library)
        }

        func file(_ name: String) -> URL { files.appendingPathComponent(name) }

        /// Writes a ZIP built from `entries` and returns its URL.
        func archive(_ entries: [ZipEntry], name: String = "in.eidstamp") throws -> URL {
            let url = file(name)
            try TemplateArchiveTests.zip(entries).write(to: url)
            return url
        }

        /// The library's folders and the bytes of `library.json`.
        func snapshot() throws -> (folders: [String], index: Data?) {
            let folders = try FileManager.default.contentsOfDirectory(atPath: library.path).sorted()
            return (folders, FileManager.default.contents(atPath: library.appendingPathComponent("library.json").path))
        }
    }

    static func zip(_ entries: [ZipEntry]) throws -> Data {
        let archive = try Archive(data: Data(), accessMode: .create)
        for entry in entries {
            let data = entry.data
            try archive.addEntry(
                with: entry.path, type: entry.type, uncompressedSize: Int64(data.count),
                compressionMethod: entry.type == .file ? .deflate : .none
            ) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        return try #require(archive.data)
    }

    static func json(_ template: StampTemplate) throws -> Data { try JSONEncoder.stamp.encode(template) }

    /// A template with one image element, `emblem.png`, and the default text.
    static func emblemTemplate(name: String = "Emblem") -> StampTemplate {
        StampTestEnv.template(
            name: name, elements: DefaultTemplates.make(.en).elements + [StampTestEnv.imageElement("emblem.png")])
    }

    static let png = StampTestEnv.imageData(png: true)

    /// A valid archive of `emblemTemplate` plus `extra` entries.
    static func emblemArchive(_ template: StampTemplate = emblemTemplate(), extra: [ZipEntry] = []) throws -> [ZipEntry] {
        [ZipEntry(path: "template.json", data: try json(template)), ZipEntry(path: "emblem.png", data: png)] + extra
    }

    func images(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != "template.json" }.sorted()
    }

    // MARK: Round trip

    @Test func exportImportRoundTrip() throws {
        let f = try Fixture()
        var template = StampTestEnv.template(name: "Two images", elements: DefaultTemplates.make(.ro).elements)
        try f.store.save(template)
        let a = try f.store.saveImage(StampTestEnv.imageData(png: true), preferredName: "a", templateID: template.id)
        let b = try f.store.saveImage(StampTestEnv.imageData(png: false), preferredName: "b", templateID: template.id)
        template.elements += [StampTestEnv.imageElement(a), StampTestEnv.imageElement(b)]
        template.reason = "Aprobat"
        try f.store.save(template)

        let url = f.file("two.\(TemplateStore.archiveExtension)")
        try f.store.exportArchive(id: template.id, to: url)
        let imported = try f.store.importArchive(from: url)

        #expect(imported.id != template.id)
        var expected = template
        expected.id = imported.id
        expected.seedID = nil
        #expect(imported == expected)
        let original = f.library.appendingPathComponent(template.id.uuidString)
        let copy = f.library.appendingPathComponent(imported.id.uuidString)
        #expect(try images(in: copy) == [a, b].sorted())
        for name in [a, b] {
            let source = try Data(contentsOf: original.appendingPathComponent(name))
            #expect(try Data(contentsOf: copy.appendingPathComponent(name)) == source)
        }
        let loaded = try #require(f.store.load().templates.first { $0.template.id == imported.id })
        #expect(loaded.template == imported)
        #expect(loaded.problems.isEmpty && loaded.images.count == 2)
    }

    @Test func importAppendsAndKeepsDefault() throws {
        let f = try Fixture()
        try f.store.seedIfNeeded()
        let before = f.store.load()
        let ru = try #require(before.templates.first { $0.template.seedID == "default-ru" })
        let url = f.file("ru.eidstamp")
        try f.store.exportArchive(id: ru.template.id, to: url)
        let imported = try f.store.importArchive(from: url)
        let after = f.store.load()
        #expect(after.index.order == before.index.order + [imported.id])
        #expect(after.index.defaultID == before.index.defaultID)
        #expect(imported.name == ru.template.name && imported.seedID == nil)
    }

    @Test func importingTwiceMakesTwoTemplates() throws {
        let f = try Fixture()
        let url = try f.archive(Self.emblemArchive())
        let first = try f.store.importArchive(from: url)
        let second = try f.store.importArchive(from: url)
        #expect(first.id != second.id)
        let loaded = f.store.load()
        #expect(loaded.skipped.isEmpty)
        #expect(loaded.templates.map(\.template.id) == [first.id, second.id])
        #expect(loaded.templates.allSatisfy { $0.problems.isEmpty && $0.images.count == 1 })
    }

    @Test func builtInMoldSignExportsWithEmblem() throws {
        let f = try Fixture()
        try f.store.seedIfNeeded()
        let moldSign = try #require(f.store.load().templates.first)
        #expect(moldSign.template.seedID == "default-moldsign")
        let url = f.file("moldsign.eidstamp")
        try f.store.exportArchive(id: moldSign.template.id, to: url)
        let imported = try f.store.importArchive(from: url)
        #expect(imported.seedID == nil)
        let loaded = try #require(f.store.load().templates.first { $0.template.id == imported.id })
        #expect(loaded.problems.isEmpty)
        let emblem = try #require(loaded.images["moldsign-emblem.png"])
        #expect(emblem.width == 588 && emblem.height == 168)
    }

    @Test func finderJunkIsIgnored() throws {
        let f = try Fixture()
        let junk = Data("junk".utf8)
        let url = try f.archive(
            Self.emblemArchive(extra: [
                ZipEntry(path: "__MACOSX/", type: .directory),
                ZipEntry(path: "__MACOSX/._template.json", data: junk),
                ZipEntry(path: "._emblem.png", data: junk),
                ZipEntry(path: "sub/", type: .directory),
                ZipEntry(path: "sub/template.json", data: try Self.json(Self.emblemTemplate(name: "Nested"))),
                ZipEntry(path: "sub/emblem.png", data: junk),
            ]))
        let imported = try f.store.importArchive(from: url)
        #expect(imported.name == "Emblem")
        let folder = f.library.appendingPathComponent(imported.id.uuidString)
        #expect(try images(in: folder) == ["emblem.png"])
        #expect(try Data(contentsOf: folder.appendingPathComponent("emblem.png")) == Self.png)
    }

    // MARK: Refused archives

    /// Each archive that must be refused, with the error it must give.
    static func refusedCases(_ f: Fixture) throws -> [(name: String, url: URL, error: TemplateStoreError)] {
        let template = emblemTemplate()
        var newer = template
        newer.version = 2
        var cases: [(String, URL, TemplateStoreError)] = []
        func add(_ name: String, _ entries: [ZipEntry], _ error: TemplateStoreError) throws {
            cases.append((name, try f.archive(entries, name: "\(name).eidstamp"), error))
        }
        let notZip = f.file("notAZip.eidstamp")
        try Data("plain text, not a zip".utf8).write(to: notZip)
        cases.append(("notAZip", notZip, .archiveUnreadable))
        try add("noTemplateJSON", [ZipEntry(path: "emblem.png", data: png)], .archiveUnreadable)
        try add(
            "duplicateEntry", emblemArchive(extra: [ZipEntry(path: "template.json", data: try json(template))]),
            .archiveUnreadable)
        try add("badJSON", [ZipEntry(path: "template.json", data: Data("{\"version\": 1".utf8))], .archiveUnreadable)
        try add("newerVersion", [ZipEntry(path: "template.json", data: try json(newer))], .unsupportedVersion(2))
        try add("missingImage", [ZipEntry(path: "template.json", data: try json(template))], .missingImage("emblem.png"))
        try add(
            "traversal",
            [ZipEntry(path: "template.json", data: try json(template)), ZipEntry(path: "../emblem.png", data: png)],
            .missingImage("emblem.png"))
        try add(
            "symlink",
            [
                ZipEntry(path: "template.json", data: try json(template)),
                ZipEntry(path: "emblem.png", type: .symlink, data: Data("/etc/hosts".utf8)),
            ],
            .missingImage("emblem.png"))
        try add(
            "nonImage",
            [ZipEntry(path: "template.json", data: try json(template)), ZipEntry(path: "emblem.png", data: Data("x".utf8))],
            .unsupportedImage)
        try add(
            "imageBytes",
            [
                ZipEntry(path: "template.json", data: try json(template)),
                ZipEntry(path: "emblem.png", data: Data(count: TemplateStore.maxImageBytes + 1)),
            ],
            .imageTooLarge)
        try add(
            "imagePixels",
            [
                ZipEntry(path: "template.json", data: try json(template)),
                ZipEntry(path: "emblem.png", data: StampTestEnv.hugeDeclaredPNG(side: 12000)),
            ],
            .imageTooLarge)
        let huge = f.file("huge.eidstamp")
        try sparseFile(at: huge, size: TemplateStore.maxArchiveBytes + 1)
        cases.append(("huge", huge, .archiveTooLarge))
        return cases
    }

    static func sparseFile(at url: URL, size: Int) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(size))
        try handle.close()
    }

    @Test func notAZipIsUnreadable() throws {
        let f = try Fixture()
        let url = f.file("x.eidstamp")
        try Data("plain text, not a zip".utf8).write(to: url)
        #expect(throws: TemplateStoreError.archiveUnreadable) { try f.store.importArchive(from: url) }
    }

    @Test func noTemplateJSONIsUnreadable() throws {
        let f = try Fixture()
        let url = try f.archive([ZipEntry(path: "emblem.png", data: Self.png)])
        #expect(throws: TemplateStoreError.archiveUnreadable) { try f.store.importArchive(from: url) }
    }

    @Test func duplicateEntryIsUnreadable() throws {
        let f = try Fixture()
        let url = try f.archive(Self.emblemArchive(extra: [ZipEntry(path: "emblem.png", data: Self.png)]))
        #expect(throws: TemplateStoreError.archiveUnreadable) { try f.store.importArchive(from: url) }
    }

    @Test func newerVersionIsRejected() throws {
        let f = try Fixture()
        var template = Self.emblemTemplate()
        template.version = 2
        let url = try f.archive(Self.emblemArchive(template))
        #expect(throws: TemplateStoreError.unsupportedVersion(2)) { try f.store.importArchive(from: url) }
    }

    @Test func missingImageIsRejected() throws {
        let f = try Fixture()
        let url = try f.archive([ZipEntry(path: "template.json", data: try Self.json(Self.emblemTemplate()))])
        #expect(throws: TemplateStoreError.missingImage("emblem.png")) { try f.store.importArchive(from: url) }
    }

    @Test func traversalEntryIsNotAnImage() throws {
        let f = try Fixture()
        let url = try f.archive([
            ZipEntry(path: "template.json", data: try Self.json(Self.emblemTemplate())),
            ZipEntry(path: "../emblem.png", data: Self.png),
        ])
        #expect(throws: TemplateStoreError.missingImage("emblem.png")) { try f.store.importArchive(from: url) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).sorted() == ["files"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.files.path) == ["in.eidstamp"])
    }

    @Test func symlinkEntryIsNotAnImage() throws {
        let f = try Fixture()
        let url = try f.archive([
            ZipEntry(path: "template.json", data: try Self.json(Self.emblemTemplate())),
            ZipEntry(path: "emblem.png", type: .symlink, data: Data("/etc/hosts".utf8)),
        ])
        #expect(throws: TemplateStoreError.missingImage("emblem.png")) { try f.store.importArchive(from: url) }
    }

    @Test func nonImageIsRejected() throws {
        let f = try Fixture()
        let url = try f.archive([
            ZipEntry(path: "template.json", data: try Self.json(Self.emblemTemplate())),
            ZipEntry(path: "emblem.png", data: Data("GIF89a, not really".utf8)),
        ])
        #expect(throws: TemplateStoreError.unsupportedImage) { try f.store.importArchive(from: url) }
    }

    @Test func hugeDeclaredImageIsRejectedBeforeExtracting() throws {
        let f = try Fixture()
        let template = try Self.json(Self.emblemTemplate())
        // A valid PNG whose catalog entry claims more than the byte cap: only the catalog can refuse it.
        var zip = try Self.zip([ZipEntry(path: "template.json", data: template), ZipEntry(path: "emblem.png", data: Self.png)])
        try Self.patchDeclaredSize(&zip, entry: "emblem.png", to: UInt32(TemplateStore.maxImageBytes + 1))
        let bytes = f.file("bytes.eidstamp")
        try zip.write(to: bytes)
        #expect(throws: TemplateStoreError.imageTooLarge) { try f.store.importArchive(from: bytes) }
        // Over the pixel cap: a small PNG that declares 12000 x 12000 pixels.
        let pixels = try f.archive(
            [
                ZipEntry(path: "template.json", data: template),
                ZipEntry(path: "emblem.png", data: StampTestEnv.hugeDeclaredPNG(side: 12000)),
            ],
            name: "pixels.eidstamp")
        #expect(throws: TemplateStoreError.imageTooLarge) { try f.store.importArchive(from: pixels) }
    }

    /// Rewrites the uncompressed size that the central directory states for `entry` (the size ZIPFoundation reports).
    static func patchDeclaredSize(_ zip: inout Data, entry: String, to size: UInt32) throws {
        let signature = Data([0x50, 0x4B, 0x01, 0x02])  // central directory file header, PK\1\2
        let name = Data(entry.utf8)
        var searchFrom = zip.startIndex
        while let found = zip.range(of: signature, in: searchFrom..<zip.endIndex) {
            let header = found.lowerBound
            if zip[(header + 46)..<(header + 46 + name.count)] == name {
                let little = (0..<4).map { UInt8((size >> (8 * $0)) & 0xFF) }
                zip.replaceSubrange((header + 24)..<(header + 28), with: little)
                #expect(try #require(Archive(data: zip, accessMode: .read)[entry]).uncompressedSize == UInt64(size))
                return
            }
            searchFrom = found.upperBound
        }
        Issue.record("no central directory entry \(entry)")
    }

    @Test func oversizedTemplateJSONIsTooLarge() throws {
        let f = try Fixture()
        var json = try Self.json(StampTestEnv.template(name: "t"))
        json.append(Data(repeating: 0x20, count: 2 * 1024 * 1024))  // trailing whitespace is still valid JSON
        let url = try f.archive([ZipEntry(path: "template.json", data: json)])
        #expect(throws: TemplateStoreError.archiveTooLarge) { try f.store.importArchive(from: url) }
    }

    /// The catalog says 20 bytes, the entry inflates to 3 MB: the cap holds while extracting.
    @Test func lyingDeclaredSizeIsCaughtWhileExtracting() throws {
        let f = try Fixture()
        var json = try Self.json(StampTestEnv.template(name: "t"))
        json.append(Data(repeating: 0x20, count: 3 * 1024 * 1024))
        var zip = try Self.zip([ZipEntry(path: "template.json", data: json)])
        try Self.patchDeclaredSize(&zip, entry: "template.json", to: 20)
        let url = f.file("lying.eidstamp")
        try zip.write(to: url)
        #expect(throws: TemplateStoreError.archiveTooLarge) { try f.store.importArchive(from: url) }
    }

    @Test func imagesOverTheTotalAreTooLarge() throws {
        let f = try Fixture()
        // Six images of 19 MB each: each under the image cap, together over the 100 MB total.
        let names = (1...6).map { "i\($0).png" }
        let template = StampTestEnv.template(name: "Many", elements: names.map(StampTestEnv.imageElement))
        let big = Data(count: 19 * 1024 * 1024)
        let url = try f.archive(
            [ZipEntry(path: "template.json", data: try Self.json(template))]
                + names.map { ZipEntry(path: $0, data: big) })
        #expect(throws: TemplateStoreError.archiveTooLarge) { try f.store.importArchive(from: url) }
    }

    @Test func oversizedArchiveFile() throws {
        let f = try Fixture()
        let url = f.file("huge.eidstamp")
        try Self.sparseFile(at: url, size: 50 * 1024 * 1024 + 1)
        #expect(throws: TemplateStoreError.archiveTooLarge) { try f.store.importArchive(from: url) }
    }

    @Test func failedImportWritesNothing() throws {
        let f = try Fixture()
        try f.store.seedIfNeeded()
        let before = try f.snapshot()
        for refused in try Self.refusedCases(f) {
            #expect(throws: refused.error, "\(refused.name)") { try f.store.importArchive(from: refused.url) }
            let after = try f.snapshot()
            #expect(after.folders == before.folders, "\(refused.name)")
            #expect(after.index == before.index, "\(refused.name)")
        }
    }

    // MARK: Export

    @Test func exportWithMissingImageFails() throws {
        let f = try Fixture()
        let template = StampTestEnv.template(name: "Gone", elements: [StampTestEnv.imageElement("gone.png")])
        try f.store.save(template)
        let url = f.file("gone.eidstamp")
        #expect(throws: TemplateStoreError.missingImage("gone.png")) {
            try f.store.exportArchive(id: template.id, to: url)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.files.path).isEmpty)
    }

    @Test func exportReplacesExistingFileAtomically() throws {
        let f = try Fixture()
        try f.store.seedIfNeeded()
        let en = try #require(f.store.load().templates.first { $0.template.seedID == "default-en" })
        let url = f.file("en.eidstamp")
        try Data("an older file".utf8).write(to: url)
        try f.store.exportArchive(id: en.template.id, to: url)
        let archive = try Archive(url: url, accessMode: .read)
        #expect(archive.map(\.path) == ["template.json"])
        let exported = try Data(contentsOf: url)

        #expect(throws: TemplateStoreError.templateNotFound) { try f.store.exportArchive(id: UUID(), to: url) }
        #expect(try Data(contentsOf: url) == exported)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.files.path) == ["en.eidstamp"])
    }
}
