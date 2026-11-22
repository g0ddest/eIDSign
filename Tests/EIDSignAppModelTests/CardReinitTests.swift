import Foundation
import Testing
import EIDSignCore
@testable import EIDSignAppModel

/// A reader with the Bit4id driver's habit: a backend sees only the tokens present when it was made (removal is seen,
/// a later insertion is not). It also counts live backends, standing in for the library registry: a backend made while
/// none is alive is a fresh C_Initialize after C_Finalize.
private final class SnapshotReader: @unchecked Sendable {
    private let lock = NSLock()
    private var present: [PKCS11Slot] = []
    private var live = 0
    private var aliveAtMake: [Int] = []
    let gate: AsyncGate?

    init(gate: AsyncGate? = nil) { self.gate = gate }

    func insert(_ slot: PKCS11Slot) { lock.withLock { present = [slot] } }
    func remove() { lock.withLock { present = [] } }
    var presentSlots: [PKCS11Slot] { lock.withLock { present } }
    /// For every backend made: how many earlier backends were still alive at that moment.
    var liveAtMake: [Int] { lock.withLock { aliveAtMake } }
    var made: Int { liveAtMake.count }

    func makeBackend() -> SnapshotBackend {
        lock.withLock {
            aliveAtMake.append(live)
            live += 1
        }
        return SnapshotBackend(reader: self, snapshot: presentSlots)
    }

    func released() { lock.withLock { live -= 1 } }
}

private final class SnapshotBackend: CardBackend, @unchecked Sendable {
    private let reader: SnapshotReader
    private let snapshot: [PKCS11Slot]
    let entered = AsyncGate()

    init(reader: SnapshotReader, snapshot: [PKCS11Slot]) {
        self.reader = reader
        self.snapshot = snapshot
    }

    deinit { reader.released() }

    func slots() async throws -> [PKCS11Slot] {
        if let gate = reader.gate {
            await entered.open()
            await gate.wait()
        }
        // A token is seen while it is still in the reader, and only if it was there at C_Initialize.
        let present = reader.presentSlots
        return snapshot.filter { slot in present.contains { $0.slotID == slot.slotID } }
    }

    func identities() async throws -> [SigningIdentity] { [.fake(cn: "Ion Popescu Ș")] }
    var signingProvider: any SigningProvider { FakeSigningProvider() }
}

private final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [CardState] = []
    func add(_ state: CardState) { lock.withLock { items.append(state) } }
    var states: [CardState] { lock.withLock { items } }
}

/// Holds the first backend the monitor makes, so a test can wait on its gate.
private final class FirstBackend: @unchecked Sendable {
    private let lock = NSLock()
    private weak var stored: SnapshotBackend?
    func keep(_ backend: SnapshotBackend) { lock.withLock { if stored == nil { stored = backend } } }
    var backend: SnapshotBackend? { lock.withLock { stored } }
}

@Suite struct CardMonitorReinitTests {
    private func makeMonitor(_ reader: SnapshotReader, first: FirstBackend = FirstBackend(), log: StateLog = StateLog())
        async -> CardMonitor {
        let monitor = CardMonitor(makeBackend: { _ in
            let backend = reader.makeBackend()
            first.keep(backend)
            return backend
        }, onChange: { log.add($0.state) })
        await monitor.setDriver(.override("/fake.so"))
        return monitor
    }

    @Test func cardInsertedAfterInitIsSeenOnlyAfterReinit() async {
        let reader = SnapshotReader()
        let log = StateLog()
        let monitor = await makeMonitor(reader, log: log)
        await monitor.pollOnce()
        #expect(await monitor.state == .noCard)
        reader.insert(.fake(id: 1, label: "Ion"))
        await monitor.pollOnce()
        #expect(await monitor.state == .noCard)          // the driver initialized without it: never seen
        #expect(await monitor.reinitialize() == .reinitialized)
        #expect(reader.made == 2)
        #expect(reader.liveAtMake == [0, 0])             // the old backend was gone first: C_Finalize, then C_Initialize
        #expect(await monitor.state == .noCard)          // kept until the next poll reads the token
        _ = await monitor.refreshNow()
        guard case .card(let info) = await monitor.state else {
            Issue.record("expected .card, got \(await monitor.state)")
            return
        }
        #expect(info.tokenLabel == "Ion")
        #expect(log.states.first == .reading(tokenLabel: "Ion"))
        reader.remove()
        _ = await monitor.refreshNow()
        #expect(await monitor.state == .noCard)          // removal is still seen
    }

