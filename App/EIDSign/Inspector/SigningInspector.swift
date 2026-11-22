import EIDSignAppModel
import SwiftUI

/// The right-hand column of the document window, top to bottom: signer, visibility, template, reason and location,
/// the signatures already in the file. The reason «Sign…» is unavailable and the output name sit below, outside the
/// scroll view, so they never scroll away.
struct SigningInspector: View {
    let model: DocumentWindowModel

    var body: some View {
        if let session = model.session {
            // The window's height bounds the column: without it a tall content stretched the whole window content.
            GeometryReader { proxy in
                InspectorContent(session: session)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
        } else {
            Color.clear
        }
    }
}

private struct InspectorContent: View {
    @Bindable var session: DocumentSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SignerSection(session: session)
                // A document that can't be signed has no stamp to set up: only the signer and its signatures stay.
                if session.analysis.issue == nil {
                    VisibilitySection(session: session)
                    // An invisible signature has no picture, so there is no template to choose.
                    if session.isVisible { TemplateGallery(session: session) }
                    ReasonLocationSection(session: session)
                }
                SignaturesList(signatures: session.analysis.existingSignatures)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier(AXID.Inspector.scroll)
        .safeAreaInset(edge: .bottom, spacing: 0) { BottomBlock(session: session) }
    }
}

struct SectionHeader: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }
}

/// A grey line of explanation; the text is also the accessibility label of the element with `identifier`.
struct HintLine: View {
    let text: String
    let identifier: String
    /// Drawn with non-breaking hyphens, so a file name wraps as a whole; the accessibility label keeps the real text.
    var keepsHyphenedWordsWhole = false

    var body: some View {
        Text(keepsHyphenedWordsWhole ? text.replacingOccurrences(of: "-", with: "\u{2011}") : text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .exposingText(text, as: identifier)
            .id(text)
    }
}

/// «Visible / Invisible» and the grey lines under it: how to move the stamp (G10) and why the name is a sample (G9).
private struct VisibilitySection: View {
    @Bindable var session: DocumentSession
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Signature on the page")
            Picker("Signature on the page", selection: $session.isVisible) {
                Text("Visible").tag(true)
                Text("Invisible").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier(AXID.Inspector.visibility)
            // An unsignable document has no stamp to move; and until the first card poll has finished nothing is said
            // about the card (G7), so "no card" does not flash at launch.
            if session.isVisible {
                HintLine(text: String(localized: "Drag the stamp to move it, drag a corner to resize; double-click the page to move it there."),
                         identifier: AXID.Inspector.moveHint)
                if session.signingIdentity == nil, app.cardChecked, !app.card.isReading {
                    HintLine(text: String(localized: "Without a card, the stamp shows a sample name — yours appears once the card is in."),
                             identifier: AXID.Inspector.sampleNameHint)
                }
            }
        }
    }
}

/// An empty field means the template's value, which is also the placeholder; «optional» when the template has none.
private struct ReasonLocationSection: View {
    @Bindable var session: DocumentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Reason", text: $session.reasonOverride, templateValue: session.template?.template.reason,
                  identifier: AXID.Inspector.reason)
            field("Location", text: $session.locationOverride, templateValue: session.template?.template.location,
                  identifier: AXID.Inspector.location)
        }
    }

    private func field(_ title: LocalizedStringKey, text: Binding<String?>, templateValue: String?,
                       identifier: String) -> some View {
        let placeholder = templateValue.flatMap { $0.isEmpty ? nil : $0 } ?? Messages.optionalField
        return VStack(alignment: .leading, spacing: 4) {
            SectionHeader(title)
            TextField(title, text: Binding(get: { text.wrappedValue ?? "" }, set: { text.wrappedValue = $0 }),
                      prompt: Text(verbatim: placeholder))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier(identifier)
        }
    }
}

/// Pinned under the scroll view: the first blocker (grey) and, below it, where the signed file will go.
private struct BottomBlock: View {
    let session: DocumentSession
    @Environment(AppModel.self) private var app

    /// Until the first card poll has finished only a document problem is named: the card blockers would say "insert the
    /// card" for a card that is merely not read yet (G7).
    private var shownBlocker: SignBlocker? {
        guard let first = session.blockers.first else { return nil }
        if case .document = first { return first }
        return app.cardChecked ? first : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let blocker = shownBlocker {
                HintLine(text: String(localized: Messages.text(for: blocker)), identifier: AXID.Inspector.blocker)
            }
            // Nothing will be saved for a document that can't be signed, so no output line next to the reason why.
            if session.analysis.issue == nil {
                HintLine(text: Messages.outputLine(session.outputPreview), identifier: AXID.Inspector.output,
                         keepsHyphenedWordsWhole: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
