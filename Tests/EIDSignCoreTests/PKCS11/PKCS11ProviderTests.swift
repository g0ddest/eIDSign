import CryptoKit
import Foundation
import Security
import Testing
@testable import EIDSignCore

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private var requests: [PinRequest] = []
    func record(_ request: PinRequest) { lock.lock(); value += 1; requests.append(request); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    var last: PinRequest? { lock.lock(); defer { lock.unlock() }; return requests.last }
}

private final class FakeBackend: PKCS11Backend, @unchecked Sendable {
    let flags: UInt
    private let lock = NSLock()
    private var signCalls = 0
    private var lastPIN: [UInt8] = []
    init(flags: UInt) { self.flags = flags }

    var signCount: Int { lock.lock(); defer { lock.unlock() }; return signCalls }
    var receivedPIN: [UInt8] { lock.lock(); defer { lock.unlock() }; return lastPIN }

    func slotsWithTokens() async throws -> [PKCS11Slot] { [] }
    func tokenInfo(slot: UInt) async throws -> PKCS11TokenInfo {
        PKCS11TokenInfo(label: "FakeToken", manufacturer: "", model: "", serial: "", flags: flags)
    }
    func certificates(slot: UInt) async throws -> [PKCS11Certificate] { [] }
    func sign(slot: UInt, keyID: Data, mechanism: PKCS11Mechanism, data: Data, pin: [UInt8]) async throws -> Data {
        lock.withLock { signCalls += 1; lastPIN = pin }
        return Data(repeating: 0x11, count: 64)
    }
}

/// Readers whose certificate reads are scripted per slot: a thrown error, or the certificates of the listed fixtures.
private final class ScriptedBackend: PKCS11Backend, @unchecked Sendable {
    enum Slot { case fails(SigningProviderError), certificates([String]) }
    let slots: [Slot]
    init(_ slots: [Slot]) { self.slots = slots }

    func slotsWithTokens() async throws -> [PKCS11Slot] {
        slots.indices.map { index in
            PKCS11Slot(slotID: UInt(index + 1), slotDescription: "reader",
                       token: PKCS11TokenInfo(label: "token", manufacturer: "", model: "", serial: "", flags: 0x400))
        }
    }
    func tokenInfo(slot: UInt) async throws -> PKCS11TokenInfo {
        PKCS11TokenInfo(label: "token", manufacturer: "", model: "", serial: "", flags: 0x400)
    }
    func certificates(slot: UInt) async throws -> [PKCS11Certificate] {
        switch slots[Int(slot) - 1] {
        case .fails(let error): throw error
        case .certificates(let names):
            return try names.enumerated().map { PKCS11Certificate(id: Data([UInt8($0.offset)]), label: $0.element, der: try TestEnv.der($0.element)) }
        }
    }
    func sign(slot: UInt, keyID: Data, mechanism: PKCS11Mechanism, data: Data, pin: [UInt8]) async throws -> Data { Data() }
}

/// Two readers: slot 1 fails while its certificates are read, slot 2 holds the signer-rsa certificate.
private final class TwoReaderBackend: PKCS11Backend, @unchecked Sendable {
    let failure: SigningProviderError
    init(failure: SigningProviderError) { self.failure = failure }

    func slotsWithTokens() async throws -> [PKCS11Slot] {
        [1, 2].map { id in
            PKCS11Slot(slotID: id, slotDescription: "reader \(id)",
                       token: PKCS11TokenInfo(label: "token \(id)", manufacturer: "", model: "", serial: "", flags: 0x400))
        }
    }
    func tokenInfo(slot: UInt) async throws -> PKCS11TokenInfo {
        PKCS11TokenInfo(label: "token \(slot)", manufacturer: "", model: "", serial: "", flags: 0x400)
    }
    func certificates(slot: UInt) async throws -> [PKCS11Certificate] {
        if slot == 1 { throw failure }
        return [PKCS11Certificate(id: Data([0x01]), label: "signer-rsa", der: try TestEnv.der("signer-rsa"))]
    }
    func sign(slot: UInt, keyID: Data, mechanism: PKCS11Mechanism, data: Data, pin: [UInt8]) async throws -> Data { Data() }
}

