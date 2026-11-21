/// A FIFO async lock: one signing at a time in the whole app. The monitor's pause is only a counter, so without
/// this two sheets could both read COUNT_LOW before either logs in, and the FINAL_TRY check would see stale flags.
public actor SigningGate {
    public static let shared = SigningGate()

    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Hands the lock to the longest waiter, or frees it.
    public func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
