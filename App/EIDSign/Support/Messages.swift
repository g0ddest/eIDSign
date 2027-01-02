import Foundation
import EIDSignAppModel
import EIDSignCore
import EIDSignStamp

/// User-facing texts shared by several views. Keys are the English texts; translations live in Localizable.xcstrings.
enum Messages {
    /// How a status line is coloured (the dot): ok = green, attention = orange, problem = red, pending = grey.
    enum Tone { case ok, attention, problem, pending }

    /// One line about the driver and the card, shown by the start window and the Settings card tab (the inspector's
    /// signer section has its own, longer texts: `signerStatus`).
    struct CardLine: Equatable {
        let text: String
        let tone: Tone
        /// The state is a driver problem: the line offers "Settings…".
        let offersSettings: Bool
    }

    /// Driver problems first, then the card itself. Until the first poll has finished the
    /// line only says that the card is being checked. The classification is `CardStateKind`'s.
    static func cardLine(_ state: CardState, driver: DriverChoice, checked: Bool, now: Date = Date(),
                         locale: Locale = displayLocale) -> CardLine {
        let kind = CardStateKind.classify(state, driver: driver, checked: checked, now: now)
        return CardLine(text: cardLineText(kind, state: state, locale: locale), tone: kind.tone,
                        offersSettings: kind.offersSettings)
    }

    private static func cardLineText(_ kind: CardStateKind, state: CardState, locale: Locale) -> String {
        switch kind {
        case .checking: return String(localized: "Checking the card…")
        case .driverNotFound: return String(localized: "Card driver not found")
        case .driverFileMissing: return String(localized: "The chosen driver file is missing")
        case .driverFailed: return String(localized: "Couldn't load the card driver")
        case .noCard: return String(localized: "Insert the card")
        case .reading: return String(localized: "Reading the card…")
        case .noCertificate: return String(localized: "The card has no signing certificate")
        case .readError: return String(localized: "Couldn't read the card — remove and reinsert it")
        case .certificateExpired(_, let identity):
            let name = identity.subjectCommonName
            let date = shortDate(identity.notAfter, locale: locale)
            return String(localized: "Card: \(name) · certificate expired on \(date)")
        case .pinLocked(let info, let identity):
            let name = identity?.subjectCommonName ?? info.tokenLabel
            return String(localized: "Card: \(name) · PIN blocked")
        case .cardWithoutIdentity(let info):
            let name = info.tokenLabel
            return String(localized: "Card: \(name)")
        case .ready(_, let identity):
            let name = identity.subjectCommonName
            let date = shortDate(identity.notAfter, locale: locale)
            return String(localized: "Card: \(name) · signature valid until \(date)")
        }
    }

    /// The inspector's "Signer" section: a bold line, an explanation and, for a card read error, the technical detail in
    /// small type. Wording differs from the start window's line for the driver and the card.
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

