import Foundation
import Testing

/// Reads App/MDSign/Resources/Localizable.xcstrings as plain JSON: every key must be translated into ru and ro.
@Suite struct LocalizationCatalogTests {
    private static let catalogURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/MDSign/Resources/Localizable.xcstrings")

    private typealias JSON = [String: Any]

    private static func load() throws -> JSON {
        let data = try Data(contentsOf: catalogURL)
        return try #require(try JSONSerialization.jsonObject(with: data) as? JSON)
    }

    private static func isTranslated(_ unit: Any?) -> Bool {
        guard let unit = (unit as? JSON)?["stringUnit"] as? JSON else { return false }
        return unit["state"] as? String == "translated" && !((unit["value"] as? String) ?? "").isEmpty
    }

    /// nil when the plural variation is absent; otherwise the categories whose units are translated.
    private static func pluralCategories(_ localization: JSON?) -> Set<String>? {
        guard let plural = ((localization?["variations"] as? JSON)?["plural"]) as? JSON else { return nil }
        return Set(plural.filter { isTranslated($0.value) }.keys)
    }

    @Test func everyStringIsTranslated() throws {
        let catalog = try Self.load()
        #expect(catalog["sourceLanguage"] as? String == "en")
        let strings = try #require(catalog["strings"] as? JSON)
        #expect(!strings.isEmpty)
        let required: [(String, Set<String>)] = [("ru", ["one", "few", "many", "other"]), ("ro", ["one", "few", "other"])]
        for (key, entry) in strings.sorted(by: { $0.key < $1.key }) {
            let entry = try #require(entry as? JSON, "\(key)")
            if entry["shouldTranslate"] as? Bool == false { continue }
            let localizations = entry["localizations"] as? JSON ?? [:]
            if let en = Self.pluralCategories(localizations["en"] as? JSON) {
                #expect(en == ["one", "other"], "en plural categories of \(key)")
            }
            for (language, categories) in required {
                let localization = localizations[language] as? JSON
                if let plural = Self.pluralCategories(localization) {
                    #expect(plural == categories, "\(language) plural categories of \(key)")
                } else {
                    #expect(Self.isTranslated(localization), "\(language) translation of \(key)")
                }
            }
        }
    }

    @Test func noStaleStrings() throws {
        let strings = try #require(try Self.load()["strings"] as? JSON)
        for (key, entry) in strings {
            #expect((entry as? JSON)?["extractionState"] as? String != "stale", "stale: \(key)")
        }
    }
}
