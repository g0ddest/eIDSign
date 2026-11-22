import Foundation

public enum Placeholders {
    public static let all: [String] = [
        "{name}", "{date}", "{time}", "{seconds}", "{zone}", "{reason}", "{location}", "{issuer}", "{serial}", "{idnp}",
    ]

    /// The editor's insert chips; `{serial}` is deliberately not offered there.
    public static let chips: [String] = ["{name}", "{date}", "{time}", "{seconds}", "{zone}", "{reason}", "{location}", "{issuer}", "{idnp}"]

    /// `{date}` is `yyyy.MM.dd`, `{time}` is `HH:mm` and `{seconds}` is `ss` in `data.timeZone`; `{zone}` is its abbreviation (EET, EEST). Unknown `{...}` stay as they are.
    /// Substituted values are never scanned again.
    public static func substitute(_ text: String, data: StampData) -> String {
        guard text.contains("{") else { return text }
        let values = [
            "{name}": data.name, "{reason}": data.reason, "{location}": data.location, "{issuer}": data.issuer,
            "{serial}": data.serial, "{idnp}": data.idnp,
        ]
        var result = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            let tail = rest[open...]
            if let close = tail.firstIndex(of: "}") {
                let token = String(tail[...close])
                let replacement =
                    switch token {
                    case "{date}": format(data, "yyyy.MM.dd")
                    case "{time}": format(data, "HH:mm")
                    case "{seconds}": format(data, "ss")
                    case "{zone}": zoneAbbreviation(data)
                    default: values[token]
                    }
                if let replacement {
                    result += replacement
                    rest = tail[tail.index(after: close)...]
                    continue
                }
            }
            result.append("{")
            rest = tail.dropFirst()
        }
        return result + rest
    }

    /// EET / EEST for Europe/Chisinau. Not DateFormatter's `zzz` (prints "GMT+2" for en_US) and not
    /// `TimeZone.abbreviation(for:)` (follows the app's language: "GMT+2" under ru). en_GB spells the Eastern European names.
    private static func zoneAbbreviation(_ data: StampData) -> String {
        let style: TimeZone.NameStyle =
            data.timeZone.isDaylightSavingTime(for: data.date) ? .shortDaylightSaving : .shortStandard
        return data.timeZone.localizedName(for: style, locale: Locale(identifier: "en_GB"))
            ?? data.timeZone.abbreviation(for: data.date) ?? ""
    }

    private static func format(_ data: StampData, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = data.timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: data.date)
    }
}
