import Foundation
import SwiftASN1
import Testing
import X509

@testable import EIDSignCore

struct DocumentSigningSuitabilityTests {
    private static let clientAuth: ASN1ObjectIdentifier = [1, 3, 6, 1, 5, 5, 7, 3, 2]
    private static let documentSigning: ASN1ObjectIdentifier = [1, 3, 6, 1, 5, 5, 7, 3, 36]
    private static let codeSigning: ASN1ObjectIdentifier = [1, 3, 6, 1, 5, 5, 7, 3, 3]
    private static let serverAuth: ASN1ObjectIdentifier = [1, 3, 6, 1, 5, 5, 7, 3, 1]

    private func suitable(_ der: Data) -> Bool { DocumentSigningSuitability.isSuitable(certificateDER: der) }

    @Test func noExtensionsIsSuitable() throws {
        #expect(suitable(try TestCertificates.make(cn: "Org")))
    }

    @Test func selfSignedWithCAIsSuitable() throws {
        let der = try TestCertificates.make(cn: "Org CA", keyUsage: KeyUsage(digitalSignature: true, keyCertSign: true), isCA: true)
        #expect(suitable(der))
    }

    @Test func clientAuthOnlyIsSuitable() throws {
        #expect(suitable(try TestCertificates.make(cn: "Org", eku: [Self.clientAuth])))
    }

    @Test func documentSigningEKUIsSuitable() throws {
        #expect(suitable(try TestCertificates.make(cn: "Org", eku: [Self.documentSigning])))
    }

    @Test func codeSigningOnlyIsHidden() throws {
        #expect(!suitable(try TestCertificates.make(cn: "Dev", eku: [Self.codeSigning])))
    }

    @Test func serverAuthOnlyIsHidden() throws {
        #expect(!suitable(try TestCertificates.make(cn: "Host", eku: [Self.serverAuth])))
    }

    @Test func keyUsageWithoutSignatureIsHidden() throws {
        #expect(!suitable(try TestCertificates.make(cn: "Org", keyUsage: KeyUsage(keyEncipherment: true))))
    }

    @Test func nonRepudiationOnlyIsSuitable() throws {
        #expect(suitable(try TestCertificates.make(cn: "Org", keyUsage: KeyUsage(nonRepudiation: true))))
    }

    @Test func appleIssuedIsHidden() throws {
        let der = try TestCertificates.make(
            cn: "Developer", issuerCN: "Apple Worldwide Developer Relations Certification Authority",
            issuerOrganization: "Apple Inc.")
        #expect(!suitable(der))
    }

    /// iCloud / idms identities: the issuer's CN is a reverse-DNS name like "com.apple.idms.appleid.prd.…".
    @Test func comAppleIssuerIsHidden() throws {
        #expect(!suitable(try TestCertificates.make(cn: "user", issuerCN: "com.apple.idms.appleid.prd.0123456789abcdef")))
        #expect(!suitable(try TestCertificates.make(cn: "com.apple.kerberos.kdc")))
        #expect(suitable(try TestCertificates.make(cn: "Org", issuerCN: "Applebee Org CA")))
    }

    @Test func garbageIsHidden() {
        #expect(!suitable(Data([1, 2, 3])))
    }
}
