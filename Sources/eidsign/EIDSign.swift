import ArgumentParser
import Foundation
import EIDSignCore

@main
struct EIDSign: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "eidsign",
        subcommands: [TokensCommand.self, TestSignCommand.self, SignCommand.self]
    )
}

/// A failure with a ready-made, one-line English message.
struct CLIFailure: Error {
    let message: String
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
}

func printNote(_ message: String) {
    FileHandle.standardError.write(Data(("note: " + message + "\n").utf8))
}

func printWarning(_ message: String) {
    FileHandle.standardError.write(Data(("warning: " + message + "\n").utf8))
}

func describe(_ error: SigningProviderError) -> String {
    switch error {
    case .driverLoadFailed(let path):
        return "cannot load the PKCS#11 driver at \(path)"
    case .pinIncorrect(.finalTry):
        return "incorrect PIN; the next wrong PIN will block the card"
    case .pinIncorrect(.countLow):
        return "incorrect PIN; only a few attempts remain before the card is blocked"
    case .pinIncorrect(.normal):
        return "incorrect PIN"
    case .pinInvalid(let hint):
        return "the card rejected the PIN: it contains characters the card does not accept" + attemptsNote(hint)
    case .pinLengthOutOfRange(let hint):
        return "the card rejected the PIN: it is too short or too long" + attemptsNote(hint)
    case .pinLocked:
        return "the PIN is blocked; unblock the card (PUK) before signing"
    case .tokenRemoved:
        return "the card was removed or the reader was disconnected"
    case .keyNotFound:
        return "the card has no private key matching the selected certificate"
    case .userCancelled:
        return "cancelled"
    case .unsupportedKey:
        return "unsupported key type or signature algorithm"
    case .pkcs11(let function, let rv):
        return "PKCS#11 call \(function) failed (rv=0x\(String(rv, radix: 16, uppercase: true)))"
    case .keychain(let status):
        return "keychain error \(status)"
    }
}

/// The remaining-attempts state after a rejected PIN ("" when attempts are normal).
private func attemptsNote(_ hint: PinAttemptsHint) -> String {
    switch hint {
    case .normal: ""
    case .countLow: "; only a few attempts remain before the card is blocked"
    case .finalTry: "; the next wrong PIN will block the card"
    }
}

func describe(_ error: PDFError) -> String {
    switch error {
    case .notAPDF: return "the input is not a PDF file"
    case .malformed(let detail): return "the PDF is damaged or unsupported (\(detail))"
    case .encrypted: return "encrypted PDFs are not supported"
    case .unsupportedFilter(let name): return "the PDF uses an unsupported stream filter (\(name))"
    case .objectNotFound: return "the PDF is damaged (a referenced object is missing)"
    case .certifiedNoChangesAllowed: return "the document is certified and does not allow further signatures"
    case .pageOutOfRange(let index): return "the document has no page \(index + 1)"
    case .contentsOverflow: return "the signature does not fit in the reserved space"
    }
}

func describe(_ error: TSAError) -> String {
    switch error {
    case .network(let detail): return "cannot reach the timestamp server (\(detail))"
    case .http(let status): return "the timestamp server answered HTTP \(status)"
    case .rejected(let status): return "the timestamp server rejected the request (status \(status))"
    case .malformed: return "the timestamp server sent a malformed response"
    case .nonceMismatch: return "the timestamp response does not match the request (nonce)"
    case .imprintMismatch: return "the timestamp response does not match the request (imprint)"
    case .tokenTooLarge: return "the timestamp does not fit in the space reserved for the signature"
    }
}

/// Runs a command body, turning known failures into a message on stderr and a non-zero exit.
func reportingFailures(_ body: () async throws -> Void) async throws {
    do {
        try await body()
    } catch let error as SigningProviderError {
        printError(describe(error))
        throw ExitCode.failure
    } catch let error as PDFError {
        printError(describe(error))
        throw ExitCode.failure
    } catch PAdESError.signerCertificateRevoked {
        printError("the signing certificate is revoked; nothing was signed")
        throw ExitCode.failure
    } catch PAdESError.issuerCertificateRevoked {
        printError("an issuing CA certificate of the signing certificate is revoked; nothing was signed")
        throw ExitCode.failure
    } catch PAdESError.timestampFailed(let recovery) {
        printError(describe(recovery.underlying))
        throw ExitCode.failure
    } catch let error as CLIFailure {
        printError(error.message)
        throw ExitCode.failure
    }
}

