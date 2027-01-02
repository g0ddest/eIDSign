import Foundation

/// DEBUG overrides from environment variables; in Release (`debugBuild == false`) every `EIDSIGN_*` is ignored.
public struct AppEnvironment: Sendable, Equatable {
    /// `EIDSIGN_PKCS11_LIBRARY`: a path (and nothing else is consulted) or "none" (= no driver found).
    public var driverOverride: String?
    /// `EIDSIGN_TOKEN_FLAGS_OR`, hex ("0x20000"): ORed into the token flags, to show the PIN hints on SoftHSM.
    public var tokenFlagsOverlay: UInt
    /// `EIDSIGN_APP_SUPPORT_DIR`, otherwise `~/Library/Application Support/eIDSign`.
    public var appSupportDirectory: URL
    /// `EIDSIGN_DEFAULTS_SUITE`: `UserDefaults(suiteName:)` instead of `.standard`.
    public var defaultsSuite: String?
    /// `EIDSIGN_RESET_STATE=1`, only when both `EIDSIGN_APP_SUPPORT_DIR` and `EIDSIGN_DEFAULTS_SUITE` are set.
    public var resetState: Bool
    /// `EIDSIGN_TSA_URL`.
    public var initialTSAURL: String?
    /// `EIDSIGN_OPEN`.
    public var openAtLaunch: URL?
    /// `EIDSIGN_TEST_IMPORT_FILE`: "+ Image → From File…" takes this file instead of showing the open panel (UI tests).
    public var testImportFile: URL?
    /// `EIDSIGN_TEST_PANEL_DIR`: the folder the editor's "Export Template…" and "Import Template…" panels open in
    /// (UI tests).
    public var testPanelDirectory: URL?
    /// `EIDSIGN_TEST_LAUNCH_FILE`: handed to the app delegate's `application(_:open:)` as the app finishes launching,
    /// where AppKit hands over a file that launched the app from Finder (UI tests).
    public var testLaunchFile: URL?
    /// `EIDSIGN_TEST_DARK=1`: the app takes the dark appearance (UI tests; `-AppleInterfaceStyle Dark` as a launch
    /// argument no longer darkens the windows).
    public var testDarkAppearance: Bool
    /// `EIDSIGN_KEYCHAIN`: a keychain file to read identities from instead of the default keychains.
    public var keychainFile: URL?

    public init(driverOverride: String?, tokenFlagsOverlay: UInt, appSupportDirectory: URL, defaultsSuite: String?,
                resetState: Bool, initialTSAURL: String?, openAtLaunch: URL?, testImportFile: URL? = nil,
                testDarkAppearance: Bool = false, keychainFile: URL? = nil, testPanelDirectory: URL? = nil,
                testLaunchFile: URL? = nil) {
        self.driverOverride = driverOverride
        self.tokenFlagsOverlay = tokenFlagsOverlay
        self.appSupportDirectory = appSupportDirectory
        self.defaultsSuite = defaultsSuite
        self.resetState = resetState
        self.initialTSAURL = initialTSAURL
        self.openAtLaunch = openAtLaunch
        self.testImportFile = testImportFile
        self.testDarkAppearance = testDarkAppearance
        self.keychainFile = keychainFile
        self.testPanelDirectory = testPanelDirectory
        self.testLaunchFile = testLaunchFile
    }

    public static func resolve(environment: [String: String], debugBuild: Bool, home: URL) -> AppEnvironment {
        let defaultSupport = home.appendingPathComponent("Library/Application Support/eIDSign")
        guard debugBuild else {
            return AppEnvironment(driverOverride: nil, tokenFlagsOverlay: 0, appSupportDirectory: defaultSupport,
                                  defaultsSuite: nil, resetState: false, initialTSAURL: nil, openAtLaunch: nil)
        }
        #if DEBUG
        func value(_ key: String) -> String? {
            guard let v = environment[key], !v.isEmpty else { return nil }
            return v
        }
        let supportDir = value("EIDSIGN_APP_SUPPORT_DIR")
        let suite = value("EIDSIGN_DEFAULTS_SUITE")
        return AppEnvironment(
            driverOverride: value("EIDSIGN_PKCS11_LIBRARY"),
            tokenFlagsOverlay: value("EIDSIGN_TOKEN_FLAGS_OR").flatMap(parseHex) ?? 0,
            appSupportDirectory: supportDir.map { URL(fileURLWithPath: $0) } ?? defaultSupport,
            defaultsSuite: suite,
            resetState: value("EIDSIGN_RESET_STATE") == "1" && supportDir != nil && suite != nil,
            initialTSAURL: value("EIDSIGN_TSA_URL"),
            openAtLaunch: value("EIDSIGN_OPEN").map { URL(fileURLWithPath: $0) },
            testImportFile: value("EIDSIGN_TEST_IMPORT_FILE").map { URL(fileURLWithPath: $0) },
            testDarkAppearance: value("EIDSIGN_TEST_DARK") == "1",
            keychainFile: value("EIDSIGN_KEYCHAIN").map { URL(fileURLWithPath: $0) },
            testPanelDirectory: value("EIDSIGN_TEST_PANEL_DIR").map { URL(fileURLWithPath: $0, isDirectory: true) },
            testLaunchFile: value("EIDSIGN_TEST_LAUNCH_FILE").map { URL(fileURLWithPath: $0) })
        #else
        // A build without DEBUG does not even carry the variable names.
        return AppEnvironment(driverOverride: nil, tokenFlagsOverlay: 0, appSupportDirectory: defaultSupport,
                              defaultsSuite: nil, resetState: false, initialTSAURL: nil, openAtLaunch: nil)
        #endif
    }

    public var templatesDirectory: URL { appSupportDirectory.appendingPathComponent("templates") }

    private static func parseHex(_ s: String) -> UInt? {
        let digits = s.hasPrefix("0x") || s.hasPrefix("0X") ? String(s.dropFirst(2)) : s
        return UInt(digits, radix: 16)
    }
}
