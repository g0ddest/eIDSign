import AppKit
import EIDSignAppModel
import EIDSignCore
import EIDSignStamp
import Network
import Observation
import Foundation
import os

/// What is being signed right now; the signing flow updates it, and quitting consults it.
@MainActor @Observable
final class SigningActivity {
    /// Signings between the PIN being sent and the outcome being known.
    var activeSignings = 0
    /// Signed files that exist only in memory (timestamp failed, saving failed).
    var unsavedResults = 0
    /// Windows whose signing sheet is starting or shown: the sheet holds the card's provider, which keeps the driver
    /// initialized. Weak, so a window that goes away drops out by itself.
    @ObservationIgnored private let sheetWindows = NSHashTable<AnyObject>.weakObjects()

    /// Called when the last sheet went away (through `setSheet`).
    @ObservationIgnored var onSheetsClosed: (@MainActor () -> Void)?

    func setSheet(_ shown: Bool, for window: AnyObject) {
        let had = hasSheet
        if shown { sheetWindows.add(window) } else { sheetWindows.remove(window) }
        if had, !hasSheet { onSheetsClosed?() }
    }

    var hasSheet: Bool { !sheetWindows.allObjects.isEmpty }
}

/// Wires the package into the app: settings, templates, card monitor, keychain identities, window presence.
@MainActor @Observable
final class AppModel {
    let environment: AppEnvironment
    let defaults: UserDefaults
    let settings: AppSettings
    let library: TemplateLibrary
    let monitor: CardMonitor
    let card: CardStatus
    /// Identities from the macOS Keychain (`EIDSIGN_KEYCHAIN` in DEBUG builds: one keychain file only).
    let keychain: KeychainCertificates
    /// Signs with a keychain identity; also the source of `keychain`.
    let keychainProvider: KeychainProvider
    let presence: WindowPresence
    let editorRoute: EditorRoute
    /// The only HTTP client of the app; every signing service gets this one.
    let http: any HTTPClient = URLSessionHTTPClient()
    let signingActivity = SigningActivity()

    var settingsTab: SettingsTab = .general
    /// The language choice this run started with; the interface keeps showing it until the next launch.
    let launchLanguage: InterfaceLanguage
    /// Computed by `start()`; tells "not found" from "chosen file is missing".
    private(set) var driverChoice: DriverChoice = .notFound
    /// False until the first card poll after (re)choosing the driver has finished: the UI says "Checking the card…".
    private(set) var cardChecked = false
    /// Passive network status for the signing summary.
    private(set) var isOnline = true

    @ObservationIgnored private var driverGeneration = 0
    @ObservationIgnored private var presenceChain: Task<Void, Never>?
    @ObservationIgnored private var polling = true      // not paused for lack of windows
    @ObservationIgnored private var started = false
    @ObservationIgnored private var pendingOpenAtLaunch: URL?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var cardWatcher: CardPresenceWatcher?
    @ObservationIgnored private var reinitPolicy = CardReinitPolicy()
    @ObservationIgnored private var reinitTimer: Task<Void, Never>?
    @ObservationIgnored private var reinitRunning = false
    /// The provider's copy of `settings.showAllKeychainCertificates`: the provider reads it off the main actor.
    @ObservationIgnored private let showAllKeychain: OSAllocatedUnfairLock<Bool>
    /// Keychain reads run one after another, so the last one (with the latest setting) is the one that stays.
    @ObservationIgnored private var keychainRefresh: Task<Void, Never>?

    init(environment: AppEnvironment) {
        self.environment = environment
        pendingOpenAtLaunch = environment.openAtLaunch
        let suiteDefaults = environment.defaultsSuite.flatMap { UserDefaults(suiteName: $0) }
        defaults = suiteDefaults ?? .standard
        #if DEBUG
        // A test run (its own suite) never writes AppleLanguages to the app's real domain.
        settings = AppSettings(defaults: defaults, languageDefaults: suiteDefaults ?? .standard)
        #else
        settings = AppSettings(defaults: defaults, languageDefaults: .standard)
        #endif
        if environment.resetState {
            settings.reset()
            try? FileManager.default.removeItem(at: environment.appSupportDirectory)
        }
        launchLanguage = settings.language
        let store = TemplateStore(directory: environment.templatesDirectory)
        _ = try? store.seedIfNeeded()
        library = TemplateLibrary(store: store)
        if let tsa = environment.initialTSAURL { settings.tsaURL = tsa }

        let status = CardStatus()
        card = status
        #if DEBUG
        let overlay = environment.tokenFlagsOverlay
        #endif
        monitor = CardMonitor(
            makeBackend: { path in
                let backend = try PKCS11CardBackend(libraryPath: path)
                #if DEBUG
                return overlay == 0 ? backend : TokenFlagsOverlayBackend(base: backend, extraFlags: overlay)
                #else
                return backend
                #endif
            },
            onChange: { change in Task { @MainActor in status.apply(change) } })   // out-of-order tasks: revisions
        let showAll = OSAllocatedUnfairLock(initialState: settings.showAllKeychainCertificates)
        showAllKeychain = showAll
        let provider = KeychainProvider(source: SystemKeychainSource(keychainFile: environment.keychainFile),
                                        showAll: { showAll.withLock { $0 } })
        keychainProvider = provider
        keychain = KeychainCertificates(load: { try await provider.identities() })
        presence = WindowPresence()
        editorRoute = EditorRoute()
    }

