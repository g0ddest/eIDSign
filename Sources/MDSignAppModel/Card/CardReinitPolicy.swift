/// When to re-initialize the card driver because macOS sees a card the driver doesn't.
///
/// The Bit4id driver fixes the set of tokens at `C_Initialize`: a process that initialized without a card never sees
/// one inserted later (a removal is seen). So when CryptoTokenKit reports a reader change or a slot that became
/// `validCard`, the driver is finalized and initialized again — first 0.5 s after the event (ctkd probes the card
/// first), then at +2 s and +5 s, each only while the card is still unseen; then nothing until the next event. A
/// re-init never runs while the card is busy (signing, a signing sheet, the monitor paused): the attempt waits and
/// happens afterwards, again only if the card is still unseen. Coming back to the app re-initializes once more when
/// there is no card, at most every 5 s (the fallback when CryptoTokenKit is unavailable).
///
/// Pure: the app feeds it events, the clock, the card state and whether the card is busy, and runs what it returns.
public struct CardReinitPolicy: Sendable {
    public typealias Instant = ContinuousClock.Instant

    public enum Reason: String, Sendable {
        case validCard, slots, activation
    }

    public struct Attempt: Sendable, Equatable {
        public let reason: Reason
        /// 1-based, within the plan of one event.
        public let number: Int

        public init(reason: Reason, number: Int) {
            self.reason = reason
            self.number = number
        }
    }

    /// The wait before each attempt of a plan: 0.5 s after the event, then 2 s and 5 s after it.
    public static let gaps: [Duration] = [.milliseconds(500), .milliseconds(1500), .seconds(3)]
    /// Activation re-inits are at least this far from the previous re-init.
    public static let activationSpacing: Duration = .seconds(5)

    /// How many times one attempt may be handed back by `refused` before it counts as made.
    public static let maxRefusals = 3

    private struct Plan: Sendable {
        var reason: Reason
        var attempt: Int        // the next attempt's number
        var due: Instant
        var refusals = 0        // times attempt number `attempt` was handed back by `refused`
    }

    private var plan: Plan?
    private var lastReinit: Instant?

    public init() {}

    /// When `due` should be asked next; nil when nothing is planned. In the past while an attempt waits for the card
    /// to stop being busy.
    public var nextDue: Instant? { plan?.due }

    /// A state in which macOS may see a card the driver doesn't.
    public static func isUnseen(_ state: CardState) -> Bool {
        switch state {
        case .noCard, .noCertificate, .readError: true
        case .card, .reading, .noDriver, .driverFailed: false
        }
    }

    /// A CryptoTokenKit event (reader list changed, a slot became `validCard`): starts the plan, or starts it again
    /// from this event when one is running, so overlapping events make one plan. The state is judged when an attempt
    /// is due, not now: a card pulled and pushed back quickly may still show as `.card` here.
    public mutating func cardEvent(_ reason: Reason, at now: Instant) {
        plan = Plan(reason: reason, attempt: 1, due: now + Self.gaps[0])
    }

    /// The attempt to run now, if one is due: nil before its time, while `busy` (it stays due), or when the card is
    /// no longer unseen (the plan ends).
    public mutating func due(at now: Instant, state: CardState, busy: Bool) -> Attempt? {
        guard var current = plan, now >= current.due else { return nil }
        guard Self.isUnseen(state) else {
            plan = nil
            return nil
        }
        guard !busy else { return nil }
        let attempt = Attempt(reason: current.reason, number: current.attempt)
        lastReinit = now
        handedOut = (attempt, current.refusals)
        if current.attempt < Self.gaps.count {
            current.due = now + Self.gaps[current.attempt]
            current.attempt += 1
            current.refusals = 0
            plan = current
        } else {
            plan = nil
        }
        return attempt
    }

    /// The attempt `due` returned last, with the refusals it had.
    private var handedOut: (attempt: Attempt, refusals: Int)?

    /// The monitor refused the attempt `due` just returned (a pause came in, the driver changed, it sees the card).
    /// While the card is still unseen, the attempt is due again at once — it waits like a busy one — instead of using
    /// up a slot of the plan; at most `maxRefusals` times. A plan an event started meanwhile is kept.
    public mutating func refused(_ attempt: Attempt, at now: Instant, state: CardState) {
        guard let handed = handedOut, handed.attempt == attempt else { return }
        handedOut = nil
        guard Self.isUnseen(state), handed.refusals < Self.maxRefusals else { return }
        if let current = plan, current.reason != attempt.reason || current.attempt != attempt.number + 1 { return }
        plan = Plan(reason: attempt.reason, attempt: attempt.number, due: now, refusals: handed.refusals + 1)
    }

    /// The app became active: one re-init when there is no card, nothing is busy or planned, and the previous re-init
    /// is at least `activationSpacing` ago.
    public mutating func activation(at now: Instant, state: CardState, busy: Bool) -> Attempt? {
        guard state == .noCard, !busy, plan == nil else { return nil }
        if let lastReinit, now - lastReinit < Self.activationSpacing { return nil }
        lastReinit = now
        return Attempt(reason: .activation, number: 1)
    }

    /// The state's case name, for the log: no labels, paths or names.
    public static func logKind(_ state: CardState) -> String {
        switch state {
        case .noDriver: "noDriver"
        case .driverFailed: "driverFailed"
        case .noCard: "noCard"
        case .reading: "reading"
        case .card: "card"
        case .noCertificate: "noCertificate"
        case .readError: "readError"
        }
    }
}
