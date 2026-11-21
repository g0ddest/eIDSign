import Foundation
import MDSignAppModel

/// User-facing texts shared by several views. Keys are the English texts; translations live in Localizable.xcstrings.
enum Messages {
    /// The one-line card status of the start window: driver problems first, then the card itself (guidance C0-C2, D1-D3).
    static func cardStatus(_ state: CardState, driver: DriverChoice, checked: Bool) -> String {
        switch state {
        case .noDriver:
            if case .userPathMissing = driver { return String(localized: "The chosen driver file is missing.") }
            return String(localized: "Card driver not found.")
        case .driverFailed:
            return String(localized: "Couldn't load the card driver.")
        case .noCard:
            return checked ? String(localized: "Insert the card into the reader.") : String(localized: "Checking the card…")
        case .noCertificate:
            return String(localized: "The card has no signing certificate.")
        case .card:
            return String(localized: "Card ready")
        case .readError:
            return String(localized: "Couldn't read the card")
        }
    }

    static func isDriverProblem(_ state: CardState) -> Bool {
        switch state {
        case .noDriver, .driverFailed: true
        default: false
        }
    }

    // Quitting during signing (guidance O4).
    static var signingInProgressTitle: String { String(localized: "Signing is in progress.") }
    static var signingInProgressBody: String {
        String(localized: "You can quit MDSign when it finishes (usually a few seconds).")
    }
    static var unsavedResultTitle: String { String(localized: "The signed file isn't saved yet.") }
    static var unsavedResultBody: String {
        String(localized: "If you quit now, the signature is lost, and signing again will need the PIN.")
    }
    static var ok: String { String(localized: "OK") }
    static var dontQuit: String { String(localized: "Don't Quit") }
    static var quit: String { String(localized: "Quit") }
}
