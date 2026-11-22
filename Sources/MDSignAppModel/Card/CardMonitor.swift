import Foundation
import MDSignCore

public struct CardInfo: Sendable, Equatable {
    public let slotID: UInt
    public let readerName: String
    public let tokenLabel: String
    public let tokenModel: String
    /// Those with nonRepudiation; all of the token's identities when there are none.
    public let identities: [SigningIdentity]
    public let pinHint: PinAttemptsHint
    public let pinLocked: Bool
}

public enum CardState: Sendable, Equatable {
    case noDriver
    case driverFailed(path: String)
    case noCard
    /// A new token is in the reader and its certificates are being read (this can take seconds on a real card).
    case reading(tokenLabel: String)
    case card(CardInfo)
    case noCertificate(tokenLabel: String)
    case readError(SigningProviderError)
}

/// Polls the token. While paused (signing), no PKCS#11 call is made, so nothing interleaves with the card login.
public actor CardMonitor {
    private static let tokenInitialized: UInt = 0x400   // CKF_TOKEN_INITIALIZED

    private struct TokenKey: Equatable { let slotID: UInt; let label: String; let serial: String }

    private let makeBackend: @Sendable (String) throws -> any CardBackend
    private let onChange: @Sendable (CardState) -> Void
    private var backend: (any CardBackend)?
    private var generation = 0                  // bumped by setDriver: a poll started earlier is discarded
    private var knownTokens: [TokenKey]?        // token set the cached identities belong to
    private var cachedIdentities: [SigningIdentity] = []
    private var pauseCount = 0
    private var pollTask: Task<Void, Never>?

    public private(set) var state: CardState = .noCard

    /// Outstanding `pause()` calls; tests use it to know a `pause()` has begun waiting.
    var pauseDepth: Int { pauseCount }

    public var signingProvider: (any SigningProvider)? { backend?.signingProvider }

    public init(makeBackend: @escaping @Sendable (String) throws -> any CardBackend,
                onChange: @escaping @Sendable (CardState) -> Void = { _ in }) {
        self.makeBackend = makeBackend
        self.onChange = onChange
    }

    public func setDriver(_ choice: DriverChoice) {
        generation += 1
        backend = nil
        knownTokens = nil
        cachedIdentities = []
        guard let path = choice.loadablePath else { return update(.noDriver) }
        do {
            backend = try makeBackend(path)
            update(.noCard)
        } catch {
            update(.driverFailed(path: path))
        }
    }

    public func pollOnce() async {
        guard pauseCount == 0 else { return }
        if let running = pollTask {         // never two polls at once: join the running one
            await running.value
            return
        }
        // No suspension between the check above and the assignment below, so pause() always sees this task.
        let task = Task { await self.performPoll() }
        pollTask = task
        await task.value
    }

    public func run(interval: Duration = .seconds(1)) async {
        while !Task.isCancelled {
            await pollOnce()
            try? await Task.sleep(for: interval)
        }
    }

    public func refreshNow() async -> CardState {
        await pollOnce()
        return state
    }

    public func pause() async {
        pauseCount += 1
        // Counted first, so a poll starting meanwhile is refused; then wait for the one already running.
        if let running = pollTask { await running.value }
    }

    public func resume() {
        pauseCount = max(0, pauseCount - 1)
    }

    private func update(_ new: CardState) {
        guard new != state else { return }
        state = new
        onChange(new)
    }

    private func performPoll() async {
        defer { pollTask = nil }
        guard let backend else { return }
        let started = generation
        let result: CardState
        do {
            result = try await read(backend, generation: started)
        } catch let error as SigningProviderError {
            knownTokens = nil
            result = error == .tokenRemoved ? .noCard : .readError(error)
        } catch {
            knownTokens = nil
            result = .readError(.pkcs11(function: "poll", rv: 0))
        }
        guard started == generation else { return }   // the driver changed while reading
        update(result)
    }

    private func read(_ backend: any CardBackend, generation started: Int) async throws -> CardState {
        let slots = try await backend.slots()
            .filter { $0.token.flags & Self.tokenInitialized != 0 }
            .sorted { $0.slotID < $1.slotID }
        guard !slots.isEmpty else {
            knownTokens = nil
            return .noCard
        }
        let key = slots.map { TokenKey(slotID: $0.slotID, label: $0.token.label, serial: $0.token.serial) }
        if key != knownTokens {
            guard started == generation else { return state }
            update(.reading(tokenLabel: slots[0].token.label))   // until the identities arrive
            let identities = try await backend.identities()
            guard started == generation else { return state }   // discarded by the caller too
            cachedIdentities = identities
            knownTokens = key
        }
        for slot in slots {
            let own = cachedIdentities.filter { $0.slotID == slot.slotID }
            guard !own.isEmpty else { continue }
            let signing = own.filter(\.isNonRepudiation)
            return .card(CardInfo(
                slotID: slot.slotID, readerName: slot.slotDescription, tokenLabel: slot.token.label,
                tokenModel: slot.token.model, identities: signing.isEmpty ? own : signing,
                pinHint: slot.token.pinHint, pinLocked: slot.token.isPINLocked))
        }
        return .noCertificate(tokenLabel: slots[0].token.label)
    }
}
