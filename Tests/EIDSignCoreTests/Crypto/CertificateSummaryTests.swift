import Foundation
import Testing
@testable import EIDSignCore

@Suite struct CertificateSummaryTests {
    // Fixtures/certs/idnp-sample.der (key discarded), run from the repository root:
    //   /opt/homebrew/opt/openssl@3/bin/openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
    //     -keyout /dev/null -subj "/CN=Ion Popescu/serialNumber=0000000000000" -set_serial 0x0A0B0C -days 3650 \
    //     -outform DER -out Tests/EIDSignCoreTests/Fixtures/certs/idnp-sample.der
    @Test func subjectSerialNumberAndSerialHex() throws {
        let s = try #require(CertificateSummary(der: TestEnv.cert("idnp-sample")))
        #expect(s.subjectSerialNumber == "0000000000000")
        #expect(s.serialNumberHex == "0A0B0C")
        #expect(s.subjectCommonName == "Ion Popescu")
    }

    @Test func signerWithoutSubjectSerial() throws {
        let s = try #require(CertificateSummary(der: TestEnv.der("signer-rsa")))
        #expect(s.subjectSerialNumber == nil)
        #expect(s.serialNumberHex == "1000")
        #expect(s.issuerCommonName == "MDSign Test Sub CA")
    }
}
