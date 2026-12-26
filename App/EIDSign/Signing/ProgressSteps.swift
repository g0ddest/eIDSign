import EIDSignCore
import SwiftUI

/// The steps of a signing run: finished ones with a check mark, the current one with a spinner, the rest
/// dimmed. `keychain`: the signer is a keychain certificate (the first step names the certificate, not the card).
/// `allDone` marks every step finished (the outcome is known).
struct ProgressSteps: View {
    let stages: [SigningStage]
    let current: SigningStage?
    var keychain = false
    var allDone = false

    private enum StepState { case done, running, pending }

    var body: some View {
        let titles = stages.map { Messages.stageTitle($0, keychain: keychain) }
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(stages.enumerated()), id: \.offset) { index, _ in
                let state = state(of: index)
                HStack(spacing: 8) {
                    marker(for: state).frame(width: 16, height: 16)
                    Text(titles[index]).foregroundStyle(state == .pending ? .secondary : .primary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // One line per step with its state, in the label: SwiftUI did not expose an accessibility value on this element.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(stages.indices.map { spoken(titles[$0], state(of: $0)) }.joined(separator: "\n"))
        .accessibilityIdentifier(AXID.Sheet.progress)
    }

    private func spoken(_ title: String, _ state: StepState) -> String {
        switch state {
        case .done: Messages.stepDone(title)
        case .running: Messages.stepRunning(title)
        case .pending: Messages.stepWaiting(title)
        }
    }

    private func state(of index: Int) -> StepState {
        if allDone { return .done }
        guard let current, let position = stages.firstIndex(of: current) else { return .pending }
        if index < position { return .done }
        return index == position ? .running : .pending
    }

    @ViewBuilder private func marker(for state: StepState) -> some View {
        switch state {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .running: ProgressView().controlSize(.small)
        case .pending: Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }
}
