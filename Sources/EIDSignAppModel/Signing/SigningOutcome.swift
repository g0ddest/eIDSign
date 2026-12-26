import Foundation
import EIDSignCore

public enum SaveDestination: Sendable, Equatable {
    case nextToOriginal
    /// From the save panel, which has already confirmed replacing an existing file.
    case chosen(URL)
}

public enum OutcomeNote: Sendable, Equatable {
    case timestampSkipped
    case ltvIncomplete([String])
    case ltvDisabled
}

public struct SigningOutcome: Sendable, Equatable {
    public let savedURL: URL
    public let level: PAdESLevel
    public let notes: [OutcomeNote]

    public init(savedURL: URL, level: PAdESLevel, notes: [OutcomeNote]) {
        self.savedURL = savedURL
        self.level = level
        self.notes = notes
    }

    public var isClean: Bool { notes.isEmpty }
}

public enum SheetMessage: Sendable, Equatable {
    case pinIncorrect(PinAttemptsHint)
    /// The token rejected the PIN without counting it (characters or length it does not accept).
    case pinRejected(PinAttemptsHint)
    case finalTryAppeared
    case tokenRemoved
    case certificateRevoked
    case cardError(String)
    case saveFailed(String)
    case wouldOverwriteOriginal
    /// The keychain no longer holds the chosen certificate (or its key).
    case certificateNotFound
    /// The signer changed (a card appeared or went away) after the sheet was opened; nothing was signed.
    case signerChanged
    /// Any other keychain failure; the text is the OSStatus.
    case keychainError(String)
    /// A keychain signer failed in a way that is not a keychain status (an unsupported key, say); the text is the
    /// core's English diagnostics. The card's `cardError` texts would be wrong here.
    case keychainFailed(String)
    case other(String)
}

public enum SheetPhase: Sendable, Equatable {
    case preparing
    case ready(hint: PinAttemptsHint, message: SheetMessage?)
    case locked
    case signing
    case timestampFailed(detail: String)
    case failed(SheetMessage, canSaveAs: Bool)
    case finished(SigningOutcome)
}
