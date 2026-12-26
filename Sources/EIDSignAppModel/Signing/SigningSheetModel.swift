import Foundation
import EIDSignCore
import Observation

/// The state machine behind the signing sheet.
///
/// Card safety, in force everywhere in this file:
/// - the PIN lives in `pin` (the SecureField binding) only until "Sign"; then it becomes bytes in a `PinBox`
///   and the field is cleared;
/// - the bytes reach the core at most once and are wiped on every exit path;
/// - nothing is ever retried automatically: a wrong PIN returns to the sheet with an empty field;
/// - a FINAL_TRY the sheet never showed is never submitted.
///
/// Keychain mode (the signer is a macOS Keychain certificate, `requiresPIN == false`): no PIN exists at all — there is
/// no `PinBox`, the PIN source always cancels, and the card is not polled. macOS asks for access itself; cancelling
/// that dialog returns the sheet to "ready". The card path above is unchanged.
@MainActor @Observable
public final class SigningSheetModel {
    /// Bound to the SecureField.
    public var pin = ""
    public private(set) var phase: SheetPhase = .preparing
    /// Monotonic: an earlier stage that arrives later is ignored.
    public private(set) var stage: SigningStage?

    @ObservationIgnored private let session: DocumentSession
    @ObservationIgnored private let monitor: CardMonitor
    @ObservationIgnored private let service: any SigningService
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let destination: SaveDestination
    @ObservationIgnored private let writer: SignedFileWriter
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let gate: SigningGate
    /// The signer this sheet was opened for; the live `session.signingIdentity` may change while it is open, so the
    /// summary and the result read this one.
    @ObservationIgnored public let signer: SigningIdentity?

    @ObservationIgnored private var shownHint: PinAttemptsHint = .normal
    @ObservationIgnored private var recovery: (any TimestampRecovering)?
    @ObservationIgnored private var pendingResult: SigningResult?
    /// The box of the latest signing run, kept so tests can check it was wiped.
    @ObservationIgnored private(set) var lastPinBox: PinBox?

    public init(session: DocumentSession, monitor: CardMonitor, service: any SigningService, settings: AppSettings,
                destination: SaveDestination = .nextToOriginal, writer: SignedFileWriter = SignedFileWriter(),
                now: @escaping () -> Date = { Date() }, gate: SigningGate = .shared) {
        self.session = session
        self.monitor = monitor
        self.service = service
        self.settings = settings
        self.destination = destination
        self.writer = writer
        self.now = now
        self.gate = gate
        self.signer = session.signingIdentity
    }

    public var expectedStages: [SigningStage] {
        let options = settings.signingOptions()
        var stages: [SigningStage] = [.signingWithCard]
        if options.tsaURL != nil { stages.append(.timestamp) }
        if options.includeOCSP || options.includeCRLs { stages.append(.revocation) }
        return stages
    }

    /// False when the signer is a keychain certificate: the sheet shows no PIN field.
    public var requiresPIN: Bool { signer?.isKeychain != true }

    public var canSign: Bool {
        guard case .ready = phase else { return false }
        return (!requiresPIN || !pin.isEmpty) && session.blockers.isEmpty
    }

    public func prepare() async {
        guard phase == .preparing else { return }
        guard requiresPIN else { phase = .ready(hint: .normal, message: nil); return }
        if case .card(let info) = await monitor.refreshNow() {
            phase = info.pinLocked ? .locked : .ready(hint: info.pinHint, message: nil)
        } else {
            phase = .ready(hint: .normal, message: nil)
        }
    }

    // MARK: Signing

    public func sign() async {
        guard canSign, case .ready(let hint, _) = phase else { return }
        // The signer must still be the one the sheet (and its service) was opened for.
        guard session.signingIdentity?.id == signer?.id else {
            pin = ""
            phase = .failed(.signerChanged, canSaveAs: false)
            return
        }
        if !requiresPIN { return await signWithKeychain() }
        let box = PinBox(Array(pin.utf8))
        pin = ""
        phase = .signing          // synchronous: a second call cannot pass the guard above
        shownHint = hint
        stage = nil
        recovery = nil
        pendingResult = nil
        lastPinBox = box

        let date = now()
        guard let field = session.makeFieldSpec(date: date), let identity = signer else {
            box.wipe()
            phase = .failed(.other("field specification unavailable"), canSaveAs: false)
            return
        }

        let refusal = Flag()
        let answered = Flag()
        let shown = hint
        // Answers once in total: after the first call, whatever it did, every later call is a cancellation.
        let pinSource: PinSource = { request in
            guard answered.testAndSet() else { throw CancellationError() }
            if request.hint == .finalTry && shown != .finalTry {
                refusal.set()
                box.wipe()
                throw CancellationError()
            }
            guard let bytes = box.take() else { throw CancellationError() }
            return bytes
        }

        let service = service, pdf = session.data, options = settings.signingOptions()
        let outcome = await runService(shielding: box, gated: true) { progress in
            try await service.sign(pdf: pdf, field: field, identity: identity, options: options,
                                   pin: pinSource, progress: progress)
        }
        await complete(outcome, finalTryRefused: refusal.isSet)
    }

