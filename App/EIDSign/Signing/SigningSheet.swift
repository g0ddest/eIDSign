import EIDSignAppModel
import EIDSignCore
import SwiftUI

/// The "Sign" sheet: the summary, the PIN field with its hints (for a keychain certificate: a note that macOS may ask
/// for the keychain password instead), the steps while signing, and every error in the same sheet; nothing is retried
/// by itself.
///
/// Card safety: the PIN exists only in the SecureField's binding (`SigningSheetModel.pin`) until "Sign", which
/// turns it into bytes once and clears the field (`SigningSheetModel.sign()`). This view never logs, keeps or re-sends it.
struct SigningSheet: View {
    let window: DocumentWindowModel
    @Bindable var sheet: SigningSheetModel
    let session: DocumentSession

    var body: some View {
        let title = Messages.sheetTitle(session.sourceURL.lastPathComponent)
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline).exposingText(title, as: AXID.Sheet.title)
            SheetSummary(destination: window.sheetDestination, session: session, signer: sheet.signer)
            Divider()
            PhaseContent(sheet: sheet, session: session)
            SheetButtons(window: window, sheet: sheet)
            if case .timestampFailed = sheet.phase {
                Caption(text: Messages.timestampCancelNote(keychain: !sheet.requiresPIN), identifier: nil)
            }
        }
        .padding(20)
        .frame(width: 460)
        // Closed only by its own buttons: never by Escape while signing (a waiting signing can't be cancelled).
        .interactiveDismissDisabled()
    }
}

/// Signer, where, the timestamp server and the new file; one accessibility element with the rows in its label.
private struct SheetSummary: View {
    let destination: SaveDestination
    let session: DocumentSession
    /// The sheet's captured signer, not the live `session.signingIdentity`.
    let signer: SigningIdentity?
    @Environment(AppModel.self) private var app

    private struct Row {
        let label: String
        let value: String
        var note: String?
    }

    var body: some View {
        let rows = rows
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    Text(row.label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.value).fixedSize(horizontal: false, vertical: true)
                        if let note = row.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rows.map { row in
            [row.label + ":", row.value, row.note].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: "\n"))
        .accessibilityIdentifier(AXID.Sheet.summary)
    }

    private var rows: [Row] {
        let placement = session.isVisible
            ? Messages.visibleOnPage(session.effectivePlacement.pageIndex + 1) : Messages.invisible
        let tsa = app.settings.tsaURL
        let host = URL(string: tsa)?.host ?? tsa
        let file: Row
        switch destination {
        case .nextToOriginal:
            let url = OutputNaming.signedURL(for: session.sourceURL, suffix: app.settings.fileSuffix)
            file = Row(label: Messages.summarySaveAs, value: url.lastPathComponent)
        case .chosen(let url):
            file = Row(label: Messages.summarySaveAs, value: url.lastPathComponent,
                       note: Messages.inFolder(url.deletingLastPathComponent().lastPathComponent))
        }
        return [
            Row(label: Messages.summarySigner, value: signer?.subjectCommonName ?? "—"),
            Row(label: Messages.summaryWhere, value: placement),
            // A passive note only; signing stays possible.
            Row(label: Messages.summaryTimestamp, value: app.isOnline ? host : Messages.noNetwork(host)),
            file,
        ]
    }
}

private struct PhaseContent: View {
    @Bindable var sheet: SigningSheetModel
    let session: DocumentSession

