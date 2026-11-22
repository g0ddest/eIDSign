import Foundation

/// The values a stamp is rendered with.
public struct StampData: Sendable, Hashable {
    public var name: String
    public var issuer: String
    public var serial: String
    public var idnp: String
    public var reason: String
    public var location: String
    public var date: Date
    public var timeZone: TimeZone

    public init(
        name: String, issuer: String, serial: String, idnp: String, reason: String, location: String, date: Date,
        timeZone: TimeZone
    ) {
        self.name = name
        self.issuer = issuer
        self.serial = serial
        self.idnp = idnp
        self.reason = reason
        self.location = location
        self.date = date
        self.timeZone = timeZone
    }

    /// Placeholder data for previews.
    public static func sample(date: Date, timeZone: TimeZone = .current) -> StampData {
        StampData(
            name: "Ion Popescu", issuer: "MDQSign", serial: "0A0B0C", idnp: "0000000000000", reason: "",
            location: "", date: date, timeZone: timeZone)
    }
}
