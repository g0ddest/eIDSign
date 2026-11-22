import EIDSignAppModel
import SwiftUI

/// One line about the card: a coloured dot, the state text and, for a driver problem, the «Settings…» button.
/// The texts come from `Messages.cardLine`; the start window and the Settings card tab both show this view.
struct CardStatusLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    let identifier: String
    var settingsButtonIdentifier: String?

    var body: some View {
        let line = Messages.cardLine(model.card.state, driver: model.driverChoice, checked: model.cardChecked)
        HStack(spacing: 6) {
            Circle()
                .fill(line.tone.color)
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            Text(line.text)
                .foregroundStyle(line.tone == .pending ? .secondary : .primary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(line.text)
                .accessibilityIdentifier(identifier)
            if line.offersSettings, let settingsButtonIdentifier {
                Text(verbatim: "—").foregroundStyle(.secondary).accessibilityHidden(true)
                Button("Settings…") {
                    model.settingsTab = .card
                    openSettings()
                }
                .buttonStyle(.link)
                .accessibilityIdentifier(settingsButtonIdentifier)
            }
        }
    }
}

extension Messages.Tone {
    var color: Color {
        switch self {
        case .ok: .green
        case .attention: .orange
        case .problem: .red
        case .pending: .gray
        }
    }
}