    var body: some View {
        switch sheet.phase {
        case .preparing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                if sheet.requiresPIN {
                    Text("Checking the card…").foregroundStyle(.secondary)
                } else {
                    Text(Messages.preparing).foregroundStyle(.secondary)
                }
            }
        case .ready(_, let message) where !sheet.requiresPIN:
            KeychainReady(session: session, message: message)
        case .ready(let hint, let message):
            PINEntry(sheet: sheet, session: session, hint: hint, message: message)
        case .locked:
            NoticeView(notice: Messages.pinBlockedInSheet, identifier: AXID.Sheet.message)
        case .signing:
            VStack(alignment: .leading, spacing: 10) {
                ProgressSteps(stages: sheet.expectedStages, current: sheet.stage, keychain: !sheet.requiresPIN)
                if sheet.stage == nil { Caption(text: Messages.preparing, identifier: nil) }
                // While the card is (about to be) in use.
                if sheet.requiresPIN, sheet.stage == nil || sheet.stage == .signingWithCard {
                    Caption(text: Messages.keepCardIn, identifier: AXID.Sheet.keepCard)
                }
            }
        case .timestampFailed(let detail):
            VStack(alignment: .leading, spacing: 8) {
                NoticeView(notice: Messages.timestampUnavailable(keychain: !sheet.requiresPIN), identifier: AXID.Sheet.message)
                Caption(text: Messages.timestampDetail(host: tsaHost, reason: detail), identifier: AXID.Sheet.details)
            }
        case .failed(let message, _):
            VStack(alignment: .leading, spacing: 8) {
                NoticeView(notice: Messages.notice(for: message, keychain: !sheet.requiresPIN), identifier: AXID.Sheet.message)
                if let technical = Messages.technicalDetail(for: message) {
                    Caption(text: technical, identifier: AXID.Sheet.details)
                }
            }
        case .finished:
            ProgressSteps(stages: sheet.expectedStages, current: sheet.stage, keychain: !sheet.requiresPIN, allDone: true)
        }
    }

    @Environment(AppModel.self) private var app
    private var tsaHost: String { URL(string: app.settings.tsaURL)?.host ?? app.settings.tsaURL }
}

/// `.ready`: one message or attempts warning above the field, the field, and a calm line (or the blocker) under it.
private struct PINEntry: View {
    @Bindable var sheet: SigningSheetModel
    let session: DocumentSession
    let hint: PinAttemptsHint
    let message: SheetMessage?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // A message replaces the attempts warning; it carries its own caution.
            if let message {
                NoticeView(notice: Messages.notice(for: message), identifier: AXID.Sheet.message)
            } else if let warning = Messages.attemptsWarning(hint) {
                NoticeView(notice: warning, identifier: AXID.Sheet.hint)
            }
            HStack(spacing: 10) {
                Text(verbatim: "PIN")
                // The label sits on the left; no placeholder repeats it.
                SecureField(text: $sheet.pin, prompt: Text(verbatim: "")) { Text(verbatim: "PIN") }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .accessibilityIdentifier(AXID.Sheet.pin)
            }
            // "Sign" is off because of a blocker (the card was pulled, say): say which, instead of the calm line.
            if let blocker = session.blockers.first {
                let text = String(localized: Messages.text(for: blocker))
                // A card still being read is a wait, not a problem: grey, like the status lines.
                Text(text).font(.callout)
                    .foregroundStyle(blocker == .cardReading ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                    .fixedSize(horizontal: false, vertical: true)
                    .exposingText(text, as: AXID.Sheet.blocker)
            } else {
                Caption(text: Messages.pinNeverStored, identifier: AXID.Sheet.pinNote)
            }
        }
        .onAppear(perform: focusField)
        .onChange(of: message) { focusField() }
        // SwiftUI may still focus the first text field when the sheet becomes key: on the last attempt the guard
        // undoes any focus the person did not give.
        .background(LastAttemptFocusGuard(active: hint == .finalTry))
    }

    /// The field takes the focus when the sheet opens and after an error, except on the last attempt: a reflexive
    /// Return must not spend it.
    private func focusField() {
        focused = hint != .finalTry
    }
}

/// `.ready` for a keychain certificate: no PIN at all. A message (none after a cancelled macOS dialog), then the
/// blocker that keeps "Sign" off, or the note that macOS may ask for the keychain password.
private struct KeychainReady: View {
    let session: DocumentSession
    let message: SheetMessage?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message {
                NoticeView(notice: Messages.notice(for: message, keychain: true), identifier: AXID.Sheet.message)
            }
            if let blocker = session.blockers.first {
                let text = String(localized: Messages.text(for: blocker))
                Text(text).font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .exposingText(text, as: AXID.Sheet.blocker)
            } else {
                Caption(text: Messages.keychainPasswordNote, identifier: AXID.Sheet.keychainNote)
            }
        }
    }
}

