import Observation

/// Main-actor mirror of `CardMonitor.state` for the UI.
@MainActor @Observable
public final class CardStatus {
    public private(set) var state: CardState = .noCard

    public init() {}

    /// A just-inserted card whose certificates are still being read.
    public var isReading: Bool {
        if case .reading = state { true } else { false }
    }

    public func apply(_ state: CardState) {
        if self.state != state { self.state = state }
    }
}