    /// Keychain mode: nothing secret passes through the sheet; the provider talks to macOS itself.
    private func signWithKeychain() async {
        pin = ""
        phase = .signing
        shownHint = .normal
        stage = nil
        recovery = nil
        pendingResult = nil
        lastPinBox = nil

        guard let field = session.makeFieldSpec(date: now()), let identity = signer else {
            phase = .failed(.other("field specification unavailable"), canSaveAs: false)
            return
        }
        let noPIN: PinSource = { _ in throw CancellationError() }
        let service = service, pdf = session.data, options = settings.signingOptions()
        let outcome = await runService(shielding: nil, gated: true) { progress in
            try await service.sign(pdf: pdf, field: field, identity: identity, options: options,
                                   pin: noPIN, progress: progress)
        }
        await complete(outcome, finalTryRefused: false)
    }

    public func retryTimestamp() async {
        guard case .timestampFailed = phase, let recovery else { return }
        phase = .signing
        let outcome = await runService(shielding: nil, gated: false) { _ in try await recovery.retry() }
        await complete(outcome, finalTryRefused: false)
    }

    public func continueWithoutTimestamp() async {
        guard case .timestampFailed = phase, let recovery else { return }
        await continueWithout(recovery)
    }

    public func saveAs(_ url: URL) async {
        guard case .failed(_, canSaveAs: true) = phase, let result = pendingResult else { return }
        phase = .signing
        write(result, to: url, replacingExisting: true)
    }

    // MARK: Private

    /// Holds the signing gate (when `gated`) and pauses the card monitor around `body`, forwards stages in order, and wipes `box` whatever happens.
    private func runService(shielding box: PinBox?, gated: Bool, _ body: @escaping @Sendable (@escaping SigningProgress) async throws -> SigningResult)
        async -> Result<SigningResult, any Error> {
        let (stages, continuation) = AsyncStream.makeStream(of: SigningStage.self)
        let consumer = Task { @MainActor [weak self] in
            for await next in stages { self?.advance(to: next) }
        }
        // Only one signing at a time in the app: the card is read and logged into by one sheet only.
        if gated { await gate.acquire() }
        await monitor.pause()
        let outcome: Result<SigningResult, any Error>
        do {
            outcome = .success(try await body { continuation.yield($0) })
        } catch {
            outcome = .failure(error)
        }
        box?.wipe()
        continuation.finish()
        await consumer.value
        await monitor.resume()
        if gated { await gate.release() }
        return outcome
    }

    private func advance(to next: SigningStage) {
        guard let current = stage else { stage = next; return }
        if Self.order(next) > Self.order(current) { stage = next }
    }

    private static func order(_ stage: SigningStage) -> Int {
        switch stage {
        case .signingWithCard: 0
        case .timestamp: 1
        case .revocation: 2
        }
    }

    private func continueWithout(_ recovery: any TimestampRecovering) async {
        phase = .signing
        let outcome = await runService(shielding: nil, gated: false) { _ in try await recovery.continueWithoutTimestamp() }
        await complete(outcome, finalTryRefused: false)
    }

    private func complete(_ outcome: Result<SigningResult, any Error>, finalTryRefused: Bool) async {
        switch outcome {
        case .success(let result):
            finish(with: result)
        case .failure(let error):
            if let unavailable = Self.timestampUnavailable(from: error) {
                recovery = unavailable.recovery
                if settings.timestampFailurePolicy == .continueWithout {
                    await continueWithout(unavailable.recovery)
                } else {
                    phase = .timestampFailed(detail: unavailable.detail)
                }
            } else {
                phase = Self.phase(for: error, shownHint: shownHint, finalTryRefused: finalTryRefused,
                                   keychain: signer?.isKeychain == true)
            }
        }
    }

