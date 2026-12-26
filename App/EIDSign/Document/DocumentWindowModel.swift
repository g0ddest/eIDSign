import AppKit
import EIDSignAppModel
import EIDSignCore
import Observation
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// One document window: the bytes (read once, shared by PDFKit and the core), the analysis, the session and the stage;
/// the signing sheet while it is shown, and result mode when the window opened the file a signing has just made.
@MainActor @Observable
final class DocumentWindowModel {
    let url: URL
    /// From the same bytes that go to the core.
    private(set) var pdfDocument: PDFDocument?
    /// nil while the document is being analysed.
    private(set) var session: DocumentSession?
    @ObservationIgnored let stage = PDFStageController()
    /// The pictures of the thumbnail strip, rendered from the same bytes.
    @ObservationIgnored let thumbnails = PageThumbnails()
    var currentPageIndex = 0
    var zoomPercent = 100
    /// The date shown in the stamp; moves to the next value at every minute boundary.
    var previewDate = Date()
    /// Result mode: the outcome of the signing that made this file.
    private(set) var result: SigningOutcome?
    private(set) var resultDetails = ResultDetails()
    /// The signing sheet while it is shown.
    private(set) var sheet: SigningSheetModel? {
        didSet { holdCard() }
    }
    /// Where the shown sheet saves; its summary names it.
    private(set) var sheetDestination: SaveDestination = .nextToOriginal
    /// Between "Sign…" and the sheet (the save panel, the provider): a second request does nothing.
    private(set) var startingSheet = false {
        didSet { holdCard() }
    }
    /// From a finished signing until the signed file's window has taken over (up to 5 s): no second signing meanwhile.
    private(set) var switching = false
    /// The window's own undo manager: the document's would mark this read-only document as edited.
    @ObservationIgnored let undoManager = UndoManager()
    /// The window this model's view is in (`WindowAccessor`).
    @ObservationIgnored private(set) weak var window: NSWindow?
    /// Set by the view; opens the signed file in its own window.
    @ObservationIgnored var openDocument: OpenDocumentAction?

    @ObservationIgnored private var data: Data
    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private var loadStarted = false
    /// Counts the documents this window has shown; an analysis of an older one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var clock: Task<Void, Never>?
    /// The original window's frame, applied once this window exists (result mode).
    @ObservationIgnored private var pendingFrame: NSRect?
    /// Taken when the PIN is sent; result mode shows it.
    @ObservationIgnored private var pendingDetails = ResultDetails()
    /// What this window has added to `AppModel.signingActivity`.
    @ObservationIgnored private var countsActiveSigning = false
    @ObservationIgnored private var countsUnsavedResult = false

    /// While the sheet starts or is shown it holds the card's provider: the app does not re-initialize the driver.
    private func holdCard() {
        app.signingActivity.setSheet(sheet != nil || startingSheet, for: self)
    }

    var pageCount: Int { pdfDocument.map { $0.isLocked ? 0 : $0.pageCount } ?? 0 }

    init(document: PDFFileDocument, url: URL, app: AppModel) {
        self.url = url
        self.app = app
        data = document.data
        pdfDocument = PDFDocument(data: document.data)
        stage.undoManager = undoManager
        stage.onPageChange = { [weak self] index in
            guard let self, self.currentPageIndex != index else { return }
            self.currentPageIndex = index
        }
        stage.onScaleChange = { [weak self] percent in
            guard let self, self.zoomPercent != percent else { return }
            self.zoomPercent = percent
        }
        stage.previewDate = { [weak self] in self?.previewDate ?? Date() }
        stage.setDocument(pdfDocument)
        thumbnails.setDocument(pdfDocument, data: document.data)
        // The window of a file a signing has just made: result mode, in the original window's place.
        if let entry = WindowSwitchRegistry.shared.take(for: url) {
            result = entry.outcome
            resultDetails = entry.details
            pendingFrame = entry.frame
            undoManager.removeAllActions()
            stage.enterResultMode(showing: entry.details.stampPage, around: entry.details.stampRect)
        }
        trackLibrary()
        startClock()
    }

    func load() async {
        guard !loadStarted else { return }
        loadStarted = true
        await analyze()
    }

