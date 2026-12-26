import CoreGraphics
import Crypto
import Foundation
import Security
import SwiftASN1
import Testing
import X509
@testable import EIDSignCore

/// A `KeychainSource` over fixed items: no keychain is touched. Counts the calls of each kind.
private final class InMemoryKeychainSource: KeychainSource, @unchecked Sendable {
    let stored: [KeychainItem]
    private let lock = NSLock()
    private var itemsCalls = 0
    private var keyCalls = 0

    init(items: [KeychainItem]) { stored = items }

    func items() throws -> [KeychainItem] {
        lock.withLock { itemsCalls += 1 }
        return stored
    }

    func key(certificateSHA1: Data) throws -> KeychainKey? {
        lock.withLock { keyCalls += 1 }
        return stored.first { Data(Insecure.SHA1.hash(data: $0.certificateDER)) == certificateSHA1 }
            .map { KeychainKey(privateKey: $0.privateKey, isTokenBacked: $0.isTokenBacked) }
    }

    var counts: (items: Int, key: Int) { lock.withLock { (itemsCalls, keyCalls) } }
}

private let field = SignatureFieldSpec.fixture(rect: CGRect(x: 50, y: 50, width: 200, height: 70))
private let codeSigningOID: ASN1ObjectIdentifier = [1, 3, 6, 1, 5, 5, 7, 3, 3]

/// Fails the test if the provider ever asks for a PIN.
private let pinNeverAsked: PinSource = { _ in
    Issue.record("pin asked")
    return []
}

private func liveHTTP() -> FakeHTTPClient { FakeHTTPClient(passthrough: URLSessionHTTPClient()) }

/// A Fixtures/pki identity (`signer-rsa`, `signer-ec`) as a software keychain item.
private func fixtureItem(_ name: String, chain: [String] = [], tokenBacked: Bool = false) throws -> KeychainItem {
    KeychainItem(certificateDER: try TestEnv.der(name), privateKey: try SoftwareSigningProvider.privateKey(name: name),
                 chainDER: try chain.map(TestEnv.der), isTokenBacked: tokenBacked)
}

/// A self-signed synthetic P-256 certificate and its key as a keychain item.
private func syntheticItem(
    cn: String, keyUsage: X509.KeyUsage? = nil, eku: [ASN1ObjectIdentifier]? = nil, isCA: Bool = false
) throws -> (item: KeychainItem, key: P256.Signing.PrivateKey) {
    let key = P256.Signing.PrivateKey()
    let der = try TestCertificates.make(cn: cn, keyUsage: keyUsage, eku: eku, isCA: isCA, key: key)
    var error: Unmanaged<CFError>?
    let secKey = try #require(SecKeyCreateWithData(
        key.x963Representation as CFData,
        [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, &error))
    return (KeychainItem(certificateDER: der, privateKey: secKey, chainDER: [], isTokenBacked: false), key)
}

private func provider(_ items: [KeychainItem], showAll: Bool = false) -> KeychainProvider {
    KeychainProvider(source: InMemoryKeychainSource(items: items), showAll: { showAll })
}

private func digest(_ message: Data) -> Data { Data(SHA256.hash(data: message)) }

@Suite struct KeychainProviderTests {
    // MARK: identities()

    @Test func listsSoftwareIdentitiesWithKeychainFields() async throws {
        let ids = try await provider([fixtureItem("signer-rsa", chain: ["sub-ca"])]).identities()
        let id = try #require(ids.first)
        #expect(ids.count == 1)
        #expect(id.providerID == "keychain"); #expect(id.providerID == KeychainProvider.providerID)
        #expect(id.tokenLabel == "Keychain"); #expect(id.slotID == 0)
        #expect(id.keyID == Data(Insecure.SHA1.hash(data: try TestEnv.der("signer-rsa"))))
        #expect(id.certificateDER == (try TestEnv.der("signer-rsa")))
        #expect(id.chainDER == [try TestEnv.der("sub-ca")])
        #expect(id.keyAlgorithm == .rsa(bits: 2048))
        #expect(id.isKeychain)
        #expect(try !TestEnv.identity("signer-rsa").isKeychain)
    }

