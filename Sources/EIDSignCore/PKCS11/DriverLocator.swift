import Foundation

public enum DriverLocator {
    /// The driver's file name, inside the app bundle and in every known location.
    public static let driverFileName = "libbit4xpki.dylib"

    /// Known locations of the Bit4id driver, in search order.
    public static let knownPaths: [String] = [
        "/Applications/STISC/MoldSign/native_lib/libbit4xpki.dylib",
        NSHomeDirectory() + "/Library/Application Support/eIDSign/drivers/libbit4xpki.dylib",
        // Bit4id Universal Middleware (cdn.bit4id.com): the current installer, then the location older ones used.
        "/Applications/PKIManager-bit4id.app/Contents/Resources/etc/libbit4xpki.dylib",
        "/Library/bit4id/pkcs11/libbit4xpki.dylib",
        "/usr/local/lib/libbit4xpki.dylib",
        "/opt/homebrew/lib/libbit4xpki.dylib",
    ]

    /// The driver a release build ships in `Contents/Frameworks`; nil outside an app bundle (the CLI, tests).
    public static func bundledPath(in bundle: Bundle = .main) -> String? {
        guard bundle.bundleURL.pathExtension == "app", let frameworks = bundle.privateFrameworksPath else { return nil }
        return (frameworks as NSString).appendingPathComponent(driverFileName)
    }

    /// The bundled driver first, then the known locations.
    public static func firstAvailable() -> String? {
        firstAvailable(bundled: bundledPath(), fileExists: { FileManager.default.fileExists(atPath: $0) })
    }

    static func firstAvailable(bundled: String?, fileExists: (String) -> Bool) -> String? {
        ([bundled].compactMap { $0 } + knownPaths).first(where: fileExists)
    }
}