func resolveLibraryPath(_ explicit: String?) throws -> String {
    if let explicit { return explicit }
    if let found = DriverLocator.firstAvailable() { return found }
    throw CLIFailure(message: "no PKCS#11 driver found; pass --lib PATH (looked in: "
        + DriverLocator.knownPaths.joined(separator: ", ") + ")")
}

func parseHex(_ text: String) throws -> Data {
    let digits = Array(text.utf8)
    guard !digits.isEmpty, digits.count % 2 == 0 else {
        throw CLIFailure(message: "--cert-id must be an even number of hex digits, e.g. 02")
    }
    var bytes: [UInt8] = []
    for index in stride(from: 0, to: digits.count, by: 2) {
        guard let byte = UInt8(String(decoding: digits[index..<index + 2], as: UTF8.self), radix: 16) else {
            throw CLIFailure(message: "--cert-id must be hex digits, e.g. 02")
        }
        bytes.append(byte)
    }
    return Data(bytes)
}

func selectIdentity(from identities: [SigningIdentity], certID: String?) throws -> SigningIdentity {
    if let certID {
        let wanted = try parseHex(certID)
        guard let match = SigningIdentity.preferred(identities.filter { $0.keyID == wanted }) else {
            throw CLIFailure(message: "no identity with --cert-id \(certID) on the card")
        }
        return match
    }
    guard let preferred = SigningIdentity.preferred(identities) else {
        throw CLIFailure(message: "no signing identity found on the card")
    }
    return preferred
}

/// Refuses a certificate outside its validity period at `now`. Called before any PIN prompt: every validator rejects
/// such a signature, so the PIN attempt would be spent for nothing.
func requireValidCertificate(_ identity: SigningIdentity, now: Date = Date()) throws {
    guard let summary = CertificateSummary(der: identity.certificateDER) else {
        throw CLIFailure(message: "the selected certificate cannot be read; nothing was sent to the card")
    }
    let period = "valid from \(utcTimestamp(summary.notBefore)) to \(utcTimestamp(summary.notAfter))"
    if now < summary.notBefore {
        throw CLIFailure(message: "the certificate is not valid yet (\(period)); nothing was sent to the card")
    }
    if now > summary.notAfter {
        throw CLIFailure(message: "the certificate has expired (\(period)); nothing was sent to the card")
    }
}

private func utcTimestamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
    return formatter.string(from: date)
}

/// Reads the PIN: `(prompt, fromStdin)`; `PINInput.read` outside of tests.
typealias PINReader = @Sendable (_ prompt: String, _ fromStdin: Bool) throws -> [UInt8]

/// The PIN prompt shared by the signing commands: attempt hints on stderr, the PIN read without echo (or from stdin).
/// A PIN from stdin (`--pin-stdin`, meant for test tokens) is only ever sent while the token reports a normal attempt
/// count: nobody sees the warning before a piped PIN goes out, and one wrong PIN at the final attempt blocks the card.
func makePinSource(fromStdin: Bool, read: @escaping PINReader = PINInput.read) -> PinSource {
    { request in
        FileHandle.standardError.write(Data("Token: \(request.tokenLabel)\n".utf8))
        switch request.hint {
        case .finalTry: printWarning("final PIN attempt: one more wrong PIN will block the card")
        case .countLow: printWarning("only a few PIN attempts remain before the card is blocked")
        case .normal: break
        }
        if fromStdin, request.hint != .normal {
            printError("--pin-stdin is for test tokens only and never sends a PIN when few attempts remain; "
                + "no PIN was sent to the card (enter it at the prompt instead, without --pin-stdin)")
            throw CancellationError()
        }
        do {
            return try read("PIN: ", fromStdin)
        } catch let failure as CLIFailure {
            printError(failure.message)
            throw CancellationError()
        }
    }
}
