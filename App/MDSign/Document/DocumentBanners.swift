import MDSignAppModel
import SwiftUI

/// Above the page: a red banner for a document that cannot be signed (no stamp, «Подписать…» disabled), grey lines for
/// existing signatures and PDF/A-1, and "Checking the document…" until the analysis is ready.
struct DocumentBanners: View {
    let model: DocumentWindowModel
    let openAnother: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let session = model.session {
                if let issue = session.analysis.issue { IssueBanner(issue: issue, openAnother: openAnother) }
                let signatures = session.analysis.existingSignatures.count
                if signatures > 0 { InfoStrip(text: Messages.existingSignatures(signatures), identifier: AXID.Doc.signaturesHint) }
                if session.analysis.isPDFA1 { InfoStrip(text: Messages.pdfaNote, identifier: AXID.Doc.pdfaNote) }
            } else {
                InfoStrip(text: Messages.checkingDocument, identifier: nil)
            }
        }
    }
}

private struct IssueBanner: View {
    let issue: DocumentIssue
    let openAnother: () -> Void

    var body: some View {
        let text = Messages.issueText(issue)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.octagon.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(text.title).fontWeight(.semibold)
                Text(text.detail).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(AXID.Doc.issueBanner)
            Button(Messages.openAnother, action: openAnother)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.red.opacity(0.14))
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct InfoStrip: View {
    let text: String
    let identifier: String?

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityIdentifier(identifier ?? AXID.Doc.checking)
    }
}