    @Test func setDriverWithTheSameChoiceMakesANewBackend() async {
        let reader = SnapshotReader()
        let monitor = await makeMonitor(reader)
        await monitor.setDriver(.override("/fake.so"))
        #expect(reader.liveAtMake == [0, 0])
    }

    @Test func reinitWaitsForThePollInFlight() async {
        let gate = AsyncGate()
        let reader = SnapshotReader(gate: gate)
        let first = FirstBackend()
        let monitor = await makeMonitor(reader, first: first)
        guard let entered = first.backend?.entered else {   // only the gate: the test keeps no backend alive
            Issue.record("no backend")
            return
        }
        let poll = Task { await monitor.pollOnce() }
        await entered.wait()                     // slots() of the old backend is blocked on the gate
        let reinit = Task { await monitor.reinitialize() }
        await waitUntil("reinitialize() waits for the poll") { await monitor.reinitWaiting }
        #expect(reader.made == 1)                        // not before the poll lets go of the old backend
        await gate.open()
        #expect(await reinit.value == .reinitialized)
        await poll.value
        #expect(reader.liveAtMake == [0, 0])
    }

    @Test func refusedWhilePaused() async {
        let reader = SnapshotReader()
        let monitor = await makeMonitor(reader)
        await monitor.pause()
        #expect(await monitor.reinitialize() == .refused)
        #expect(reader.made == 1)
        await monitor.resume()
        #expect(await monitor.reinitialize() == .reinitialized)
        #expect(reader.made == 2)
    }

    @Test func pauseArrivingMeanwhileKeepsTheOldBackend() async {
        let gate = AsyncGate()
        let reader = SnapshotReader(gate: gate)
        let first = FirstBackend()
        let monitor = await makeMonitor(reader, first: first)
        guard let entered = first.backend?.entered else {   // only the gate: the test keeps no backend alive
            Issue.record("no backend")
            return
        }
        let poll = Task { await monitor.pollOnce() }
        await entered.wait()
        let reinit = Task { await monitor.reinitialize() }
        await waitUntil("reinitialize() waits for the poll") { await monitor.reinitWaiting }
        let pausing = Task { await monitor.pause() }
        await waitUntil("pause() has started") { await monitor.pauseDepth > 0 }
        await gate.open()
        #expect(await reinit.value == .refused)          // no C_Initialize while a signing holds the card
        await pausing.value
        await poll.value
        #expect(reader.made == 1)
        #expect(await monitor.signingProvider != nil)    // the old backend is back
    }

    @Test func refusedWithoutADriver() async {
        let monitor = CardMonitor(makeBackend: { _ in SnapshotReader().makeBackend() })
        await monitor.setDriver(.notFound)
        #expect(await monitor.reinitialize() == .refused)
        #expect(await monitor.state == .noDriver)
    }

    @Test func failedReloadIsADriverFailure() async {
        let reader = SnapshotReader()
        let calls = EventLog()
        let monitor = CardMonitor(makeBackend: { path in
            calls.add(path)
            if calls.events.count > 1 { throw SigningProviderError.driverLoadFailed(path) }
            return reader.makeBackend()
        })
        await monitor.setDriver(.override("/fake.so"))
        #expect(await monitor.reinitialize() == .failed)
        #expect(await monitor.state == .driverFailed(path: "/fake.so"))
    }

    @Test func refusedWhileTheMonitorSeesOrReadsTheCard() async {
        let reader = SnapshotReader()
        reader.insert(.fake(id: 1, label: "Ion"))
        let monitor = await makeMonitor(reader)
        _ = await monitor.refreshNow()
        guard case .card = await monitor.state else {
            Issue.record("expected .card, got \(await monitor.state)")
            return
        }
        #expect(await monitor.reinitialize() == .refused)   // a lagging copy of the state on the main actor said otherwise
        #expect(reader.made == 1)
    }

    @Test func refusedWhileReadingTheCard() async {
        let gate = AsyncGate()
        let backend = FakeCardBackend(steps: [.slots([.fake(id: 1, label: "Ion")])],
                                      identities: .success([.fake(cn: "A")]), identitiesGate: gate)
        let made = EventLog()
        let monitor = CardMonitor(makeBackend: { path in made.add(path); return backend })
        await monitor.setDriver(.override("/fake.so"))
        let poll = Task { await monitor.pollOnce() }
        await backend.identitiesEntered.wait()
        #expect(await monitor.state == .reading(tokenLabel: "Ion"))
        #expect(await monitor.reinitialize() == .refused)   // the read in flight is not discarded
        await gate.open()
        await poll.value
        guard case .card = await monitor.state else {
            Issue.record("expected .card, got \(await monitor.state)")
            return
        }
        #expect(made.events.count == 1)
    }
}

