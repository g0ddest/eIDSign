import SwiftUI

/// Stub; the tabs arrive with the settings task.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Text(verbatim: "MDSign")
            .frame(width: 420, height: 240)
            .onAppear { model.presence.appeared(.settings) }
            .onDisappear { model.presence.disappeared(.settings) }
    }
}

enum SettingsTab: Hashable { case general, signing, card }
