import Foundation
import Testing

/// Reads App/EIDSign/Resources/Localizable.xcstrings as plain JSON: every key must be translated into ru and ro.
@Suite struct LocalizationCatalogTests {
    private static let catalogURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("App/EIDSign/Resources/Localizable.xcstrings")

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

    /// G4: the blocker line (`Messages.text(for:)`) says what guidance §3.1 says, in ru and ro; the key is the en text.
    @Test func blockerTextsMatchTheGuidance() throws {
        let strings = try #require(try Self.load()["strings"] as? JSON)
        let expected: [(key: String, ru: String, ro: String)] = [
            ("This document can't be signed — see the red banner above the page.",
             "Этот документ подписать нельзя — причина в красной плашке над страницей.",
             "Acest document nu poate fi semnat — motivul este în mesajul roșu de deasupra paginii."),
            ("To sign, eIDSign needs the card driver — see Settings → Card.",
             "Чтобы подписать, нужен драйвер карты — см. Настройки → «Карта».",
             "Pentru a semna, este nevoie de driverul cardului — vedeți Configurări → „Card”."),
            ("To sign, the card driver must load — see Settings → Card.",
             "Чтобы подписать, драйвер карты должен загрузиться — см. Настройки → «Карта».",
             "Pentru a semna, driverul cardului trebuie să se încarce — vedeți Configurări → „Card”."),
            ("To sign, insert the card into the reader.", "Чтобы подписать, вставьте карту в ридер.",
             "Pentru a semna, introduceți cardul în cititor."),
            ("To sign, insert a card with a signing certificate.", "Чтобы подписать, вставьте карту с сертификатом подписи.",
             "Pentru a semna, introduceți un card cu certificat de semnătură."),
            ("To sign, remove and reinsert the card — it couldn't be read.",
             "Чтобы подписать, выньте карту и вставьте снова — её не удалось прочитать.",
             "Pentru a semna, scoateți cardul și introduceți-l din nou — nu a putut fi citit."),
            ("Wait — the card is still being read.", "Подождите — карта ещё читается.",
             "Așteptați — cardul încă se citește."),
            ("Can't sign: the certificate expired on %@.", "Подписать нельзя: срок сертификата истёк %@.",
             "Nu se poate semna: certificatul a expirat la %@."),
            ("Can't sign: the PIN is blocked; ASP can unblock it.", "Подписать нельзя: PIN заблокирован, разблокировка — в ASP.",
             "Nu se poate semna: PIN-ul este blocat, deblocarea se face la ASP."),
            ("A visible signature needs a template — restore the defaults or choose Invisible.",
             "Для видимой подписи нужен шаблон — восстановите стандартные или выберите «Невидимая».",
             "Semnătura vizibilă are nevoie de un șablon — restaurați-le pe cele standard sau alegeți „Invizibilă”."),
            ("Fix template “%@” — the image “%@” is missing — or choose Invisible.",
             "Исправьте шаблон «%@» — в нём нет картинки «%@» — или выберите «Невидимая».",
             "Corectați șablonul „%@” — lipsește imaginea „%@” — sau alegeți „Invizibilă”."),
            ("Fix template “%@” — the image “%@” is damaged — or choose Invisible.",
             "Исправьте шаблон «%@» — картинка «%@» повреждена — или выберите «Невидимая».",
             "Corectați șablonul „%@” — imaginea „%@” este deteriorată — sau alegeți „Invizibilă”."),
        ]
        func value(_ key: String, _ language: String) -> String? {
            let entry = strings[key] as? JSON
            let unit = ((entry?["localizations"] as? JSON)?[language] as? JSON)?["stringUnit"] as? JSON
            return unit?["value"] as? String
        }
        for item in expected {
            #expect(value(item.key, "ru") == item.ru, "ru \(item.key)")
            #expect(value(item.key, "ro") == item.ro, "ro \(item.key)")
        }
    }
}
