import Foundation

/// Throwaway UserDefaults suites that never touch ~/Library/Preferences.
///
/// A suite name that is an absolute path makes CFPreferences keep the plist at `<name>.plist`
/// instead of in ~/Library/Preferences. (With plain `md.eidsign.test.<UUID>` names cfprefsd
/// re-creates an empty plist in the user's Preferences folder a few seconds after teardown,
/// even after `removePersistentDomain` and deleting the file, so that approach leaks files.)
enum TestPreferences {
    static let directory = FileManager.default.temporaryDirectory.appendingPathComponent("md.eidsign.test-prefs")
    static let prefix = "md.eidsign.test."

    /// A fresh suite name (absolute path, no extension); derive related suites by appending a suffix.
    static func newSuite() -> String {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent(prefix + UUID().uuidString).path
    }

    static func plistURL(forSuite suite: String) -> URL { URL(fileURLWithPath: suite + ".plist") }

    /// Flushes pending writes, then deletes the exact plist of a suite made by `newSuite()`.
    static func remove(suite: String) {
        let url = plistURL(forSuite: suite)
        precondition(url.deletingLastPathComponent().path == directory.path
                     && url.lastPathComponent.hasPrefix(prefix), "refusing to touch non-test suite \(suite)")
        CFPreferencesAppSynchronize(suite as CFString)
        try? FileManager.default.removeItem(at: url)
    }
}
