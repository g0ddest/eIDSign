import CryptoTokenKit
import Foundation
import os

/// Watches the smart-card readers macOS knows (CryptoTokenKit) and reports a change of the reader list and a slot that
/// became `validCard`. Read-only: it reads slot names and each slot's `state` only — it never makes a `TKSmartCard`,
/// never begins a session and never sends an APDU, so it cannot interfere with the card or the driver.
///
/// A light poll (0.5 s) of the slot states rather than KVO: everything stays on the main actor. The first look at
/// the readers is the baseline: a card already in at launch is no event (the first driver load sees it).
@MainActor
final class CardPresenceWatcher {
    enum Event {
        case slotsChanged
        case slotBecameValid
    }

    private static let interval: TimeInterval = 0.5
    private static let log = Logger(subsystem: "md.mdsign", category: "card")

    private let onEvent: @MainActor (Event) -> Void
    private var manager: TKSmartCardSlotManager?
    private var timer: Timer?
    private var names: Set<String>?                 // nil until the first look
    private var slots: [String: TKSmartCardSlot] = [:]
    private var requested: Set<String> = []         // asked for, the reply not yet in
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
        let current = Set(manager.slotNames)
        let firstLook = names == nil
        if let names, names != current { onEvent(.slotsChanged) }
        names = current
        for gone in slots.keys where !current.contains(gone) {
            slots[gone] = nil
            states[gone] = nil
        }
        for name in current where slots[name] == nil && !requested.contains(name) {
            requested.insert(name)
            // Only the slot object; a slot is never asked for a card (no makeSmartCard, no session).
            manager.getSlot(withName: name) { [weak self] slot in
                let box = SlotBox(slot)
                Task { @MainActor in self?.arrived(name, box.slot) }
            }
        }
        var becameValid = false
        for (name, slot) in slots {
            let state = slot.state
            let previous = states.updateValue(state, forKey: name)
            if state == .validCard, let previous, previous != .validCard { becameValid = true }
        }
        if becameValid, !firstLook { onEvent(.slotBecameValid) }
    }

    /// A slot's first state is its baseline: a reader plugged in later is reported as `.slotsChanged` already.
    private func arrived(_ name: String, _ slot: TKSmartCardSlot?) {
        requested.remove(name)
        guard let slot, names?.contains(name) == true else { return }
        slots[name] = slot
        states[name] = slot.state
    }
}

/// Carries the reply's slot to the main actor; the slot is only read there.
private struct SlotBox: @unchecked Sendable {
    let slot: TKSmartCardSlot?
    init(_ slot: TKSmartCardSlot?) { self.slot = slot }
}