@Suite struct CardReinitPolicyTests {
    private let t0 = ContinuousClock.now
    private func at(_ seconds: Double) -> ContinuousClock.Instant { t0 + .milliseconds(Int(seconds * 1000)) }
    private let card = CardState.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Ion", tokenModel: "M",
                                               identities: [], pinHint: .normal, pinLocked: false))

    @Test func validCardWhileNoCardRetriesAtHalfTwoAndFiveSeconds() {
        var policy = CardReinitPolicy()
        policy.cardEvent(.validCard, at: at(0))
        #expect(policy.nextDue == at(0.5))
        #expect(policy.due(at: at(0.4), state: .noCard, busy: false) == nil)   // not yet
        #expect(policy.due(at: at(0.5), state: .noCard, busy: false) == .init(reason: .validCard, number: 1))
        #expect(policy.nextDue == at(2))
        #expect(policy.due(at: at(2), state: .noCard, busy: false) == .init(reason: .validCard, number: 2))
        #expect(policy.nextDue == at(5))
        #expect(policy.due(at: at(5), state: .noCard, busy: false) == .init(reason: .validCard, number: 3))
        #expect(policy.nextDue == nil)                                         // then stop until the next event
        #expect(policy.due(at: at(9), state: .noCard, busy: false) == nil)
    }

    @Test func otherUnseenStatesAlsoReinit() {
        for state in [CardState.noCertificate(tokenLabel: "X"), .readError(.pkcs11(function: "C_GetSlotList", rv: 5))] {
            var policy = CardReinitPolicy()
            policy.cardEvent(.slots, at: at(0))
            #expect(policy.due(at: at(0.5), state: state, busy: false) == .init(reason: .slots, number: 1))
        }
    }

    @Test func noReinitWhileTheCardIsSeenOrRead() {
        for state in [card, .reading(tokenLabel: "Ion"), .noDriver, .driverFailed(path: "/p")] {
            var policy = CardReinitPolicy()
            policy.cardEvent(.validCard, at: at(0))
            #expect(policy.due(at: at(0.5), state: state, busy: false) == nil)
            #expect(policy.nextDue == nil)
        }
    }

    @Test func retriesStopOnceTheCardIsSeen() {
        var policy = CardReinitPolicy()
        policy.cardEvent(.validCard, at: at(0))
        #expect(policy.due(at: at(0.5), state: .noCard, busy: false) != nil)
        #expect(policy.due(at: at(2), state: .reading(tokenLabel: "Ion"), busy: false) == nil)
        #expect(policy.nextDue == nil)
        #expect(policy.due(at: at(5), state: .noCard, busy: false) == nil)
    }

    @Test func noReinitWhileSigningThenOnlyIfStillUnseen() {
        var policy = CardReinitPolicy()
        policy.cardEvent(.validCard, at: at(0))
        #expect(policy.due(at: at(0.5), state: .noCard, busy: true) == nil)
        #expect(policy.nextDue == at(0.5))                                     // deferred, not dropped
        #expect(policy.due(at: at(30), state: .noCard, busy: false) == .init(reason: .validCard, number: 1))
        #expect(policy.nextDue == at(31.5))                                    // the gaps count from the attempt

        var seen = CardReinitPolicy()
        seen.cardEvent(.validCard, at: at(0))
        #expect(seen.due(at: at(0.5), state: .noCard, busy: true) == nil)
        #expect(seen.due(at: at(30), state: card, busy: false) == nil)
        #expect(seen.nextDue == nil)
    }

    @Test func overlappingEventsMakeOnePlan() {
        var policy = CardReinitPolicy()
        policy.cardEvent(.slots, at: at(0))
        policy.cardEvent(.validCard, at: at(0.2))
        #expect(policy.nextDue == at(0.7))
        #expect(policy.due(at: at(0.5), state: .noCard, busy: false) == nil)
        #expect(policy.due(at: at(0.7), state: .noCard, busy: false) == .init(reason: .validCard, number: 1))
    }

    @Test func activationReinitsOnlyForNoCardAndAtMostEveryFiveSeconds() {
        var policy = CardReinitPolicy()
        #expect(policy.activation(at: at(0), state: .noCard, busy: false) == .init(reason: .activation, number: 1))
        #expect(policy.activation(at: at(4.9), state: .noCard, busy: false) == nil)
        #expect(policy.activation(at: at(5), state: .noCard, busy: false) == .init(reason: .activation, number: 1))
        #expect(policy.activation(at: at(20), state: card, busy: false) == nil)
        #expect(policy.activation(at: at(20), state: .noCertificate(tokenLabel: "X"), busy: false) == nil)
        #expect(policy.activation(at: at(20), state: .noCard, busy: true) == nil)
        #expect(policy.nextDue == nil)
    }

    @Test func activationDefersToARunningPlanAndCountsItsReinits() {
        var policy = CardReinitPolicy()
        policy.cardEvent(.validCard, at: at(0))
        #expect(policy.activation(at: at(0.1), state: .noCard, busy: false) == nil)   // the plan is about to try
        #expect(policy.due(at: at(0.5), state: .noCard, busy: false) != nil)
        #expect(policy.activation(at: at(1), state: .noCard, busy: false) == nil)
        _ = policy.due(at: at(2), state: .noCard, busy: false)
        _ = policy.due(at: at(5), state: .noCard, busy: false)
        #expect(policy.activation(at: at(9.9), state: .noCard, busy: false) == nil)   // 5 s after the last attempt
        #expect(policy.activation(at: at(10), state: .noCard, busy: false) != nil)
    }

    @Test func refusedAttemptIsDueAgainWithoutUsingASlot() {
        var policy = CardReinitPolicy()
        policy.cardEvent(.validCard, at: at(0))
        let first = policy.due(at: at(0.5), state: .noCard, busy: false)
        #expect(first == .init(reason: .validCard, number: 1))
        policy.refused(.init(reason: .validCard, number: 1), at: at(0.6), state: .noCard)
        #expect(policy.nextDue == at(0.6))                                     // due again, waits like a busy one
        #expect(policy.due(at: at(0.6), state: .noCard, busy: true) == nil)
        #expect(policy.due(at: at(1), state: .noCard, busy: false) == .init(reason: .validCard, number: 1))
        #expect(policy.nextDue == at(2.5))
    }

    @Test func refusedAttemptIsDroppedWhenTheCardIsSeen() {
        var policy = CardReinitPolicy()
        policy.cardEvent(.validCard, at: at(0))
        _ = policy.due(at: at(0.5), state: .noCard, busy: false)
        policy.refused(.init(reason: .validCard, number: 1), at: at(0.6), state: card)
        #expect(policy.nextDue == at(2))                                       // the plan goes on (and ends then)
        #expect(policy.due(at: at(2), state: card, busy: false) == nil)
        #expect(policy.nextDue == nil)
    }

    @Test func lastAttemptRefusedComesBackAndRefusalsAreCapped() {
        var policy = CardReinitPolicy()
        policy.cardEvent(.slots, at: at(0))
        for t in [0.5, 2, 5] { _ = policy.due(at: at(t), state: .noCard, busy: false) }
        #expect(policy.nextDue == nil)
        var now = 5.0
        for _ in 0..<CardReinitPolicy.maxRefusals {
            policy.refused(.init(reason: .slots, number: 3), at: at(now), state: .noCard)
            #expect(policy.nextDue == at(now))
            now += 1
            #expect(policy.due(at: at(now), state: .noCard, busy: false) == .init(reason: .slots, number: 3))
        }
        policy.refused(.init(reason: .slots, number: 3), at: at(now), state: .noCard)
        #expect(policy.nextDue == nil)                                         // counted as made at last
    }

    @Test func refusalKeepsAPlanAnEventStartedMeanwhile() {
        var policy = CardReinitPolicy()
        policy.cardEvent(.slots, at: at(0))
        _ = policy.due(at: at(0.5), state: .noCard, busy: false)
        policy.cardEvent(.validCard, at: at(0.7))
        policy.refused(.init(reason: .slots, number: 1), at: at(0.8), state: .noCard)
        #expect(policy.nextDue == at(1.2))
        #expect(policy.due(at: at(1.2), state: .noCard, busy: false) == .init(reason: .validCard, number: 1))
    }

    @Test func stateKindsForTheLog() {
        #expect(CardReinitPolicy.logKind(.noCard) == "noCard")
        #expect(CardReinitPolicy.logKind(.reading(tokenLabel: "secret")) == "reading")
        #expect(CardReinitPolicy.logKind(card) == "card")
        #expect(CardReinitPolicy.logKind(.driverFailed(path: "/x")) == "driverFailed")
    }
}
