import ArgumentParser
import Foundation
import MDSignCore

@main
struct MDSign: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mdsign",
        subcommands: [TokensCommand.self, TestSignCommand.self]
    )
}

/// A failure with a ready-made, one-line English message.
struct CLIFailure: Error {
    let message: String
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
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
    }
}

/// Runs a command body, turning known failures into a message on stderr and a non-zero exit.
func reportingFailures(_ body: () async throws -> Void) async throws {
    do {
        try await body()
    } catch let error as SigningProviderError {
        printError(describe(error))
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