    static func fromProcess() -> AppModel {
        #if DEBUG
        let debugBuild = true
        #else
        let debugBuild = false
        #endif
        return AppModel(environment: .resolve(environment: ProcessInfo.processInfo.environment, debugBuild: debugBuild,
                                              home: FileManager.default.homeDirectoryForCurrentUser))
    }

    /// The file to open at launch (EIDSIGN_OPEN), handed out once per app run.
    func takeOpenAtLaunch() -> URL? {
        defer { pendingOpenAtLaunch = nil }
        return pendingOpenAtLaunch
    }

    func start() {
        guard !started else { return }
        started = true
        observeDriverPath()
        observeWindowPresence()
        observeActivation()
        observeNetwork()
        watchCardPresence()
        observeKeychainSetting()
        refreshKeychain()
        Task {
            await applyDriver(force: true)
            await monitor.run()
        }
    }

    // MARK: Driver

    /// Resolves the driver and hands it to the monitor. Nothing happens when the choice is unchanged, unless forced.
    private func applyDriver(force: Bool) async {
        let choice = DriverResolution.resolve(
            environment: environment, userPath: settings.driverPath,
            fileExists: { FileManager.default.fileExists(atPath: $0) }, locator: DriverLocator.firstAvailable)
        let changed = choice != driverChoice
        guard changed || force else { return }
        driverGeneration += 1
        let generation = driverGeneration
        driverChoice = choice
        if changed { cardChecked = false }
        await monitor.setDriver(choice)
        let change = await monitor.refreshRevision()
        guard generation == driverGeneration else { return }   // a newer choice took over
        card.apply(change)
        cardChecked = true
    }

