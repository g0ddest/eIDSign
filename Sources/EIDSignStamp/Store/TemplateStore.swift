import CoreGraphics
import Foundation
import ImageIO

public extension JSONEncoder {
    static var stamp: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

public extension JSONDecoder {
    static var stamp: JSONDecoder { JSONDecoder() }
}

public struct TemplateLibraryIndex: Codable, Sendable, Equatable {
    public var defaultID: UUID?
    public var order: [UUID]

    public init(defaultID: UUID?, order: [UUID]) {
        self.defaultID = defaultID
        self.order = order
    }
}

public enum TemplateProblem: Sendable, Hashable {
    case missingImage(String)
    case unreadableImage(String)
    /// A text element's `fontFamily` that is neither an installed family nor a full font name; the system font
    /// is drawn instead. A warning, not a reason to refuse signing.
    case missingFont(String)
}

public struct LoadedTemplate: @unchecked Sendable {  // CGImage is immutable
    public let template: StampTemplate
    public let images: [String: CGImage]
    public let problems: [TemplateProblem]

    public init(template: StampTemplate, images: [String: CGImage], problems: [TemplateProblem]) {
        self.template = template
        self.images = images
        self.problems = problems
    }
}

public struct SkippedTemplate: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case unreadable
        case unsupportedVersion(Int)
        /// The folder's name is not the template's id.
        case idMismatch
    }

    public let directoryName: String
    public let reason: Reason

    public init(directoryName: String, reason: Reason) {
        self.directoryName = directoryName
        self.reason = reason
    }
}

public struct TemplateLoadResult: Sendable {
    public let templates: [LoadedTemplate]
    public let skipped: [SkippedTemplate]
    public let index: TemplateLibraryIndex
    /// The index's default if that template loaded, otherwise the first template.
    public let defaultID: UUID?
    /// `library.json` exists but cannot be read: the order and the default are lost for this load, and the store
    /// refuses to overwrite the file (`TemplateStoreError.unreadableIndex`).
    public let indexUnreadable: Bool
}

public enum TemplateStoreError: Error, Equatable {
    case unsupportedImage
    case imageTooLarge
    /// The template has no folder yet (save it first) or no readable file.
    case templateNotFound
    /// `library.json` exists but cannot be read; it is left as it is.
    case unreadableIndex
    /// Not a ZIP, damaged, without a root `template.json`, a `template.json` that can't be read, or two entries
    /// with one name.
    case archiveUnreadable
    /// Over a cap: the archive file, its `template.json` or everything it unpacks.
    case archiveTooLarge
    /// The template's `version` is newer than this build knows.
    case unsupportedVersion(Int)
    /// An image the template refers to is not there (exporting: not a readable file; importing: not a file entry
    /// at the archive's root).
    case missingImage(String)
    case io(String)
}

/// Templates on disk: `<directory>/<uuid>/template.json` plus the template's images beside it,
/// and `<directory>/library.json` for the order and the default.
public struct TemplateStore: Sendable {
    public static let maxImageBytes = 20 * 1024 * 1024
    static let maxTemplateBytes = 2 * 1024 * 1024
    private static let maxImagePixels = 100_000_000
    static let templateFile = "template.json"
    private static let indexFile = "library.json"

    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    // MARK: Loading

