import Foundation
import Testing

@testable import EIDSignStamp

@Suite struct PlaceholderTests {
    @Test func substitutesAllPlaceholders() {
        let data = StampData(
            name: "Ion Popescu Ș", issuer: "MDQSign", serial: "0A0B0C", idnp: "", reason: "Sunt de acord",
            location: "Chișinău", date: StampTestEnv.d, timeZone: StampTestEnv.chisinau)
        #expect(
            Placeholders.substitute("{name}|{date}|{time}|{reason}|{location}|{issuer}|{serial}|{idnp}|{x}", data: data)
                == "Ion Popescu Ș|2026.11.20|12:00|Sunt de acord|Chișinău|MDQSign|0A0B0C||{x}")
    }

    @Test func dateUsesTheDataTimeZone() {
        let utc = StampData.sample(date: StampTestEnv.d, timeZone: TimeZone(identifier: "UTC")!)
        #expect(Placeholders.substitute("{time}", data: utc) == "10:00")
        let late = StampData.sample(date: StampTestEnv.d.addingTimeInterval(13 * 3600), timeZone: StampTestEnv.chisinau)
        #expect(Placeholders.substitute("{date} {time}", data: late) == "2026.11.21 01:00")
    }

    @Test func substitutedValuesAreNotSubstitutedAgain() {
        let data = StampData(
            name: "{issuer}", issuer: "X", serial: "", idnp: "", reason: "", location: "", date: StampTestEnv.d,
            timeZone: StampTestEnv.chisinau)
        #expect(Placeholders.substitute("{name}", data: data) == "{issuer}")
    }

    @Test func sampleValues() {
        let s = StampData.sample(date: StampTestEnv.d, timeZone: StampTestEnv.chisinau)
        #expect(s.name == "Ion Popescu" && s.issuer == "MDQSign" && s.serial == "0A0B0C")
        #expect(s.idnp == "0000000000000" && s.reason == "" && s.location == "")
    }

    @Test func allAndChipsFollowSpec() {
        #expect(Placeholders.all == ["{name}", "{date}", "{time}", "{seconds}", "{zone}", "{reason}", "{location}", "{issuer}", "{serial}", "{idnp}"])
        #expect(Placeholders.chips == ["{name}", "{date}", "{time}", "{seconds}", "{zone}", "{reason}", "{location}", "{issuer}", "{idnp}"])
    }

    @Test func secondsAndZone() {
        // 2026-11-21 12:05:09 UTC
        let winter = StampData.sample(date: Date(timeIntervalSince1970: 1_795_262_709), timeZone: StampTestEnv.chisinau)
        #expect(Placeholders.substitute("{time}:{seconds} {zone}", data: winter) == "14:05:09 EET")
        #expect(Placeholders.substitute("{date} {time}", data: winter) == "2026.11.21 14:05")
        // 2026-07-21 12:05:09 UTC
        let summer = StampData.sample(date: Date(timeIntervalSince1970: 1_784_635_509), timeZone: StampTestEnv.chisinau)
        #expect(Placeholders.substitute("{time}:{seconds} {zone}", data: summer) == "15:05:09 EEST")
    }
}
