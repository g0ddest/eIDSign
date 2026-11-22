import EIDSignAppModel
import SwiftUI

enum SettingsTab: Hashable { case general, signing, card }

/// The Settings window (spec UI §6): General, Signing and Card tabs. The selected tab lives in `AppModel.settingsTab`,
/// so «Settings…» links elsewhere in the app can open the window on the right one.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var app = model
        TabView(selection: $app.settingsTab) {
            GeneralTab(settings: model.settings, launchLanguage: model.launchLanguage)
                .frame(height: 300)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            SigningTab(settings: model.settings)
                .frame(height: 400)
                .tabItem { Label("Signature", systemImage: "signature") }
                .tag(SettingsTab.signing)
            CardTab()
                .frame(height: 430)
                .tabItem { Label("Card", systemImage: "creditcard") }
                .tag(SettingsTab.card)
        }
        .scenePadding()
        .frame(width: 560)  // the window follows the selected tab's height
        .background(WindowAnchor(kind: .settings, presence: model.presence, identifier: AXID.Settings.window))
    }
}

/// A text field that edits a draft held by the caller: the value is saved on Return or when the field loses focus, and
/// only if it is valid (`AppSettings` itself reverts an invalid value, so a field bound to it directly couldn't be
/// edited). While the draft is invalid the red error (guidance O7) shows under the field and the saved value stays as
/// it was. The error belongs to this view, and once shown it leaves the layout only when a value is saved: a row that
/// disappears while the person is typing makes the form take the focus from the field.
struct DraftField: View {
    @Binding var draft: String
    let identifier: String
    let errorIdentifier: String
    let errorText: String
    /// The saved value.
    let saved: String
    /// Whether the draft may be saved.
    let isValid: (String) -> Bool
    /// Saves the (trimmed) draft.
    let commit: (String) -> Void

    @FocusState private var focused: Bool
    /// The error row is in the layout: set when the draft turns invalid, cleared by a save.
    @State private var errorShown = false

    var body: some View {
        let valid = isValid(draft)
        VStack(alignment: .leading, spacing: 4) {
            TextField("", text: $draft)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .focused($focused)
                .onSubmit(save)
                .accessibilityIdentifier(identifier)
            if errorShown {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(valid ? 0 : 1)
                    .exposingText(errorText, as: errorIdentifier)
                    .accessibilityHidden(valid)
            }
        }
        .onAppear { draft = saved }
        .onChange(of: draft) { _, value in if !isValid(value) { errorShown = true } }
        .onChange(of: focused) { _, isFocused in if !isFocused { save() } }
        .onChange(of: saved) { _, value in if !focused, isValid(draft) { draft = value } }
        .onDisappear(perform: save)
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValid(trimmed) else {
            errorShown = true
            return
        }
        commit(trimmed)
        draft = trimmed
        errorShown = false
    }
}
