import Foundation
import Testing
@testable import MDSignCore

// Fixtures/certs/no-sources.der, a leaf of the test sub CA without AIA/OCSP and without a CRL distribution point:
//   openssl req -new -key pki/auth-rsa.key.pem -subj "/CN=No Revocation Sources" -out nosrc.csr
//   openssl x509 -req -in nosrc.csr -CA pki/sub-ca.pem -CAkey pki/sub-ca.key.pem -set_serial 0x4E4F53 -days 7300 \
//     -sha256 -extfile nosrc.ext -outform DER -out certs/no-sources.der
//   (nosrc.ext: basicConstraints = CA:false / keyUsage = critical, digitalSignature / authorityKeyIdentifier = keyid:always)
// openssl is /opt/homebrew/opt/openssl@3/bin/openssl; run from Tests/MDSignCoreTests/Fixtures.

@Suite struct LTVOutcomeTests {
    private func problems(_ warnings: [SigningWarning]) -> [String] {
        for case .ltvIncomplete(let problems) in warnings { return problems }
        return []
    }

    @Test func redundantFailureKeepsBLT() throws {
        let failures = ["ocsp http://127.0.0.1:18082: http(500)"]
        let outcome = PAdESSigner.ltvOutcome(revocation: RevocationData(failures: failures), tsaChainFound: true, dssFailure: nil)
        #expect(outcome.level == .blt)
        #expect(outcome.warnings == [.revocationSourceFailed(failures)])
    }

    @Test func cleanRunIsBLTWithoutWarnings() {
        let outcome = PAdESSigner.ltvOutcome(revocation: RevocationData(), tsaChainFound: true, dssFailure: nil)
        #expect(outcome.level == .blt); #expect(outcome.warnings.isEmpty)
    }

    @Test func uncoveredGivesBT() throws {
        let revocation = RevocationData(uncovered: [try TestEnv.cert("no-sources")])
        let outcome = PAdESSigner.ltvOutcome(revocation: revocation, tsaChainFound: true, dssFailure: nil)
        #expect(outcome.level == .bt)
        #expect(problems(outcome.warnings).contains("No Revocation Sources: no revocation data"))
        #expect(!outcome.warnings.contains { if case .revocationSourceFailed = $0 { true } else { false } })
    }

    @Test func problemsComeInTheDocumentedOrder() throws {
        let revocation = RevocationData(revoked: [try TestEnv.der("tsa")], failures: ["crl x: y"],
                                        uncovered: [try TestEnv.cert("no-sources")])
        let outcome = PAdESSigner.ltvOutcome(revocation: revocation, tsaChainFound: false, dssFailure: "dss: boom")
        #expect(outcome.level == .bt)
        #expect(outcome.warnings == [.ltvIncomplete([
            "No Revocation Sources: no revocation data", "crl x: y",
            "timestamp: the TSA certificate was not found in the token",
            "revoked certificate in a chain: MDSign Test TSA", "dss: boom",
        ])])
    }

    @Test func missingTSAChainGivesBT() {
        let outcome = PAdESSigner.ltvOutcome(revocation: RevocationData(), tsaChainFound: false, dssFailure: nil)
        #expect(outcome.level == .bt)
        #expect(problems(outcome.warnings) == ["timestamp: the TSA certificate was not found in the token"])
    }

    @Test func dssFailureGivesBT() {
        let outcome = PAdESSigner.ltvOutcome(revocation: RevocationData(), tsaChainFound: true, dssFailure: "dss: broken")
        #expect(outcome.level == .bt)
        #expect(problems(outcome.warnings) == ["dss: broken"])
    }

    @Test func revokedTSACertificateGivesBT() throws {
        let revocation = RevocationData(revoked: [try TestEnv.der("tsa")])
        let outcome = PAdESSigner.ltvOutcome(revocation: revocation, tsaChainFound: true, dssFailure: nil)
        #expect(outcome.level == .bt)
        #expect(problems(outcome.warnings) == ["revoked certificate in a chain: MDSign Test TSA"])
    }

    @Test func revokedIssuerRefuses() throws {
        let chain = [try TestEnv.der("signer-rsa"), try TestEnv.der("sub-ca"), try TestEnv.der("root-ca")]
        let signer = chain[0]
        #expect {
            try PAdESSigner.refuseRevoked(RevocationData(revoked: [chain[1]]), signer: signer, signerChain: chain)
        } throws: { if case PAdESError.issuerCertificateRevoked = $0 { true } else { false } }
        #expect {
            try PAdESSigner.refuseRevoked(RevocationData(revoked: [chain[1], signer]), signer: signer, signerChain: chain)
        } throws: { if case PAdESError.signerCertificateRevoked = $0 { true } else { false } }
        try PAdESSigner.refuseRevoked(RevocationData(revoked: [try TestEnv.der("tsa")]), signer: signer, signerChain: chain)
    }
}
