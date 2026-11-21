import MDSignAppModel
import SwiftUI

/// The first window. The drop zone and the file button arrive with the document tasks; for now it shows the card status.
struct StartWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let state = model.card.state
        VStack(spacing: 12) {
            Text(Messages.cardStatus(state, driver: model.driverChoice, checked: model.cardChecked))
                .foregroundStyle(.secondary)
                .accessibilityIdentifier(AXID.Start.cardStatus)
            if Messages.isDriverProblem(state) {
                Button("Settings…") {
                    model.settingsTab = .card
                    openSettings()
                }
                .accessibilityIdentifier(AXID.Start.openSettings)
            }
        }
        .padding(40)
        .frame(minWidth: 480, minHeight: 320)
        .background(WindowIdentifier(AXID.Start.window))
        .onAppear { model.presence.appeared(.start) }
        .onDisappear { model.presence.disappeared(.start) }
    }
}