    /// Builds the session from the bytes shown now; dropped if the window has moved on to other bytes meanwhile.
    private func analyze() async {
        let data = data
        let generation = generation
        // A password-protected document is not readable by PDFKit: no page geometry (the core says "encrypted").
        let pages: [PageGeometry]? = pdfDocument.flatMap { document in
            document.isLocked ? nil : (0..<document.pageCount).compactMap { document.page(at: $0).map(PageGeometry.init(pdfKitPage:)) }
        }
        let analysis = await Task.detached(priority: .userInitiated) {
            DocumentAnalysis.analyze(data: data, pdfKitPages: pages)
        }.value
        guard generation == self.generation else { return }
        let session = DocumentSession(sourceURL: url, data: data, analysis: analysis, library: app.library,
                                      settings: app.settings, card: app.card, keychain: app.keychain)
        self.session = session
        stage.attach(session: session)
    }

    /// The window shows `newData` from now on: page view, thumbnails and a new session.
    private func replaceDocument(with newData: Data) async {
        generation += 1
        undoManager.removeAllActions()   // the stamp moves belonged to the old bytes' session
        data = newData
        session = nil
        pdfDocument = PDFDocument(data: newData)
        stage.setDocument(pdfDocument)
        thumbnails.setDocument(pdfDocument, data: newData)
        currentPageIndex = 0
        loadStarted = true
        await analyze()
    }