/// Slot 1: uninitialized token whose certificate read fails; slot 2: initialized token with no certificates.
private final class UninitializedPlusEmptyBackend: PKCS11Backend, @unchecked Sendable {
    private let lock = NSLock()
    private var read: [UInt] = []
    var certificateReads: [UInt] { lock.withLock { read } }

    func slotsWithTokens() async throws -> [PKCS11Slot] {
        [(1, UInt(0)), (2, UInt(0x400))].map { id, flags in
            PKCS11Slot(slotID: UInt(id), slotDescription: "reader \(id)",
                       token: PKCS11TokenInfo(label: "token \(id)", manufacturer: "", model: "", serial: "", flags: flags))
        }
    }
    func tokenInfo(slot: UInt) async throws -> PKCS11TokenInfo {
        PKCS11TokenInfo(label: "token \(slot)", manufacturer: "", model: "", serial: "", flags: 0x400)
    }
    func certificates(slot: UInt) async throws -> [PKCS11Certificate] {
        lock.withLock { read.append(slot) }
        if slot == 1 { throw SigningProviderError.pkcs11(function: "C_FindObjectsInit", rv: 0xE1) }
        return []
    }
    func sign(slot: UInt, keyID: Data, mechanism: PKCS11Mechanism, data: Data, pin: [UInt8]) async throws -> Data { Data() }
}

private func identity(
    keyID: UInt8 = 1, slot: UInt = 0, nonRepudiation: Bool = true, notAfter: Date = Date(timeIntervalSince1970: 2_000_000_000),
    algorithm: KeyAlgorithm = .ecP256
) -> SigningIdentity {
    SigningIdentity(
        providerID: "pkcs11:test", tokenLabel: "FakeToken", slotID: slot, keyID: Data([keyID]),
        certificateDER: Data(), chainDER: [], keyAlgorithm: algorithm, subjectCommonName: "X",
        isNonRepudiation: nonRepudiation, notAfter: notAfter)
}

@Suite struct PKCS11ProviderTests {
    private let digest = Data(SHA256.hash(data: Data("eidsign".utf8)))

    @Test func preferredPicksNonRepudiation() {
        let auth = identity(keyID: 3, nonRepudiation: false, notAfter: Date(timeIntervalSince1970: 3_000_000_000))
        let signer = identity(keyID: 1)
        #expect(SigningIdentity.preferred([auth, signer]) == signer)
        #expect(SigningIdentity.preferred([signer, auth]) == signer)
        #expect(SigningIdentity.preferred([]) == nil)
    }

    @Test func preferredBreaksTiesByExpiryThenSlotThenKeyID() {
        let later = identity(keyID: 9, slot: 5, notAfter: Date(timeIntervalSince1970: 2_100_000_000))
        let earlier = identity(keyID: 1, slot: 0)
        #expect(SigningIdentity.preferred([earlier, later]) == later)

        let lowSlot = identity(keyID: 7, slot: 1), highSlot = identity(keyID: 1, slot: 2)
        #expect(SigningIdentity.preferred([highSlot, lowSlot]) == lowSlot)

        let lowKey = identity(keyID: 1, slot: 1), highKey = identity(keyID: 2, slot: 1)
        #expect(SigningIdentity.preferred([highKey, lowKey]) == lowKey)
    }

    @Test func uninitializedTokenIsSkippedNotSurfaced() async throws {
        let backend = UninitializedPlusEmptyBackend()
        let provider = PKCS11Provider(backend: backend, id: "pkcs11:fake")
        #expect(try await provider.identities().isEmpty)
        #expect(backend.certificateReads == [2])   // the uninitialized token was never read
    }

