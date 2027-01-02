import CoreGraphics
import Foundation
import ImageIO
import ZIPFoundation

/// One template as one file: a ZIP with `template.json` and the template's images at its root. On import the root
/// can also be the archive's one top-level folder, as Finder's "Compress" makes it from a folder. Everything else in
/// the archive (deeper folders, `__MACOSX/`, `._*` files, links) is ignored on import.
extension TemplateStore {
    public static let archiveExtension = "eidstamp"
    static let maxArchiveBytes = 50 * 1024 * 1024
    /// Everything one import unpacks: `template.json` and the images.
    static let maxUnpackedBytes = 100 * 1024 * 1024

    // MARK: Export

    /// Writes the saved template `id` and its images to `url` as a ZIP, replacing the file there atomically.
    /// Every image the template refers to must be a readable file, otherwise `.missingImage`. An archive that import
    /// would refuse as too large (over `maxUnpackedBytes` unpacked or `maxArchiveBytes` packed) throws
    /// `.archiveTooLarge`. On any error the file at `url` is left as it was.
    public func exportArchive(id: UUID, to url: URL) throws {
        let folder = templateFolder(id)
        guard let data = readFile(folder.appendingPathComponent(Self.templateFile), maxBytes: Self.maxTemplateBytes),
            let template = try? JSONDecoder.stamp.decode(StampTemplate.self, from: data), template.id == id
        else { throw TemplateStoreError.templateNotFound }

        var files: [(name: String, data: Data)] = []
        for name in Self.imageNames(template) {
            guard Self.isArchivableImageName(name),
                let image = readFile(folder.appendingPathComponent(name), maxBytes: Self.maxImageBytes)
            else { throw TemplateStoreError.missingImage(name) }
            files.append((name, image))
        }

        let entries = [(name: Self.templateFile, data: try io { try JSONEncoder.stamp.encode(template) })] + files
        guard entries.reduce(0, { $0 + $1.data.count }) <= Self.maxUnpackedBytes else {
            throw TemplateStoreError.archiveTooLarge
        }

        let zip: Data = try io {
            let archive = try Archive(data: Data(), accessMode: .create)
            for file in entries {
                let bytes = file.data
                try archive.addEntry(
                    with: file.name, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate
                ) { position, size in
                    bytes.subdata(in: Int(position)..<Int(position) + size)
                }
            }
            guard let zip = archive.data else { throw TemplateStoreError.io("The archive could not be created.") }
            return zip
        }
        guard zip.count <= Self.maxArchiveBytes else { throw TemplateStoreError.archiveTooLarge }
        // Atomic: written to a temporary file first, then moved over `url`.
        try io { try zip.write(to: url, options: .atomic) }
    }

    // MARK: Import

    /// Adds the template in the archive at `url` to the library: a new id, no `seedID`, the same name, at the end
    /// of the order; the default does not change. Everything is checked before anything is written, and a failed
    /// write removes the new folder, so on any error the library is as it was. Returns the saved template.
    public func importArchive(from url: URL) throws -> StampTemplate {
        let archive: Archive
        do {
            archive = try Archive(data: try Self.readArchiveFile(url), accessMode: .read)
        } catch let error as TemplateStoreError {
            throw error
        } catch {
            throw TemplateStoreError.archiveUnreadable
        }

        // Names as UTF-8 even without the UTF-8 flag: `ditto` (Finder's "Compress") and `zip` write UTF-8 names
        // without it, and ZIPFoundation would read them as code page 437. It gives "" for bytes that are not UTF-8.
        let entries = archive.map { entry -> (path: String, entry: Entry) in
            let utf8 = entry.path(using: .utf8)
            let path = utf8.isEmpty ? entry.path : utf8
            return (path.hasSuffix("/") ? String(path.dropLast()) : path, entry)
        }
        let root = Self.archiveRoot(entries.map { ($0.path, $0.entry.type) })

        // Regular files directly in the root, by name. Two entries with one name (as the case-insensitive file
        // system sees it) make the archive ambiguous.
        var files: [String: Entry] = [:]
        var names = Set<String>()
        for (path, entry) in entries {
            guard path.hasPrefix(root) else { continue }
            let name = String(path.dropFirst(root.count))
            guard Self.isPlainFileName(name) else { continue }
            guard names.insert(name.lowercased()).inserted else { throw TemplateStoreError.archiveUnreadable }
            if entry.type == .file { files[name] = entry }
        }

        guard let templateEntry = files[Self.templateFile] else { throw TemplateStoreError.archiveUnreadable }
        guard templateEntry.uncompressedSize <= Self.maxTemplateBytes else { throw TemplateStoreError.archiveTooLarge }
        var unpacked = 0
        let data = try Self.extract(
            templateEntry, from: archive, maxBytes: Self.maxTemplateBytes, tooLarge: .archiveTooLarge,
            unpacked: &unpacked)

        // As in `load`: the version first, so a newer template says so instead of failing to decode.
        guard let probe = try? JSONDecoder.stamp.decode(VersionProbe.self, from: data) else {
            throw TemplateStoreError.archiveUnreadable
        }
        if probe.version > StampTemplate.currentVersion { throw TemplateStoreError.unsupportedVersion(probe.version) }
        guard probe.version >= 1, var template = try? JSONDecoder.stamp.decode(StampTemplate.self, from: data),
            template.canvas.width.isFinite, template.canvas.height.isFinite,
            template.canvas.width > 0, template.canvas.height > 0
        else { throw TemplateStoreError.archiveUnreadable }

        // Declared sizes first, so nothing is unpacked from an archive that is too large anyway.
        var imageEntries: [(name: String, entry: Entry)] = []
        for name in Self.imageNames(template) {
            guard Self.isArchivableImageName(name), let entry = files[name] else {
                throw TemplateStoreError.missingImage(name)
            }
            imageEntries.append((name, entry))
        }
        guard imageEntries.allSatisfy({ $0.entry.uncompressedSize <= Self.maxImageBytes }) else {
            throw TemplateStoreError.imageTooLarge
        }
        let declared = imageEntries.reduce(templateEntry.uncompressedSize) { $0 + $1.entry.uncompressedSize }
        guard declared <= Self.maxUnpackedBytes else { throw TemplateStoreError.archiveTooLarge }

        var images: [(name: String, data: Data)] = []
        for (name, entry) in imageEntries {
            let image = try Self.extract(
                entry, from: archive, maxBytes: Self.maxImageBytes, tooLarge: .imageTooLarge, unpacked: &unpacked)
            switch Self.inspectImage(image) {
            case .valid(let source, _):
                // Pixel size is already capped, so a full decode is bounded; it proves the data really decodes.
                guard CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
                    throw TemplateStoreError.unsupportedImage
                }
            case .unsupported: throw TemplateStoreError.unsupportedImage
            case .tooLarge: throw TemplateStoreError.imageTooLarge
            }
            images.append((name, image))
        }

