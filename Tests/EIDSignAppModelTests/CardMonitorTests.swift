import Foundation
import Testing
import EIDSignCore
@testable import EIDSignAppModel

private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [CardState] = []
    func add(_ state: CardState) { lock.withLock { items.append(state) } }
    var states: [CardState] { lock.withLock { items } }
}

private final class RevisionRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Int] = []
    func add(_ revision: Int) { lock.withLock { items.append(revision) } }
    var revisions: [Int] { lock.withLock { items } }
}

private func monitor(with backend: FakeCardBackend, onChange: @escaping @Sendable (CardStateRevision) -> Void = { _ in })
    async -> CardMonitor {
    let monitor = CardMonitor(makeBackend: { _ in backend }, onChange: onChange)
    await monitor.setDriver(.override("/fake.so"))
    return monitor
}

@Suite struct CardMonitorTests {
    @Test func noDriverState() async {
        let calls = EventLog()
        let monitor = CardMonitor(makeBackend: { path in calls.add(path); throw SigningProviderError.driverLoadFailed(path) })
        await monitor.setDriver(.notFound)
        #expect(await monitor.state == .noDriver)
        await monitor.setDriver(.userPathMissing("/gone"))
        #expect(await monitor.state == .noDriver)
        #expect(calls.events.isEmpty)
        #expect(await monitor.signingProvider == nil)
    }

    @Test func driverLoadFailure() async {
        let monitor = CardMonitor(makeBackend: { _ in throw SigningProviderError.driverLoadFailed("/p") })
        await monitor.setDriver(.user("/p"))
        #expect(await monitor.state == .driverFailed(path: "/p"))
    }

    @Test func cardInsertedAndRemoved() async {
        let backend = FakeCardBackend(
            polls: [[], [.fake(id: 1, label: "Ion")], []], identities: [.fake(cn: "Ion Popescu Ș")])
        let monitor = await monitor(with: backend)
        await monitor.pollOnce()
        #expect(await monitor.state == .noCard)
        await monitor.pollOnce()
        guard case .card(let info) = await monitor.state else {
            Issue.record("expected .card, got \(await monitor.state)")
            return
        }
        #expect(info.identities.map(\.subjectCommonName) == ["Ion Popescu Ș"])
        #expect(info.tokenLabel == "Ion")
        #expect(info.readerName == "Reader 1")
        #expect(info.tokenModel == "FakeModel")
        #expect(info.pinHint == .normal)
        #expect(!info.pinLocked)
        await monitor.pollOnce()
        #expect(await monitor.state == .noCard)
    }

    @Test func uninitializedTokenIsNoCard() async {
        let backend = FakeCardBackend(polls: [[.fake(id: 1, flags: 0)]], identities: [.fake(cn: "X")])
        let monitor = await monitor(with: backend)
        await monitor.pollOnce()
        #expect(await monitor.state == .noCard)
        #expect(backend.identitiesCallCount == 0)
    }

    @Test func tokenWithoutIdentitiesIsNoCertificate() async {
        let backend = FakeCardBackend(polls: [[.fake(id: 1, label: "Empty")]])
        let monitor = await monitor(with: backend)
        await monitor.pollOnce()
        #expect(await monitor.state == .noCertificate(tokenLabel: "Empty"))
    }

    @Test func noCertificateDespiteForeignUninitializedToken() async {
        // Mirrors the core contract (PKCS11Provider.identities() skips uninitialized tokens): [] and no error.
        let backend = FakeCardBackend(polls: [[.fake(id: 1, label: "Empty"), .fake(id: 2, label: "Foreign", flags: 0)]])
        let monitor = await monitor(with: backend)
        await monitor.pollOnce()
        #expect(await monitor.state == .noCertificate(tokenLabel: "Empty"))
    }

    @Test func identitiesReadOnlyOnTokenChange() async {
        let backend = FakeCardBackend(
            polls: [[.fake(id: 1)], [.fake(id: 1)], [.fake(id: 1, flags: 0x10400)]], identities: [.fake(cn: "A")])
        let monitor = await monitor(with: backend)
        for _ in 0..<3 { await monitor.pollOnce() }
        #expect(backend.slotsCallCount == 3)
        #expect(backend.identitiesCallCount == 1)
        guard case .card(let info) = await monitor.state else {
            Issue.record("expected .card")
            return
        }
        #expect(info.pinHint == .countLow)
    }

