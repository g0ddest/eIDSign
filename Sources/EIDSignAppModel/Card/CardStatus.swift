import Observation

/// Main-actor mirror of `CardMonitor.state` for the UI.
@MainActor @Observable
public final class CardStatus {
    public private(set) var state: CardState = .noCard
    /// The revision of `state`; the monitor's initial `.noCard` is revision 0.
    @ObservationIgnored private var revision = 0

    public init() {}

    /// A change from the monitor; one older than the state shown (a task that ran late) is dropped.
    public func apply(_ change: CardStateRevision) {
        guard change.revision >= revision else { return }
        revision = change.revision
        if state != change.state { state = change.state }
    }

    /// A just-inserted card whose certificates are still being read.
    public var isReading: Bool {
        if case .reading = state { true } else { false }
    }

    /// A state without a revision (tests): taken as the newest.
    public func apply(_ state: CardState) {
        apply(CardStateRevision(state: state, revision: revision + 1))
    }
}
