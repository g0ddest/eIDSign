import Foundation
import EIDSignCore
import EIDSignStamp
import PDFKit
import Testing
@testable import EIDSignAppModel

private let signedBytes = Data("%PDF-signed".utf8)
private let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

private func signed(_ level: PAdESLevel = .blt, _ warnings: [SigningWarning] = []) -> SigningResult {
    SigningResult(pdf: signedBytes, level: level, warnings: warnings)
}

@MainActor private final class Env {
    let dir: URL
    let source: URL
    let original: Data
    let settings: AppSettings
    let library: TemplateLibrary
    let card = CardStatus()
    let keychain = KeychainCertificates()
    let backend: FakeCardBackend
    let monitor: CardMonitor
    private let suite = TestPreferences.newSuite()

    /// `flags` are the token flags the monitor sees at `prepare()`.
    init(sourceName: String = "doc.pdf", flags: UInt = 0x400) async throws {
        dir = try AppTestEnv.tmpDir()
        let store = TemplateStore(directory: dir.appendingPathComponent("templates"))
        try store.seedIfNeeded()
        library = TemplateLibrary(store: store)
        settings = AppSettings(defaults: UserDefaults(suiteName: suite)!, languageDefaults: UserDefaults(suiteName: suite + ".lang")!)
        original = try AppTestEnv.pdf("multipage")
        source = dir.appendingPathComponent(sourceName)
        try original.write(to: source)
        card.apply(.card(CardInfo(slotID: 1, readerName: "R", tokenLabel: "Card", tokenModel: "M",
                                  identities: [.fake(cn: "Ion Popescu")], pinHint: .normal, pinLocked: false)))
        backend = FakeCardBackend(polls: [[.fake(id: 1, flags: flags)]], identities: [.fake(cn: "Ion Popescu")])
        let backend = backend
        monitor = CardMonitor(makeBackend: { _ in backend })
        await monitor.setDriver(.override("/fake.so"))
    }

    func cleanup() {
        chmod(dir.path, 0o755)
        try? FileManager.default.removeItem(at: dir)
        TestPreferences.remove(suite: suite)
        TestPreferences.remove(suite: suite + ".lang")
    }

    func session() throws -> DocumentSession {
        let doc = try #require(PDFDocument(data: original))
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }.map(PageGeometry.init(pdfKitPage:))
        let analysis = DocumentAnalysis.analyze(data: original, pdfKitPages: pages)
        return DocumentSession(sourceURL: source, data: original, analysis: analysis, library: library,
                               settings: settings, card: card, keychain: keychain, now: { fixedNow })
    }

    func model(_ service: any SigningService, destination: SaveDestination = .nextToOriginal,
               gate: SigningGate = SigningGate()) throws -> SigningSheetModel {
        SigningSheetModel(session: try session(), monitor: monitor, service: service, settings: settings,
                          destination: destination, now: { fixedNow }, gate: gate)
    }

    /// A model that has been prepared and has the PIN typed in.
    func readyModel(_ service: any SigningService, pin: String = "1234",
                    destination: SaveDestination = .nextToOriginal,
                    gate: SigningGate = SigningGate()) async throws -> SigningSheetModel {
        let m = try model(service, destination: destination, gate: gate)
        await m.prepare()
        m.pin = pin
        return m
    }

    /// A model whose signer is the keychain certificate `k1` (chosen explicitly, although the card is present); not prepared.
    func keychainModel(_ service: any SigningService, destination: SaveDestination = .nextToOriginal) throws -> SigningSheetModel {
        let k1 = SigningIdentity.fakeKeychain(cn: "K1")
        keychain.set([k1])
        let session = try session()
        session.selectedIdentityID = k1.id
        return SigningSheetModel(session: session, monitor: monitor, service: service, settings: settings,
                                 destination: destination, now: { fixedNow }, gate: SigningGate())
    }
}

@MainActor @Suite struct SigningSheetModelTests {
    // MARK: Keychain certificates: no PIN anywhere

