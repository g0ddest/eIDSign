import Foundation
import Testing
@testable import EIDSignAppModel

private let allOverrides = [
    "EIDSIGN_PKCS11_LIBRARY": "/x.so", "EIDSIGN_TOKEN_FLAGS_OR": "0x20000",
    "EIDSIGN_APP_SUPPORT_DIR": "/tmp/a", "EIDSIGN_DEFAULTS_SUITE": "s", "EIDSIGN_RESET_STATE": "1",
    "EIDSIGN_TSA_URL": "http://127.0.0.1:1", "EIDSIGN_OPEN": "/tmp/a.pdf",
]
private let home = URL(fileURLWithPath: "/Users/u")

/// A throwaway UserDefaults suite, wiped when the value goes out of scope of `cleanup()`.
private struct TestSuite {
    let name = TestPreferences.newSuite()
    var defaults: UserDefaults { UserDefaults(suiteName: name)! }
    /// What this suite itself stores; `object(forKey:)` would also see AppleLanguages from the global domain.
    var storedAppleLanguages: [String]? { defaults.persistentDomain(forName: name)?["AppleLanguages"] as? [String] }
    func cleanup() { TestPreferences.remove(suite: name) }
}

@Suite struct SettingsTests {
    @MainActor @Test func keychainSettingsPersistAndReset() {
        let suite = TestSuite(); defer { suite.cleanup() }
        let lang = TestSuite(); defer { lang.cleanup() }
        let settings = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        #expect(!settings.showAllKeychainCertificates)
        #expect(settings.rememberedIdentityID == nil)
        settings.showAllKeychainCertificates = true
        settings.rememberedIdentityID = "keychain/0/ab"
        let reread = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        #expect(reread.showAllKeychainCertificates)
        #expect(reread.rememberedIdentityID == "keychain/0/ab")
        reread.reset()
        #expect(!reread.showAllKeychainCertificates)
        #expect(reread.rememberedIdentityID == nil)
        let third = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        #expect(!third.showAllKeychainCertificates)
        #expect(third.rememberedIdentityID == nil)
    }

    // MARK: AppEnvironment

