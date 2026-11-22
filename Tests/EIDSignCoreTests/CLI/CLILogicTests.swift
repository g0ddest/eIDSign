import ArgumentParser
import Foundation
import Testing
@testable import EIDSignCore
@testable import eidsign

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

    // MARK: Failure reporting

    @Test func revokedCertificatesEndInAFailureExit() async {
        for error in [PAdESError.issuerCertificateRevoked, .signerCertificateRevoked] {
            do {
                try await reportingFailures { throw error }
                Issue.record("expected a failure exit for \(error)")
            } catch let exit as ExitCode {
                #expect(exit == .failure)
            } catch {
                Issue.record("unexpected error \(error)")
            }
        }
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

    // MARK: Output file permissions

    private static func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    /// The signed copy is never more readable than the original: it gets the input's permission bits, also when an
    /// existing (more open) output file is replaced.
    @Test func signedOutputGetsTheInputPermissions() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-perm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fresh = dir.appendingPathComponent("fresh.pdf")
        try SignCommand.writeAtomically(Data("signed".utf8), to: fresh, permissions: 0o600)
        #expect(try Self.mode(fresh) == 0o600)
        #expect(try Data(contentsOf: fresh) == Data("signed".utf8))

        let existing = dir.appendingPathComponent("existing.pdf")
        try Data("old".utf8).write(to: existing)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: existing.path)
        try SignCommand.writeAtomically(Data("new".utf8), to: existing, permissions: 0o600)
        #expect(try Self.mode(existing) == 0o600)
        #expect(try Data(contentsOf: existing) == Data("new".utf8))

        try SignCommand.writeAtomically(Data("x".utf8), to: dir.appendingPathComponent("group.pdf"), permissions: 0o640)
        #expect(try Self.mode(dir.appendingPathComponent("group.pdf")) == 0o640)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["existing.pdf", "fresh.pdf", "group.pdf"])
    }

    @Test(arguments: [(mode_t(0o777), mode_t(0o022), mode_t(0o644)), (0o640, 0o022, 0o640),
                      (0o600, 0o077, 0o600), (0o666, 0o002, 0o664), (0o755, 0o000, 0o644)])
    func outputModeKeepsReadWriteBitsTheUmaskAllows(inputMode: mode_t, umask: mode_t, expected: mode_t) {
        #expect(SignCommand.outputMode(inputMode: inputMode, umask: umask) == expected)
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