        template.id = UUID()
        template.seedID = nil
        // The library stores the template pretty-printed, which can be larger than the file in the archive; over
        // the cap, `load` would skip it as unreadable.
        let encoded = try io { try JSONEncoder.stamp.encode(template) }
        guard encoded.count <= Self.maxTemplateBytes else { throw TemplateStoreError.archiveTooLarge }
        return try io {
            var index = try writableIndex()
            let folder = templateFolder(template.id)
            try FileManager.default.createDirectory(
                at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            do {
                for image in images {
                    try image.data.write(to: folder.appendingPathComponent(image.name), options: .atomic)
                }
                try encoded.write(to: folder.appendingPathComponent(Self.templateFile), options: .atomic)
                index.order.append(template.id)
                try writeIndex(index)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            return template
        }
    }

    // MARK: Helpers

    /// The image file names the template refers to, each once, in layer order.
    private static func imageNames(_ template: StampTemplate) -> [String] {
        var seen = Set<String>()
        return template.elements.compactMap { element in
            guard case .image(let content) = element.content, seen.insert(content.fileName).inserted else { return nil }
            return content.fileName
        }
    }

    /// The folder inside the archive that holds `template.json`, as a path prefix: "" for the archive's root, or
    /// "name/" when the root has no `template.json` and every entry except Finder's `__MACOSX/` and `._*` files is
    /// in the one top-level folder `name`, which has a `template.json`. Otherwise "", and import finds no template.
    private static func archiveRoot(_ entries: [(path: String, type: Entry.EntryType)]) -> String {
        func isFile(_ path: String) -> Bool { entries.contains { $0.path == path && $0.type == .file } }
        if isFile(templateFile) { return "" }
        var topLevel = Set<String>()
        for (path, _) in entries {
            let first = String(path.prefix { $0 != "/" })
            if first == "__MACOSX" || first.hasPrefix("._") { continue }
            topLevel.insert(first)
        }
        guard topLevel.count == 1, let folder = topLevel.first, isPlainFileName(folder),
            isFile(folder + "/" + templateFile)
        else { return "" }
        return folder + "/"
    }

    /// A name an image can have in an archive: a bare file name that is not `template.json`.
    private static func isArchivableImageName(_ name: String) -> Bool {
        isPlainFileName(name) && name != templateFile
    }

    /// The archive's bytes: a regular file (links followed) of at most `maxArchiveBytes`.
    private static func readArchiveFile(_ url: URL) throws -> Data {
        let file = url.resolvingSymlinksInPath()
        let values: URLResourceValues
        do {
            values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        } catch {
            throw TemplateStoreError.io(error.localizedDescription)
        }
        guard values.isRegularFile == true else { throw TemplateStoreError.archiveUnreadable }
        if let size = values.fileSize, size > maxArchiveBytes { throw TemplateStoreError.archiveTooLarge }
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            data = try handle.read(upToCount: maxArchiveBytes + 1) ?? Data()
        } catch {
            throw TemplateStoreError.io(error.localizedDescription)
        }
        guard data.count <= maxArchiveBytes else { throw TemplateStoreError.archiveTooLarge }
        return data
    }

    private enum ExtractLimit: Error {
        case entry
        case total
    }

    /// Unpacks `entry` into memory, counting bytes as they come: the declared size can lie. More than `maxBytes`
    /// throws `tooLarge`; pushing `unpacked` over `maxUnpackedBytes` throws `.archiveTooLarge`. A damaged entry or
    /// a wrong checksum throws `.archiveUnreadable`.
    private static func extract(
        _ entry: Entry, from archive: Archive, maxBytes: Int, tooLarge: TemplateStoreError, unpacked: inout Int
    ) throws -> Data {
        var data = Data()
        do {
            let checksum = try archive.extract(entry) { chunk in
                guard data.count + chunk.count <= maxBytes else { throw ExtractLimit.entry }
                guard unpacked + chunk.count <= maxUnpackedBytes else { throw ExtractLimit.total }
                data.append(chunk)
                unpacked += chunk.count
            }
            guard checksum == entry.checksum else { throw TemplateStoreError.archiveUnreadable }
        } catch ExtractLimit.entry {
            throw tooLarge
        } catch ExtractLimit.total {
            throw TemplateStoreError.archiveTooLarge
        } catch {
            throw TemplateStoreError.archiveUnreadable
        }
        return data
    }
}
