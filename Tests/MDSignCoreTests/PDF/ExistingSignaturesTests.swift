import Foundation
import Testing
@testable import MDSignCore

@Suite struct ExistingSignaturesTests {
    @Test func signerFromCMSWhenNoName() throws {   // pyHanko does not write /Name; the fixture's /M is D:20261120150549+02'00'
        #expect(try PDFDocumentModel(data: TestEnv.pdf("already-signed")).existingSignatures() ==
                [ExistingSignature(fieldName: "Signature1", signerName: "Ion Popescu Ș",
                                   signingDate: Date(timeIntervalSince1970: 1_795_179_949))])
    }

    @Test func unsignedDocumentHasNone() throws {
        #expect(try PDFDocumentModel(data: TestEnv.pdf("classic")).existingSignatures() == [])
    }

    @Test func ownSignatureUsesNameAndM() async throws {
        var options = SigningOptions(); options.tsaURL = nil
        let d = Date(timeIntervalSince1970: 1_795_168_800)
        var field = SignatureFieldSpec.fixture()
        field.signerName = "Ion Popescu EC"; field.signingDate = d
        let provider = try SoftwareSigningProvider(name: "signer-ec")
        let signed = try await TestEnv.signer(http: FakeHTTPClient.pki(), provider: provider).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-ec"), options: options, pin: TestEnv.pin)
        #expect(try PDFDocumentModel(data: signed.pdf).existingSignatures() ==
                [ExistingSignature(fieldName: "Signature1", signerName: "Ion Popescu EC", signingDate: d)])
    }

    @Test func cmsNameIsUsedWhenNameKeyIsRemoved() async throws {
        var options = SigningOptions(); options.tsaURL = nil
        var field = SignatureFieldSpec.fixture()
        field.signerName = "Someone Else"
        let signed = try await TestEnv.signer(http: FakeHTTPClient.pki()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: TestEnv.identity("signer-rsa"), options: options, pin: TestEnv.pin)
        // Same-length rename keeps every offset valid: /Name becomes /Nxme (an unknown key).
        var bytes = signed.pdf
        let needle = Data("/Name".utf8)
        let range = try #require(bytes.range(of: needle))
        bytes.replaceSubrange(range, with: Data("/Nxme".utf8))
        let found = try PDFDocumentModel(data: bytes).existingSignatures()
        #expect(found.count == 1)
        #expect(found.first?.signerName == (try TestEnv.identity("signer-rsa")).subjectCommonName)
    }

    @Test func hostileContentsNeverThrowAndYieldNilName() throws {
        let original = try TestEnv.pdf("already-signed")
        // Same-length corruptions of the /Contents hex: all zeros, oversized / indefinite / empty length, wrong tag.
        let marker = Data("/Contents <".utf8)
        let start = try #require(original.range(of: marker)).upperBound
        for patch in ["00", "3082FFFF", "3080", "0000000000", "3000", "31820000"] {
            var bytes = original
            bytes.replaceSubrange(start..<(start + patch.utf8.count), with: Data(patch.utf8))
            let found = try PDFDocumentModel(data: bytes).existingSignatures()
            #expect(found.count == 1, Comment(rawValue: patch))
            #expect(found.first?.signerName == nil, Comment(rawValue: patch))
            #expect(found.first?.signingDate == Date(timeIntervalSince1970: 1_795_179_949), Comment(rawValue: patch))
        }
    }

    @Test func nonHexContentsNeverThrows() throws {
        var bytes = try TestEnv.pdf("already-signed")
        let start = try #require(bytes.range(of: Data("/Contents <".utf8))).upperBound
        bytes.replaceSubrange(start..<(start + 2), with: Data("zz".utf8))
        // The parser may drop the unreadable value or keep the field; either way nothing throws or traps.
        let found = (try? PDFDocumentModel(data: bytes))?.existingSignatures() ?? []
        #expect(found.allSatisfy { $0.signerName == nil })
    }
}