    @Test func lockedTokenDoesNotAskForPIN() async {
        let provider = PKCS11Provider(backend: FakeBackend(flags: 0x40000), id: "pkcs11:fake")
        let counter = Counter()
        await #expect(throws: SigningProviderError.pinLocked) {
            _ = try await provider.sign(digest: digest, algorithm: .ecdsaSHA256, identity: identity()) { request in
                counter.record(request)
                return Array("1234".utf8)
            }
        }
        #expect(counter.count == 0)
    }

    @Test func finalTryHintPassedToPinSource() async throws {
        let backend = FakeBackend(flags: 0x20000)
        let provider = PKCS11Provider(backend: backend, id: "pkcs11:fake")
        let counter = Counter()
        let signature = try await provider.sign(digest: digest, algorithm: .ecdsaSHA256, identity: identity()) { request in
            counter.record(request)
            return Array("1234".utf8)
        }
        #expect(counter.last?.hint == .finalTry)
        #expect(counter.last?.tokenLabel == "FakeToken")
        #expect(backend.receivedPIN == Array("1234".utf8))
        // raw r||s was converted to DER
        #expect(signature.first == 0x30)
    }

    @Test func algorithmMustMatchKeyType() async {
        let provider = PKCS11Provider(backend: FakeBackend(flags: 0), id: "pkcs11:fake")
        await #expect(throws: SigningProviderError.unsupportedKey) {
            _ = try await provider.sign(digest: digest, algorithm: .rsaPKCS1v15SHA256, identity: identity()) { _ in [] }
        }
    }

    @Test func cancelledPINSourceMapsToUserCancelled() async {
        let backend = FakeBackend(flags: 0)
        let provider = PKCS11Provider(backend: backend, id: "pkcs11:fake")
        await #expect(throws: SigningProviderError.userCancelled) {
            _ = try await provider.sign(digest: digest, algorithm: .ecdsaSHA256, identity: identity()) { _ in
                throw CancellationError()
            }
        }
        #expect(backend.signCount == 0)
    }

    /// A token in another reader whose certificates cannot be read must not hide the identities of the other tokens.
    @Test(arguments: [SigningProviderError.pkcs11(function: "C_FindObjectsInit", rv: 0x30),
                      .pkcs11(function: "C_OpenSession", rv: 0x06), .tokenRemoved, .pkcs11(function: "C_OpenSession", rv: 0xE1)])
    func identitiesSkipAnUnreadableToken(failure: SigningProviderError) async throws {
        let provider = PKCS11Provider(backend: TwoReaderBackend(failure: failure), id: "pkcs11:fake")
        let identities = try await provider.identities()
        #expect(identities.map(\.slotID) == [2])
        #expect(identities.first?.subjectCommonName == "Ion Popescu Ș")
    }

    /// When nothing was found and a token could not be read, that is the cause worth reporting, not "no identity".
    @Test func identitiesSurfaceTheOnlySlotsError() async {
        let failure = SigningProviderError.pkcs11(function: "C_FindObjects", rv: 0x30)
        let provider = PKCS11Provider(backend: ScriptedBackend([.fails(failure)]), id: "pkcs11:fake")
        await #expect(throws: failure) { _ = try await provider.identities() }
    }

    @Test func identitiesSkipFailedSlotWhenAnotherWorks() async throws {
        let failure = SigningProviderError.pkcs11(function: "C_FindObjects", rv: 0x30)
        let backend = ScriptedBackend([.fails(failure), .certificates(["signer-rsa"])])
        let identities = try await PKCS11Provider(backend: backend, id: "pkcs11:fake").identities()
        #expect(identities.map(\.slotID) == [2])
    }

    @Test func noIdentitiesWithoutErrorsIsEmpty() async throws {
        // A token with only a CA certificate has no signing identity, and nothing failed.
        let backend = ScriptedBackend([.certificates([]), .certificates(["sub-ca"])])
        #expect(try await PKCS11Provider(backend: backend, id: "pkcs11:fake").identities().isEmpty)
    }

    /// An empty PIN is a cancellation: it never reaches the token, where it could count as a wrong attempt.
    @Test func emptyPINIsACancellationAndNeverReachesTheToken() async {
        let backend = FakeBackend(flags: 0)
        let provider = PKCS11Provider(backend: backend, id: "pkcs11:fake")
        await #expect(throws: SigningProviderError.userCancelled) {
            _ = try await provider.sign(digest: digest, algorithm: .ecdsaSHA256, identity: identity()) { _ in [] }
        }
        #expect(backend.signCount == 0)
    }

    @Test func driverLocatorKnowsTheVendorPaths() {
        #expect(DriverLocator.knownPaths.first == "/Applications/STISC/MoldSign/native_lib/libbit4xpki.dylib")
        #expect(DriverLocator.knownPaths.count == 6)
        #expect(DriverLocator.knownPaths.contains("/Applications/PKIManager-bit4id.app/Contents/Resources/etc/libbit4xpki.dylib"))
        #expect(DriverLocator.knownPaths[1].hasSuffix("/Library/Application Support/eIDSign/drivers/libbit4xpki.dylib"))
        #expect(!DriverLocator.knownPaths[1].hasPrefix("~"))
    }

    @Test func driverLocatorPrefersTheBundledDriver() {
        let bundled = "/Applications/eIDSign.app/Contents/Frameworks/libbit4xpki.dylib"
        let moldSign = DriverLocator.knownPaths[0]
        #expect(DriverLocator.firstAvailable(bundled: bundled, fileExists: { _ in true }) == bundled)
        #expect(DriverLocator.firstAvailable(bundled: bundled, fileExists: { $0 == moldSign }) == moldSign)
        #expect(DriverLocator.firstAvailable(bundled: nil, fileExists: { $0 == moldSign }) == moldSign)
        #expect(DriverLocator.firstAvailable(bundled: bundled, fileExists: { _ in false }) == nil)
        #expect(DriverLocator.bundledPath() == nil)   // the test runner is not an app bundle
    }

    @Test func loadingMissingDriverFails() {
        #expect(throws: SigningProviderError.driverLoadFailed("/nonexistent/libx.dylib")) {
            _ = try PKCS11Provider.load(libraryPath: "/nonexistent/libx.dylib")
        }
    }

}

