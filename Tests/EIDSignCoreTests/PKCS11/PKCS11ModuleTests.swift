import Foundation
import Testing
@testable import EIDSignCore

@Suite struct PKCS11ModuleTests {
    @Test func missingLibraryThrows() {
        #expect(throws: SigningProviderError.driverLoadFailed("/nonexistent.dylib")) {
            _ = try PKCS11Module(libraryPath: "/nonexistent.dylib")
        }
    }

    @Test(.enabled(if: TestEnv.integration)) func listsSoftHSMCertificates() async throws {
        TestEnv.configureSoftHSM()
        let module = try PKCS11Module(libraryPath: TestEnv.softHSMLibrary)
        let slot = try #require(try await module.slotsWithTokens().first { $0.token.label == "MDSignTest" })
        let certs = try await module.certificates(slot: slot.slotID)
        #expect(Set(certs.map(\.id)) == [Data([0x01]), Data([0x02]), Data([0x03]), Data([0x10])])
        #expect(certs.first { $0.id == Data([0x01]) }?.label == "signer-rsa")
    }

    @Test(.enabled(if: TestEnv.integration)) func secondModuleSurvivesFirstBeingReleased() async throws {
        TestEnv.configureSoftHSM()
        let second = try PKCS11Module(libraryPath: TestEnv.softHSMLibrary)
        weak var weakFirst: PKCS11Module?
        do {
            let first = try PKCS11Module(libraryPath: TestEnv.softHSMLibrary)
            weakFirst = first
            _ = try await first.slotsWithTokens()
        }
        #expect(weakFirst == nil)   // the first lease really was released
        let slot = try #require(try await second.slotsWithTokens().first { $0.token.label == "MDSignTest" })
        let certs = try await second.certificates(slot: slot.slotID)
        #expect(certs.count == 4)
    }
}
