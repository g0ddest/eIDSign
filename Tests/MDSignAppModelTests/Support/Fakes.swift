import Foundation
import MDSignCore
@testable import MDSignAppModel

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

    init(steps: [Step], identities: Result<[SigningIdentity], any Error> = .success([]),
         gate: AsyncGate? = nil, log: EventLog? = nil) {
        self.steps = steps
        self.identityResult = identities
        self.gate = gate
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
