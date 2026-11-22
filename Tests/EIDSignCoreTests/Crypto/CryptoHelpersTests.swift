import Foundation
import SwiftASN1
import Testing
@testable import EIDSignCore

@Suite struct CryptoHelpersTests {
    @Test func digestInfoPrefix() {
        #expect(DigestInfo.sha256(Data(repeating: 0xAB, count: 32)).prefix(19) ==
            Data([0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20]))
        #expect(DigestInfo.sha256(Data(repeating: 0xAB, count: 32)).count == 51)
    }

    @Test func digestInfoPrefixEncodesSHA256OID() throws {
        var serializer = DER.Serializer()
        try serializer.serialize(OIDs.sha256)
        let oid = Data(serializer.serializedBytes)
        #expect(DigestInfo.sha256(Data(count: 32)).range(of: oid) != nil)
    }

    @Test func ecdsaRawToDER() throws {
        let r = Data([0x80] + Array(repeating: 0, count: 31)), s = Data(Array(repeating: 0, count: 31) + [0x05])
        #expect(try ECDSASignature.der(fromRaw: r + s) ==
            Data([0x30, 0x26, 0x02, 0x21, 0x00, 0x80] + Array(repeating: 0, count: 31) + [0x02, 0x01, 0x05]))
    }

    @Test func ecdsaRawStripsLeadingZerosAndHandlesLongForm() throws {
        let zero = Data(repeating: 0, count: 32)
        let s = Data(Array(repeating: 0, count: 31) + [0x7F])
        #expect(try ECDSASignature.der(fromRaw: zero + s) == Data([0x30, 0x06, 0x02, 0x01, 0x00, 0x02, 0x01, 0x7F]))
        // P-521 sized: 2 * 66 bytes with high bits set -> body of 138 bytes, long-form length
        let big = try ECDSASignature.der(fromRaw: Data(repeating: 0xFF, count: 132))
        #expect(big.prefix(3) == Data([0x30, 0x81, 0x8A]))
        #expect(big.count == 3 + 138)
    }

    @Test func ecdsaRawRejectsOddOrEmptyInput() {
        #expect(throws: SigningProviderError.self) { _ = try ECDSASignature.der(fromRaw: Data()) }
        #expect(throws: SigningProviderError.self) { _ = try ECDSASignature.der(fromRaw: Data(count: 63)) }
    }

    @Test func identityFieldsOfSignerRSA() throws {
        let fields = try CertificateInfo.identityFields(der: TestEnv.der("signer-rsa"))
        #expect(fields.cn == "Ion Popescu Ș")
        #expect(fields.keyAlgorithm == .rsa(bits: 2048))
        #expect(fields.nonRepudiation)
        #expect(!fields.isCA)
        #expect(fields.notAfter > Date())
    }

    @Test func identityFieldsOfSignerEC() throws {
        let fields = try CertificateInfo.identityFields(der: TestEnv.der("signer-ec"))
        #expect(fields.cn == "Ion Popescu EC")
        #expect(fields.keyAlgorithm == .ecP256)
        #expect(fields.nonRepudiation)
    }

    @Test func authCertificateHasNoNonRepudiation() throws {
        let fields = try CertificateInfo.identityFields(der: TestEnv.der("auth-rsa"))
        #expect(!fields.nonRepudiation)
        #expect(!fields.isCA)
    }

    @Test func subCAIsCA() throws {
        let fields = try CertificateInfo.identityFields(der: TestEnv.der("sub-ca"))
        #expect(fields.isCA)
    }

    @Test func garbageIsRejected() {
        #expect(throws: (any Error).self) { _ = try CertificateInfo.identityFields(der: Data([1, 2, 3])) }
        #expect(CertificateSummary(der: Data([1, 2, 3])) == nil)
    }

    @Test func summaryDescribesCertificate() throws {
        let summary = try #require(CertificateSummary(der: TestEnv.der("signer-ec")))
        #expect(summary.subjectCommonName == "Ion Popescu EC")
        #expect(summary.keyAlgorithm == .ecP256)
        #expect(summary.keyUsage.contains("nonRepudiation"))
        #expect(summary.issuerCommonName != nil)
    }
}