    public func load() -> TemplateLoadResult {
        let indexRead = readIndex()
        let index = indexRead.index ?? TemplateLibraryIndex(defaultID: nil, order: [])
        var loaded: [(directoryName: String, template: LoadedTemplate)] = []
        var skipped: [SkippedTemplate] = []
        for url in templateDirectories() {
            let name = url.lastPathComponent
            switch loadTemplate(at: url) {
            case .loaded(let template): loaded.append((name, template))
            case .skipped(let reason): skipped.append(SkippedTemplate(directoryName: name, reason: reason))
            }
        }

        var position: [UUID: Int] = [:]
        for (offset, id) in index.order.enumerated() where position[id] == nil { position[id] = offset }
        loaded.sort { lhs, rhs in
            switch (position[lhs.template.template.id], position[rhs.template.template.id]) {
            case (let l?, let r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                switch lhs.template.template.name.localizedStandardCompare(rhs.template.template.name) {
                case .orderedAscending: return true
                case .orderedDescending: return false
                case .orderedSame: return lhs.directoryName < rhs.directoryName
                }
            }
        }

        let templates = loaded.map(\.template)
        let defaultID =
            index.defaultID.flatMap { id in templates.contains { $0.template.id == id } ? id : nil }
            ?? templates.first?.template.id
        return TemplateLoadResult(
            templates: templates, skipped: skipped, index: index, defaultID: defaultID,
            indexUnreadable: indexRead.isUnreadable)
    }

    struct VersionProbe: Decodable { let version: Int }

    private enum LoadOutcome {
        case loaded(LoadedTemplate)
        case skipped(SkippedTemplate.Reason)
    }

    private func templateDirectories() -> [URL] {
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func loadTemplate(at url: URL) -> LoadOutcome {
        let file = url.appendingPathComponent(Self.templateFile)
        guard let data = readFile(file, maxBytes: Self.maxTemplateBytes),
            let probe = try? JSONDecoder.stamp.decode(VersionProbe.self, from: data)
        else { return .skipped(.unreadable) }
        if probe.version > StampTemplate.currentVersion { return .skipped(.unsupportedVersion(probe.version)) }
        guard probe.version >= 1, let template = try? JSONDecoder.stamp.decode(StampTemplate.self, from: data),
            template.canvas.width.isFinite, template.canvas.height.isFinite,
            template.canvas.width > 0, template.canvas.height > 0
        else { return .skipped(.unreadable) }
        guard template.id.uuidString.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame else {
            return .skipped(.idMismatch)
        }

        var images: [String: CGImage] = [:]
        var problems: [TemplateProblem] = []
        var seen = Set<String>()
        for case let .image(content) in template.elements.map(\.content) where seen.insert(content.fileName).inserted {
            let name = content.fileName
            guard Self.isPlainFileName(name),
                FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
            else {
                problems.append(.missingImage(name))
                continue
            }
            if let image = readImage(url.appendingPathComponent(name)) {
                images[name] = image
            } else {
                problems.append(.unreadableImage(name))
            }
        }
        var fonts = Set<String>()
        for case let .text(content) in template.elements.map(\.content) {
            guard let family = content.fontFamily, !family.isEmpty, fonts.insert(family).inserted,
                !TextDrawing.isInstalled(family)
            else { continue }
            problems.append(.missingFont(family))
        }
        return .loaded(LoadedTemplate(template: template, images: images, problems: problems))
    }

    private enum IndexRead {
        case missing
        case readable(TemplateLibraryIndex)
        /// Present (a file, a link or anything else) but not a readable index.
        case unreadable

        var index: TemplateLibraryIndex? {
            if case .readable(let index) = self { index } else { nil }
        }

        var isUnreadable: Bool {
            if case .unreadable = self { true } else { false }
        }
    }

    private func readIndex() -> IndexRead {
        let url = directory.appendingPathComponent(Self.indexFile)
        // attributesOfItem does not follow links, so a dangling link still counts as present.
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { return .missing }
        guard let data = readFile(url, maxBytes: Self.maxTemplateBytes),
            let index = try? JSONDecoder.stamp.decode(TemplateLibraryIndex.self, from: data)
        else { return .unreadable }
        return .readable(index)
    }

    /// The index to modify: empty when there is none yet; throws rather than let an unreadable one be overwritten.
    func writableIndex() throws -> TemplateLibraryIndex {
        switch readIndex() {
        case .missing: TemplateLibraryIndex(defaultID: nil, order: [])
        case .readable(let index): index
        case .unreadable: throw TemplateStoreError.unreadableIndex
        }
    }

    /// Reads a regular file of at most `maxBytes`. Symbolic links, special files, oversized and unreadable files give `nil`.
    /// Never reads more than `maxBytes + 1` bytes.
    func readFile(_ url: URL, maxBytes: Int) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]),
            values.isSymbolicLink != true, values.isRegularFile == true,
            let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
        return data
    }

    private func readImage(_ url: URL) -> CGImage? {
        guard let data = readFile(url, maxBytes: Self.maxImageBytes),
            case .valid(let source, _) = Self.inspectImage(data)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    enum ImageInspection {
        case valid(CGImageSource, pathExtension: String)
        case unsupported
        case tooLarge
    }

    /// The one image check for saving and loading: PNG or JPEG, within the byte cap, and with pixel dimensions
    /// (read from the properties, before any decode) within the pixel cap.
    static func inspectImage(_ data: Data) -> ImageInspection {
        guard data.count <= maxImageBytes else { return .tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetCount(source) > 0,
            let type = CGImageSourceGetType(source) as String?,
            let pathExtension = ["public.png": "png", "public.jpeg": "jpg"][type],
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0
        else { return .unsupported }
        guard width <= maxImagePixels / height else { return .tooLarge }
        guard CGImageSourceGetStatus(source) == .statusComplete else { return .unsupported }
        return .valid(source, pathExtension: pathExtension)
    }

    /// A bare file name: no separators, nothing hidden and no `..`.
    static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains(":") && !name.contains("\0")
    }

    // MARK: Writing

    public func save(_ template: StampTemplate) throws {
        try io {
            var index = try writableIndex()
            let folder = templateFolder(template.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder.stamp.encode(template).write(
                to: folder.appendingPathComponent(Self.templateFile), options: .atomic)
            if !index.order.contains(template.id) {
                index.order.append(template.id)
                try writeIndex(index)
            }
        }
    }

    public func delete(id: UUID) throws {
        try io {
            var index = try writableIndex()
            let folder = templateFolder(id)
            if FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.removeItem(at: folder)
            }
            index.order.removeAll { $0 == id }
            if index.defaultID == id { index.defaultID = nil }
            try writeIndex(index)
        }
    }

    /// Replaces the order and the default (setting the default goes through here).
    public func saveIndex(_ index: TemplateLibraryIndex) throws {
        try io {
            _ = try writableIndex()
            try writeIndex(index)
        }
    }

    /// Stores a PNG or JPEG next to the template and returns its file name, made unique within the template.
    /// The template must be saved first: without its folder this throws `.templateNotFound` and creates nothing.
    public func saveImage(_ data: Data, preferredName: String, templateID: UUID) throws -> String {
        try storeImage(data, preferredName: preferredName, templateID: templateID, createFolder: false)
    }

    /// Copies the template `id` under a new id and `newName`, with copies of its images in the new folder and no
    /// `seedID`; in the order it comes right after the original. Returns the copy.
    public func duplicate(id: UUID, newName: String) throws -> StampTemplate {
        try io {
            var index = try writableIndex()
            let source = templateFolder(id)
            guard let data = readFile(source.appendingPathComponent(Self.templateFile), maxBytes: Self.maxTemplateBytes),
                let original = try? JSONDecoder.stamp.decode(StampTemplate.self, from: data), original.id == id
            else { throw TemplateStoreError.templateNotFound }
            var copy = original
            copy.id = UUID()
            copy.name = newName
            copy.seedID = nil
            let folder = templateFolder(copy.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            do {
                var copied = Set<String>()
                for case let .image(content) in copy.elements.map(\.content)
                where copied.insert(content.fileName).inserted && Self.isPlainFileName(content.fileName) {
                    let file = source.appendingPathComponent(content.fileName)
                    // Only regular files are copied: a missing or odd one stays a problem in the copy, as in the original.
                    guard let image = readFile(file, maxBytes: Self.maxImageBytes) else { continue }
                    try image.write(to: folder.appendingPathComponent(content.fileName), options: .atomic)
                }
                try JSONEncoder.stamp.encode(copy).write(
                    to: folder.appendingPathComponent(Self.templateFile), options: .atomic)
                if let position = index.order.firstIndex(of: id) {
                    index.order.insert(copy.id, at: position + 1)
                } else {
                    index.order.append(copy.id)
                }
                try writeIndex(index)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            return copy
        }
    }

    private func storeImage(_ data: Data, preferredName: String, templateID: UUID, createFolder: Bool) throws -> String {
        let pathExtension: String
        switch Self.inspectImage(data) {
        case .valid(let source, let found):
            // Pixel size is already capped, so a full decode is bounded; it proves the data really decodes.
            guard CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw TemplateStoreError.unsupportedImage }
            pathExtension = found
        case .unsupported: throw TemplateStoreError.unsupportedImage
        case .tooLarge: throw TemplateStoreError.imageTooLarge
        }

        return try io {
            let folder = templateFolder(templateID)
            if createFolder {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } else {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue
                else { throw TemplateStoreError.templateNotFound }
            }
            let stem = Self.sanitizedStem(preferredName)
            var name = "\(stem).\(pathExtension)"
            var counter = 2
            while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) {
                name = "\(stem)-\(counter).\(pathExtension)"
                counter += 1
            }
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            return name
        }
    }

    private static func sanitizedStem(_ preferredName: String) -> String {
        var name = String(preferredName.split(separator: "/", omittingEmptySubsequences: true).last ?? "")
        name.removeAll { $0 == ":" || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
        name = name.trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        let url = URL(fileURLWithPath: name)
        if ["png", "jpg", "jpeg"].contains(url.pathExtension.lowercased()) {
            name = url.deletingPathExtension().lastPathComponent
        }
        let stem = String(name.prefix(80)).trimmingCharacters(in: .whitespaces)
        return stem.isEmpty ? "image" : stem
    }

    // MARK: Seeding

    /// Creates MoldSign, ro, ru and en, in that order, when the library has neither an index nor any template folder.
    /// MoldSign is the default. Returns whether it seeded.
    @discardableResult
    public func seedIfNeeded() throws -> Bool {
        let indexExists = FileManager.default.fileExists(atPath: directory.appendingPathComponent(Self.indexFile).path)
        guard !indexExists, templateDirectories().isEmpty else { return false }
        let moldSign = try saveMoldSign()
        for language in StampLanguage.allCases { try save(DefaultTemplates.make(language)) }
        var index = try writableIndex()
        index.defaultID = moldSign.id
        try saveIndex(index)
        return true
    }

    /// Re-creates the built-in templates whose `seedID` is not among the loadable ones; a re-created MoldSign goes
    /// first in the order, the others to the end.
    /// The default moves only when the current one no longer exists (deleted, or never set): then MoldSign becomes the
    /// default, whether it was just re-created or was there all along. A default the user chose is kept.
    /// It is also the way out of an unreadable `library.json`, which every other write refuses: the file is moved
    /// aside and the index rebuilt first (`repairIndex`).
    @discardableResult
    public func restoreDefaults() throws -> [UUID] {
        if readIndex().isUnreadable { try io { try repairIndex() } }
        let present = Set(load().templates.compactMap(\.template.seedID))
        var created: [UUID] = []
        if !present.contains(DefaultTemplates.moldSignSeedID) {
            let moldSign = try saveMoldSign()
            created.append(moldSign.id)
            try io {
                var index = try writableIndex()
                index.order.removeAll { $0 == moldSign.id }
                index.order.insert(moldSign.id, at: 0)
                try writeIndex(index)
            }
        }
        for language in StampLanguage.allCases where !present.contains(DefaultTemplates.seedID(language)) {
            let template = DefaultTemplates.make(language)
            try save(template)
            created.append(template.id)
        }
        let loaded = load()
        if let moldSign = loaded.templates.first(where: { $0.template.seedID == DefaultTemplates.moldSignSeedID }),
            loaded.index.defaultID.map({ id in !loaded.templates.contains { $0.template.id == id } }) ?? true
        {
            var index = loaded.index
            index.defaultID = moldSign.template.id
            try saveIndex(index)
        }
        return created
    }

    /// The repair path for an unreadable `library.json`, run by `restoreDefaults`: the file is moved aside as
    /// `library.json.unreadable-<yyyyMMdd-HHmmss>` (its bytes kept), and a new index is built from the templates that
    /// load: MoldSign first, then ro, ru and en, then the rest by name; the default is MoldSign if present, else the
    /// first template.
    private func repairIndex() throws {
        let url = directory.appendingPathComponent(Self.indexFile)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stem = "\(Self.indexFile).unreadable-\(formatter.string(from: Date()))"
        var aside = directory.appendingPathComponent(stem)
        var counter = 2
        while (try? FileManager.default.attributesOfItem(atPath: aside.path)) != nil {
            aside = directory.appendingPathComponent("\(stem)-\(counter)")
            counter += 1
        }
        try FileManager.default.moveItem(at: url, to: aside)

        // With no index, load() lists the templates by name (then folder name).
        let templates = load().templates.map(\.template)
        let seedOrder = [DefaultTemplates.moldSignSeedID] + StampLanguage.allCases.map(DefaultTemplates.seedID)
        let seeded = seedOrder.flatMap { seed in templates.filter { $0.seedID == seed } }
        let rest = templates.filter { template in !seedOrder.contains { $0 == template.seedID } }
        let order = (seeded + rest).map(\.id)
        let moldSign = templates.first { $0.seedID == DefaultTemplates.moldSignSeedID }
        try writeIndex(TemplateLibraryIndex(defaultID: moldSign?.id ?? order.first, order: order))
    }

    /// Saves MoldSign with its emblem next to it; the image goes first so the template never points at nothing.
    private func saveMoldSign() throws -> StampTemplate {
        var template = DefaultTemplates.makeMoldSign()
        let fileName = try storeImage(
            DefaultTemplates.moldSignEmblemPNG, preferredName: DefaultTemplates.moldSignImageName,
            templateID: template.id, createFolder: true)
        for index in template.elements.indices {
            if case .image(var content) = template.elements[index].content {
                content.fileName = fileName
                template.elements[index].content = .image(content)
            }
        }
        try save(template)
        return template
    }

    // MARK: Helpers

    func templateFolder(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func writeIndex(_ index: TemplateLibraryIndex) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder.stamp.encode(index).write(
            to: directory.appendingPathComponent(Self.indexFile), options: .atomic)
    }

    func io<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as TemplateStoreError {
            throw error
        } catch {
            throw TemplateStoreError.io(error.localizedDescription)
        }
    }
}
