import Foundation
import MDSignAppModel
import MDSignCore
import MDSignStamp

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

    /// The inspector's «Signer» section: a bold line, an explanation and, for a card read error, the technical detail in
    /// small type. Wording differs from the start window's line for the driver and the card (guidance C0-C7, D1-D3).
    struct SignerStatus: Equatable {
        let title: String
        let detail: String?
        let technical: String?
        let tone: Tone
        let offersSettings: Bool

        init(_ title: String, _ detail: String? = nil, technical: String? = nil, tone: Tone, offersSettings: Bool = false) {
            self.title = title
            self.detail = detail
            self.technical = technical
            self.tone = tone
            self.offersSettings = offersSettings
        }

        fileprivate static var noCertificate: SignerStatus {
            SignerStatus(String(localized: "The card has no signing certificate."),
                         String(localized: "Insert the ID card with your electronic signature; if the card has none, contact ASP."),
                         tone: .attention)
        }
    }

    /// `identity` is the signing identity the document window resolved (`DocumentSession.signingIdentity`).
    static func signerStatus(_ state: CardState, driver: DriverChoice, checked: Bool, identity: SigningIdentity?,
                             now: Date = Date(), locale: Locale = displayLocale) -> SignerStatus {
        guard checked else { return SignerStatus(String(localized: "Checking the card…"), tone: .pending) }
        switch state {
        case .noDriver:
            if case .userPathMissing = driver {
                return SignerStatus(String(localized: "The chosen driver file is missing."),
                                    String(localized: "It was moved or deleted. Choose it again or switch to automatic search."),
                                    tone: .problem, offersSettings: true)
            }
            return SignerStatus(String(localized: "Card driver not found."),
                                String(localized: "Install MoldSign or Bit4id Universal Middleware, or choose the driver file in Settings."),
                                tone: .problem, offersSettings: true)
        case .driverFailed:
            return SignerStatus(String(localized: "Couldn't load the card driver."),
                                String(localized: "The file exists, but macOS can't load it. Reinstall MoldSign or choose another file in Settings."),
                                tone: .problem, offersSettings: true)
        case .noCard:
            return SignerStatus(String(localized: "Insert the card into the reader."),
                                String(localized: "Use the ID card with your electronic signature; the status updates by itself."),
                                tone: .attention)
        case .noCertificate:
            return .noCertificate
        case .readError(let error):
            var technical: String?
            if case .pkcs11(let function, let rv) = error { technical = "\(function) · 0x\(String(rv, radix: 16, uppercase: true))" }
            return SignerStatus(String(localized: "Couldn't read the card."),
                                String(localized: "Remove it and insert it again; if that doesn't help, reconnect the reader."),
                                technical: technical, tone: .attention)
        case .card(let info):
            guard let identity else { return .noCertificate }
            let date = shortDate(identity.notAfter, locale: locale)
            if identity.notAfter < now {
                return SignerStatus(String(localized: "The certificate expired on \(date)."),
                                    String(localized: "It can't sign anymore; contact ASP for a new one."), tone: .problem)
            }
            if info.pinLocked {
                return SignerStatus(String(localized: "The PIN is blocked."),
                                    String(localized: "This card can't sign until ASP unblocks the PIN."), tone: .problem)
            }
            let issuer = CertificateSummary(der: identity.certificateDER)?.issuerCommonName
            let validity = issuer.map { String(localized: "\($0) · until \(date)") } ?? String(localized: "Until \(date)")
            return SignerStatus(identity.subjectCommonName, validity, tone: .ok)
        }
    }

    /// Why «Sign…» is unavailable, as one line (guidance §3.1); the signing sheet reuses it.
    static func text(for blocker: SignBlocker, locale: Locale = displayLocale) -> LocalizedStringResource {
        switch blocker {
        case .document:
            LocalizedStringResource("This document can't be signed — see the red banner above the page.", locale: locale)
        case .noDriver:
            LocalizedStringResource("To sign, MDSign needs the card driver — see Settings → Card.", locale: locale)
        case .driverFailed:
            LocalizedStringResource("To sign, the card driver must load — see Settings → Card.", locale: locale)
        case .noCard:
            LocalizedStringResource("To sign, insert the card into the reader.", locale: locale)
        case .noCertificate:
            LocalizedStringResource("To sign, insert a card with a signing certificate.", locale: locale)
        case .cardError:
            LocalizedStringResource("To sign, remove and reinsert the card — it couldn't be read.", locale: locale)
        case .certificateExpired(let date):
            LocalizedStringResource("Can't sign: the certificate expired on \(shortDate(date, locale: locale)).", locale: locale)
        case .pinLocked:
            LocalizedStringResource("Can't sign: the PIN is blocked; ASP can unblock it.", locale: locale)
        case .noTemplate:
            LocalizedStringResource("A visible signature needs a template — restore the defaults or choose Invisible.", locale: locale)
        case .templateProblem(let name, .missingImage(let file)):
            LocalizedStringResource("Fix template “\(name)” — the image “\(file)” is missing — or choose Invisible.", locale: locale)
        case .templateProblem(let name, .unreadableImage(let file)):
            LocalizedStringResource("Fix template “\(name)” — the image “\(file)” is damaged — or choose Invisible.", locale: locale)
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

    // Inspector.
    static var optionalField: String { String(localized: "optional") }
    static func outputLine(_ preview: OutputPreview) -> String {
        switch preview {
        case .nextToOriginal(let name): String(localized: "Will be saved next to the original: \(name)")
        case .askOnSigning: String(localized: "We'll ask where to save when you sign")
        }
    }

    /// A template's thumbnail caption for its first problem (TM1).
    static func caption(for problem: TemplateProblem) -> String {
        switch problem {
        case .missingImage: String(localized: "Image missing")
        case .unreadableImage: String(localized: "Image damaged")
        }
    }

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
