import Observation

/// Main-actor mirror of `CardMonitor.state` for the UI.
@MainActor @Observable
public final class CardStatus {
    public private(set) var state: CardState = .noCard

    public init() {}

    public func apply(_ state: CardState) {
        if self.state != state { self.state = state }
    }
}
