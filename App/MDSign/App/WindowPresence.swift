import Observation

/// Which kinds of windows are open. `allWindows` falling to 0 pauses the card poll; the poll runs only while a window is open.
@MainActor @Observable
final class WindowPresence {
    enum Kind: Hashable { case start, document, editor, settings }

    private var counts: [Kind: Int] = [:]

    var documentWindows: Int { counts[.document, default: 0] }
    var allWindows: Int { counts.values.reduce(0, +) }

    func appeared(_ kind: Kind) {
        counts[kind, default: 0] += 1
    }

    func disappeared(_ kind: Kind) {
        counts[kind] = max(0, counts[kind, default: 0] - 1)
    }
}