    /// A template changed behind the stamp: its rectangle takes the new proportions.
    private func trackLibrary() {
        withObservationTracking {
            _ = app.library.revision
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.session?.normalizeAspect()
                self?.trackLibrary()
            }
        }
    }

    private func startClock() {
        clock = Task { [weak self] in
            while !Task.isCancelled {
                let now = Date.now.timeIntervalSinceReferenceDate
                let untilNextMinute = 60 - now.truncatingRemainder(dividingBy: 60)
                try? await Task.sleep(for: .seconds(untilNextMinute + 0.05))
                guard let self else { return }
                self.previewDate = Date()
            }
        }
    }

    // MARK: Window

    func attach(window: NSWindow) {
        self.window = window
        guard let frame = pendingFrame else { return }
        pendingFrame = nil
        window.setFrame(frame, display: true)
        // SwiftUI may place a new document window once more while showing it; the original's frame wins.
        DispatchQueue.main.async { window.setFrame(frame, display: true) }
    }

    /// The window closes (AppKit refuses that while the sheet is up): nothing stays counted and the PIN is dropped.
    func windowClosing() {
        sheet?.pin = ""
        sheet = nil
        track(nil)
    }

    // MARK: Page navigation

    var canGoToPreviousPage: Bool { currentPageIndex > 0 }
    var canGoToNextPage: Bool { currentPageIndex < pageCount - 1 }
    func goToPreviousPage() { goToPage(currentPageIndex - 1) }
    func goToNextPage() { goToPage(currentPageIndex + 1) }

    /// Shows the page in the stage; an index outside the document does nothing.
    func goToPage(_ index: Int) {
        guard (0..<pageCount).contains(index) else { return }
        stage.goToPage(index)
    }

    // MARK: Result mode

    /// "Add Signature": only when this window's file is the one the signing saved. A window showing the
    /// result of another file (the fallback in `settle`) has no such button.
    var canAddSignature: Bool {
        guard let result else { return false }
        return Self.samePath(result.savedURL, url) && sheet == nil && !switching
    }

    /// Leaves result mode in place: the banner goes, the signing inspector and the stamp come back. The session
    /// describes the file as it is on disk now (rebuilt when the bytes this window read are not those).
    func addSignature() async {
        guard canAddSignature else { return }
        let url = url
        let onDisk = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
        guard canAddSignature else { return }
        if let onDisk, onDisk != data {
            await replaceDocument(with: onDisk)
        }
        result = nil
        resultDetails = ResultDetails()
        stage.leaveResultMode()
    }

    private static func samePath(_ a: URL, _ b: URL) -> Bool {
        a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: Signing

    /// "Sign…" (toolbar and menu): not in result mode, not twice, and only without blockers.
    var canBeginSigning: Bool {
        result == nil && sheet == nil && !startingSheet && !switching && session?.blockers.isEmpty == true
    }

    /// In "ask every time" mode the save panel comes first (cancelling it does nothing), then the sheet with a
    /// fresh look at the card. Every service gets the app's one HTTP client. A keychain signer signs through the
    /// app's keychain provider and needs nothing from the card monitor.
    func beginSigning() async {
        guard canBeginSigning, let session else { return }
        startingSheet = true
        defer { startingSheet = false }
        var destination = SaveDestination.nextToOriginal
        if app.settings.saveLocation == .ask {
            let message = Messages.savePanelMessage(keychain: session.signingIdentity?.isKeychain == true)
            guard let chosen = await SignedCopyPanel.choose(original: url, suffix: app.settings.fileSuffix,
                                                            message: message, on: window) else { return }
            destination = .chosen(chosen)
        }
        // The panel may have been open a while: the card is checked again.
        guard result == nil, sheet == nil, session.blockers.isEmpty else { return }
        let cardProvider = session.signingIdentity?.isKeychain == true ? nil : await app.monitor.signingProvider
        let monitor = await sheetMonitor()
        // No suspension from here to the sheet's init, which captures the same signer the provider is chosen for.
        guard result == nil, sheet == nil, session.blockers.isEmpty else { return }
        let signer = session.signingIdentity
        let provider: any SigningProvider
        if signer?.isKeychain == true {
            provider = app.keychainProvider
        } else if let cardProvider {
            provider = cardProvider
        } else {
            return
        }
        let model = SigningSheetModel(session: session, monitor: monitor,
                                      service: PAdESSigningService(provider: provider, http: app.http),
                                      settings: app.settings, destination: destination)
        sheetDestination = destination
        sheet = model
        await model.prepare()
    }

    /// The monitor the sheet checks the card with: the app's, except for the DEBUG-only test seam below.
    private func sheetMonitor() async -> CardMonitor {
        #if DEBUG
        if let monitor = await lockedSheetTestMonitor() { return monitor }
        #endif
        return app.monitor
    }

    #if DEBUG
    /// TEST-ONLY seam, compiled into DEBUG builds only: SoftHSM never blocks a PIN, so UI tests show a PIN
    /// that blocked between "Sign…" and the sheet's card check this way. Active only when
    /// EIDSIGN_SHEET_TOKEN_FLAGS_OR (hex) includes CKF_USER_PIN_LOCKED, so the sheet ends in `.locked` and nothing is
    /// ever sent to the token; it only reads slots and identities. It loads only the library EIDSIGN_PKCS11_LIBRARY
    /// names (the app's own `.override` choice, never a path it resolves itself, never the real card driver), it never
    /// polls by itself, and it goes away with the sheet that holds it.
    private func lockedSheetTestMonitor() async -> CardMonitor? {
        let pinLocked: UInt = 0x40000   // CKF_USER_PIN_LOCKED
        let value = ProcessInfo.processInfo.environment["EIDSIGN_SHEET_TOKEN_FLAGS_OR"] ?? ""
        let digits = value.hasPrefix("0x") || value.hasPrefix("0X") ? String(value.dropFirst(2)) : value
        guard let flags = UInt(digits, radix: 16), flags & pinLocked != 0,
              case .override(let path) = app.driverChoice, !path.contains("bit4xpki") else { return nil }
        let monitor = CardMonitor(makeBackend: { library in
            TokenFlagsOverlayBackend(base: try PKCS11CardBackend(libraryPath: library), extraFlags: flags)
        })
        await monitor.setDriver(.override(path))
        return monitor
    }
    #endif

    /// The sheet's "Sign": an active signing from the PIN leaving the field until the outcome is known.
    func sign() async {
        guard let sheet, sheet.canSign, let session else { return }
        pendingDetails = details(of: session, signer: sheet.signer)
        track(.signing)
        await sheet.sign()
        await settle(sheet)
    }

    /// "Try Again": the same signature, no PIN.
    func retryTimestamp() async {
        guard let sheet, case .timestampFailed = sheet.phase else { return }
        track(.signing)
        await sheet.retryTimestamp()
        await settle(sheet)
    }

    /// "Save Without Timestamp".
    func continueWithoutTimestamp() async {
        guard let sheet, case .timestampFailed = sheet.phase else { return }
        track(.signing)
        await sheet.continueWithoutTimestamp()
        await settle(sheet)
    }

    /// "Save As…": the signed bytes kept in memory go to another place; no PIN.
    func saveAs() async {
        guard let sheet, case .failed(_, canSaveAs: true) = sheet.phase else { return }
        guard let target = await SignedCopyPanel.choose(original: url, suffix: app.settings.fileSuffix,
                                                        message: Messages.saveAsPanelMessage,
                                                        on: window?.attachedSheet ?? window),
              self.sheet === sheet, case .failed(_, canSaveAs: true) = sheet.phase else { return }
        track(.signing)
        await sheet.saveAs(target)
        await settle(sheet)
    }

    /// "Cancel", "Close", "Don't Save". Refused while signing: a signing waiting for the card can't be cancelled.
    func dismissSheet() {
        guard let sheet, sheet.phase != .signing else { return }
        sheet.pin = ""
        self.sheet = nil
        track(nil)
    }

    /// After every step of the sheet: the counters follow the phase; a finished signing switches the window.
    private func settle(_ sheet: SigningSheetModel) async {
        guard self.sheet === sheet else { return }
        track(sheet.phase)
        guard case .finished(let outcome) = sheet.phase else { return }
        let details = pendingDetails
        switching = true
        defer { switching = false }
        self.sheet = nil
        if let window, let openDocument,
           await WindowSwitcher.switchToSigned(outcome, details: details, from: window, openDocument: openDocument) {
            return
        }
        // No new window took the result (the signed file was open already, say): this window shows it.
        result = outcome
        resultDetails = details
        undoManager.removeAllActions()   // stamp moves of the signing just done can't be undone in result mode
        stage.enterResultMode(showing: details.stampPage, around: details.stampRect)
    }

    /// `signer`: the sheet's captured signer, whose expiry the result shows (the live one may have changed).
    private func details(of session: DocumentSession, signer: SigningIdentity?) -> ResultDetails {
        let placement = session.effectivePlacement
        let pages = session.analysis.pages
        let geometry = session.isVisible && pages.indices.contains(placement.pageIndex) ? pages[placement.pageIndex] : nil
        return ResultDetails(stampPage: geometry.map { _ in placement.pageIndex },
                             stampRect: geometry?.pageRect(fromVisible: placement.rect),
                             stampPageRotated: (geometry?.rotation ?? 0) != 0,
                             certificateExpiry: signer?.notAfter,
                             timestampSkippedBySettings: app.settings.timestampFailurePolicy == .continueWithout)
    }

    /// Keeps `AppModel.signingActivity` in step with the sheet: one active signing while `.signing`, one unsaved
    /// result while a signed PDF exists only in memory. nil (no sheet) clears both.
    private func track(_ phase: SheetPhase?) {
        let active = phase == .signing
        let unsaved: Bool = switch phase {
        case .timestampFailed?, .failed(_, canSaveAs: true)?: true
        default: false
        }
        let activity = app.signingActivity
        if active != countsActiveSigning {
            activity.activeSignings += active ? 1 : -1
            countsActiveSigning = active
        }
        if unsaved != countsUnsavedResult {
            activity.unsavedResults += unsaved ? 1 : -1
            countsUnsavedResult = unsaved
        }
    }
}

