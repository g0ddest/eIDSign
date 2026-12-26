import EIDSignAppModel
import EIDSignCore
import SwiftUI

/// "Signer": a coloured dot, the name and the issuer with the validity, or what is missing (card, driver). With more
/// than one identity on the card, or any identity in the keychain, there is a picker; with keychain identities it is
/// grouped by source under headings. A driver problem offers "Settings…", like the start window.
struct SignerSection: View {
    @Bindable var session: DocumentSession
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let status = Messages.signerStatus(app.card.state, driver: app.driverChoice, checked: app.cardChecked,
                                           identity: session.signingIdentity)
        let label = [status.title, status.detail, status.technical].compactMap { $0 }.joined(separator: " ")
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Signer")
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(status.tone.color)
                    .frame(width: 9, height: 9)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.title).fontWeight(.semibold)
                    if let detail = status.detail { Text(detail).foregroundStyle(.secondary) }
                    if let technical = status.technical { Text(technical).font(.caption).foregroundStyle(.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(status.tone == .pending ? .secondary : .primary)
                .exposingText(label, as: AXID.Inspector.signer)
                .id(label)
            }
            if status.offersSettings {
                Button("Settings…") {
                    app.settingsTab = .card
                    openSettings()
                }
                .buttonStyle(.link)
                .accessibilityIdentifier(AXID.Inspector.openSettings)
            }
            if !session.keychainIdentities.isEmpty || session.cardIdentities.count > 1 { picker }
        }
    }

    /// Shown even without a signer: a keychain identity is never chosen by default, so with no card the picker offers
    /// "Choose a signer" until the person picks one.
    private var picker: some View {
        Picker("Signer", selection: Binding(get: { session.signingIdentity?.id ?? "" },
                                            set: { if !$0.isEmpty { session.selectedIdentityID = $0 } })) {
            if session.signingIdentity == nil {
                Text(Messages.chooseSigner).tag("")
            }
            if session.keychainIdentities.isEmpty {
                items(session.cardIdentities)     // card only: a plain list, as before keychain identities existed
            } else {
                group(Messages.cardIdentitiesHeading, session.cardIdentities)
                group(Messages.keychainIdentitiesHeading, session.keychainIdentities)
            }
        }
        .labelsHidden()
        .accessibilityIdentifier(AXID.Inspector.identityPicker)
    }

    private func items(_ identities: [SigningIdentity]) -> some View {
        ForEach(identities) { Text($0.subjectCommonName).tag($0.id) }
    }

    /// A group with its heading; none for a source without identities.
    @ViewBuilder private func group(_ heading: String, _ identities: [SigningIdentity]) -> some View {
        if !identities.isEmpty {
            Section(heading) { items(identities) }
        }
    }
}