/// Login state is per token, not per session, so tests that log in must not overlap.
@Suite(.serialized) struct PKCS11ProviderSoftHSMTests {
    private let digest = Data(SHA256.hash(data: Data("eidsign".utf8)))

    private func softHSMProvider() throws -> PKCS11Provider {
        TestEnv.configureSoftHSM()
        return try PKCS11Provider.load(libraryPath: TestEnv.softHSMLibrary)
    }

    @Test(.enabled(if: TestEnv.integration)) func identitiesFromSoftHSM() async throws {
        let provider = try softHSMProvider()
        #expect(provider.id == "pkcs11:libsofthsm2.so")
        let identities = try await provider.identities().filter { $0.tokenLabel == "MDSignTest" }
        #expect(identities.count == 3)   // the CA certificate (id 10) is not an identity
        let rsa = try #require(identities.first { $0.keyID == Data([0x01]) })
        #expect(rsa.keyAlgorithm == .rsa(bits: 2048))
        #expect(rsa.isNonRepudiation)
        #expect(rsa.subjectCommonName == "Ion Popescu Ș")
        #expect(rsa.chainDER == [try TestEnv.der("sub-ca")])
        let ec = try #require(identities.first { $0.keyID == Data([0x02]) })
        #expect(ec.keyAlgorithm == .ecP256)
        let auth = try #require(identities.first { $0.keyID == Data([0x03]) })
        #expect(!auth.isNonRepudiation)
        #expect(SigningIdentity.preferred(identities)?.keyID == Data([0x01]))
    }

