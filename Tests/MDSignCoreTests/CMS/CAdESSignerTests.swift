import CryptoKit
import Foundation
import SwiftASN1
import Testing
@testable import MDSignCore

struct CAdESSignerTests {
    static func chain() throws -> [Data] { [try TestEnv.der("sub-ca"), try TestEnv.der("root-ca")] }

    static func makeDraft(_ name: String, digest: Data = Data(repeating: 7, count: 32),
                          chain: [Data]? = nil, provider: SoftwareSigningProvider? = nil) async throws -> CMSSignatureDraft {
        try await CAdESSigner.sign(
            contentDigest: digest, identity: TestEnv.identity(name), chainDER: chain ?? self.chain(),
            provider: provider ?? SoftwareSigningProvider(name: name), pin: TestEnv.pin)
    }

    @Test(arguments: ["signer-rsa", "signer-ec"]) func signedAttributes(name: String) async throws {
        let draft = try await Self.makeDraft(name)
        #expect(draft.signedAttributesDER.first == 0x31)
        let attrs = try TestCMS.attributes(draft.signedAttributesDER)
        #expect(attrs.map(\.encoded) == attrs.map(\.encoded).sorted(by: TestCMS.derOrder))
        #expect(Set(attrs.map(\.oid)) == ["1.2.840.113549.1.9.3", "1.2.840.113549.1.9.4", "1.2.840.113549.1.9.16.2.47"])
        #expect(try TestCMS.messageDigest(attrs) == Data(repeating: 7, count: 32))
        #expect(try TestCMS.essCertHash(attrs) == Data(SHA256.hash(data: TestEnv.der(name))))
        #expect(try TestEnv.verify(signature: draft.signatureValue, over: draft.signedAttributesDER, cert: TestEnv.der(name)))
    }

    @Test func providerCalledOnceWithOnePinRequest() async throws {
        let provider = try SoftwareSigningProvider(name: "signer-rsa")
        _ = try await Self.makeDraft("signer-rsa", provider: provider)
        #expect(provider.pinCalls == 1)
    }