    @Test func identitiesReReadWhenTokenSwapped() async {
        let backend = FakeCardBackend(
            polls: [[.fake(id: 1, serial: "A")], [.fake(id: 1, serial: "B")]], identities: [.fake(cn: "A")])
        let monitor = await monitor(with: backend)
        await monitor.pollOnce()
        await monitor.pollOnce()
        #expect(backend.identitiesCallCount == 2)
    }

    @Test func lockedFlag() async {
        let backend = FakeCardBackend(polls: [[.fake(id: 1, flags: 0x40400)]], identities: [.fake(cn: "A")])
        let monitor = await monitor(with: backend)
        await monitor.pollOnce()
        guard case .card(let info) = await monitor.state else {
            Issue.record("expected .card")
            return
        }
        #expect(info.pinLocked)
    }

    @Test func onlyNonRepudiationOffered() async {
        let signer = SigningIdentity.fake(cn: "Signer")
        let auth = SigningIdentity.fake(cn: "Auth", nonRepudiation: false)
        for (all, expected) in [([signer, auth], ["Signer"]), ([auth], ["Auth"])] {
            let backend = FakeCardBackend(polls: [[.fake(id: 1)]], identities: all)
            let monitor = await monitor(with: backend)
            await monitor.pollOnce()
            guard case .card(let info) = await monitor.state else {
                Issue.record("expected .card")
                return
            }
            #expect(info.identities.map(\.subjectCommonName) == expected)
        }
    }

    @Test func firstSlotWithIdentitiesWins() async {
        let backend = FakeCardBackend(
            polls: [[.fake(id: 5, label: "B"), .fake(id: 2, label: "A")]],
            identities: [.fake(cn: "B", slotID: 5)])
        let monitor = await monitor(with: backend)
        await monitor.pollOnce()
        guard case .card(let info) = await monitor.state else {
            Issue.record("expected .card")
            return
        }
        #expect(info.slotID == 5)
    }

    @Test func readErrorsAreMapped() async {
        let steps: [FakeCardBackend.Step] = [
            .fail(SigningProviderError.tokenRemoved),
            .fail(SigningProviderError.pkcs11(function: "C_GetSlotList", rv: 5)),
            .fail(CancellationError()),
        ]
        let backend = FakeCardBackend(steps: steps)
        let monitor = await monitor(with: backend)
        await monitor.pollOnce()
        #expect(await monitor.state == .noCard)
        await monitor.pollOnce()
        #expect(await monitor.state == .readError(.pkcs11(function: "C_GetSlotList", rv: 5)))
        await monitor.pollOnce()
        #expect(await monitor.state == .readError(.pkcs11(function: "poll", rv: 0)))
    }

    @Test func identityReadErrorIsReportedAndRetried() async {
        let backend = FakeCardBackend(
            steps: [.slots([.fake(id: 1)])],
            identities: .failure(SigningProviderError.pkcs11(function: "C_FindObjects", rv: 7)))
        let monitor = await monitor(with: backend)
        await monitor.pollOnce()
        #expect(await monitor.state == .readError(.pkcs11(function: "C_FindObjects", rv: 7)))
        await monitor.pollOnce()
        #expect(backend.identitiesCallCount == 2)   // not cached after a failure
    }

    @Test func onChangeFiresOnlyOnChange() async {
        let recorder = StateRecorder()
        let backend = FakeCardBackend(polls: [[], [], [.fake(id: 1)], [.fake(id: 1)]], identities: [.fake(cn: "A")])
        let monitor = await monitor(with: backend, onChange: { recorder.add($0.state) })
        for _ in 0..<4 { await monitor.pollOnce() }
        let states = recorder.states
        // .noCard is the initial state: nothing to report until the card appears; then reading it, then the card.
        #expect(states.count == 2)
        #expect(states.first == .reading(tokenLabel: "Card"))
        guard case .card = states.last else {
            Issue.record("expected .card last, got \(states)")
            return
        }
    }