    @Test func keychainSheetNeedsNoPIN() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.keychainModel(FakeSigningService(outcome: .success(signed())))
        await m.prepare()
        #expect(!m.requiresPIN)
        #expect(m.pin == "")
        #expect(m.canSign)
    }

    @Test func keychainPrepareDoesNotPollCard() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.keychainModel(FakeSigningService(outcome: .success(signed())))
        let before = env.backend.slotsCallCount
        await m.prepare()
        #expect(env.backend.slotsCallCount == before)
        #expect(m.phase == .ready(hint: .normal, message: nil))
    }

    @Test func keychainSignNeverAnswersPIN() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let service = FakeSigningService(requestHint: .normal, outcome: .failure(SigningProviderError.userCancelled))
        let m = try env.keychainModel(service)
        await m.prepare()
        await m.sign()
        #expect(service.pinRequestCount == 1)
        #expect(service.pinReplyLog.count == 1)
        guard case .failure? = service.pinReplyLog.first else { Issue.record("PIN source answered"); return }
        #expect(m.lastPinBox == nil)
        #expect(m.phase == .ready(hint: .normal, message: nil))
    }

    @Test func keychainCancelReturnsToReady() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.keychainModel(FakeSigningService(requestHint: nil, outcome: .failure(SigningProviderError.userCancelled)))
        await m.prepare()
        await m.sign()
        #expect(m.phase == .ready(hint: .normal, message: nil))
    }

    @Test func keychainMissingCertificate() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.keychainModel(FakeSigningService(requestHint: nil, outcome: .failure(SigningProviderError.keyNotFound)))
        await m.prepare()
        await m.sign()
        #expect(m.phase == .failed(.certificateNotFound, canSaveAs: false))
    }

    @Test func keychainOtherError() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.keychainModel(FakeSigningService(requestHint: nil, outcome: .failure(SigningProviderError.keychain(status: -25291))))
        await m.prepare()
        await m.sign()
        #expect(m.phase == .failed(.keychainError("-25291"), canSaveAs: false))
    }

    @Test func keychainTimestampRetryWorks() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let recovery = FakeRecovery(retry: .success(signed()), continueWithout: .success(signed(.bb, [.timestampSkipped])))
        let m = try env.keychainModel(FakeSigningService(requestHint: nil,
            outcome: .failure(TimestampUnavailable(recovery: recovery, detail: "tsa down"))))
        await m.prepare()
        await m.sign()
        #expect(m.phase == .timestampFailed(detail: "tsa down"))
        await m.retryTimestamp()
        guard case .finished = m.phase else { Issue.record("unexpected phase \(m.phase)"); return }
        #expect(recovery.retryCalls == 1)
    }

    @Test func keychainUnsupportedKeyIsNotACardError() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.keychainModel(FakeSigningService(requestHint: nil, outcome: .failure(SigningProviderError.unsupportedKey)))
        await m.prepare()
        await m.sign()
        #expect(m.phase == .failed(.keychainFailed("unsupportedKey"), canSaveAs: false))
    }

    @Test func cardUnsupportedKeyStaysACardError() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .failure(SigningProviderError.unsupportedKey)))
        await m.sign()
        #expect(m.phase == .failed(.cardError("unsupportedKey"), canSaveAs: false))
    }

    @Test func sheetExposesTheCapturedSigner() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.keychainModel(FakeSigningService(outcome: .success(signed())))
        #expect(m.signer?.subjectCommonName == "K1")
        env.keychain.set([])     // the live signer becomes the card's
        #expect(m.signer?.subjectCommonName == "K1")
    }

    /// The chosen keychain certificate disappears from the keychain while the sheet is open: the card takes over.
    @Test func signerFlipKeychainToCardIsRefused() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let service = FakeSigningService(outcome: .success(signed()))
        let m = try env.keychainModel(service)
        await m.prepare()
        env.keychain.set([])
        await m.sign()
        #expect(m.phase == .failed(.signerChanged, canSaveAs: false))
        #expect(service.callCount == 0)
    }

    /// The remembered keychain certificate appears only after the sheet was opened for the card.
    @Test func signerFlipCardToKeychainWipesPIN() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let k1 = SigningIdentity.fakeKeychain(cn: "K1")
        env.settings.rememberedIdentityID = k1.id
        let service = FakeSigningService(outcome: .success(signed()))
        let m = try await env.readyModel(service, pin: "1234")
        #expect(m.requiresPIN)
        env.keychain.set([k1])
        await m.sign()
        #expect(m.phase == .failed(.signerChanged, canSaveAs: false))
        #expect(m.pin == "")
        #expect(service.callCount == 0)
    }

    @Test func capturedSignerIsPassedToService() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let service = FakeSigningService(outcome: .success(signed()))
        let m = try await env.readyModel(service)
        let expected = SigningIdentity.fake(cn: "Ion Popescu")
        await m.sign()
        #expect(service.calls.first?.identity.id == expected.id)
    }

    @Test func cardSheetStillRequiresPIN() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.model(FakeSigningService(outcome: .success(signed())))
        await m.prepare()
        #expect(m.requiresPIN)
        #expect(!m.canSign)
    }

    @Test func lockedCardShowsNoPINField() async throws {
        let env = try await Env(flags: 0x40400); defer { env.cleanup() }
        let service = FakeSigningService(outcome: .success(signed()))
        let m = try env.model(service)
        await m.prepare()
        #expect(m.phase == .locked)
        m.pin = "1234"
        #expect(!m.canSign)
        await m.sign()
        #expect(service.callCount == 0)
        #expect(m.phase == .locked)
    }

    @Test func prepareReadsHint() async throws {
        let env = try await Env(flags: 0x10400); defer { env.cleanup() }
        let m = try env.model(FakeSigningService(outcome: .success(signed())))
        #expect(m.phase == .preparing)
        await m.prepare()
        #expect(m.phase == .ready(hint: .countLow, message: nil))
    }

    @Test func successWritesNextToOriginal() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .success(signed())))
        await m.sign()
        let target = env.dir.appendingPathComponent("doc-signed.pdf")
        #expect(try Data(contentsOf: target) == signedBytes)
        #expect(try Data(contentsOf: env.source) == env.original)
        #expect(m.phase == .finished(SigningOutcome(savedURL: target, level: .blt, notes: [])))
    }

    @Test func fieldSpecUsesSessionAndNow() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let service = FakeSigningService(outcome: .success(signed()))
        let m = try await env.readyModel(service)
        await m.sign()
        let call = try #require(service.calls.first)
        #expect(call.field.signerName == "Ion Popescu")
        #expect(call.field.signingDate == fixedNow)
        #expect(call.identity.subjectCommonName == "Ion Popescu")
    }

    @Test func canSignNeedsPinAndReadyPhase() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.model(FakeSigningService(outcome: .success(signed())))
        #expect(!m.canSign)
        await m.prepare()
        #expect(!m.canSign)
        m.pin = "1"
        #expect(m.canSign)
    }

    @Test func cardBeingReadSendsNoPIN() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let service = FakeSigningService(outcome: .success(signed()))
        let m = try await env.readyModel(service)
        env.card.apply(.reading(tokenLabel: "Card"))
        #expect(!m.canSign)
        await m.sign()
        #expect(service.callCount == 0)
    }

    @Test func pinFieldClearedBeforeServiceRuns() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let seen = EventLog()
        let box = ModelBox()
        let service = FakeSigningService(outcome: .success(signed()), onCall: {
            let pin = await MainActor.run { box.model?.pin }
            seen.add(pin ?? "nil")
        })
        let m = try await env.readyModel(service)
        box.model = m
        await m.sign()
        #expect(seen.events == [""])
        #expect(m.pin == "")
    }

    @Test func wrongPINClearsFieldAndNeverRetries() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let service = FakeSigningService(outcome: .failure(SigningProviderError.pinIncorrect(.countLow)))
        let m = try await env.readyModel(service)
        await m.sign()
        #expect(m.phase == .ready(hint: .countLow, message: .pinIncorrect(.countLow)))
        #expect(m.pin == "")
        #expect(service.callCount == 1)
        #expect(service.pinRequestCount == 1)
    }

    @Test(arguments: [SigningProviderError.pinInvalid(.countLow), .pinLengthOutOfRange(.finalTry)])
    func pinRejectedClearsFieldAndNeverRetries(error: SigningProviderError) async throws {
        let env = try await Env(); defer { env.cleanup() }
        let service = FakeSigningService(outcome: .failure(error))
        let m = try await env.readyModel(service)
        await m.sign()
        let hint: PinAttemptsHint = error == .pinInvalid(.countLow) ? .countLow : .finalTry
        #expect(m.phase == .ready(hint: hint, message: .pinRejected(hint)))
        #expect(m.pin == "")
        #expect(service.callCount == 1)
        #expect(service.pinRequestCount == 1)
    }

    @Test func finalTryAppearingAtSigningTimeIsNotSubmitted() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let service = FakeSigningService(requestHint: .finalTry, outcome: .success(signed()))
        let m = try await env.readyModel(service)
        await m.sign()
        #expect(service.pinReplyLog.count == 1)
        guard case .failure = service.pinReplyLog[0] else {
            Issue.record("the PIN was handed out at FINAL_TRY that was never shown")
            return
        }
        #expect(m.phase == .ready(hint: .finalTry, message: .finalTryAppeared))
        #expect(m.pin == "")
        #expect(service.callCount == 1)
    }

    @Test func finalTryShownBeforehandIsSubmitted() async throws {
        let env = try await Env(flags: 0x20400); defer { env.cleanup() }
        let service = FakeSigningService(requestHint: .finalTry, outcome: .success(signed()))
        let m = try await env.readyModel(service, pin: "1234")
        #expect(m.phase == .ready(hint: .finalTry, message: nil))
        await m.sign()
        #expect(service.pinReplyLog.count == 1)
        guard case .success(let bytes) = service.pinReplyLog[0] else {
            Issue.record("the PIN was refused although FINAL_TRY was shown")
            return
        }
        #expect(bytes == [0x31, 0x32, 0x33, 0x34])
    }

    @Test func pinIsHandedOutAtMostOnce() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let box = PinProbe()
        // Drives the model's real PinSource twice.
        let twice = TwiceAskingService(probe: box, result: signed())
        let m = try await env.readyModel(twice)
        await m.sign()
        #expect(box.replies == ["ok", "cancelled"])
    }

    @Test func refusedFinalTryNeverHandsOutBytesLater() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let probe = PinProbe()
        let m = try await env.readyModel(AskingService(probe: probe, hints: [.finalTry, .normal], result: signed()))
        await m.sign()
        #expect(probe.replies == ["cancelled", "cancelled"])
        #expect(try #require(m.lastPinBox).isEmpty)
    }

    @Test func concurrentSheetsSignOneAtATime() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let gate = SigningGate()
        let release = AsyncGate()
        let log = EventLog()
        let a = try await env.readyModel(
            FakeSigningService(requestHint: nil, outcome: .success(signed()), onCall: {
                log.add("A-start")
                await release.wait()
            }), gate: gate)
        let b = try await env.readyModel(
            FakeSigningService(requestHint: nil, outcome: .success(signed()), onCall: { log.add("B-start") }), gate: gate)
        let taskA = Task { await a.sign() }
        await waitUntil("A's service has started") { !log.events.isEmpty }
        let taskB = Task { await b.sign() }
        await waitUntil("B is signing") { b.phase == .signing }
        for _ in 0..<50 { await Task.yield() }
        #expect(log.events == ["A-start"])
        #expect(b.stage == nil)
        log.add("A-released")
        await release.open()
        await taskA.value
        await taskB.value
        #expect(log.events == ["A-start", "A-released", "B-start"])
        guard case .finished = a.phase, case .finished = b.phase else {
            Issue.record("unexpected phases \(a.phase) \(b.phase)")
            return
        }
    }

    @Test func secondSheetSeesFreshHintAndRefusesFinalTry() async throws {
        let env = try await Env(flags: 0x10400); defer { env.cleanup() }
        let gate = SigningGate()
        let release = AsyncGate()
        let log = EventLog()
        let a = try await env.readyModel(
            FakeSigningService(requestHint: nil, outcome: .failure(SigningProviderError.pinIncorrect(.finalTry)),
                               onCall: { log.add("A"); await release.wait() }), gate: gate)
        let bService = FakeSigningService(requestHint: .finalTry, outcome: .success(signed()))
        let b = try await env.readyModel(bService, gate: gate)
        #expect(b.phase == .ready(hint: .countLow, message: nil))
        let taskA = Task { await a.sign() }
        await waitUntil("A's service has started") { !log.events.isEmpty }
        let taskB = Task { await b.sign() }
        await waitUntil("B is signing") { b.phase == .signing }
        await release.open()
        await taskA.value
        await taskB.value
        #expect(b.phase == .ready(hint: .finalTry, message: .finalTryAppeared))
        #expect(bService.pinReplyLog.count == 1)
        guard case .failure = bService.pinReplyLog[0] else {
            Issue.record("bytes were handed out at a FINAL_TRY the sheet never showed")
            return
        }
    }

    @Test func pinBytesAreWiped() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let ok = try await env.readyModel(FakeSigningService(outcome: .success(signed())))
        await ok.sign()
        #expect(try #require(ok.lastPinBox).isEmpty)

        let failing = try await env.readyModel(FakeSigningService(outcome: .failure(SigningProviderError.pinIncorrect(.normal))))
        await failing.sign()
        #expect(try #require(failing.lastPinBox).isEmpty)

        let notAsked = try await env.readyModel(FakeSigningService(requestHint: nil, outcome: .success(signed())))
        await notAsked.sign()
        #expect(try #require(notAsked.lastPinBox).isEmpty)
    }

    @Test func tokenRemovedShownInSheet() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .failure(SigningProviderError.tokenRemoved)))
        await m.sign()
        #expect(m.phase == .ready(hint: .normal, message: .tokenRemoved))
        #expect(m.pin == "")
    }

    @Test func pinLockedDuringSigning() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .failure(SigningProviderError.pinLocked)))
        await m.sign()
        #expect(m.phase == .locked)
    }

    @Test func otherCardErrorsFail() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .failure(SigningProviderError.keyNotFound)))
        await m.sign()
        guard case .failed(.cardError, canSaveAs: false) = m.phase else {
            Issue.record("unexpected phase \(m.phase)")
            return
        }
        let other = try await env.readyModel(FakeSigningService(outcome: .failure(CocoaError(.fileReadUnknown))))
        await other.sign()
        guard case .failed(.other, canSaveAs: false) = other.phase else {
            Issue.record("unexpected phase \(other.phase)")
            return
        }
    }

    @Test(arguments: [PAdESErrorCase.signer, .issuer])
    func revokedCertificateFailsWithoutSaveAs(which: PAdESErrorCase) async throws {
        let env = try await Env(); defer { env.cleanup() }
        let error: PAdESError = which == .signer ? .signerCertificateRevoked : .issuerCertificateRevoked
        let m = try await env.readyModel(FakeSigningService(outcome: .failure(error)))
        await m.sign()
        #expect(m.phase == .failed(.certificateRevoked, canSaveAs: false))
        #expect(m.pin == "")
        #expect(!FileManager.default.fileExists(atPath: env.dir.appendingPathComponent("doc-signed.pdf").path))
    }

    @Test func redundantRevocationFailureIsClean() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(
            outcome: .success(signed(.blt, [.revocationSourceFailed(["crl down"])]))))
        await m.sign()
        guard case .finished(let outcome) = m.phase else { Issue.record("unexpected phase \(m.phase)"); return }
        #expect(outcome.notes.isEmpty)
        #expect(outcome.isClean)
    }

    @Test func timestampFailureAsksAndRetriesWithoutPIN() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let recovery = FakeRecovery(retry: .success(signed()), continueWithout: .success(signed(.bb, [.timestampSkipped])))
        let service = FakeSigningService(outcome: .failure(TimestampUnavailable(recovery: recovery, detail: "tsa down")))
        let m = try await env.readyModel(service)
        await m.sign()
        #expect(m.phase == .timestampFailed(detail: "tsa down"))
        #expect(m.pin == "")
        await m.retryTimestamp()
        guard case .finished(let outcome) = m.phase else { Issue.record("unexpected phase \(m.phase)"); return }
        #expect(outcome.notes.isEmpty)
        #expect(service.pinRequestCount == 1)
        #expect(service.callCount == 1)
        #expect(recovery.retryCalls == 1)
        #expect(recovery.continueCalls == 0)
    }

    @Test func retryFailingAgainAsksAgain() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let second = FakeRecovery(retry: .success(signed()), continueWithout: .success(signed(.bb, [.timestampSkipped])))
        let first = FakeRecovery(retry: .failure(TimestampUnavailable(recovery: second, detail: "again")),
                                 continueWithout: .success(signed(.bb, [.timestampSkipped])))
        let m = try await env.readyModel(FakeSigningService(
            outcome: .failure(TimestampUnavailable(recovery: first, detail: "first"))))
        await m.sign()
        await m.retryTimestamp()
        #expect(m.phase == .timestampFailed(detail: "again"))
        await m.continueWithoutTimestamp()
        #expect(second.continueCalls == 1)
        #expect(first.continueCalls == 0)
    }

    @Test func continueWithoutTimestampNotes() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let recovery = FakeRecovery(retry: .success(signed()), continueWithout: .success(signed(.bb, [.timestampSkipped])))
        let m = try await env.readyModel(FakeSigningService(
            outcome: .failure(TimestampUnavailable(recovery: recovery, detail: "x"))))
        await m.sign()
        await m.continueWithoutTimestamp()
        guard case .finished(let outcome) = m.phase else { Issue.record("unexpected phase \(m.phase)"); return }
        #expect(outcome.notes == [.timestampSkipped])
        #expect(outcome.level == .bb)
        #expect(!outcome.isClean)
    }

    @Test func policyContinueSkipsQuestion() async throws {
        let env = try await Env(); defer { env.cleanup() }
        env.settings.timestampFailurePolicy = .continueWithout
        let recovery = FakeRecovery(retry: .success(signed()), continueWithout: .success(signed(.bb, [.timestampSkipped])))
        let m = try await env.readyModel(FakeSigningService(
            outcome: .failure(TimestampUnavailable(recovery: recovery, detail: "x"))))
        await m.sign()
        guard case .finished(let outcome) = m.phase else { Issue.record("unexpected phase \(m.phase)"); return }
        #expect(outcome.notes == [.timestampSkipped])
        #expect(recovery.continueCalls == 1)
        #expect(recovery.retryCalls == 0)
    }

    @Test func recoveryOnlyFromTimestampFailedPhase() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .success(signed())))
        await m.retryTimestamp()
        await m.continueWithoutTimestamp()
        #expect(m.phase == .ready(hint: .normal, message: nil))
    }

    @Test func stagesAreMonotonic() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(
            stages: [.timestamp, .signingWithCard], requestHint: nil, outcome: .success(signed())))
        await m.sign()
        #expect(m.stage == .timestamp)
    }

    @Test func expectedStagesFollowSettings() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try env.model(FakeSigningService(outcome: .success(signed())))
        #expect(m.expectedStages == [.signingWithCard, .timestamp, .revocation])
        env.settings.includeOCSP = false
        #expect(m.expectedStages == [.signingWithCard, .timestamp, .revocation])
        env.settings.includeCRLs = false
        #expect(m.expectedStages == [.signingWithCard, .timestamp])
    }

    @Test func monitorPausedOnlyDuringSigning() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let counts = EventLog()
        let backend = env.backend, monitor = env.monitor
        let service = FakeSigningService(outcome: .failure(SigningProviderError.pinIncorrect(.normal)), onCall: {
            let before = backend.slotsCallCount
            await monitor.pollOnce()
            counts.add(backend.slotsCallCount == before ? "untouched" : "touched")
        })
        let m = try await env.readyModel(service)
        await m.sign()
        #expect(counts.events == ["untouched"])
        let before = backend.slotsCallCount
        await monitor.pollOnce()
        #expect(backend.slotsCallCount == before + 1)
    }

    @Test func monitorResumedAfterTimestampRecovery() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let recovery = FakeRecovery(retry: .failure(CocoaError(.fileReadUnknown)), continueWithout: .success(signed()))
        let m = try await env.readyModel(FakeSigningService(
            outcome: .failure(TimestampUnavailable(recovery: recovery, detail: "x"))))
        await m.sign()
        await m.retryTimestamp()
        #expect(await env.monitor.pauseDepth == 0)
    }

    @Test func writeFailureKeepsResultForSaveAs() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let service = FakeSigningService(outcome: .success(signed()))
        let m = try await env.readyModel(service)
        chmod(env.dir.path, 0o555)
        await m.sign()
        guard case .failed(.saveFailed, canSaveAs: true) = m.phase else {
            Issue.record("unexpected phase \(m.phase)")
            return
        }
        chmod(env.dir.path, 0o755)
        let other = try AppTestEnv.tmpDir(); defer { try? FileManager.default.removeItem(at: other) }
        let target = other.appendingPathComponent("x.pdf")
        await m.saveAs(target)
        #expect(try Data(contentsOf: target) == signedBytes)
        #expect(m.phase == .finished(SigningOutcome(savedURL: target, level: .blt, notes: [])))
        #expect(service.callCount == 1)
    }

    @Test func saveAsOnlyAfterSaveFailure() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .failure(SigningProviderError.keyNotFound)))
        await m.sign()
        let before = m.phase
        await m.saveAs(env.dir.appendingPathComponent("y.pdf"))
        #expect(m.phase == before)
        #expect(!FileManager.default.fileExists(atPath: env.dir.appendingPathComponent("y.pdf").path))
    }

    @Test func chosenDestinationReplacesExisting() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let target = env.dir.appendingPathComponent("chosen.pdf")
        try Data("old".utf8).write(to: target)
        let m = try await env.readyModel(FakeSigningService(outcome: .success(signed())), destination: .chosen(target))
        await m.sign()
        #expect(try Data(contentsOf: target) == signedBytes)
    }

    @Test func chosenDestinationEqualToSourceIsRefused() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .success(signed())), destination: .chosen(env.source))
        await m.sign()
        #expect(m.phase == .failed(.wouldOverwriteOriginal, canSaveAs: true))
        #expect(try Data(contentsOf: env.source) == env.original)
    }

    @Test func cyrillicNameNextToOriginal() async throws {
        let env = try await Env(sourceName: "Договор.pdf"); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .success(signed())))
        await m.sign()
        let target = env.dir.appendingPathComponent("Договор-signed.pdf")
        #expect(try Data(contentsOf: target) == signedBytes)
    }

    @Test func existingSignedFileGetsNextNumber() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let previous = env.dir.appendingPathComponent("doc-signed.pdf")
        try Data("previous".utf8).write(to: previous)
        let m = try await env.readyModel(FakeSigningService(outcome: .success(signed())))
        await m.sign()
        #expect(try Data(contentsOf: previous) == Data("previous".utf8))
        #expect(try Data(contentsOf: env.dir.appendingPathComponent("doc-signed-2.pdf")) == signedBytes)
    }

    @Test func ltvDisabledNote() async throws {
        let env = try await Env(); defer { env.cleanup() }
        env.settings.includeOCSP = false
        env.settings.includeCRLs = false
        let m = try await env.readyModel(FakeSigningService(outcome: .success(signed(.bt))))
        await m.sign()
        guard case .finished(let outcome) = m.phase else { Issue.record("unexpected phase \(m.phase)"); return }
        #expect(outcome.notes == [.ltvDisabled])
    }

    @Test func ltvIncompleteNote() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let m = try await env.readyModel(FakeSigningService(outcome: .success(signed(.bt, [.ltvIncomplete(["ocsp down"])]))))
        await m.sign()
        guard case .finished(let outcome) = m.phase else { Issue.record("unexpected phase \(m.phase)"); return }
        #expect(outcome.notes == [.ltvIncomplete(["ocsp down"])])
    }

    @Test func secondSignWhileSigningIsIgnored() async throws {
        let env = try await Env(); defer { env.cleanup() }
        let gate = AsyncGate()
        let service = FakeSigningService(outcome: .success(signed()), onCall: { await gate.wait() })
        let m = try await env.readyModel(service)
        let first = Task { await m.sign() }
        await waitUntil("the first signing has started") { m.phase == .signing }
        m.pin = "9999"
        #expect(!m.canSign)
        await m.sign()
        #expect(service.callCount <= 1)
        await gate.open()
        await first.value
        #expect(service.callCount == 1)
    }
}