    /// `identity` is the signing identity the document window resolved (`DocumentSession.signingIdentity`). The
    /// classification is `CardStateKind`'s; a card the window has no identity for reads as "no signing certificate".
    /// A keychain identity is described by itself: the card's state does not matter to it.
    static func signerStatus(_ state: CardState, driver: DriverChoice, checked: Bool, identity: SigningIdentity?,
                             now: Date = Date(), locale: Locale = displayLocale) -> SignerStatus {
        if let identity, identity.isKeychain { return keychainSignerStatus(identity, now: now, locale: locale) }
        let kind = CardStateKind.classify(state, driver: driver, checked: checked, identity: identity, now: now)
        switch kind {
        case .checking:
            return SignerStatus(String(localized: "Checking the card…"), tone: .pending)
        case .reading:
            return SignerStatus(String(localized: "Reading the card…"), tone: kind.tone)
        case .driverFileMissing:
            return SignerStatus(String(localized: "The chosen driver file is missing."),
                                String(localized: "It was moved or deleted. Choose it again or switch to automatic search."),
                                tone: kind.tone, offersSettings: true)
        case .driverNotFound:
            return SignerStatus(String(localized: "inspector.driverNotFound", defaultValue: "Card driver not found."),
                                String(localized: "Install MoldSign or Bit4id Universal Middleware, or choose the driver file in Settings."),
                                tone: kind.tone, offersSettings: true)
        case .driverFailed:
            return SignerStatus(String(localized: "Couldn't load the card driver."),
                                String(localized: "The file exists, but macOS can't load it. Reinstall MoldSign or choose another file in Settings."),
                                tone: kind.tone, offersSettings: true)
        case .noCard:
            return SignerStatus(String(localized: "Insert the card into the reader."),
                                String(localized: "Use the ID card with your electronic signature; the status updates by itself."),
                                tone: kind.tone)
        case .noCertificate, .cardWithoutIdentity, .pinLocked(_, nil):
            return .noCertificate
        case .readError(let error):
            var technical: String?
            if case .pkcs11(let function, let rv) = error { technical = "\(function) · 0x\(String(rv, radix: 16, uppercase: true))" }
            return SignerStatus(String(localized: "Couldn't read the card."),
                                String(localized: "Remove it and insert it again; if that doesn't help, reconnect the reader."),
                                technical: technical, tone: kind.tone)
        case .certificateExpired(_, let identity):
            let date = shortDate(identity.notAfter, locale: locale)
            return SignerStatus(String(localized: "The certificate expired on \(date)."),
                                String(localized: "It can't sign anymore; contact ASP for a new one."), tone: kind.tone)
        case .pinLocked:
            return SignerStatus(String(localized: "The PIN is blocked."),
                                String(localized: "This card can't sign until ASP unblocks the PIN."), tone: kind.tone)
        case .ready(_, let identity):
            let date = shortDate(identity.notAfter, locale: locale)
            let issuer = CertificateSummary(der: identity.certificateDER)?.issuerCommonName
            let validity = issuer.map { String(localized: "\($0) · until \(date)") } ?? String(localized: "Until \(date)")
            return SignerStatus(identity.subjectCommonName, validity, tone: kind.tone)
        }
    }

    /// A keychain identity: its name, issuer and validity; or, once expired, why it can't sign.
    private static func keychainSignerStatus(_ identity: SigningIdentity, now: Date, locale: Locale) -> SignerStatus {
        let date = shortDate(identity.notAfter, locale: locale)
        if identity.notAfter < now {
            return SignerStatus(String(localized: "The certificate expired on \(date)."),
                                String(localized: "It can't sign anymore; ask whoever issued it for a new one."),
                                tone: .problem)
        }
        let line = signerLine(identity, locale: locale)
        return SignerStatus(line.name, line.detail, tone: .ok)
    }

    /// The headings of the signer picker's groups.
    static var cardIdentitiesHeading: String { String(localized: "ID card") }
    static var keychainIdentitiesHeading: String { String(localized: "Keychain") }
    /// The signer picker with nothing chosen (no card, and no keychain certificate picked yet).
    static var chooseSigner: String { String(localized: "Choose a signer") }

    /// Why "Sign…" is unavailable, as one line; the signing sheet reuses it.
    static func text(for blocker: SignBlocker, locale: Locale = displayLocale) -> LocalizedStringResource {
        switch blocker {
        case .document:
            LocalizedStringResource("This document can't be signed — see the red banner above the page.", locale: locale)
        case .noDriver:
            LocalizedStringResource("To sign, eIDSign needs the card driver — see Settings → Card.", locale: locale)
        case .driverFailed:
            LocalizedStringResource("To sign, the card driver must load — see Settings → Card.", locale: locale)
        case .noCard:
            LocalizedStringResource("To sign, insert the card into the reader.", locale: locale)
        case .noCertificate:
            LocalizedStringResource("To sign, insert a card with a signing certificate.", locale: locale)
        case .cardError:
            LocalizedStringResource("To sign, remove and reinsert the card — it couldn't be read.", locale: locale)
        case .cardReading:
            LocalizedStringResource("Wait — the card is still being read.", locale: locale)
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
        case .templateProblem(_, .missingFont(let font)):
            // Never a blocker (DocumentSession leaves it out); should one appear, it reads as the warning it is.
            missingFont(font, locale: locale)
        }
    }

