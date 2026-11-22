import Foundation

public enum DriverLocator {
    /// Known locations of the Bit4id driver, in search order.
    public static let knownPaths: [String] = [
        "/Applications/STISC/MoldSign/native_lib/libbit4xpki.dylib",
        NSHomeDirectory() + "/Library/Application Support/eIDSign/drivers/libbit4xpki.dylib",
        "/usr/local/lib/libbit4xpki.dylib",
        "/opt/homebrew/lib/libbit4xpki.dylib",
    ]

    public static func firstAvailable() -> String? {
        knownPaths.first { FileManager.default.fileExists(atPath: $0) }
    }
}
