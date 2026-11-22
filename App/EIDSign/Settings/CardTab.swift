import AppKit
import EIDSignAppModel
import EIDSignCore
import SwiftUI
import UniformTypeIdentifiers

/// «Card»: where the driver comes from (with a file chooser) and what is in the reader. Everything shown here is read
/// from the same observable `AppModel` values as the rest of the app; the tab starts no card calls of its own.
/// Card safety: choosing a file only stores its path; `AppModel` loads it the way it loads any chosen driver.
struct CardTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let kind = CardStateKind.classify(model.card.state, driver: model.driverChoice, checked: model.cardChecked)
        let overridden = model.environment.driverOverride != nil
        Form {
            Section("Card driver") { driverSection(kind: kind, overridden: overridden) }
            Section("Card") { cardSection(kind: kind) }
        }
        .formStyle(.grouped)
    }

    // MARK: Driver

    @ViewBuilder
    private func driverSection(kind: CardStateKind, overridden: Bool) -> some View {
        let driver = Messages.driverDescription(model.driverChoice, kind: kind, overridden: overridden)
        VStack(alignment: .leading, spacing: 4) {
            if let path = driver.path {
                Text(path)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            if let state = driver.state {
                HStack(spacing: 6) {
                    Circle().fill(driver.tone.color).frame(width: 9, height: 9).accessibilityHidden(true)
                    Text(state).fontWeight(.semibold)
                }
            }
            if let explanation = driver.explanation {
                Text(explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let note = driver.overrideNote {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .exposingText(driver.accessibilityText, as: AXID.Settings.driverPath)
        HStack {
            Button("Choose…", action: chooseDriver)
                .accessibilityIdentifier(AXID.Settings.chooseDriver)
            Button("Automatic") { model.settings.driverPath = nil }
                .disabled(model.settings.driverPath == nil)
                .accessibilityIdentifier(AXID.Settings.autoDriver)
        }
        .disabled(overridden)
    }

    private func chooseDriver() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose the card driver file")
        panel.prompt = String(localized: "Choose")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["dylib", "so"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.settings.driverPath = url.path
    }

    // MARK: Card

    @ViewBuilder
    private func cardSection(kind: CardStateKind) -> some View {
        let info = kind.cardInfo
        let identity = info.flatMap { SigningIdentity.preferred($0.identities) }
        LabeledContent("Reader") {
            Text(info?.readerName ?? dash).exposingText(info?.readerName ?? dash, as: AXID.Settings.reader)
        }
        LabeledContent("Card") {
            let token = tokenLine(kind: kind)
            Text(token).exposingText(token, as: AXID.Settings.cardState)
        }
        LabeledContent("Signer") {
            if let identity {
                let line = Messages.signerLine(identity)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(line.name)
                    Text(line.detail).font(.caption).foregroundStyle(.secondary)
                }
                .exposingText("\(line.name) · \(line.detail)", as: AXID.Settings.signer)
            } else {
                Text(dash).exposingText(dash, as: AXID.Settings.signer)
            }
        }
        LabeledContent("PIN") {
            if let info {
                let state = Messages.pinState(info)
                HStack(spacing: 6) {
                    Circle().fill(Messages.pinStateTone(info).color).frame(width: 9, height: 9).accessibilityHidden(true)
                    Text(state)
                }
                .exposingText(state, as: AXID.Settings.pinState)
            } else {
                Text(dash).exposingText(dash, as: AXID.Settings.pinState)
            }
        }
        CardStatusLine(identifier: AXID.Settings.cardLine)
    }

    private let dash = "—"

    private func tokenLine(kind: CardStateKind) -> String {
        if let info = kind.cardInfo { return Messages.tokenLine(label: info.tokenLabel, model: info.tokenModel) }
        if case .noCertificate(let label) = model.card.state, case .noCertificate = kind { return label }
        if case .reading(let label) = model.card.state, case .reading = kind { return label }
        return dash
    }
}
