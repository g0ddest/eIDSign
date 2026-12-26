import Foundation
import Testing
@testable import EIDSignCore

/// Uses only a temporary keychain file in $TMPDIR: never the login keychain, never the user's search list.
@Suite struct SystemKeychainSourceTests {
    private static func security(_ args: [String]) async throws {
        let r = try await ExternalTools.run("/usr/bin/security", args)
        #expect(r.status == 0, Comment(rawValue: "security \(args.first ?? ""): " + r.stdout + r.stderr))
        if r.status != 0 { throw ExternalTools.ToolError(description: "security \(args.first ?? "") exited \(r.status)") }
    }

    @Test func readsIdentitiesFromTemporaryKeychain() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("eidsign-test-\(UUID().uuidString).keychain-db")
        let p12 = TestEnv.fixtures.appendingPathComponent("pki/signer-rsa.p12")
        try await Self.security(["create-keychain", "-p", "test", file.path])
        do {
            try await Self.security(["import", p12.path, "-k", file.path, "-P", "test", "-A"])
            try await Self.security(["unlock-keychain", "-p", "test", file.path])

            let items = try SystemKeychainSource(keychainFile: file).items()
            #expect(items.count == 1)
            let item = try #require(items.first)
            #expect(item.certificateDER == (try TestEnv.der("signer-rsa")))
            #expect(item.isTokenBacked == false)
            #expect(item.intermediatesDER == [try TestEnv.der("sub-ca")])
        } catch {
            try? await Self.security(["delete-keychain", file.path])
            throw error
        }
        try await Self.security(["delete-keychain", file.path])
    }
}
