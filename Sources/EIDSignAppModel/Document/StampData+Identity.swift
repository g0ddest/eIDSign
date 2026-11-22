import Foundation
import EIDSignCore
import EIDSignStamp

extension StampData {
    /// No identity → `.sample` (with the given reason and location). The issuer, serial and IDNP come from the
    /// certificate; what it lacks is empty.
    public init(identity: SigningIdentity?, reason: String, location: String, date: Date, timeZone: TimeZone = .current) {
        guard let identity else {
            var sample = StampData.sample(date: date, timeZone: timeZone)
            sample.reason = reason
            sample.location = location
            self = sample
            return
        }
        let summary = CertificateSummary(der: identity.certificateDER)
        self.init(name: identity.subjectCommonName, issuer: summary?.issuerCommonName ?? "",
                  serial: summary?.serialNumberHex ?? "", idnp: summary?.subjectSerialNumber ?? "",
                  reason: reason, location: location, date: date, timeZone: timeZone)
    }
}