    @Test(.enabled(if: TestEnv.integration), arguments: [Data([0x01]), Data([0x02])])
    func signsAndVerifies(keyID: Data) async throws {
        let provider = try softHSMProvider()
        let identity = try #require(try await provider.identities().first {
            $0.tokenLabel == "MDSignTest" && $0.keyID == keyID
        })
        let algorithm: SignatureAlgorithm = identity.keyAlgorithm == .ecP256 ? .ecdsaSHA256 : .rsaPKCS1v15SHA256
        let signature = try await provider.sign(digest: digest, algorithm: algorithm, identity: identity) { request in
            #expect(request.tokenLabel == "MDSignTest")
            return TestEnv.userPIN
        }

        let certificate = try #require(SecCertificateCreateWithData(nil, identity.certificateDER as CFData))
        let key = try #require(SecCertificateCopyKey(certificate))
        let secAlgorithm: SecKeyAlgorithm = algorithm == .ecdsaSHA256
            ? .ecdsaSignatureDigestX962SHA256 : .rsaSignatureDigestPKCS1v15SHA256
        var error: Unmanaged<CFError>?
        #expect(SecKeyVerifySignature(key, secAlgorithm, digest as CFData, signature as CFData, &error))
    }

    @Test(.enabled(if: TestEnv.integration)) func wrongPINThrowsPinIncorrect() async throws {
        let provider = try softHSMProvider()
        let identity = try #require(try await provider.identities().first {
            $0.tokenLabel == "MDSignTest" && $0.keyID == Data([0x02])
        })
        do {
            _ = try await provider.sign(digest: digest, algorithm: .ecdsaSHA256, identity: identity) { _ in
                Array("0000".utf8)
            }
            Issue.record("expected pinIncorrect")
        } catch SigningProviderError.pinIncorrect(let hint) {
            // SoftHSM sets CKF_USER_PIN_COUNT_LOW after a wrong PIN; the token flags are re-read after the failure.
            #expect(hint == .countLow)
        }
        // A correct login clears the flag again, so the shared token is left as it was found.
        _ = try await provider.sign(digest: digest, algorithm: .ecdsaSHA256, identity: identity) { request in
            #expect(request.hint == .countLow)
            return TestEnv.userPIN
        }
    }

    /// The module itself never calls C_Login with an empty PIN (SoftHSM would count it as a wrong PIN).
    @Test(.enabled(if: TestEnv.integration)) func moduleRefusesAnEmptyPINBeforeLogin() async throws {
        let provider = try softHSMProvider()
        let identity = try #require(try await provider.identities().first {
            $0.tokenLabel == "MDSignTest" && $0.keyID == Data([0x02])
        })
        // A correct login first: SoftHSM then reports a normal attempt count, and a counted attempt would show.
        _ = try await provider.sign(digest: digest, algorithm: .ecdsaSHA256, identity: identity) { _ in TestEnv.userPIN }

        let module = try PKCS11Module(libraryPath: TestEnv.softHSMLibrary)
        await #expect(throws: SigningProviderError.userCancelled) {
            _ = try await module.sign(slot: identity.slotID, keyID: Data([0x02]), mechanism: .ecdsa, data: digest, pin: [])
        }
        #expect(try await module.tokenInfo(slot: identity.slotID).pinHint == .normal, "a PIN attempt was counted")
    }

    /// The PIN length range the token reports is exposed (for display), never enforced.
    @Test(.enabled(if: TestEnv.integration)) func tokenReportsItsPINLengthRange() async throws {
        TestEnv.configureSoftHSM()
        let module = try PKCS11Module(libraryPath: TestEnv.softHSMLibrary)
        let slot = try #require(try await module.slotsWithTokens().first { $0.token.label == "MDSignTest" })
        #expect(slot.token.minPINLength == 4)
        #expect(slot.token.maxPINLength == 255)
    }

    @Test(.enabled(if: TestEnv.integration)) func cancelledPINThrowsUserCancelled() async throws {
        let provider = try softHSMProvider()
        let identity = try #require(try await provider.identities().first {
            $0.tokenLabel == "MDSignTest" && $0.keyID == Data([0x01])
        })
        await #expect(throws: SigningProviderError.userCancelled) {
            _ = try await provider.sign(digest: digest, algorithm: .rsaPKCS1v15SHA256, identity: identity) { _ in
                throw CancellationError()
            }
        }
    }
}
