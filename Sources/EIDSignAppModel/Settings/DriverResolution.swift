import Foundation

public enum DriverChoice: Sendable, Equatable {
    case override(String), user(String), auto(String), notFound, userPathMissing(String)

    /// A path that can be loaded; `nil` for `.notFound` and `.userPathMissing`.
    public var loadablePath: String? {
        switch self {
        case .override(let p), .user(let p), .auto(let p): p
        case .notFound, .userPathMissing: nil
        }
    }
}

public enum DriverResolution {
    /// override (exclusive: the locator and the user path are not consulted; "none" → `.notFound`) →
    /// the path from the settings → `DriverLocator`. The function loads nothing itself.
    public static func resolve(environment: AppEnvironment, userPath: String?, fileExists: (String) -> Bool,
                               locator: () -> String?) -> DriverChoice {
        if let override = environment.driverOverride {
            return override == "none" ? .notFound : .override(override)
        }
        if let userPath {
            return fileExists(userPath) ? .user(userPath) : .userPathMissing(userPath)
        }
        if let found = locator() { return .auto(found) }
        return .notFound
    }
}