    @Test func releaseIgnoresOverrides() {
        #expect(AppEnvironment.resolve(environment: allOverrides, debugBuild: false, home: home) ==
                AppEnvironment(driverOverride: nil, tokenFlagsOverlay: 0,
                               appSupportDirectory: URL(fileURLWithPath: "/Users/u/Library/Application Support/eIDSign"),
                               defaultsSuite: nil, resetState: false, initialTSAURL: nil, openAtLaunch: nil))
    }

    @Test func debugHonorsOverrides() {
        let env = AppEnvironment.resolve(environment: allOverrides, debugBuild: true, home: home)
        #expect(env.driverOverride == "/x.so")
        #expect(env.tokenFlagsOverlay == 0x20000)
        #expect(env.appSupportDirectory == URL(fileURLWithPath: "/tmp/a"))
        #expect(env.defaultsSuite == "s")
        #expect(env.resetState)
        #expect(env.initialTSAURL == "http://127.0.0.1:1")
        #expect(env.openAtLaunch == URL(fileURLWithPath: "/tmp/a.pdf"))
        #expect(env.templatesDirectory == URL(fileURLWithPath: "/tmp/a/templates"))
    }

    @Test func debugWithoutOverridesUsesDefaults() {
        let env = AppEnvironment.resolve(environment: [:], debugBuild: true, home: home)
        #expect(env.appSupportDirectory.path == "/Users/u/Library/Application Support/eIDSign")
        #expect(env.tokenFlagsOverlay == 0 && env.driverOverride == nil && !env.resetState)
    }

    @Test func debugImportFileOverride() {
        let debug = AppEnvironment.resolve(environment: ["EIDSIGN_TEST_IMPORT_FILE": "/tmp/s.png"], debugBuild: true,
                                           home: home)
        #expect(debug.testImportFile == URL(fileURLWithPath: "/tmp/s.png"))
        #expect(AppEnvironment.resolve(environment: [:], debugBuild: true, home: home).testImportFile == nil)
        let release = AppEnvironment.resolve(environment: ["EIDSIGN_TEST_IMPORT_FILE": "/tmp/s.png"], debugBuild: false,
                                             home: home)
        #expect(release.testImportFile == nil)
    }

    @Test func debugPanelDirectoryOverride() {
        let environment = ["EIDSIGN_TEST_PANEL_DIR": "/tmp/panels"]
        let debug = AppEnvironment.resolve(environment: environment, debugBuild: true, home: home)
        #expect(debug.testPanelDirectory == URL(fileURLWithPath: "/tmp/panels", isDirectory: true))
        #expect(AppEnvironment.resolve(environment: [:], debugBuild: true, home: home).testPanelDirectory == nil)
        #expect(AppEnvironment.resolve(environment: environment, debugBuild: false, home: home).testPanelDirectory == nil)
    }

    @Test func debugLaunchFileOverride() {
        let environment = ["EIDSIGN_TEST_LAUNCH_FILE": "/tmp/t.eidstamp"]
        let debug = AppEnvironment.resolve(environment: environment, debugBuild: true, home: home)
        #expect(debug.testLaunchFile == URL(fileURLWithPath: "/tmp/t.eidstamp"))
        #expect(AppEnvironment.resolve(environment: [:], debugBuild: true, home: home).testLaunchFile == nil)
        #expect(AppEnvironment.resolve(environment: environment, debugBuild: false, home: home).testLaunchFile == nil)
    }

    /// The UI tests' dark mode: `-AppleInterfaceStyle Dark` as a launch argument no longer darkens the windows.
    @Test func debugDarkAppearanceOverride() {
        let debug = AppEnvironment.resolve(environment: ["EIDSIGN_TEST_DARK": "1"], debugBuild: true, home: home)
        #expect(debug.testDarkAppearance)
        #expect(!AppEnvironment.resolve(environment: [:], debugBuild: true, home: home).testDarkAppearance)
        #expect(!AppEnvironment.resolve(environment: ["EIDSIGN_TEST_DARK": "0"], debugBuild: true, home: home)
            .testDarkAppearance)
        let release = AppEnvironment.resolve(environment: ["EIDSIGN_TEST_DARK": "1"], debugBuild: false, home: home)
        #expect(!release.testDarkAppearance)
    }

    @Test func resetNeedsIsolatedLocations() {
        var noDir = allOverrides; noDir["EIDSIGN_APP_SUPPORT_DIR"] = nil
        var noSuite = allOverrides; noSuite["EIDSIGN_DEFAULTS_SUITE"] = nil
        let onlyReset = ["EIDSIGN_RESET_STATE": "1"]
        for e in [noDir, noSuite, onlyReset] {
            #expect(!AppEnvironment.resolve(environment: e, debugBuild: true, home: home).resetState)
        }
    }

    // MARK: DriverResolution

    private func env(driver: String?) -> AppEnvironment {
        AppEnvironment(driverOverride: driver, tokenFlagsOverlay: 0, appSupportDirectory: home,
                       defaultsSuite: nil, resetState: false, initialTSAURL: nil, openAtLaunch: nil)
    }

    @Test func overrideIsExclusive() {
        nonisolated(unsafe) var locatorCalls = 0
        let choice = DriverResolution.resolve(environment: env(driver: "/x.so"), userPath: "/user.so",
                                              fileExists: { _ in true }, locator: { locatorCalls += 1; return "/auto.so" })
        #expect(choice == .override("/x.so"))
        #expect(locatorCalls == 0)
        #expect(choice.loadablePath == "/x.so")
    }

    @Test func noneMeansNotFound() {
        let choice = DriverResolution.resolve(environment: env(driver: "none"), userPath: "/user.so",
                                              fileExists: { _ in true }, locator: { "/auto.so" })
        #expect(choice == .notFound)
        #expect(choice.loadablePath == nil)
    }

    @Test func userPathThenAuto() {
        let e = env(driver: nil)
        #expect(DriverResolution.resolve(environment: e, userPath: "/u.so", fileExists: { $0 == "/u.so" },
                                         locator: { "/auto.so" }) == .user("/u.so"))
        let missing = DriverResolution.resolve(environment: e, userPath: "/u.so", fileExists: { _ in false },
                                               locator: { "/auto.so" })
        #expect(missing == .userPathMissing("/u.so"))
        #expect(missing.loadablePath == nil)
        #expect(DriverResolution.resolve(environment: e, userPath: nil, fileExists: { _ in false },
                                         locator: { "/auto.so" }) == .auto("/auto.so"))
        #expect(DriverResolution.resolve(environment: e, userPath: nil, fileExists: { _ in false },
                                         locator: { nil }) == .notFound)
    }

    // MARK: AppSettings

    @MainActor @Test func settingsTestsLeaveNoPreferenceFiles() {
        let suite = TestSuite()
        suite.defaults.set("x", forKey: "k")
        #expect(suite.defaults.string(forKey: "k") == "x")
        _ = suite.defaults.synchronize()
        let temp = TestPreferences.plistURL(forSuite: suite.name)
        // The data must provably live at the suite's own temp path, not in ~/Library/Preferences.
        #expect(temp.path.hasPrefix(TestPreferences.directory.path))
        #expect(FileManager.default.fileExists(atPath: temp.path))
        let prefs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        let inPrefs = prefs.appendingPathComponent(URL(fileURLWithPath: suite.name).lastPathComponent + ".plist")
        #expect(!FileManager.default.fileExists(atPath: inPrefs.path))
        suite.cleanup()
        #expect(!FileManager.default.fileExists(atPath: temp.path))
        #expect(!FileManager.default.fileExists(atPath: inPrefs.path))
    }

    @MainActor @Test func settingsDefaults() {
        let suite = TestSuite(), lang = TestSuite()
        defer { suite.cleanup(); lang.cleanup() }
        let s = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        #expect(s.language == .system)
        #expect(s.saveLocation == .nextToOriginal)
        #expect(s.fileSuffix == "-signed")
        #expect(s.tsaURL == AppSettings.defaultTSA)
        #expect(s.includeOCSP && s.includeCRLs)
        #expect(s.timestampFailurePolicy == .ask)
        #expect(s.driverPath == nil)
        #expect(s.placementMemory == nil)
    }

    @MainActor @Test func invalidValuesAreNotStored() {
        let suite = TestSuite(), lang = TestSuite()
        defer { suite.cleanup(); lang.cleanup() }
        let s = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        for bad in ["", "  ", "a/b", "a:b"] {
            s.fileSuffix = bad
            #expect(s.fileSuffix == "-signed")
        }
        for bad in ["ftp://x", "notaurl", "", "http://"] {
            s.tsaURL = bad
            #expect(s.tsaURL == AppSettings.defaultTSA)
        }
        s.fileSuffix = "-ok"
        s.tsaURL = "https://tsa.example/x"
        #expect(s.fileSuffix == "-ok" && s.tsaURL == "https://tsa.example/x")
        let again = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        #expect(again.fileSuffix == "-ok" && again.tsaURL == "https://tsa.example/x")
    }

    @MainActor @Test func languageWritesAppleLanguages() {
        let suite = TestSuite(), lang = TestSuite()
        defer { suite.cleanup(); lang.cleanup() }
        let s = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        s.language = .ro
        #expect(lang.storedAppleLanguages == ["ro"])
        #expect(AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults).language == .ro)
        s.language = .system
        #expect(lang.storedAppleLanguages == nil)
    }

    @MainActor @Test func signingOptionsFromSettings() {
        let suite = TestSuite(), lang = TestSuite()
        defer { suite.cleanup(); lang.cleanup() }
        let s = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        s.tsaURL = "http://tsa.example/"
        s.includeCRLs = false
        var o = s.signingOptions()
        #expect(o.includeOCSP && !o.includeCRLs && o.addLTV)
        #expect(o.tsaURL == URL(string: "http://tsa.example/"))
        s.includeOCSP = false
        o = s.signingOptions()
        #expect(!o.addLTV && !o.includeOCSP && !o.includeCRLs)
    }

    @MainActor @Test func placementMemoryPersists() {
        let suite = TestSuite(), lang = TestSuite()
        defer { suite.cleanup(); lang.cleanup() }
        let s = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        let memory = PlacementMemory(corner: .topLeft, offset: CGSize(width: 10, height: 12), width: 150, pageRule: .index(2))
        s.placementMemory = memory
        #expect(AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults).placementMemory == memory)
        s.placementMemory = nil
        #expect(AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults).placementMemory == nil)
    }

    @MainActor @Test func resetRestoresDefaults() {
        let suite = TestSuite(), lang = TestSuite()
        defer { suite.cleanup(); lang.cleanup() }
        let s = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        s.language = .en; s.saveLocation = .ask; s.fileSuffix = "-x"; s.includeOCSP = false
        s.driverPath = "/d.so"; s.placementMemory = .initial; s.timestampFailurePolicy = .continueWithout
        s.reset()
        #expect(s.language == .system && s.saveLocation == .nextToOriginal && s.fileSuffix == "-signed")
        #expect(s.includeOCSP && s.driverPath == nil && s.placementMemory == nil && s.timestampFailurePolicy == .ask)
        #expect(lang.storedAppleLanguages == nil)
        let again = AppSettings(defaults: suite.defaults, languageDefaults: lang.defaults)
        #expect(again.language == .system && again.fileSuffix == "-signed" && again.driverPath == nil)
    }
}
