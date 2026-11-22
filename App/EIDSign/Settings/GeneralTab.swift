import EIDSignAppModel
import SwiftUI

/// «General»: interface language, where the signed copy goes and how it is named.
struct GeneralTab: View {
    @Bindable var settings: AppSettings
    /// The choice this run started with: the note about the restart shows once the choice differs from it.
    let launchLanguage: InterfaceLanguage
    @State private var suffixDraft: String

    init(settings: AppSettings, launchLanguage: InterfaceLanguage) {
        self.settings = settings
        self.launchLanguage = launchLanguage
        _suffixDraft = State(initialValue: settings.fileSuffix)
    }

    var body: some View {
        Form {
            Section {
                Picker("Language", selection: $settings.language) {
                    ForEach(InterfaceLanguage.allCases, id: \.self) { Text(Messages.languageName($0)).tag($0) }
                }
                .accessibilityIdentifier(AXID.Settings.language)
                if launchLanguage != settings.language {
                    let note = String(localized: "The language changes after eIDSign restarts")
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .exposingText(note, as: AXID.Settings.restartNote)
                }
            }
            Section {
                Picker("Save signed copy", selection: $settings.saveLocation) {
                    ForEach(SaveLocation.allCases, id: \.self) { Text(Messages.saveLocationName($0)).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .accessibilityIdentifier(AXID.Settings.saveLocation)
                LabeledContent("File name suffix") {
                    DraftField(draft: $suffixDraft, identifier: AXID.Settings.suffix,
                               errorIdentifier: AXID.Settings.suffixError,
                               errorText: String(localized: "The suffix can't be empty or contain “/” or “:”."),
                               saved: settings.fileSuffix, isValid: AppSettings.isValidSuffix,
                               commit: { settings.fileSuffix = $0 })
                        .frame(width: 260)
                }
                Text(Messages.suffixExample(exampleSuffix))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// The example follows the field while the value is valid, and the saved suffix otherwise.
    private var exampleSuffix: String {
        let trimmed = suffixDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppSettings.isValidSuffix(trimmed) ? trimmed : settings.fileSuffix
    }
}
