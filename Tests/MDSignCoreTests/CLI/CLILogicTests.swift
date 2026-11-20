import Foundation
import Testing
@testable import MDSignCore
@testable import mdsign

/// Records how often the PIN reader was asked; returns a fixed PIN.
private final class ReaderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [Bool] = []
    var count: Int { lock.withLock { calls.count } }
    var reader: PINReader {
        { [self] _, fromStdin in
            lock.withLock { calls.append(fromStdin) }
            return Array("1234".utf8)
        }
    }
}

/// CLI logic tested in-process (no driver, no card, no subprocess).
@Suite struct CLILogicTests {
    // MARK: --pin-stdin and the PIN attempt hints

    @Test(arguments: [PinAttemptsHint.countLow, .finalTry])
    func pinFromStdinIsNeverSentWhenAttemptsAreLow(hint: PinAttemptsHint) async {
        let log = ReaderLog()
        let source = makePinSource(fromStdin: true, read: log.reader)
        await #expect(throws: CancellationError.self) {
            _ = try await source(PinRequest(tokenLabel: "T", hint: hint))
        }
        #expect(log.count == 0, "the PIN must not even be read from stdin")
    }

    @Test func pinFromStdinIsReadWhenAttemptsAreNormal() async throws {
        let log = ReaderLog()
        let pin = try await makePinSource(fromStdin: true, read: log.reader)(PinRequest(tokenLabel: "T", hint: .normal))
        #expect(pin == Array("1234".utf8))
        #expect(log.count == 1)
    }

    // MARK: Certificate validity (checked before any PIN prompt)

    private static func date(_ iso: String) throws -> Date { try #require(ISO8601DateFormatter().date(from: iso)) }

    /// signer-rsa is valid from 2026-11-20 11:53:11 UTC to 2046-11-15 11:53:11 UTC.
    @Test func certificateOutsideItsValidityIsRefused() throws {
        let identity = try TestEnv.identity("signer-rsa")
        try requireValidCertificate(identity, now: Self.date("2030-01-01T00:00:00Z"))
        for (now, word) in [("2026-11-20T11:53:10Z", "not valid yet"), ("2046-11-15T11:53:12Z", "expired")] {
            do {
                try requireValidCertificate(identity, now: Self.date(now))
                Issue.record("expected a refusal at \(now)")
            } catch let failure as CLIFailure {
                #expect(failure.message.contains(word), Comment(rawValue: failure.message))
                #expect(failure.message.contains("valid from 2026-11-20 11:53:11 UTC to 2046-11-15 11:53:11 UTC"),
                        Comment(rawValue: failure.message))
            }
        }
    }

    // MARK: Messages for PIN errors

    @Test func pinFormatErrorsHaveClearMessages() {
        let invalid = describe(.pinInvalid(.normal))
        #expect(invalid.contains("characters"), Comment(rawValue: invalid))
        let length = describe(.pinLengthOutOfRange(.normal))
        #expect(length.contains("too short or too long"), Comment(rawValue: length))
        // The remaining-attempts state is part of every PIN rejection message.
        #expect(describe(.pinInvalid(.finalTry)).contains("the next wrong PIN will block the card"))
        #expect(describe(.pinLengthOutOfRange(.countLow)).contains("only a few attempts remain"))
        #expect(!describe(.pinInvalid(.normal)).contains("attempt"))
        #expect(describe(.pinLocked).contains("blocked"))
    }

    /// Interactive entry stays possible at low attempts: the warning is printed before the prompt.
    @Test(arguments: [PinAttemptsHint.countLow, .finalTry])
    func interactivePromptStillAsksWhenAttemptsAreLow(hint: PinAttemptsHint) async throws {
        let log = ReaderLog()
        let pin = try await makePinSource(fromStdin: false, read: log.reader)(PinRequest(tokenLabel: "T", hint: hint))
        #expect(pin == Array("1234".utf8))
        #expect(log.count == 1)
    }
}
