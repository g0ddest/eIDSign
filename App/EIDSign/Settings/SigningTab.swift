import EIDSignAppModel
import SwiftUI

/// "Signing": the timestamp server, what long-term validation adds, what to do when the server doesn't answer, and
/// which keychain certificates the signer picker offers.
struct SigningTab: View {
    @Bindable var settings: AppSettings
    @State private var tsaDraft: String

    init(settings: AppSettings) {
        self.settings = settings
        _tsaDraft = State(initialValue: settings.tsaURL)
    }

    var body: some View {
        Form {
            Section("Timestamp server") {
                HStack(alignment: .top, spacing: 8) {
                    DraftField(draft: $tsaDraft, identifier: AXID.Settings.tsa, errorIdentifier: AXID.Settings.tsaError,
                               errorText: String(localized: "Enter an address like http://… or https://…"),
                               saved: settings.tsaURL, isValid: AppSettings.isValidTSA,
                               commit: { settings.tsaURL = $0 })
                    Button("Default") {
                        settings.tsaURL = AppSettings.defaultTSA
                        tsaDraft = AppSettings.defaultTSA
                    }
                    .disabled(settings.tsaURL == AppSettings.defaultTSA && tsaDraft == AppSettings.defaultTSA)
                    .accessibilityIdentifier(AXID.Settings.tsaDefault)
                }
            }
            Section("Long-term validation") {
                Toggle("Add OCSP responses", isOn: $settings.includeOCSP)
                    .accessibilityIdentifier(AXID.Settings.ocsp)
                Toggle("Add revocation lists (CRL)", isOn: $settings.includeCRLs)
                    .accessibilityIdentifier(AXID.Settings.crl)
                Text("≈ +120 KB to the file")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("If the timestamp server is unavailable", selection: $settings.timestampFailurePolicy) {
                    ForEach(TimestampFailurePolicy.allCases, id: \.self) { Text(Messages.timestampPolicyName($0)).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .accessibilityIdentifier(AXID.Settings.tsaPolicy)
            }
            Section("Keychain") {
                Toggle("Show all keychain certificates", isOn: $settings.showAllKeychainCertificates)
                    .accessibilityIdentifier(AXID.Settings.showAllKeychain)
                Text("By default, certificates not meant for signing documents (developer, iCloud and similar) are hidden.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}
