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
}

public enum TemplateStoreError: Error, Equatable {
    case unsupportedImage
    case imageTooLarge
    case io(String)
}

/// Templates on disk: `<directory>/<uuid>/template.json` plus the template's images beside it,
/// and `<directory>/library.json` for the order and the default.
public struct TemplateStore: Sendable {
    public static let maxImageBytes = 20 * 1024 * 1024
    private static let maxTemplateBytes = 2 * 1024 * 1024
    private static let maxImagePixels = 100_000_000
    private static let templateFile = "template.json"
    private static let indexFile = "library.json"

    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    // MARK: Loading

    public func load() -> TemplateLoadResult {
        let index = readIndex() ?? TemplateLibraryIndex(defaultID: nil, order: [])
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
        return TemplateLoadResult(templates: templates, skipped: skipped, index: index, defaultID: defaultID)
    }

    private struct VersionProbe: Decodable { let version: Int }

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
            template.id.uuidString.caseInsensitiveCompare(url.lastPathComponent) == .orderedSame,
            template.canvas.width.isFinite, template.canvas.height.isFinite,
            template.canvas.width > 0, template.canvas.height > 0
        else { return .skipped(.unreadable) }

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
        return .loaded(LoadedTemplate(template: template, images: images, problems: problems))
    }

    private func readIndex() -> TemplateLibraryIndex? {
        guard let data = readFile(directory.appendingPathComponent(Self.indexFile), maxBytes: Self.maxTemplateBytes)
        else { return nil }
        return try? JSONDecoder.stamp.decode(TemplateLibraryIndex.self, from: data)
    }

    /// Reads a regular file of at most `maxBytes`. Symbolic links, special files, oversized and unreadable files give `nil`.
    /// Never reads more than `maxBytes + 1` bytes.
    private func readFile(_ url: URL, maxBytes: Int) -> Data? {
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

    private enum ImageInspection {
        case valid(CGImageSource, pathExtension: String)
        case unsupported
        case tooLarge
    }

    /// The one image check for saving and loading: PNG or JPEG, within the byte cap, and with pixel dimensions
    /// (read from the properties, before any decode) within the pixel cap.
    private static func inspectImage(_ data: Data) -> ImageInspection {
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
    private static func isPlainFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains(":") && !name.contains("\0")
    }

    // MARK: Writing

    public func save(_ template: StampTemplate) throws {
        try io {
            let folder = templateFolder(template.id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder.stamp.encode(template).write(
                to: folder.appendingPathComponent(Self.templateFile), options: .atomic)
            var index = readIndex() ?? TemplateLibraryIndex(defaultID: nil, order: [])
            if !index.order.contains(template.id) {
                index.order.append(template.id)
                try writeIndex(index)
            }
        }
    }

    public func delete(id: UUID) throws {
        try io {
            let folder = templateFolder(id)
            if FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.removeItem(at: folder)
            }
            var index = readIndex() ?? TemplateLibraryIndex(defaultID: nil, order: [])
            index.order.removeAll { $0 == id }
            if index.defaultID == id { index.defaultID = nil }
            try writeIndex(index)
        }
    }

    public func saveIndex(_ index: TemplateLibraryIndex) throws {
        try io { try writeIndex(index) }
    }

    /// Stores a PNG or JPEG next to the template and returns its file name, made unique within the template.
    public func saveImage(_ data: Data, preferredName: String, templateID: UUID) throws -> String {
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
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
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
        var index = readIndex() ?? TemplateLibraryIndex(defaultID: nil, order: [])
        index.defaultID = moldSign.id
        try saveIndex(index)
        return true
    }

    /// Re-creates the built-in templates whose `seedID` is not among the loadable ones.
    /// The default changes only when the current one no longer exists: then it becomes MoldSign.
    @discardableResult
    public func restoreDefaults() throws -> [UUID] {
        let present = Set(load().templates.compactMap(\.template.seedID))
        var created: [UUID] = []
        if !present.contains(DefaultTemplates.moldSignSeedID) { created.append(try saveMoldSign().id) }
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

    /// Saves MoldSign with its emblem next to it; the image goes first so the template never points at nothing.
    private func saveMoldSign() throws -> StampTemplate {
        var template = DefaultTemplates.makeMoldSign()
        let fileName = try saveImage(
            DefaultTemplates.moldSignEmblemPNG, preferredName: DefaultTemplates.moldSignImageName,
            templateID: template.id)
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

    private func templateFolder(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func writeIndex(_ index: TemplateLibraryIndex) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder.stamp.encode(index).write(
            to: directory.appendingPathComponent(Self.indexFile), options: .atomic)
    }

    private func io<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as TemplateStoreError {
            throw error
        } catch {
            throw TemplateStoreError.io(error.localizedDescription)
        }
    }
}