    static func isDriverProblem(_ state: CardState) -> Bool {
        switch state {
        case .noDriver, .driverFailed: true
        default: false
        }
    }

    /// The language the interface is shown in (not the region format of the system); Romanian when the system
    /// language is none of the app's (CFBundleDevelopmentRegion).
    static var displayLocale: Locale {
        Locale(identifier: Bundle.main.preferredLocalizations.first ?? "ro")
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

    // Quitting during signing.
    static var signingInProgressTitle: String { String(localized: "Signing is in progress.") }
    static var signingInProgressBody: String {
        String(localized: "You can quit eIDSign when it finishes (usually a few seconds).")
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
    static var leftOutPrompt: String { String(localized: "Won't appear in the signature") }
    static func outputLine(_ preview: OutputPreview) -> String {
        switch preview {
        case .nextToOriginal(let name): String(localized: "Will be saved next to the original: \(name)")
        case .askOnSigning: String(localized: "We'll ask where to save when you sign")
        }
    }

    /// A template's thumbnail caption for its first problem.
    static func caption(for problem: TemplateProblem) -> String {
        switch problem {
        case .missingImage: String(localized: "Image missing")
        case .unreadableImage: String(localized: "Image damaged")
        case .missingFont(let font): String(localized: missingFont(font))
        }
    }

    /// A template's font is not installed; a warning only.
    static func missingFont(_ font: String, locale: Locale = displayLocale) -> LocalizedStringResource {
        LocalizedStringResource("Font “\(font)” not found — the system font is used", locale: locale)
    }

    static func existingSignatures(_ count: Int) -> String {
        String(localized: "The document already has \(count) signatures — the new one will be added; the existing ones stay intact.")
    }

    /// A bold first sentence and the explanation.
    static func issueText(_ issue: DocumentIssue) -> (title: String, detail: String) {
        switch issue {
        case .notPDF:
            (String(localized: "This isn't a PDF file."), String(localized: "eIDSign signs only PDFs."))
        case .encrypted:
            (String(localized: "The document is password-protected."),
             String(localized: "eIDSign doesn't sign password-protected PDFs — you need a copy without a password."))
        case .protectedFromChanges:
            (String(localized: "The document is protected against changes."),
             String(localized: "Its author disallowed changes, and a signature is a change too; you need an unprotected copy."))
        case .certifiedNoChanges:
            (String(localized: "The document is certified with no changes allowed."),
             String(localized: "A new signature would break the certification, so it can't be signed."))
        case .damaged:
            (String(localized: "Couldn't read the document."),
             String(localized: "The file is damaged or built in a way eIDSign can't parse safely."))
        case .pageMismatch:
            (String(localized: "The document's pages read ambiguously."),
             String(localized: "So the stamp can't end up on the wrong page, this file can't be signed."))
        }
    }

    // MARK: Signing sheet

    /// A message in the signing sheet: the bold first sentence, the explanation and its colour.
    struct Notice: Equatable {
        /// caution = yellow, warning = orange, error = red.
        enum Tone { case caution, warning, error }

        let title: String
        let detail: String?
        let tone: Tone
    }

    static func sheetTitle(_ fileName: String) -> String { String(localized: "Sign “\(fileName)”") }

    static var summarySigner: String { String(localized: "Signer") }
    static var summaryWhere: String { String(localized: "Where") }
    static var summaryTimestamp: String { String(localized: "Timestamp") }
    static var summarySaveAs: String { String(localized: "Save as") }
    static func visibleOnPage(_ page: Int) -> String { String(localized: "Page \(page), visible") }
    static var invisible: String { String(localized: "invisible") }
    /// A passive note on the timestamp line; signing stays possible.
    static func noNetwork(_ host: String) -> String { String(localized: "\(host) — no network connection") }
    /// The folder of a file chosen in the save panel.
    static func inFolder(_ folder: String) -> String { String(localized: "in “\(folder)”") }

    /// The calm line under the PIN field.
    static var pinNeverStored: String { String(localized: "The PIN is never stored.") }

    private static var fewAttemptsLeft: String { String(localized: "Few attempts left.") }
    private static var unsureAtCountLow: String {
        String(localized: "If you're unsure of the PIN, click Cancel: only ASP can unblock a blocked PIN.")
    }
    private static var oneMoreMistake: String {
        String(localized: "One more mistake will block the card; if you're unsure, click Cancel.")
    }

    /// The warning above the PIN field before an attempt; nil for the normal hint.
    static func attemptsWarning(_ hint: PinAttemptsHint) -> Notice? {
        switch hint {
        case .normal:
            nil
        case .countLow:
            Notice(title: fewAttemptsLeft, detail: unsureAtCountLow, tone: .caution)
        case .finalTry:
            Notice(title: String(localized: "Last attempt: a wrong PIN will block the card."),
                   detail: String(localized: "If you're unsure of the PIN, click Cancel; only ASP can unblock it."), tone: .warning)
        }
    }

    /// What a wrong or rejected PIN adds, by the hint read after it: a caution at every hint, never a promise
    /// that attempts are sufficient. The message replaces the attempts warning, so it names the low count itself.
    private static func caution(after hint: PinAttemptsHint) -> String {
        switch hint {
        case .normal:
            String(localized: "The field is cleared — enter the PIN again carefully: after several mistakes the card blocks the PIN.")
        case .countLow:
            "\(fewAttemptsLeft) \(unsureAtCountLow)"
        case .finalTry:
            "\(String(localized: "One attempt left.")) \(oneMoreMistake)"
        }
    }

    /// The sheet without a PIN field.
    static var pinBlockedInSheet: Notice {
        Notice(title: String(localized: "The PIN is blocked. ASP can unblock it."), detail: nil, tone: .error)
    }

    /// Every `SheetMessage` in the user's language. `keychain`: the signer is a keychain certificate, so no text names
    /// ASP, the card or the PIN.
    static func notice(for message: SheetMessage, keychain: Bool = false) -> Notice {
        switch message {
        case .pinIncorrect(.finalTry):
            Notice(title: String(localized: "Wrong PIN. One attempt left."), detail: oneMoreMistake, tone: .error)
        case .pinIncorrect(let hint):
            Notice(title: String(localized: "Wrong PIN."), detail: caution(after: hint), tone: .error)
        case .pinRejected(let hint):
            // T9-m7: the token may have counted this attempt, so nothing here says it was free.
            Notice(title: String(localized: "The card didn't accept the PIN."),
                   detail: "\(String(localized: "It seems too short, too long, or contains characters the card doesn't allow.")) \(caution(after: hint))",
                   tone: .error)
        case .finalTryAppeared:
            Notice(title: String(localized: "PIN not sent: one attempt left."),
                   detail: String(localized: "The card has just reported it. If you're sure of the PIN, enter it again and click Sign."),
                   tone: .warning)
        case .tokenRemoved:
            Notice(title: String(localized: "The card was removed during signing."),
                   detail: String(localized: "No file was created. Insert the card, enter the PIN and click Sign again."), tone: .warning)
        case .certificateRevoked where keychain:
            Notice(title: String(localized: "The certificate is revoked."),
                   detail: String(localized: "The certificate or its issuer's was revoked, so the signature would be invalid — no file was created. Contact whoever issued the certificate."),
                   tone: .error)
        case .certificateRevoked:
            Notice(title: String(localized: "The certificate is revoked."),
                   detail: String(localized: "Your signing certificate or its issuer's was revoked, so the signature would be invalid — no file was created. Contact ASP."),
                   tone: .error)
        case .cardError:
            Notice(title: String(localized: "The card couldn't sign."),
                   detail: String(localized: "No file was created. Remove and reinsert the card, then try again; if another app (such as MoldSign) is using it, quit that app."),
                   tone: .error)
        case .saveFailed where keychain:
            Notice(title: String(localized: "Couldn't save the signed file."),
                   detail: String(localized: "The signature is ready and safe — choose another place."), tone: .warning)
        case .saveFailed:
            Notice(title: String(localized: "Couldn't save the signed file."),
                   detail: String(localized: "The signature is ready and safe — choose another place; no PIN needed."), tone: .warning)
        case .wouldOverwriteOriginal:
            Notice(title: cannotOverwriteOriginal, detail: cannotOverwriteOriginalDetail, tone: .error)
        case .certificateNotFound:
            Notice(title: String(localized: "The certificate is no longer in the keychain."),
                   detail: String(localized: "No file was created; the original is unchanged."), tone: .error)
        case .keychainError(let status):
            Notice(title: String(localized: "The keychain couldn't sign (error \(status))."),
                   detail: String(localized: "No file was created; the original is unchanged."), tone: .error)
        case .keychainFailed:
            Notice(title: String(localized: "The certificate couldn't sign."),
                   detail: String(localized: "No file was created; the original is unchanged."), tone: .error)
        case .signerChanged:
            Notice(title: String(localized: "The signer changed while this window was open."),
                   detail: String(localized: "Close it and sign again."), tone: .error)
        case .other:
            Notice(title: String(localized: "Couldn't sign the document."),
                   detail: String(localized: "No file was created; the original is unchanged."), tone: .error)
        }
    }

    /// The small-type line under a message: the core's English diagnostics (for a keychain failure, its OSStatus); for
    /// a folder macOS denied, where to allow it.
    static func technicalDetail(for message: SheetMessage) -> String? {
        switch message {
        case .cardError(let detail), .keychainFailed(let detail), .other(let detail):
            detail
        case .keychainError(let status):
            "OSStatus \(status)"
        case .saveFailed(let detail) where detail == String(cString: strerror(EPERM)):
            "\(String(localized: "macOS denied access to the folder: System Settings → Privacy & Security → Files and Folders.")) (\(detail))"
        case .saveFailed(let detail):
            detail
        default:
            nil
        }
    }

    /// The timestamp server did not answer. `keychain`: the signer is a keychain certificate, so no card and no PIN.
    static func timestampUnavailable(keychain: Bool = false) -> Notice {
        Notice(title: String(localized: "The timestamp server is unavailable."),
               detail: keychain
                   ? String(localized: "The certificate has already signed. Try again, or save without a timestamp — the signing time then won't be confirmed.")
                   : String(localized: "The card has already signed, so no PIN is needed again. Try again, or save without a timestamp — the signing time then won't be confirmed."),
               tone: .warning)
    }

    /// Under the timestamp failure's buttons. `keychain`: signing again needs no PIN.
    static func timestampCancelNote(keychain: Bool = false) -> String {
        keychain ? String(localized: "Cancel creates no file.")
            : String(localized: "Cancel creates no file; signing again will need the PIN.")
    }

    /// The timestamp-failure small type: "{host}: {reason}" (the reason is the core's English diagnostics).
    static func timestampDetail(host: String, reason: String) -> String { "\(host): \(reason)" }

    /// The steps. `keychain`: the signer is a keychain certificate, so the first step is not the card's.
    static func stageTitle(_ stage: SigningStage, keychain: Bool = false) -> String {
        switch stage {
        case .signingWithCard where keychain: String(localized: "Signing with the certificate…")
        case .signingWithCard: String(localized: "Signing with the card…")
        case .timestamp: String(localized: "Getting the timestamp…")
        case .revocation: String(localized: "Checking certificate status…")
        }
    }

    /// A step's state for accessibility (VoiceOver and UI tests read the steps' label).
    static func stepDone(_ title: String) -> String { String(localized: "\(title) — done") }
    static func stepRunning(_ title: String) -> String { String(localized: "\(title) — in progress") }
    static func stepWaiting(_ title: String) -> String { String(localized: "\(title) — waiting") }

    static var preparing: String { String(localized: "Preparing…") }
    /// In place of the PIN field when the signer is a keychain certificate.
    static var keychainPasswordNote: String { String(localized: "macOS may ask for your keychain password.") }

    /// Shown while the card is (about to be) in use.
    static var keepCardIn: String { String(localized: "Don't remove the card while signing.") }

    // MARK: Save panel

    static var savePanelTitle: String { String(localized: "Save the Signed Copy") }
    /// "Ask every time": a keychain signer enters no PIN, so only the first sentence.
    static func savePanelMessage(keychain: Bool = false) -> String {
        keychain ? saveAsPanelMessage
            : String(localized: "The original won't change. You'll enter the PIN after choosing the place.")
    }
    /// "Save As…" after a failed save needs no PIN, so only the first sentence of the save-panel message.
    static var saveAsPanelMessage: String { String(localized: "The original won't change.") }
    static var cannotOverwriteOriginal: String { String(localized: "You can't save over the original.") }
    static var cannotOverwriteOriginalDetail: String {
        String(localized: "The signed copy is always a separate file — choose another name or folder.")
    }

    // MARK: Result

    /// The result banner: green or yellow with one note, the timestamp note first, then the details note, then the long-term validation note.
    struct ResultText: Equatable {
        let title: String
        let detail: String
        let isClean: Bool
        /// The banner links to Settings.
        let offersSettings: Bool
        /// The core's English diagnostics behind "Details".
        let diagnostics: [String]

        var accessibilityText: String { isClean ? "\(title) · \(detail)" : "\(title) \(detail)" }
    }

    static func resultText(_ outcome: SigningOutcome, details: ResultDetails, locale: Locale = displayLocale) -> ResultText {
        let name = outcome.savedURL.lastPathComponent
        let expiry = details.certificateExpiry.map { shortDate($0, locale: locale) } ?? "…"
        if outcome.notes.contains(.timestampSkipped) {
            var detail = String(localized: "The signing time isn't confirmed by a server, and long-term validation wasn't added. If you need a timestamp, sign the original again when the server is available.")
            if details.timestampSkippedBySettings { detail += " " + String(localized: "As set in Settings.") }
            return ResultText(title: String(localized: "Signed without a timestamp · Saved as \(name)."), detail: detail,
                              isClean: false, offersSettings: false, diagnostics: [])
        }
        for case .ltvIncomplete(let diagnostics) in outcome.notes {
            return ResultText(
                title: String(localized: "Signed, but without long-term validation · Saved as \(name)."),
                detail: String(localized: "The timestamp is there, but the certificate status couldn't be fetched — after \(expiry) the signature may become impossible to verify. You can sign the original again later."),
                isClean: false, offersSettings: false, diagnostics: diagnostics)
        }
        if outcome.notes.contains(.ltvDisabled) {
            return ResultText(
                title: String(localized: "Signed without long-term validation · Saved as \(name)."),
                detail: String(localized: "It's turned off in Settings; after \(expiry) the signature may become impossible to verify."),
                isClean: false, offersSettings: true, diagnostics: [])
        }
        return ResultText(title: String(localized: "✓ Signed · Saved as \(name)"),
                          detail: String(localized: "signature with a timestamp and long-term validation"),
                          isClean: true, offersSettings: false, diagnostics: [])
    }

    /// Shown when the stamp sits on a rotated page.
    static var rotatedPageNote: String {
        String(localized: "The stamp is in the file, but on rotated pages macOS doesn't show it everywhere: thumbnails and Quick Look may leave it out. Adobe Acrobat Reader shows it.")
    }
}

// MARK: Settings window

extension Messages {
    static func languageName(_ language: InterfaceLanguage) -> String {
        switch language {
        case .system: String(localized: "System default")
        case .ru: "Русский"
        case .ro: "Română"
        case .en: "English"
        }
    }

    static func saveLocationName(_ location: SaveLocation) -> String {
        switch location {
        case .nextToOriginal: String(localized: "Next to the original")
        case .ask: String(localized: "Ask every time")
        }
    }

    static func timestampPolicyName(_ policy: TimestampFailurePolicy) -> String {
        switch policy {
        case .ask: String(localized: "Ask")
        case .continueWithout: String(localized: "Sign without a timestamp (with a warning)")
        }
    }

    /// The living example under the suffix field: "Contract.pdf → Contract-signed.pdf".
    static func suffixExample(_ suffix: String) -> String {
        let name = String(localized: "Contract")
        return "\(name).pdf → \(name)\(suffix).pdf"
    }

    /// The driver box of the card tab: the path (when there is one), the state word, its explanation and the test note.
    struct DriverDescription: Equatable {
        let path: String?
        let state: String?
        let explanation: String?
        /// Set under the launch override of the debug builds and the tests.
        let overrideNote: String?
        let tone: Tone

        /// One element for VoiceOver and the UI tests.
        var accessibilityText: String { [path, state, overrideNote].compactMap { $0 }.joined(separator: " · ") }
    }

    static func driverDescription(_ choice: DriverChoice, kind: CardStateKind, overridden: Bool) -> DriverDescription {
        let note = overridden ? String(localized: "overridden for tests") : nil
        func make(_ path: String?, _ state: String?, _ explanation: String?, _ tone: Tone = .pending) -> DriverDescription {
            DriverDescription(path: path, state: state, explanation: explanation, overrideNote: note, tone: tone)
        }
        // A driver that is there but doesn't load says so before anything else.
        if case .driverFailed = kind, let path = choice.loadablePath {
            return make(path, String(localized: "won't load"),
                        String(localized: "The file exists, but macOS can't load it. Reinstall MoldSign or choose another file."),
                        .problem)
        }
        switch choice {
        case .override(let path): return make(path, nil, nil)
        case .user(let path): return make(path, String(localized: "chosen manually"), nil, .ok)
        case .auto(let path): return make(path, String(localized: "found automatically"), nil, .ok)
        case .notFound:
            return make(nil, String(localized: "not found"),
                        String(localized: "Install MoldSign or Bit4id Universal Middleware, or choose the driver file"), .problem)
        case .userPathMissing(let path):
            return make(path, String(localized: "file not found"),
                        String(localized: "It was moved or deleted. Choose it again or switch to automatic search."), .problem)
        }
    }

    /// The PIN row. Never "fine": the driver may not report the counter.
    static func pinState(_ info: CardInfo) -> String {
        if info.pinLocked { return String(localized: "blocked") }
        switch info.pinHint {
        case .normal: return String(localized: "not blocked")
        case .countLow: return String(localized: "few attempts left")
        case .finalTry: return String(localized: "last attempt")
        }
    }

    static func pinStateTone(_ info: CardInfo) -> Tone {
        if info.pinLocked { return .problem }
        switch info.pinHint {
        case .normal: return .pending
        case .countLow: return .attention
        case .finalTry: return .attention
        }
    }

    /// The token row: the label and, when the driver reports it, the model.
    static func tokenLine(label: String, model: String) -> String {
        model.trimmingCharacters(in: .whitespaces).isEmpty ? label : "\(label) · \(model)"
    }

    /// The signer row: the name and "issuer · until date".
    static func signerLine(_ identity: SigningIdentity, locale: Locale = displayLocale) -> (name: String, detail: String) {
        let date = shortDate(identity.notAfter, locale: locale)
        let issuer = CertificateSummary(der: identity.certificateDER)?.issuerCommonName
        let detail = issuer.map { String(localized: "\($0) · until \(date)") } ?? String(localized: "Until \(date)")
        return (identity.subjectCommonName, detail)
    }
}

// MARK: Template editor

extension Messages {
    /// The name of an editor step in Edit → Undo / Redo.
    static func undoName(_ action: EditorAction) -> String {
        switch action {
        case .move: String(localized: "Move")
        case .resize: String(localized: "Resize")
        case .nudge: String(localized: "Nudge")
        case .addText: String(localized: "Add Text")
        case .addImage: String(localized: "Add Image")
        case .addEmblem: String(localized: "Add Coat of Arms")
        case .addShape: String(localized: "Add Shape")
        case .addQR: String(localized: "Add QR Code")
        case .delete: String(localized: "Delete")
        case .duplicate: String(localized: "Duplicate")
        case .reorder: String(localized: "Reorder Layers")
        case .arrange: String(localized: "Arrange")
        case .editText: String(localized: "Edit Text")
        case .editProperty: String(localized: "Change Property")
        case .canvasSize: String(localized: "Change Stamp Size")
        case .replaceImage: String(localized: "Replace Image")
        }
    }

    /// The text's visible lines don't all fit its frame with the preview data (a warning; signing is not blocked).
    static var textDoesNotFit: String {
        String(localized: "The text doesn't fit the frame — enlarge the frame or turn on Fit to Frame")
    }

    /// A QR code's content (with the preview data) is more than a QR code can hold; it would draw nothing.
    static var qrTooLong: String { String(localized: "Too much text for a QR code") }

    /// The mark of the default template in the editor's list.
    static var defaultMark: String { String(localized: "default") }

    /// The name of a template made with "+".
    static var newTemplateName: String { String(localized: "New Template") }

    /// The name of a template made with "⧉".
    static func copyName(_ name: String) -> String { String(localized: "\(name) (copy)") }

    /// The question before a template is deleted (deleting is not undoable).
    static func deleteTemplateQuestion(_ name: String) -> String {
        String(localized: "Delete template “\(name)”? This can't be undone.")
    }

    /// Why a folder of the library is listed as a template that could not be loaded.
    static func skippedReason(_ reason: SkippedTemplate.Reason) -> String {
        switch reason {
        case .unreadable: String(localized: "The template file can't be read")
        case .unsupportedVersion: String(localized: "The template is from a newer version of eIDSign")
        case .idMismatch: String(localized: "The template folder isn't named after its ID")
        }
    }

    /// The accessible value of a layer row with a problem (the row shows a warning sign).
    static var layerHasWarning: String { String(localized: "Has a warning") }

    /// The image inspector's line for a missing or damaged image file, naming it.
    static func imageProblem(_ problem: TemplateProblem) -> String? {
        switch problem {
        case .missingImage(let file): String(localized: "The image “\(file)” is missing")
        case .unreadableImage(let file): String(localized: "The image “\(file)” is damaged")
        case .missingFont: nil
        }
    }

    /// The title of the alert for a template change that could not be saved; `storeErrorDetail` says why.
    static var templateNotSaved: String { String(localized: "Couldn't save the template.") }

    /// Why the template store refused; `io` carries the system's own (English) description.
    static func storeErrorDetail(_ error: TemplateStoreError) -> String {
        switch error {
        case .unsupportedImage: String(localized: "Only PNG and JPEG are supported.")
        case .imageTooLarge: String(localized: "The file is larger than 20 MB.")
        case .templateNotFound: String(localized: "The template's folder is missing — it may have been deleted outside eIDSign.")
        case .unreadableIndex:
            String(localized: "The template list can't be read — restore the default templates to repair it.")
        case .archiveUnreadable: String(localized: "This isn't an eIDSign template file, or it is damaged.")
        case .archiveTooLarge: String(localized: "The template file is too large.")
        case .unsupportedVersion:
            String(localized: "The template was made by a newer version of eIDSign. Update eIDSign and try again.")
        case .missingImage(let name): String(localized: "The image “\(name)” is missing.")
        case .io(let detail): detail
        }
    }

    /// The file name "Export Template…" suggests for a template whose name leaves nothing usable.
    static var untitledTemplateName: String { String(localized: "Template") }

    /// The title of the alert for an export that failed; `storeErrorDetail` says why.
    static var templateNotExported: String { String(localized: "Couldn't export the template") }

    /// The title of the alert for one `.eidstamp` file that could not be imported; `storeErrorDetail` says why.
    static func templateNotImported(_ fileName: String) -> String { String(localized: "Couldn't import “\(fileName)”") }

    /// The title of the alert for a file from "From File…" or dropped on the canvas that could not be added.
    static var imageNotAdded: String { String(localized: "Couldn't add the image.") }

    /// Why: the store's own reason for a file it refuses, otherwise one plain sentence.
    static func imageErrorDetail(_ error: TemplateStoreError) -> String {
        switch error {
        case .unsupportedImage, .imageTooLarge: storeErrorDetail(error)
        default: String(localized: "The file couldn't be read or saved with the template.")
        }
    }
}
