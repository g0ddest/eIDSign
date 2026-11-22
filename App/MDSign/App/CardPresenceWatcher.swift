import CryptoTokenKit
import Foundation
import os

/// Watches the smart-card readers macOS knows (CryptoTokenKit) and reports a reader that appeared and a slot that
/// became `validCard` (an unplugged reader is no event: the driver sees a removal by itself). Read-only: it reads slot names and each slot's `state` only — it never makes a `TKSmartCard`,
/// never begins a session and never sends an APDU, so it cannot interfere with the card or the driver.
///
/// A light poll (0.5 s) of the slot states rather than KVO: everything stays on the main actor. The readers of the
/// first look are the baseline: a card already in at launch is no event (the first driver load sees it). A slot that
/// turns `.missing` is dropped and fetched again while its name is listed, so a quickly replugged reader is seen; a
/// slot fetched again (not part of the baseline) that already holds a valid card reports it.
@MainActor
final class CardPresenceWatcher {
    enum Event {
        case slotsChanged
        case slotBecameValid
    }

    private static let interval: TimeInterval = 0.5
    /// After a nil reply for a listed name, it is not asked for again before this.
    private static let nilReplyBackoff: Duration = .seconds(5)
    /// After a slot turned `.missing`, it is fetched again no sooner than this.
    private static let missingBackoff: Duration = .seconds(1)
    private static let log = Logger(subsystem: "md.eidsign", category: "card")

    private let onEvent: @MainActor (Event) -> Void
    private var manager: TKSmartCardSlotManager?
    private var timer: Timer?
    private var names: Set<String>?                 // nil until the first look
    private var slots: [String: TKSmartCardSlot] = [:]
    private var requested: Set<String> = []         // asked for, the reply not yet in
    private var baselinePending: Set<String> = []   // asked for at the first look: their first state is the baseline
    private var notBefore: [String: ContinuousClock.Instant] = [:]   // backoff per name
    private var states: [String: TKSmartCardSlot.State] = [:]

    init(onEvent: @escaping @MainActor (Event) -> Void) {
        self.onEvent = onEvent
    }

    /// Whether CryptoTokenKit is available (the smart-card entitlement is present); without it the app relies on the
    /// activation fallback.
    @discardableResult
    func start() -> Bool {
        guard timer == nil else { return true }
        guard let manager = TKSmartCardSlotManager.default else {
            Self.log.info("card watcher: smart card slot manager unavailable, activation fallback only")
            return false
        }
        self.manager = manager
        Self.log.info("card watcher: started")
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        tick()
        return true
    }

    private func tick() {
        guard let manager else { return }
        let now = ContinuousClock.now
        let current = Set(manager.slotNames)
        let firstLook = names == nil
        if let names, !current.subtracting(names).isEmpty { onEvent(.slotsChanged) }   // added only
        names = current
        for gone in Set(slots.keys).union(notBefore.keys) where !current.contains(gone) {
            slots[gone] = nil
            states[gone] = nil
            notBefore[gone] = nil
        }
        var becameValid = false
        for (name, slot) in slots {
            let state = slot.state
            if state == .missing {                      // the reader went away: fetch the slot again later
                slots[name] = nil
                states[name] = nil
                notBefore[name] = now + Self.missingBackoff
                continue
            }
            let previous = states.updateValue(state, forKey: name)
            if state == .validCard, let previous, previous != .validCard { becameValid = true }
        }
        if becameValid { onEvent(.slotBecameValid) }
        for name in current where slots[name] == nil && !requested.contains(name) {
            if let wait = notBefore[name], now < wait { continue }
            notBefore[name] = nil
            requested.insert(name)
            if firstLook { baselinePending.insert(name) }
            // Only the slot object; a slot is never asked for a card (no makeSmartCard, no session).
            manager.getSlot(withName: name) { [weak self] slot in
                let box = SlotBox(slot)
                Task { @MainActor in self?.arrived(name, box.slot) }
            }
        }
    }

    /// The first state of a slot of the first look is its baseline. A slot fetched later (a reader plugged in or
    /// replugged) that already holds a valid card reports it: its insertion may have come before the fetch.
    private func arrived(_ name: String, _ slot: TKSmartCardSlot?) {
        requested.remove(name)
        let baseline = baselinePending.remove(name) != nil
        guard names?.contains(name) == true else { return }
        guard let slot else {
            notBefore[name] = .now + Self.nilReplyBackoff
            return
        }
        let state = slot.state
        guard state != .missing else {
            notBefore[name] = .now + Self.missingBackoff
            return
        }
        slots[name] = slot
        states[name] = state
        if !baseline, state == .validCard { onEvent(.slotBecameValid) }
    }
}

/// Carries the reply's slot to the main actor; the slot is only read there.
private struct SlotBox: @unchecked Sendable {
    let slot: TKSmartCardSlot?
    init(_ slot: TKSmartCardSlot?) { self.slot = slot }
}
