import Foundation
import EIDSignCore
@testable import EIDSignAppModel

/// One-shot gate: `wait()` suspends until `open()`; waiters arriving after it opened pass at once.
actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

/// Thread-safe append-only log, for ordering assertions across tasks.
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ event: String) { lock.withLock { items.append(event) } }
    var events: [String] { lock.withLock { items } }
}

struct FakeSigningProvider: SigningProvider {
    let id = "fake"
    func identities() async throws -> [SigningIdentity] { [] }
    func sign(digest: Data, algorithm: SignatureAlgorithm, identity: SigningIdentity, pin: PinSource) async throws -> Data {
        fatalError("FakeSigningProvider never signs")
    }
}

/// Scripted backend: the n-th `slots()` call plays step n (the last step repeats). Never touches a real token.
final class FakeCardBackend: CardBackend, @unchecked Sendable {
    enum Step {
        case slots([PKCS11Slot])
        case fail(any Error)
    }

    private let lock = NSLock()
    private var steps: [Step]
    private var identityResult: Result<[SigningIdentity], any Error>
    private var slotsCalls = 0
    private var identitiesCalls = 0
    private let log: EventLog?

    /// When set, `slots()` reports `entered`, then suspends until `gate` opens.
    let gate: AsyncGate?
    let entered = AsyncGate()
    /// When set, `identities()` reports `identitiesEntered`, then suspends until `identitiesGate` opens.
    let identitiesGate: AsyncGate?
    let identitiesEntered = AsyncGate()

    init(steps: [Step], identities: Result<[SigningIdentity], any Error> = .success([]),
         gate: AsyncGate? = nil, identitiesGate: AsyncGate? = nil, log: EventLog? = nil) {
        self.steps = steps
        self.identityResult = identities
        self.gate = gate
        self.identitiesGate = identitiesGate
        self.log = log
    }

    convenience init(polls: [[PKCS11Slot]], identities: [SigningIdentity] = []) {
        self.init(steps: polls.map { .slots($0) }, identities: .success(identities))
    }

    var slotsCallCount: Int { lock.withLock { slotsCalls } }
    var identitiesCallCount: Int { lock.withLock { identitiesCalls } }

    func slots() async throws -> [PKCS11Slot] {
        let step: Step = lock.withLock {
            let index = min(slotsCalls, steps.count - 1)
            slotsCalls += 1
            return steps[index]
        }
        if let gate {
            await entered.open()
            await gate.wait()
            log?.add("slots-finished")
        }
        switch step {
        case .slots(let slots): return slots
        case .fail(let error): throw error
        }
    }

    func identities() async throws -> [SigningIdentity] {
        lock.withLock { identitiesCalls += 1 }
        if let identitiesGate {
            await identitiesEntered.open()
            await identitiesGate.wait()
        }
        return try lock.withLock { identityResult }.get()
    }

    var signingProvider: any SigningProvider { FakeSigningProvider() }
}

extension PKCS11Slot {
    /// Default flags 0x400 = CKF_TOKEN_INITIALIZED.
    static func fake(id: UInt, label: String = "Card", flags: UInt = 0x400, serial: String = "S1") -> PKCS11Slot {
        PKCS11Slot(slotID: id, slotDescription: "Reader \(id)", token: PKCS11TokenInfo(
            label: label, manufacturer: "Fake", model: "FakeModel", serial: serial, flags: flags))
    }
}

extension SigningIdentity {
    static func fake(cn: String, nonRepudiation: Bool = true, slotID: UInt = 1,
                     notAfter: Date = Date(timeIntervalSince1970: 4_000_000_000)) -> SigningIdentity {
        SigningIdentity(
            providerID: "fake", tokenLabel: "Card", slotID: slotID, keyID: Data(cn.utf8),
            certificateDER: Data(), chainDER: [], keyAlgorithm: .ecP256, subjectCommonName: cn,
            isNonRepudiation: nonRepudiation, notAfter: notAfter)
    }
}

extension SigningIdentity {
    /// A keychain identity: `providerID "keychain"`, slot 0, so `id` is "keychain/0/<sha1>".
    static func fakeKeychain(cn: String, notAfter: Date = Date(timeIntervalSince1970: 4_000_000_000)) -> SigningIdentity {
        SigningIdentity(
            providerID: "keychain", tokenLabel: "Keychain", slotID: 0, keyID: Data(cn.utf8),
            certificateDER: Data(), chainDER: [], keyAlgorithm: .ecP256, subjectCommonName: cn,
            isNonRepudiation: true, notAfter: notAfter)
    }
}

/// Scripted signing service: reports `stages`, optionally asks the PIN source once with `requestHint`, then returns
/// or throws `outcome`. Never touches a card, a network or a real PIN.
final class FakeSigningService: SigningService, @unchecked Sendable {
    struct Call: Sendable {
        let field: SignatureFieldSpec
        let identity: SigningIdentity
    }

    private let lock = NSLock()
    private var recordedCalls: [Call] = []
    private var pinRequests = 0
    private var pinReplies: [Result<[UInt8], CancellationError>] = []

    private let stages: [SigningStage]
    private let requestHint: PinAttemptsHint?
    private let outcome: Result<SigningResult, any Error>
    private let onCall: (@Sendable () async -> Void)?

    init(stages: [SigningStage] = [], requestHint: PinAttemptsHint? = .normal,
         outcome: Result<SigningResult, any Error>, onCall: (@Sendable () async -> Void)? = nil) {
        self.stages = stages
        self.requestHint = requestHint
        self.outcome = outcome
        self.onCall = onCall
    }

    var calls: [Call] { lock.withLock { recordedCalls } }
    var callCount: Int { lock.withLock { recordedCalls.count } }
    var pinRequestCount: Int { lock.withLock { pinRequests } }
    /// What the PIN source answered, in order: the bytes it handed out or the cancellation it raised.
    var pinReplyLog: [Result<[UInt8], CancellationError>] { lock.withLock { pinReplies } }

    func sign(pdf: Data, field: SignatureFieldSpec, identity: SigningIdentity, options: SigningOptions,
              pin: @escaping PinSource, progress: @escaping SigningProgress) async throws -> SigningResult {
        lock.withLock { recordedCalls.append(Call(field: field, identity: identity)) }
        await onCall?()
        for stage in stages { progress(stage) }
        if let requestHint {
            lock.withLock { pinRequests += 1 }
            do {
                let bytes = try await pin(PinRequest(tokenLabel: "T", hint: requestHint))
                lock.withLock { pinReplies.append(.success(bytes)) }
            } catch {
                lock.withLock { pinReplies.append(.failure(CancellationError())) }
                throw SigningProviderError.userCancelled
            }
        }
        return try outcome.get()
    }
}

final class FakeRecovery: TimestampRecovering, @unchecked Sendable {
    private let lock = NSLock()
    private var retries = 0
    private var continues = 0
    private let retryOutcome: Result<SigningResult, any Error>
    private let continueOutcome: Result<SigningResult, any Error>

    init(retry: Result<SigningResult, any Error>, continueWithout: Result<SigningResult, any Error>) {
        retryOutcome = retry
        continueOutcome = continueWithout
    }

    var retryCalls: Int { lock.withLock { retries } }
    var continueCalls: Int { lock.withLock { continues } }

    func retry() async throws -> SigningResult {
        lock.withLock { retries += 1 }
        return try retryOutcome.get()
    }

    func continueWithoutTimestamp() async throws -> SigningResult {
        lock.withLock { continues += 1 }
        return try continueOutcome.get()
    }
}
