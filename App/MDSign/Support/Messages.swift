import Foundation
import MDSignAppModel
import MDSignCore

/// User-facing texts shared by several views. Keys are the English texts; translations live in Localizable.xcstrings.
enum Messages {
    /// How a status line is coloured (the dot): ok = green, attention = orange, problem = red, pending = grey.
    enum Tone { case ok, attention, problem, pending }

    /// One line about the driver and the card, shared by the start window, the inspector and the Settings card tab (G4).
    struct CardLine: Equatable {
        let text: String
        let tone: Tone
        /// The state is a driver problem: the line offers «Settings…».
        let offersSettings: Bool
    }

    /// Driver problems first, then the card itself (guidance C0-C7, D1-D3). Until the first poll has finished the
    /// line only says that the card is being checked (C0).
    static func cardLine(_ state: CardState, driver: DriverChoice, checked: Bool, now: Date = Date(),
                         locale: Locale = displayLocale) -> CardLine {
        guard checked else { return CardLine(text: String(localized: "Checking the card…"), tone: .pending, offersSettings: false) }
        switch state {
        case .noDriver:
            if case .userPathMissing = driver {
                return CardLine(text: String(localized: "The chosen driver file is missing"), tone: .problem, offersSettings: true)
            }
            return CardLine(text: String(localized: "Card driver not found"), tone: .problem, offersSettings: true)
        case .driverFailed:
            return CardLine(text: String(localized: "Couldn't load the card driver"), tone: .problem, offersSettings: true)
        case .noCard:
            return CardLine(text: String(localized: "Insert the card"), tone: .attention, offersSettings: false)
        case .noCertificate:
            return CardLine(text: String(localized: "The card has no signing certificate"), tone: .attention, offersSettings: false)
        case .readError:
            return CardLine(text: String(localized: "Couldn't read the card — remove and reinsert it"),
                            tone: .attention, offersSettings: false)
        case .card(let info):
            let identity = SigningIdentity.preferred(info.identities)
            let name = identity?.subjectCommonName ?? info.tokenLabel
            if let identity, identity.notAfter < now {
                let date = shortDate(identity.notAfter, locale: locale)
                return CardLine(text: String(localized: "Card: \(name) · certificate expired on \(date)"),
                                tone: .problem, offersSettings: false)
            }
            if info.pinLocked {
                return CardLine(text: String(localized: "Card: \(name) · PIN blocked"), tone: .problem, offersSettings: false)
            }
            guard let identity else { return CardLine(text: String(localized: "Card: \(name)"), tone: .ok, offersSettings: false) }
            let date = shortDate(identity.notAfter, locale: locale)
            return CardLine(text: String(localized: "Card: \(name) · signature valid until \(date)"), tone: .ok, offersSettings: false)
        }
    }

    static func isDriverProblem(_ state: CardState) -> Bool {
        switch state {
        case .noDriver, .driverFailed: true
        default: false
        }
    }

    /// The language the interface is shown in (not the region format of the system).
    static var displayLocale: Locale {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
    }

    static func shortDate(_ date: Date, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: .omitted).locale(locale))
    }

    // Start window.
    static var dropZoneTitle: String { String(localized: "Drop a PDF here") }
    static func notAPDF(_ name: String) -> String {
        String(localized: "“\(name)” isn't a PDF. Drag a PDF file here or click Choose File….")
    }

    static func openFailed(_ name: String) -> String { String(localized: "Couldn't open “\(name)”.") }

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

    // Document window.
    static var moveStamp: String { String(localized: "Move Stamp") }
    static func pageIndicator(_ page: Int, of total: Int) -> String { String(localized: "Page \(page) of \(total)") }
    static var checkingDocument: String { String(localized: "Checking the document…") }
    static var openAnother: String { String(localized: "Open Another…") }
    static var pdfaNote: String { String(localized: "PDF/A-1: stamp transparency is off") }

    static func existingSignatures(_ count: Int) -> String {
        String(localized: "The document already has \(count) signatures — the new one will be added; the existing ones stay intact.")
    }

    /// A bold first sentence and the explanation (guidance F1-F6).
    static func issueText(_ issue: DocumentIssue) -> (title: String, detail: String) {
        switch issue {
        case .notPDF:
            (String(localized: "This isn't a PDF file."), String(localized: "MDSign signs only PDFs."))
        case .encrypted:
            (String(localized: "The document is password-protected."),
             String(localized: "MDSign doesn't sign password-protected PDFs — you need a copy without a password."))
        case .protectedFromChanges:
            (String(localized: "The document is protected against changes."),
             String(localized: "Its author disallowed changes, and a signature is a change too; you need an unprotected copy."))
        case .certifiedNoChanges:
            (String(localized: "The document is certified with no changes allowed."),
             String(localized: "A new signature would break the certification, so it can't be signed."))
        case .damaged:
            (String(localized: "Couldn't read the document."),
             String(localized: "The file is damaged or built in a way MDSign can't parse safely."))
        case .pageMismatch:
            (String(localized: "The document's pages read ambiguously."),
             String(localized: "So the stamp can't end up on the wrong page, this file can't be signed."))
        }
    }
}