    /// A newly installed driver is picked up when the person comes back to eIDSign: one load attempt per activation.
    /// Without a card, the driver is re-initialized instead (at most every 5 s): the fallback for a card inserted after
    /// launch when CryptoTokenKit reports nothing.
    private func observeActivation() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scheduleReinitCheck()   // a plan parked for a sheet whose window went away silently
                self.refreshKeychain()       // a certificate added or removed in Keychain Access meanwhile
                if Messages.isDriverProblem(self.card.state) {
                    Task { await self.applyDriver(force: true) }
                } else if let attempt = self.reinitPolicy.activation(at: .now, state: self.card.state,
                                                                     busy: self.cardBusy) {
                    self.runReinit(attempt)
                }
            }
        }
    }

    // MARK: A card inserted after launch

    /// The Bit4id driver sees only the tokens present at C_Initialize. When macOS reports a reader change or a card
    /// in a reader, and the card is not seen, the driver is finalized and initialized again (`CardReinitPolicy`).
    private func watchCardPresence() {
        let watcher = CardPresenceWatcher { [weak self] event in
            guard let self else { return }
            Self.cardLog.info("card watcher: \(event == .slotBecameValid ? "validCard" : "slots", privacy: .public)")
            reinitPolicy.cardEvent(event == .slotBecameValid ? .validCard : .slots, at: .now)
            scheduleReinitCheck()
        }
        watcher.start()
        cardWatcher = watcher
        signingActivity.onSheetsClosed = { [weak self] in self?.scheduleReinitCheck() }
    }

    private static let cardLog = Logger(subsystem: "md.eidsign", category: "card")

    /// No re-init while a signing runs or a signing sheet holds the provider, while the monitor is paused, before the
    /// first card check after choosing the driver, or while a re-init is running.
    private var cardBusy: Bool {
        signingActivity.activeSignings > 0 || signingActivity.hasSheet || !polling || !cardChecked || reinitRunning
    }

    /// Wakes up when the policy's next attempt is due. An attempt waiting for the card to be free is parked while
    /// that lasts long — no windows (monitor paused: rescheduled when a window opens) or a signing sheet (rescheduled
    /// when the last sheet closes; looked at every 5 s in case its window went away without saying so). Short waits
    /// (the first card check, a re-init running) are looked at every 0.5 s. Main actor only, no PKCS#11 call.
    private func scheduleReinitCheck() {
        reinitTimer?.cancel()
        reinitTimer = nil
        guard let due = reinitPolicy.nextDue else { return }
        let now = ContinuousClock.now
        let wake: ContinuousClock.Instant
        if due > now {
            wake = due
        } else if !polling {
            return
        } else if signingActivity.hasSheet || signingActivity.activeSignings > 0 {
            wake = now + .seconds(5)
        } else {
            wake = now + .milliseconds(500)
        }
        reinitTimer = Task { [weak self] in
            try? await Task.sleep(until: wake, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            if let attempt = reinitPolicy.due(at: .now, state: card.state, busy: cardBusy) { runReinit(attempt) }
            scheduleReinitCheck()
        }
    }

    private func runReinit(_ attempt: CardReinitPolicy.Attempt) {
        reinitRunning = true
        Task {
            await reinitializeDriver(attempt)
            reinitRunning = false
            scheduleReinitCheck()
        }
    }

    /// `CardMonitor.reinitialize()` (old backend released → C_Finalize; new one → C_Initialize), then a fresh poll. A
    /// driver choice made meanwhile wins (its own `applyDriver` shows the state).
    private func reinitializeDriver(_ attempt: CardReinitPolicy.Attempt) async {
        let generation = driverGeneration
        let result = await monitor.reinitialize()
        let change = await monitor.refreshRevision()
        if result == .refused { reinitPolicy.refused(attempt, at: .now, state: change.state) }
        guard generation == driverGeneration else { return }
        card.apply(change)
        let reason = attempt.reason.rawValue, number = attempt.number
        let after = CardReinitPolicy.logKind(change.state)
        let outcome = switch result {
        case .reinitialized: ""
        case .refused: " refused"
        case .failed: " failed"
        }
        Self.cardLog.info("card reinit: reason=\(reason, privacy: .public) attempt=\(number, privacy: .public)\(outcome, privacy: .public) state-after=\(after, privacy: .public)")
    }

    private func observeDriverPath() {
        observe({ self.settings.driverPath }) { [weak self] _ in
            guard let self else { return }
            Task { await self.applyDriver(force: false) }
        }
    }

    // MARK: Keychain

    /// Reads the keychain identities again, after any read still running.
    func refreshKeychain() {
        let previous = keychainRefresh
        keychainRefresh = Task {
            await previous?.value
            await keychain.refresh()
        }
    }

    private func observeKeychainSetting() {
        observe({ self.settings.showAllKeychainCertificates }) { [weak self] showAll in
            guard let self else { return }
            showAllKeychain.withLock { $0 = showAll }
            refreshKeychain()
        }
    }

    // MARK: Polling only while a window is open

    private func observeWindowPresence() {
        observe({ self.presence.allWindows > 0 }) { [weak self] open in
            guard let self else { return }
            if open, !polling {
                polling = true
                chain { await self.monitor.resume() }
                scheduleReinitCheck()       // a plan parked while the monitor was paused
            } else if !open, polling {
                polling = false
                chain { await self.monitor.pause() }
            }
        }
    }

    /// Pause and resume calls run in the order they were made, so they stay balanced.
    private func chain(_ work: @escaping @Sendable () async -> Void) {
        let previous = presenceChain
        presenceChain = Task {
            await previous?.value
            await work()
        }
    }

    // MARK: Network

    private func observeNetwork() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.isOnline = online }
        }
        pathMonitor.start(queue: DispatchQueue(label: "md.eidsign.network"))
    }

    // MARK: Observation helper

    /// Calls `apply` with the new value every time `read` changes (the initial value is not reported).
    private func observe<Value: Equatable & Sendable>(_ read: @escaping @MainActor () -> Value,
                                                      _ apply: @escaping @MainActor (Value) -> Void) {
        track(read: read, apply: apply, last: read())
    }

    private func track<Value: Equatable & Sendable>(read: @escaping @MainActor () -> Value,
                                                    apply: @escaping @MainActor (Value) -> Void, last: Value) {
        withObservationTracking {
            _ = read()
        } onChange: { [weak self] in
            Task { @MainActor in
                let value = read()
                if value != last { apply(value) }
                self?.track(read: read, apply: apply, last: value)
            }
        }
    }
}