    @Test func pausedPollDoesNotTouchBackend() async {
        let backend = FakeCardBackend(polls: [[]])
        let monitor = await monitor(with: backend)
        await monitor.pause()
        await monitor.pollOnce()
        #expect(backend.slotsCallCount == 0)
        await monitor.resume()
        await monitor.pollOnce()
        #expect(backend.slotsCallCount == 1)
    }

    @Test func pauseWaitsForInFlightPoll() async {
        let log = EventLog()
        let gate = AsyncGate()
        let backend = FakeCardBackend(steps: [.slots([])], gate: gate, log: log)
        let monitor = await monitor(with: backend)
        let poll = Task { await monitor.pollOnce() }
        await backend.entered.wait()                 // slots() is now blocked on the gate
        let pausing = Task {
            await monitor.pause()
            log.add("pause-returned")
        }
        await waitUntil("pause() has started") { await monitor.pauseDepth > 0 }
        for _ in 0..<20 { await Task.yield() }
        #expect(log.events.isEmpty)                  // pause() is still waiting for the poll
        await gate.open()
        await pausing.value
        await poll.value
        #expect(log.events == ["slots-finished", "pause-returned"])
    }

    @Test func pausesAreCounted() async {
        let backend = FakeCardBackend(polls: [[]])
        let monitor = await monitor(with: backend)
        await monitor.pause()
        await monitor.pause()
        await monitor.resume()
        await monitor.pollOnce()
        #expect(backend.slotsCallCount == 0)
        await monitor.resume()
        await monitor.pollOnce()
        #expect(backend.slotsCallCount == 1)
        await monitor.resume()                       // never below zero
        await monitor.pause()
        await monitor.pollOnce()
        #expect(backend.slotsCallCount == 1)
    }

    @Test func setDriverDuringPollDiscardsStaleResult() async {
        let gate = AsyncGate()
        let backend = FakeCardBackend(steps: [.slots([.fake(id: 1)])], identities: .success([.fake(cn: "A")]), gate: gate)
        let monitor = await monitor(with: backend)
        let poll = Task { await monitor.pollOnce() }
        await backend.entered.wait()
        await monitor.setDriver(.notFound)
        await gate.open()
        await poll.value
        #expect(await monitor.state == .noDriver)
    }

    @Test func readingIsPublishedBeforeIdentitiesArrive() async {
        let recorder = StateRecorder()
        let gate = AsyncGate()
        let backend = FakeCardBackend(steps: [.slots([]), .slots([.fake(id: 1, label: "Ion")])],
                                      identities: .success([.fake(cn: "Ion Popescu Ș")]), identitiesGate: gate)
        let monitor = await monitor(with: backend, onChange: { recorder.add($0.state) })
        await monitor.pollOnce()
        #expect(await monitor.state == .noCard)
        let poll = Task { await monitor.pollOnce() }
        await backend.identitiesEntered.wait()          // identities() is now blocked on the gate
        #expect(await monitor.state == .reading(tokenLabel: "Ion"))
        await gate.open()
        await poll.value
        let states = recorder.states
        #expect(states.count == 2)
        #expect(states.first == .reading(tokenLabel: "Ion"))
        guard case .card(let info) = states.last else {
            Issue.record("expected .card last, got \(states)")
            return
        }
        #expect(info.tokenLabel == "Ion")
    }

    @Test func driverChangeWhileReadingDiscardsTheRead() async {
        let gate = AsyncGate()
        let backend = FakeCardBackend(steps: [.slots([.fake(id: 1, label: "Ion")])],
                                      identities: .success([.fake(cn: "A")]), identitiesGate: gate)
        let monitor = await monitor(with: backend)
        let poll = Task { await monitor.pollOnce() }
        await backend.identitiesEntered.wait()
        #expect(await monitor.state == .reading(tokenLabel: "Ion"))
        await monitor.setDriver(.notFound)
        await gate.open()
        await poll.value
        #expect(await monitor.state == .noDriver)
    }

