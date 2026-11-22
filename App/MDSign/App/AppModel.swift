import AppKit
import MDSignAppModel
import MDSignCore
import MDSignStamp
import Network
import Observation
import Foundation

/// What is being signed right now; the signing flow updates it, and quitting consults it.
@MainActor @Observable
final class SigningActivity {
    /// Signings between the PIN being sent and the outcome being known.
    var activeSignings = 0
    /// Signed files that exist only in memory (timestamp failed, saving failed).
    var unsavedResults = 0
}

/// Wires the package into the app: settings, templates, card monitor, window presence.
@MainActor @Observable
final class AppModel {
    let environment: AppEnvironment
    let defaults: UserDefaults
    let settings: AppSettings
    let library: TemplateLibrary
    let monitor: CardMonitor
    let card: CardStatus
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

    /// The file to open at launch (MDSIGN_OPEN), handed out once per app run.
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

    /// A newly installed driver is picked up when the person comes back to MDSign: one load attempt per activation.
    private func observeActivation() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Messages.isDriverProblem(self.card.state) else { return }
                Task { await self.applyDriver(force: true) }
            }
        }
    }

    private func observeDriverPath() {
        observe({ self.settings.driverPath }) { [weak self] _ in
            guard let self else { return }
            Task { await self.applyDriver(force: false) }
        }
    }

    // MARK: Polling only while a window is open

    private func observeWindowPresence() {
        observe({ self.presence.allWindows > 0 }) { [weak self] open in
            guard let self else { return }
            if open, !polling {
                polling = true
                chain { await self.monitor.resume() }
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
        pathMonitor.start(queue: DispatchQueue(label: "md.mdsign.network"))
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