    @Test(arguments: ["signer-rsa", "signer-ec"]) func contentInfoStructure(name: String) async throws {
        let signer = try TestEnv.der(name)
        // The signer and a duplicate sub-ca in the chain must not repeat.
        let chain = try [signer, TestEnv.der("sub-ca"), TestEnv.der("root-ca"), TestEnv.der("sub-ca")]
        let draft = try await Self.makeDraft(name, chain: chain)
        let expectedCerts = try [signer, TestEnv.der("sub-ca"), TestEnv.der("root-ca")]
        #expect(draft.certificatesDER == expectedCerts)

        let contentInfo = try draft.encodedContentInfo(timestampToken: nil)
        let sd = try TestCMS.signedData(contentInfo)
        #expect(sd.version == 1)
        let sha256Alg = Data([0x30, 0x0b, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01])
        #expect(sd.digestAlgorithms == [sha256Alg])
        #expect(try TestCMS.oid(sd.encapContentInfo[0]) == "1.2.840.113549.1.7.1")
        #expect(sd.encapContentInfo.count == 1)
        #expect(sd.certificates == expectedCerts)

        // SignerInfo: version, sid, digestAlgorithm, [0] signedAttrs, signatureAlgorithm, signature
        let si = sd.signerInfo
        #expect(try TestCMS.primitive(si[0]) == Data([1]))
        let sid = try TestCMS.children(si[1])
        let certificate = try DER.parse([UInt8](signer))
        let tbs = try TestCMS.children(TestCMS.children(certificate)[0])
        let tbsOffset = tbs[0].identifier == ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific) ? 1 : 0
        #expect(try TestCMS.der(sid[0]) == TestCMS.der(tbs[tbsOffset + 2]))      // issuer verbatim
        #expect(try TestCMS.der(sid[1]) == TestCMS.der(tbs[tbsOffset]))          // serial
        #expect(try TestCMS.der(si[2]) == sha256Alg)
        #expect(si[3].identifier == ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific))
        var asSet = try TestCMS.der(si[3])
        asSet[asSet.startIndex] = 0x31
        #expect(asSet == draft.signedAttributesDER)
        let algorithm = try TestCMS.der(si[4])
        if name == "signer-rsa" {
            #expect(algorithm == Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x0b, 0x05, 0x00]))
        } else {
            #expect(algorithm == Data([0x30, 0x0a, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02]))
        }
        #expect(try TestCMS.primitive(si[5]) == draft.signatureValue)
        #expect(si.count == 6)
        #expect(try TestCMS.unsignedAttributes(contentInfo: contentInfo).isEmpty)
    }

    @Test func timestampGoesToUnsignedAttributes() async throws {
        let draft = try await Self.makeDraft("signer-rsa")
        let token = try TestEnv.net("tsa-token.der")
        let contentInfo = try draft.encodedContentInfo(timestampToken: token)
        let unsigned = try TestCMS.unsignedAttributes(contentInfo: contentInfo)
        #expect(unsigned.map(\.oid) == ["1.2.840.113549.1.9.16.2.14"])
        #expect(try TestCMS.attributeValue(unsigned[0]) == token)
        // Signed part is untouched by the timestamp.
        let plain = try TestCMS.signedData(draft.encodedContentInfo(timestampToken: nil))
        let stamped = try TestCMS.signedData(contentInfo)
        #expect(try TestCMS.der(plain.signerInfo[3]) == TestCMS.der(stamped.signerInfo[3]))
    }

    @Test(.enabled(if: TestEnv.integration)) func opensslVerifiesDetached() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mdsign-cms-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let content = Data("hello".utf8)
        for name in ["signer-rsa", "signer-ec"] {
            let draft = try await Self.makeDraft(name, digest: Data(SHA256.hash(data: content)))
            try draft.encodedContentInfo(timestampToken: nil).write(to: dir.appendingPathComponent("sig.der"))
            try content.write(to: dir.appendingPathComponent("data.bin"))
            let result = try ExternalTools.run("/opt/homebrew/opt/openssl@3/bin/openssl", [
                "cms", "-verify", "-binary", "-inform", "DER",
                "-in", dir.appendingPathComponent("sig.der").path,
                "-content", dir.appendingPathComponent("data.bin").path,
                "-CAfile", TestEnv.fixtures.appendingPathComponent("pki/root-ca.pem").path,
                "-purpose", "any", "-out", "/dev/null",
            ])
            #expect(result.stderr.contains("Verification successful"), "\(name): \(result.stderr)")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MDSIGN_REFERENCE_PDF"] != nil))
    func referenceHasSameMandatoryShape() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["MDSIGN_REFERENCE_PDF"])
        let pdf = try Data(contentsOf: URL(fileURLWithPath: path))
        let reference = try Self.contentsCMS(pdf)
        let ours = try await Self.makeDraft("signer-rsa").encodedContentInfo(timestampToken: nil)
        for cms in [reference, ours] {
            let sd = try TestCMS.signedData(cms)
            let sha256Alg = Data([0x30, 0x0b, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01])
            #expect(sd.digestAlgorithms.contains(sha256Alg))
            let signed = try #require(sd.signerInfo.first {
                $0.identifier == ASN1Identifier(tagWithNumber: 0, tagClass: .contextSpecific)
            })
            let oids = Set(try TestCMS.attributes(node: signed).map(\.oid))
            #expect(oids.contains("1.2.840.113549.1.9.3"))
            #expect(oids.contains("1.2.840.113549.1.9.4"))
            #expect(oids.contains("1.2.840.113549.1.9.16.2.47") || oids.contains("1.2.840.113549.1.9.16.2.12"))
        }
    }

    /// DER ContentInfo from the first /Contents <hex> of a PDF (trailing zero padding stripped by the parser).
    static func contentsCMS(_ pdf: Data) throws -> Data {
        let text = String(decoding: pdf, as: UTF8.self)
        let marker = try #require(text.range(of: "/Contents <"))
        let rest = text[marker.upperBound...]
        let hex = try #require(rest.firstIndex(of: ">")).self
        var bytes: [UInt8] = []
        var chars = rest[..<hex].makeIterator()
        while let a = chars.next(), let b = chars.next() { bytes.append(UInt8(String([a, b]), radix: 16) ?? 0) }
        let node = try DER.parse(bytes)   // parses the first element; trailing padding is ignored by length
        var serializer = DER.Serializer()
        serializer.serialize(node)
        return Data(serializer.serializedBytes)
    }
}