    @Test func knownTokenIsNotReadAgain() async {
        let recorder = StateRecorder()
        let backend = FakeCardBackend(polls: [[.fake(id: 1)], [.fake(id: 1)]], identities: [.fake(cn: "A")])
        let monitor = await monitor(with: backend, onChange: { recorder.add($0.state) })
        await monitor.pollOnce()
        await monitor.pollOnce()
        #expect(recorder.states.filter { if case .reading = $0 { true } else { false } }.count == 1)
    }

    @Test func failingTokenIsReadOnceThenStaysAnError() async {
        let recorder = StateRecorder()
        let failure = SigningProviderError.pkcs11(function: "C_FindObjects", rv: 7)
        let backend = FakeCardBackend(
            steps: [.slots([.fake(id: 1, label: "Bad")]), .slots([.fake(id: 1, label: "Bad")]),
                    .slots([.fake(id: 1, label: "Bad")]), .slots([.fake(id: 1, label: "Good", serial: "S2")])],
            identities: .failure(failure))
        let monitor = await monitor(with: backend, onChange: { recorder.add($0.state) })
        for _ in 0..<3 { await monitor.pollOnce() }
        #expect(backend.identitiesCallCount == 3)   // still retried on every poll
        #expect(recorder.states == [.reading(tokenLabel: "Bad"), .readError(failure)])
        await monitor.pollOnce()                     // another token: reading it is news again
        #expect(recorder.states == [.reading(tokenLabel: "Bad"), .readError(failure),
                                    .reading(tokenLabel: "Good"), .readError(failure)])
    }

    @Test func failedTokenReinsertedIsReadingAgain() async {
        let recorder = StateRecorder()
        let failure = SigningProviderError.pkcs11(function: "C_FindObjects", rv: 7)
        let backend = FakeCardBackend(steps: [.slots([.fake(id: 1)]), .slots([]), .slots([.fake(id: 1)])],
                                      identities: .failure(failure))
        let monitor = await monitor(with: backend, onChange: { recorder.add($0.state) })
        for _ in 0..<3 { await monitor.pollOnce() }
        #expect(recorder.states == [.reading(tokenLabel: "Card"), .readError(failure), .noCard,
                                    .reading(tokenLabel: "Card"), .readError(failure)])
    }

    @Test func revisionsGrowWithEveryChange() async {
        let recorder = RevisionRecorder()
        let backend = FakeCardBackend(polls: [[], [.fake(id: 1)], []], identities: [.fake(cn: "A")])
        let monitor = await monitor(with: backend, onChange: { recorder.add($0.revision) })
        for _ in 0..<3 { await monitor.pollOnce() }
        let revisions = recorder.revisions
        #expect(revisions.count == 3)                // .reading, .card, .noCard
        #expect(revisions == revisions.sorted() && Set(revisions).count == revisions.count)
        #expect(await monitor.refreshRevision().revision == revisions.last)
    }

    @Test func overlayBackendOrsFlags() async throws {
        let base = FakeCardBackend(polls: [[.fake(id: 1, flags: 0x400)]])
        let overlay = TokenFlagsOverlayBackend(base: base, extraFlags: 0x40000)
        #expect(try await overlay.slots().first?.token.flags == 0x40400)
    }

    @Test(.enabled(if: AppTestEnv.integration)) func softHSMCardState() async throws {
        AppTestEnv.configureSoftHSM()
        let path = AppTestEnv.softHSMLibrary
        precondition(!path.contains("bit4xpki"))
        let backend = try PKCS11CardBackend(libraryPath: path)
        let monitor = CardMonitor(makeBackend: { _ in backend })
        await monitor.setDriver(.override(path))
        await monitor.pollOnce()
        guard case .card(let info) = await monitor.state else {
            Issue.record("expected .card, got \(await monitor.state)")
            return
        }
        #expect(info.tokenLabel == "MDSignTest")
        #expect(Set(info.identities.map(\.subjectCommonName)) == ["Ion Popescu Ș", "Ion Popescu EC"])
        #expect(!info.readerName.isEmpty)
    }
}
