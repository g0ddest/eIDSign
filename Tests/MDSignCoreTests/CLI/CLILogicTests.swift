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