/// On the last attempt: while active, a text field (the PIN field's editor) that becomes first responder in this
/// window before the person has clicked or typed in it is resigned, so the field never takes the focus by itself.
/// A click into the field, or Tab, works as usual.
private struct LastAttemptFocusGuard: NSViewRepresentable {
    let active: Bool

    func makeNSView(context: Context) -> GuardView { GuardView() }

    func updateNSView(_ view: GuardView, context: Context) {
        view.active = active
        view.check()
    }

    final class GuardView: NSView {
        var active = false
        private var personActed = false
        private var observation: NSKeyValueObservation?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            observation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.check() }
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .keyDown]) { [weak self] event in
                if let self, event.window === self.window { self.personActed = true }
                return event
            }
            DispatchQueue.main.async { [weak self] in self?.check() }
        }

        override func removeFromSuperview() {
            stop()
            super.removeFromSuperview()
        }

        func check() {
            guard active, !personActed, let window, window.firstResponder is NSText else { return }
            window.makeFirstResponder(nil)
        }

        /// Also runs when the view leaves its window (the sheet closes), so the monitor never outlives the sheet.
        private func stop() {
            observation = nil
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

/// A message: an icon in its colour, the bold first sentence and the explanation, on a tinted background.
private struct NoticeView: View {
    let notice: Messages.Notice
    let identifier: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: notice.tone.symbol)
                .foregroundStyle(notice.tone.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.title).fontWeight(.semibold)
                if let detail = notice.detail { Text(detail) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(notice.tone.color.opacity(0.14)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([notice.title, notice.detail].compactMap { $0 }.joined(separator: " "))
        .accessibilityIdentifier(identifier)
    }
}

/// A grey line in small type; selectable, so the technical details can be copied.
private struct Caption: View {
    let text: String
    let identifier: String?

    var body: some View {
        let line = Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        if let identifier { line.exposingText(text, as: identifier) } else { line }
    }
}

/// The buttons of each phase; the main one on the right, as the default button.
private struct SheetButtons: View {
    let window: DocumentWindowModel
    let sheet: SigningSheetModel

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            switch sheet.phase {
            case .preparing, .ready, .signing, .finished:
                let entering: Bool = if case .ready = sheet.phase { true } else { sheet.phase == .preparing }
                Button("Cancel") { window.dismissSheet() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(!entering)
                    .accessibilityIdentifier(AXID.Sheet.cancel)
                // On the last attempt "Sign" is not the default button.
                Button("Sign") { Task { await window.sign() } }
                    .keyboardShortcut(isFinalTry ? nil : KeyboardShortcut.defaultAction)
                    .disabled(!sheet.canSign)
                    .accessibilityIdentifier(AXID.Sheet.sign)
            case .locked:
                Button("Close") { window.dismissSheet() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AXID.Sheet.close)
            case .timestampFailed:
                // The card has already signed: only a click discards that signature, never a reflexive Escape.
                Button("Cancel") { window.dismissSheet() }
                    .accessibilityIdentifier(AXID.Sheet.cancel)
                Button("Save Without Timestamp") { Task { await window.continueWithoutTimestamp() } }
                    .accessibilityIdentifier(AXID.Sheet.continueWithout)
                Button("Try Again") { Task { await window.retryTimestamp() } }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AXID.Sheet.retry)
            case .failed(_, canSaveAs: true):
                // The button throws the ready signature away, and says so; no key equivalent, so Escape does
                // nothing here.
                Button("Don't Save") { window.dismissSheet() }
                    .accessibilityIdentifier(AXID.Sheet.dontSave)
                Button("Save As…") { Task { await window.saveAs() } }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AXID.Sheet.saveAs)
            case .failed:
                Button("Close") { window.dismissSheet() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier(AXID.Sheet.close)
            }
        }
    }

    private var isFinalTry: Bool {
        if case .ready(.finalTry, _) = sheet.phase { true } else { false }
    }
}

extension Messages.Notice.Tone {
    var color: Color {
        switch self {
        case .caution: .yellow
        case .warning: .orange
        case .error: .red
        }
    }

    var symbol: String {
        switch self {
        case .caution: "exclamationmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }
}