/// The save panel of "ask every time" and of "Save As…", as a sheet on the window (or on the signing sheet).
/// The original is refused inside the panel, which stays open.
@MainActor private enum SignedCopyPanel {
    static func choose(original: URL, suffix: String, message: String, on host: NSWindow?) async -> URL? {
        let panel = NSSavePanel()
        panel.title = Messages.savePanelTitle
        panel.message = message
        panel.nameFieldStringValue = OutputNaming.signedURL(for: original, suffix: suffix).lastPathComponent
        panel.directoryURL = original.deletingLastPathComponent()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let validator = OriginalRefusingValidator(original: original)
        panel.delegate = validator
        let response = if let host { await panel.beginSheetModal(for: host) } else { panel.runModal() }
        panel.delegate = nil
        withExtendedLifetime(validator) {}
        return response == .OK ? panel.url : nil
    }
}

/// A URL naming the original (also through a symlink or a hard link) is refused with the catalog's text.
@MainActor private final class OriginalRefusingValidator: NSObject, NSOpenSavePanelDelegate {
    private let original: URL

    init(original: URL) {
        self.original = original
    }

    func panel(_ sender: Any, validate url: URL) throws {
        guard Self.sameFile(url, original) else { return }
        throw NSError(domain: "md.eidsign.save", code: 1, userInfo: [
            NSLocalizedDescriptionKey: Messages.cannotOverwriteOriginal,
            NSLocalizedRecoverySuggestionErrorKey: Messages.cannotOverwriteOriginalDetail,
        ])
    }

    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        if a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path {
            return true
        }
        var sa = stat(), sb = stat()
        guard stat(a.path, &sa) == 0, stat(b.path, &sb) == 0 else { return false }
        return sa.st_dev == sb.st_dev && sa.st_ino == sb.st_ino
    }
}

extension FocusedValues {
    @Entry var documentWindow: DocumentWindowModel?
    /// The focused document window can start signing; the "Sign…" menu item follows it.
    @Entry var signingAvailable: Bool?
}