    @Test func skipsTokenBackedItems() async throws {
        let ids = try await provider([fixtureItem("signer-rsa", tokenBacked: true), fixtureItem("signer-ec")]).identities()
        #expect(ids.map(\.certificateDER) == [try TestEnv.der("signer-ec")])
    }

    @Test func keepsSelfSignedCA() async throws {
        let org = try syntheticItem(cn: "Org", isCA: true)
        let ids = try await provider([org.item]).identities()
        #expect(ids.map(\.subjectCommonName) == ["Org"])
    }

    @Test func hidesUnsuitableUnlessShowAll() async throws {
        let codeSigning = try syntheticItem(cn: "Code Signing", eku: [codeSigningOID])
        let rsa = try fixtureItem("signer-rsa")
        #expect(try await provider([codeSigning.item, rsa]).identities().map(\.subjectCommonName)
            == [try TestEnv.identity("signer-rsa").subjectCommonName])
        #expect(try await provider([codeSigning.item, rsa], showAll: true).identities().count == 2)
    }

    @Test func skipsUnreadableCertificates() async throws {
        let rsa = try fixtureItem("signer-rsa")
        let junk = KeychainItem(certificateDER: Data([0x30, 0x03, 0x02, 0x01, 0x01]), privateKey: rsa.privateKey,
                                chainDER: [], isTokenBacked: false)
        #expect(try await provider([junk, rsa], showAll: true).identities().count == 1)
    }

    @Test func ordersNonRepudiationThenLaterExpiryThenName() async throws {
        // signer-rsa ("Ion Popescu Ș") and signer-ec ("Ion Popescu EC"): nonRepudiation, same notAfter (2046), so the name
        // decides. The synthetic certificates expire in a year; "Aaa" has nonRepudiation, "0 Plain" does not.
        let nearer = try syntheticItem(cn: "Aaa", keyUsage: X509.KeyUsage(digitalSignature: true, nonRepudiation: true))
        let plain = try syntheticItem(cn: "0 Plain", keyUsage: X509.KeyUsage(digitalSignature: true))
        let items = [plain.item, nearer.item, try fixtureItem("signer-rsa"), try fixtureItem("signer-ec")]
        let names = try await provider(items).identities().map(\.subjectCommonName)
        #expect(names == ["Ion Popescu EC", "Ion Popescu Ș", "Aaa", "0 Plain"])
    }

    // MARK: sign()

    @Test func signsRSADigestVerifiably() async throws {
        let p = provider([try fixtureItem("signer-rsa")])
        let identity = try #require(try await p.identities().first)
        let message = Data("keychain rsa".utf8)
        let signature = try await p.sign(digest: digest(message), algorithm: .rsaPKCS1v15SHA256, identity: identity, pin: pinNeverAsked)
        #expect(try TestEnv.verify(signature: signature, over: message, cert: identity.certificateDER))
    }

    @Test func signsECDigestAsDER() async throws {
        let synthetic = try syntheticItem(cn: "EC Signer", keyUsage: X509.KeyUsage(digitalSignature: true))
        let p = provider([synthetic.item])
        let identity = try #require(try await p.identities().first)
        let message = Data("keychain ec".utf8)
        let signature = try await p.sign(digest: digest(message), algorithm: .ecdsaSHA256, identity: identity, pin: pinNeverAsked)
        let parsed = try P256.Signing.ECDSASignature(derRepresentation: signature)
        #expect(synthetic.key.publicKey.isValidSignature(parsed, for: message))
    }

    @Test func neverCallsPinSource() async throws {
        let p = provider([try fixtureItem("signer-ec")])
        let identity = try #require(try await p.identities().first)
        _ = try await p.sign(digest: digest(Data("x".utf8)), algorithm: .ecdsaSHA256, identity: identity, pin: pinNeverAsked)
    }

    /// sign() looks up only the one key: the chain-building scan of every identity is not repeated.
    @Test func signLooksUpOnlyTheKey() async throws {
        let source = InMemoryKeychainSource(items: [try fixtureItem("signer-rsa", chain: ["sub-ca"]), try fixtureItem("signer-ec")])
        let p = KeychainProvider(source: source)
        let identity = try #require(try await p.identities().first { $0.keyAlgorithm == .ecP256 })
        #expect(source.counts.items == 1); #expect(source.counts.key == 0)
        let message = Data("one key".utf8)
        let signature = try await p.sign(digest: digest(message), algorithm: .ecdsaSHA256, identity: identity, pin: pinNeverAsked)
        #expect(try TestEnv.verify(signature: signature, over: message, cert: identity.certificateDER))
        #expect(source.counts.items == 1, "sign() scanned every identity"); #expect(source.counts.key == 1)
    }

    /// A key that turns out to be on a token when signing is refused like a missing one: the card goes through PKCS#11.
    @Test func tokenBackedKeyAtSigningIsKeyNotFound() async throws {
        let identity = try #require(try await provider([try fixtureItem("signer-rsa")]).identities().first)
        await #expect(throws: SigningProviderError.keyNotFound) {
            try await provider([try fixtureItem("signer-rsa", tokenBacked: true)]).sign(
                digest: digest(Data("x".utf8)), algorithm: .rsaPKCS1v15SHA256, identity: identity, pin: pinNeverAsked)
        }
    }

    @Test func missingItemIsKeyNotFound() async throws {
        let identity = try #require(try await provider([try fixtureItem("signer-rsa")]).identities().first)
        await #expect(throws: SigningProviderError.keyNotFound) {
            try await provider([]).sign(digest: digest(Data("x".utf8)), algorithm: .rsaPKCS1v15SHA256,
                                        identity: identity, pin: pinNeverAsked)
        }
    }

    @Test func wrongDigestLengthIsUnsupported() async throws {
        let p = provider([try fixtureItem("signer-rsa")])
        let identity = try #require(try await p.identities().first)
        await #expect(throws: SigningProviderError.unsupportedKey) {
            try await p.sign(digest: Data(repeating: 1, count: 20), algorithm: .rsaPKCS1v15SHA256, identity: identity, pin: pinNeverAsked)
        }
    }

    @Test func algorithmMismatchIsUnsupported() async throws {
        let p = provider([try fixtureItem("signer-rsa")])
        let identity = try #require(try await p.identities().first)
        await #expect(throws: SigningProviderError.unsupportedKey) {
            try await p.sign(digest: digest(Data("x".utf8)), algorithm: .ecdsaSHA256, identity: identity, pin: pinNeverAsked)
        }
    }

    @Test func mapsKeychainStatuses() {
        #expect(KeychainProvider.error(status: -128) == .userCancelled)      // errSecUserCanceled
        #expect(KeychainProvider.error(status: -25293) == .userCancelled)    // errSecAuthFailed
        #expect(KeychainProvider.error(status: -25308) == .userCancelled)    // errSecInteractionNotAllowed
        #expect(KeychainProvider.error(status: -25300) == .keyNotFound)      // errSecItemNotFound
        #expect(KeychainProvider.error(status: -34018) == .keychain(status: -34018))
    }

    // MARK: PAdES, against scripts/test-env.sh up

    @Test(.enabled(if: TestEnv.integration)) func padesEndToEndFromKeychainProvider() async throws {
        let p = provider([try fixtureItem("signer-rsa", chain: ["sub-ca"])])
        let identity = try #require(try await p.identities().first)
        let r = try await PAdESSigner(provider: p, http: liveHTTP()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: identity, options: .test, pin: pinNeverAsked)
        #expect(r.level == .blt); #expect(r.warnings.isEmpty)

        let root = try Data(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/root-ca.pem"))
        let ades = try await ExternalTools.pyhankoAdESVerify(r.pdf, trust: root)
        #expect(ades.status == 0, Comment(rawValue: ades.stdout + ades.stderr))
        #expect(ades.stdout.contains("judged VALID"))
        let sig = try await ExternalTools.pdfsig(r.pdf)
        #expect(sig.stdout.contains("Signature is Valid."), Comment(rawValue: sig.stdout))
    }

    @Test(.enabled(if: TestEnv.integration)) func secondSignatureKeepsFirst() async throws {
        let p = provider([try fixtureItem("signer-rsa", chain: ["sub-ca"]), try fixtureItem("signer-ec", chain: ["sub-ca"])])
        let ids = try await p.identities()
        let rsa = try #require(ids.first { $0.keyAlgorithm == .rsa(bits: 2048) })
        let ec = try #require(ids.first { $0.keyAlgorithm == .ecP256 })
        let signer = PAdESSigner(provider: p, http: liveHTTP())

        let first = try await signer.sign(pdf: TestEnv.pdf("classic"), field: field, identity: rsa, options: .test, pin: pinNeverAsked)
        let second = try await signer.sign(
            pdf: first.pdf, field: .fixture(rect: CGRect(x: 300, y: 50, width: 200, height: 70)),
            identity: ec, options: .test, pin: pinNeverAsked)
        #expect(second.level == .blt)
        // The first file is a byte-identical prefix, so the first signature's ByteRange and contents are unchanged.
        #expect(second.pdf.prefix(first.pdf.count) == first.pdf)
        #expect(try PDFDocumentModel(data: second.pdf).signedFieldCount == 2)

        let sig = try await ExternalTools.pdfsig(second.pdf)
        #expect(sig.stdout.components(separatedBy: "Signature is Valid.").count - 1 == 2, Comment(rawValue: sig.stdout))
    }

    /// An internal CA without HTTP AIA: the issuer and the self-signed root come only from the keychain's chain. Here
    /// the AIA caIssuers URLs answer 404, so the chain is complete only because the root reached `chainDER`, and the
    /// leaf's OCSP request is built from the issuer found there.
    @Test(.enabled(if: TestEnv.integration)) func chainWithoutAIAReachesTheRoot() async throws {
        let http = FakeHTTPClient(["http://127.0.0.1:18081/sub-ca.der": (404, Data()),
                                   "http://127.0.0.1:18081/root-ca.der": (404, Data())],
                                  passthrough: URLSessionHTTPClient())
        let p = provider([try fixtureItem("signer-rsa", chain: ["sub-ca", "root-ca"])])
        let identity = try #require(try await p.identities().first)
        #expect(identity.chainDER == [try TestEnv.der("sub-ca"), try TestEnv.der("root-ca")])
        let r = try await PAdESSigner(provider: p, http: http).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: identity, options: .test, pin: pinNeverAsked)
        #expect(r.level == .blt)
        #expect(r.warnings.isEmpty, "\(r.warnings)")
        #expect(!http.requests.contains { $0.url.path.hasSuffix(".der") }, "an AIA fetch: \(http.requests.map(\.url))")
        #expect(http.requests.contains { FakeHTTPClient.hostPort($0.url) == "127.0.0.1:18082" }, "no OCSP request for the leaf")

        let dss = try #require(try TestPDF.catalog(r.pdf)["DSS"])
        let dict = try #require(try TestPDF.resolve(r.pdf, dss).dictValue)
        #expect(try TestPDF.streams(r.pdf, dict, "OCSPs").count == 1)   // the leaf's
    }

    @Test(.enabled(if: TestEnv.integration)) func selfSignedSignerIsBLT() async throws {
        let synthetic = try syntheticItem(cn: "Org Local Signer", keyUsage: X509.KeyUsage(digitalSignature: true, nonRepudiation: true))
        let p = provider([synthetic.item])
        let identity = try #require(try await p.identities().first)
        let r = try await PAdESSigner(provider: p, http: liveHTTP()).sign(
            pdf: TestEnv.pdf("classic"), field: field, identity: identity, options: .test, pin: pinNeverAsked)
        #expect(r.level == .blt)
        #expect(!r.warnings.contains { if case .ltvIncomplete = $0 { true } else { false } }, "\(r.warnings)")
        let sig = try await ExternalTools.pdfsig(r.pdf)
        #expect(sig.stdout.contains("Signature is Valid."), Comment(rawValue: sig.stdout))
    }
}
