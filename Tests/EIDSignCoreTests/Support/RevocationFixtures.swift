import Foundation
@testable import EIDSignCore

extension RevocationData {
    /// 3 certificates (signer-rsa, sub-ca, root-ca), 1 OCSP response, 2 CRLs (sub-ca, root-ca); nothing revoked.
    static var fixture: RevocationData {
        get throws {
            RevocationData(
                certificates: try ["signer-rsa", "sub-ca", "root-ca"].map { try TestEnv.der($0) },
                ocsps: [try TestEnv.net("ocsp-signer-rsa.der")],
                crls: try ["sub-ca", "root-ca"].map {
                    try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/\($0).crl"))
                })
        }
    }
}
