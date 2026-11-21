import Foundation
import Testing

@testable import MDSignStamp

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
        #expect(Placeholders.all == ["{name}", "{date}", "{time}", "{reason}", "{location}", "{issuer}", "{serial}", "{idnp}"])
        #expect(Placeholders.chips == ["{name}", "{date}", "{time}", "{reason}", "{location}", "{issuer}", "{idnp}"])
    }
}