    private static func timestampUnavailable(from error: any Error) -> TimestampUnavailable? {
        if let unavailable = error as? TimestampUnavailable { return unavailable }
        if case PAdESError.timestampFailed(let recovery) = error {
            return TimestampUnavailable(recovery: recovery, detail: String(describing: recovery.underlying))
        }
        return nil
    }

    private static func phase(for error: any Error, shownHint: PinAttemptsHint, finalTryRefused: Bool, keychain: Bool) -> SheetPhase {
        if error is CancellationError || (error as? SigningProviderError) == .userCancelled {
            return finalTryRefused
                ? .ready(hint: .finalTry, message: .finalTryAppeared)
                : .ready(hint: shownHint, message: nil)
        }
        if let error = error as? SigningProviderError {
            switch error {
            case .pinIncorrect(let hint): return .ready(hint: hint, message: .pinIncorrect(hint))
            case .pinInvalid(let hint), .pinLengthOutOfRange(let hint):
                return .ready(hint: hint, message: .pinRejected(hint))
            case .pinLocked: return .locked
            case .tokenRemoved: return .ready(hint: shownHint, message: .tokenRemoved)
            case .keyNotFound where keychain: return .failed(.certificateNotFound, canSaveAs: false)
            case .keychain(let status): return .failed(.keychainError("\(status)"), canSaveAs: false)
            // No card is involved: never the card's "remove and reinsert" text.
            case _ where keychain: return .failed(.keychainFailed(String(describing: error)), canSaveAs: false)
            default: return .failed(.cardError(String(describing: error)), canSaveAs: false)
            }
        }
        if let error = error as? PAdESError {
            switch error {
            case .signerCertificateRevoked, .issuerCertificateRevoked:
                return .failed(.certificateRevoked, canSaveAs: false)
            case .timestampFailed:
                return .failed(.other(String(describing: error)), canSaveAs: false)
            }
        }
        return .failed(.other(String(describing: error)), canSaveAs: false)
    }

    private func finish(with result: SigningResult) {
        pendingResult = result
        switch destination {
        case .chosen(let url):
            write(result, to: url, replacingExisting: true)
        case .nextToOriginal:
            writeNextToOriginal(result)
        }
    }

    private func writeNextToOriginal(_ result: SigningResult) {
        var lastTarget = session.sourceURL
        for _ in 0..<3 {
            let target = OutputNaming.signedURL(for: session.sourceURL, suffix: settings.fileSuffix)
            lastTarget = target
            do {
                try writer.write(result.pdf, to: target, source: session.sourceURL, replacingExisting: false)
                return succeed(result, at: target)
            } catch SignedFileWriterError.destinationExists {
                continue                // somebody took the name meanwhile: the next name is computed again
            } catch {
                return fail(error)
            }
        }
        fail(SignedFileWriterError.io("\(lastTarget.lastPathComponent) already exists"))
    }

    private func write(_ result: SigningResult, to url: URL, replacingExisting: Bool) {
        do {
            try writer.write(result.pdf, to: url, source: session.sourceURL, replacingExisting: replacingExisting)
            succeed(result, at: url)
        } catch {
            fail(error)
        }
    }

    private func succeed(_ result: SigningResult, at url: URL) {
        pendingResult = nil
        phase = .finished(SigningOutcome(savedURL: url, level: result.level, notes: notes(for: result)))
    }

    private func fail(_ error: any Error) {
        switch error as? SignedFileWriterError {
        case .wouldOverwriteOriginal?:
            phase = .failed(.wouldOverwriteOriginal, canSaveAs: true)
        case .io(let text)?:
            phase = .failed(.saveFailed(text), canSaveAs: true)
        default:
            phase = .failed(.saveFailed(String(describing: error)), canSaveAs: true)
        }
    }

    private func notes(for result: SigningResult) -> [OutcomeNote] {
        var notes: [OutcomeNote] = []
        for warning in result.warnings {
            switch warning {
            case .timestampSkipped: notes.append(.timestampSkipped)
            case .ltvIncomplete(let details): notes.append(.ltvIncomplete(details))
            case .revocationSourceFailed: break     // another source covers it: the banner stays green
            }
        }
        if notes.isEmpty, result.level == .bt, !settings.includeOCSP, !settings.includeCRLs {
            notes.append(.ltvDisabled)
        }
        return notes
    }
}

/// One-way switch readable from the PIN source, which runs off the main actor.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    /// True for the first caller only.
    func testAndSet() -> Bool { lock.withLock { let first = !value; value = true; return first } }
    var isSet: Bool { lock.withLock { value } }
}