enum PAdESErrorCase: Sendable { case signer, issuer }

@MainActor private final class ModelBox { var model: SigningSheetModel? }

private final class PinProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var replies: [String] { lock.withLock { items } }
}

/// Asks the PIN source once per hint, in order.
private struct AskingService: SigningService {
    let probe: PinProbe
    let hints: [PinAttemptsHint]
    let result: SigningResult
    func sign(pdf: Data, field: SignatureFieldSpec, identity: SigningIdentity, options: SigningOptions,
              pin: @escaping PinSource, progress: @escaping SigningProgress) async throws -> SigningResult {
        for hint in hints {
            do {
                _ = try await pin(PinRequest(tokenLabel: "T", hint: hint))
                probe.add("ok")
            } catch is CancellationError {
                probe.add("cancelled")
            }
        }
        return result
    }
}

/// Asks the PIN source twice: the second answer must be a cancellation, whatever the first one was.
private struct TwiceAskingService: SigningService {
    let probe: PinProbe
    let result: SigningResult
    func sign(pdf: Data, field: SignatureFieldSpec, identity: SigningIdentity, options: SigningOptions,
              pin: @escaping PinSource, progress: @escaping SigningProgress) async throws -> SigningResult {
        for _ in 0..<2 {
            do {
                _ = try await pin(PinRequest(tokenLabel: "T", hint: .normal))
                probe.add("ok")
            } catch is CancellationError {
                probe.add("cancelled")
            }
        }
        return result
    }
}
