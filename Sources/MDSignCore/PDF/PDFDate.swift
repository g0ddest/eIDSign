import Foundation

enum PDFDate {
    /// PDF date string, e.g. "D:20261120120000+02'00'".
    static func string(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = timeZone.secondsFromGMT(for: date)
        let sign = offset < 0 ? "-" : "+"
        let minutes = abs(offset) / 60
        return String(format: "D:%04d%02d%02d%02d%02d%02d%@%02d'%02d'",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0,
                      sign, minutes / 60, minutes % 60)
    }

    /// Parses "D:YYYY[MM[DD[HH[mm[SS]]]]][Z|±HH['mm[']]]"; a missing zone means UTC. nil for anything else.
    static func parse(_ text: String) -> Date? {
        let bytes = Array(text.utf8)
        guard bytes.starts(with: Array("D:".utf8)) else { return nil }
        var i = 2

        func digits(_ count: Int) -> Int? {
            guard i + count <= bytes.count else { return nil }
            var value = 0
            for b in bytes[i..<(i + count)] {
                guard (0x30...0x39).contains(b) else { return nil }
                value = value * 10 + Int(b - 0x30)
            }
            i += count
            return value
        }

        guard let year = digits(4) else { return nil }
        // Month and day default to 1, the time fields to 0; each field needs both digits.
        var fields = [1, 1, 0, 0, 0]   // month, day, hour, minute, second
        for index in fields.indices {
            guard i < bytes.count, (0x30...0x39).contains(bytes[i]) else { break }
            guard let value = digits(2) else { return nil }
            fields[index] = value
        }

        var offset = 0
        if i < bytes.count {
            let zone = bytes[i]
            i += 1
            switch zone {
            case UInt8(ascii: "Z"): break
            case UInt8(ascii: "+"), UInt8(ascii: "-"):
                guard let hours = digits(2), hours <= 23 else { return nil }
                var minutes = 0
                if i < bytes.count {
                    if bytes[i] == UInt8(ascii: "'") { i += 1 }
                    guard let m = digits(2), m <= 59 else { return nil }
                    minutes = m
                }
                offset = (hours * 3600 + minutes * 60) * (zone == UInt8(ascii: "-") ? -1 : 1)
            default: return nil
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "'") { i += 1 }
            guard i == bytes.count else { return nil }
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: fields[0], day: fields[1],
                                        hour: fields[2], minute: fields[3], second: fields[4])
        guard fields[0] >= 1, fields[0] <= 12, fields[1] >= 1, fields[2] <= 23, fields[3] <= 59, fields[4] <= 59,
              let date = calendar.date(from: components),
              calendar.dateComponents([.month, .day], from: date).day == fields[1] else { return nil }
        return date.addingTimeInterval(-TimeInterval(offset))
    }
}
