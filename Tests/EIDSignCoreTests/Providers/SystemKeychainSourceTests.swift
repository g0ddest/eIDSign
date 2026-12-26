import Crypto
import Foundation
import Security
import Testing
@testable import EIDSignCore

/// Uses only a temporary keychain file in $TMPDIR: never the login keychain, never the user's search list.
@Suite struct SystemKeychainSourceTests {
    private static func security(_ args: [String]) async throws {
        let r = try await ExternalTools.run("/usr/bin/security", args)
        #expect(r.status == 0, Comment(rawValue: "security \(args.first ?? ""): " + r.stdout + r.stderr))
        if r.status != 0 { throw ExternalTools.ToolError(description: "security \(args.first ?? "") exited \(r.status)") }
    }

    /// A temporary keychain with signer-rsa.p12 (and `extra` PEM certificates from Fixtures/pki) imported, passed to
    /// `body`, then deleted whatever happens.
    private static func withTemporaryKeychain(extra: [String] = [], _ body: (URL) async throws -> Void) async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("eidsign-test-\(UUID().uuidString).keychain-db")
        let pki = TestEnv.fixtures.appendingPathComponent("pki")
        try await security(["create-keychain", "-p", "test", file.path])
        do {
            try await security(["import", pki.appendingPathComponent("signer-rsa.p12").path, "-k", file.path,
                                "-P", "test", "-A"])
            for name in extra {
                try await security(["import", pki.appendingPathComponent("\(name).pem").path, "-k", file.path])
            }
            try await security(["unlock-keychain", "-p", "test", file.path])
            try await body(file)
        } catch {
            try? await security(["delete-keychain", file.path])
            throw error
        }
        try await security(["delete-keychain", file.path])
    }

    @Test func readsIdentitiesFromTemporaryKeychain() async throws {
        try await Self.withTemporaryKeychain { file in
            let items = try SystemKeychainSource(keychainFile: file).items()
            #expect(items.count == 1)
            let item = try #require(items.first)
            #expect(item.certificateDER == (try TestEnv.der("signer-rsa")))
            #expect(item.isTokenBacked == false)
            #expect(item.chainDER == [try TestEnv.der("sub-ca")])
        }
    }

    /// The self-signed root macOS found is kept: `CertificateChainBuilder` would reach it only through AIA.
    @Test func keepsTheSelfSignedRoot() async throws {
        try await Self.withTemporaryKeychain(extra: ["root-ca"]) { file in
            let item = try #require(try SystemKeychainSource(keychainFile: file).items().first)
            #expect(item.chainDER == [try TestEnv.der("sub-ca"), try TestEnv.der("root-ca")])
        }
    }

    /// The key is found by the certificate's SHA-1 without building chains, and it signs.
    @Test func findsTheKeyByCertificateHash() async throws {
        try await Self.withTemporaryKeychain { file in
            let source = SystemKeychainSource(keychainFile: file)
            let der = try TestEnv.der("signer-rsa")
            let key = try #require(try source.key(certificateSHA1: Data(Insecure.SHA1.hash(data: der))))
            #expect(!key.isTokenBacked)
            #expect(try source.key(certificateSHA1: Data(repeating: 0, count: 20)) == nil)

            let provider = KeychainProvider(source: source)
            let identity = try #require(try await provider.identities().first)
            let message = Data("temporary keychain".utf8)
            let signature = try await provider.sign(digest: Data(SHA256.hash(data: message)), algorithm: .rsaPKCS1v15SHA256,
                                                    identity: identity, pin: { _ in Issue.record("pin asked"); return [] })
            #expect(try TestEnv.verify(signature: signature, over: message, cert: der))
        }
    }

    /// A CryptoTokenKit key is recognised from the key's own attributes too, not only from the identity's.
    @Test func tokenBackedDecision() {
        let token = "com.apple.pivtoken:1234" as CFString
        #expect(SystemKeychainSource.isTokenBacked(itemAttributes: [kSecAttrTokenID: token], keyAttributes: nil))
        #expect(SystemKeychainSource.isTokenBacked(itemAttributes: [:], keyAttributes: [kSecAttrTokenID: token]))
        #expect(SystemKeychainSource.isTokenBacked(itemAttributes: [:], keyAttributes: [kSecAttrAccessGroup: kSecAttrAccessGroupToken]))
        #expect(!SystemKeychainSource.isTokenBacked(itemAttributes: [:], keyAttributes: [kSecAttrAccessGroup: "md.eidsign" as CFString]))
        #expect(!SystemKeychainSource.isTokenBacked(itemAttributes: [kSecAttrLabel: "x" as CFString], keyAttributes: nil))
    }
}
