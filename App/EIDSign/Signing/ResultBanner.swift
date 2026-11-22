import AppKit
import EIDSignAppModel
import SwiftUI

/// Result mode's banner above the page (spec UI §4, guidance L1–L3, TS2): green when the signature has its timestamp
/// and long-term validation, yellow with the reason otherwise; «Показать в Finder», «Добавить подпись» (only in the
/// signed file's own window, ruling A47) and «Подписать другой…». Under it, A10's note when the stamp sits on a rotated
/// page, where macOS doesn't show it everywhere.
struct ResultBanner: View {
    let outcome: SigningOutcome
    let details: ResultDetails
    /// nil: no «Добавить подпись» (the window shows the result of another file).
    let addSignature: (() -> Void)?
    let signAnother: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let text = Messages.resultText(outcome, details: details)
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                if !text.isClean {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    // No fixedSize here: in an early narrow layout pass it made the banner tall enough to push the
                    // whole column above the window (as with DocumentBanners).
                    VStack(alignment: .leading, spacing: 2) {
                        Text(text.title).fontWeight(.semibold)
                        Text(text.detail).foregroundStyle(.secondary)
                    }
                    .exposingText(text.accessibilityText, as: AXID.Result.banner)
                    if text.offersSettings {
                        Button("Settings…") {
                            app.settingsTab = .signing
                            openSettings()
                        }
                        .buttonStyle(.link)
                        .accessibilityIdentifier(AXID.Result.openSettings)
                    }
                    if !text.diagnostics.isEmpty {
                        DisclosureGroup("Details") {
                            Text(text.diagnostics.joined(separator: "\n"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([outcome.savedURL]) }
                    .accessibilityIdentifier(AXID.Result.reveal)
                if let addSignature {
                    Button("Add Signature", action: addSignature)
                        .accessibilityIdentifier(AXID.Result.addSignature)
                }
                Button("Sign Another…", action: signAnother)
                    .accessibilityIdentifier(AXID.Result.signAnother)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background((text.isClean ? Color.green : Color.yellow).opacity(0.16))
            .overlay(alignment: .bottom) { Divider() }
            if details.stampPage != nil, details.stampPageRotated {
                RotatedPageNote()
            }
        }
    }
}

/// A10: the stamp is in the file, but PDFKit's offscreen drawing (thumbnails, Quick Look) leaves widgets on rotated
/// pages out; the page view itself draws it.
private struct RotatedPageNote: View {
    var body: some View {
        let text = Messages.rotatedPageNote
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .exposingText(text, as: AXID.Result.rotatedNote)
    }
}
