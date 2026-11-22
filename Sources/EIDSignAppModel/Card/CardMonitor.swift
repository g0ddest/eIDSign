import Foundation
import EIDSignCore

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

/// A state the monitor published, numbered in the order of publication: the main actor receives changes in separate
/// tasks, which may run out of order, and drops one older than what it already shows.
public struct CardStateRevision: Sendable, Equatable {
    public let state: CardState
    public let revision: Int

    public init(state: CardState, revision: Int) {
        self.state = state
        self.revision = revision
    }
}

/// Polls the token. While paused (signing), no PKCS#11 call is made, so nothing interleaves with the card login.
public actor CardMonitor {
    private static let tokenInitialized: UInt = 0x400   // CKF_TOKEN_INITIALIZED

    private struct TokenKey: Equatable { let slotID: UInt; let label: String; let serial: String }

    private let makeBackend: @Sendable (String) throws -> any CardBackend
    private let onChange: @Sendable (CardStateRevision) -> Void
    private var backend: (any CardBackend)?
    private var driverPath: String?             // the path `backend` was made from
    private var generation = 0                  // bumped by setDriver: a poll started earlier is discarded
    private var knownTokens: [TokenKey]?        // token set the cached identities belong to
    private var failedTokens: [TokenKey]?       // token set whose identities failed to read: no «reading» again for it
    private var revision = 0                    // bumped by every published change
    private var cachedIdentities: [SigningIdentity] = []
    private var pauseCount = 0
    private var pollTask: Task<Void, Never>?

    public private(set) var state: CardState = .noCard

    /// Outstanding `pause()` calls; tests use it to know a `pause()` has begun waiting.
    var pauseDepth: Int { pauseCount }
    /// True while `reinitialize()` waits for the poll in flight; tests use it to know it has reached that wait.
    private(set) var reinitWaiting = false

    public var signingProvider: (any SigningProvider)? { backend?.signingProvider }

    public init(makeBackend: @escaping @Sendable (String) throws -> any CardBackend,
                onChange: @escaping @Sendable (CardStateRevision) -> Void = { _ in }) {
        self.makeBackend = makeBackend
        self.onChange = onChange
    }

    public func setDriver(_ choice: DriverChoice) {
        generation += 1
        backend = nil
        knownTokens = nil
        failedTokens = nil
        cachedIdentities = []
        driverPath = choice.loadablePath
        guard let path = driverPath else { return update(.noDriver) }
        do {
            backend = try makeBackend(path)
            update(.noCard)
        } catch {
            update(.driverFailed(path: path))
        }
    }

    /// The outcome of `reinitialize()`.
    public enum ReinitResult: Sendable, Equatable {
        /// A new backend was made: the library was finalized and initialized again.
        case reinitialized
        /// Nothing was done: paused (or a pause came in meanwhile), no backend, the card is seen or being read, or
        /// `setDriver` took over.
        case refused
        /// The new backend could not be made: the state is `.driverFailed`.
        case failed
    }

    /// Drops the backend and makes a new one from the same path, so the library is finalized and initialized again: the
    /// Bit4id driver sees only the tokens present at `C_Initialize`. A poll in flight is waited for first, so its
    /// reference to the old backend is gone before the new one is made (the registry's count reaches 0, `C_Finalize`
    /// runs, then `C_Initialize`). Refused while paused — no PKCS#11 call during a signing — without a backend, and
    /// while the monitor itself sees a card or reads one (the main actor's copy of the state may lag, and a read in
    /// flight must not be discarded); also refused when a pause or `setDriver` came in meanwhile (a pause keeps the old
    /// backend). The state is kept; the next poll reads the token again (`.reading`, then `.card`). Anything else
    /// holding the backend's provider (a signing sheet) keeps the library initialized, so the caller does not re-init
    /// while one exists.
    public func reinitialize() async -> ReinitResult {
        guard pauseCount == 0, backend != nil, let path = driverPath, !Self.seesCard(state) else { return .refused }
        generation += 1                         // a poll started earlier is discarded
        let started = generation
        var old = backend
        backend = nil                           // a poll starting meanwhile finds no backend and reads nothing
        if let running = pollTask {
            reinitWaiting = true
            await running.value
            reinitWaiting = false
        }
        guard started == generation else { return .refused }    // setDriver took over
        guard pauseCount == 0 else {
            backend = old
            return .refused
        }
        knownTokens = nil
        failedTokens = nil
        cachedIdentities = []
        old = nil                               // the last reference: C_Finalize before the new C_Initialize
        do {
            backend = try makeBackend(path)
            return .reinitialized
        } catch {
            update(.driverFailed(path: path))
            return .failed
        }
    }

    private static func seesCard(_ state: CardState) -> Bool {
        switch state {
        case .card, .reading: true
        default: false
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

    /// `refreshNow()` with the revision of the state it returns, for a caller that applies it next to `onChange`.
    public func refreshRevision() async -> CardStateRevision {
        await pollOnce()
        return CardStateRevision(state: state, revision: revision)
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
        revision += 1
        onChange(CardStateRevision(state: new, revision: revision))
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
            failedTokens = nil
            return .noCard
        }
        let key = slots.map { TokenKey(slotID: $0.slotID, label: $0.token.label, serial: $0.token.serial) }
        if key != knownTokens {
            guard started == generation else { return state }
            // Until the identities arrive; not again for a token set whose read failed (each poll retries it, and the
            // line would flip between «reading» and the error every second).
            if key != failedTokens { update(.reading(tokenLabel: slots[0].token.label)) }
            let identities: [SigningIdentity]
            do {
                identities = try await backend.identities()
            } catch {
                if started == generation { failedTokens = key }
                throw error
            }
            guard started == generation else { return state }   // discarded by the caller too
            cachedIdentities = identities
            knownTokens = key
            failedTokens = nil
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
