import Foundation

public enum DriverChoice: Sendable, Equatable {
    case override(String), user(String), auto(String), notFound, userPathMissing(String)

    /// Путь, который можно загружать; `nil` для `.notFound` и `.userPathMissing`.
    public var loadablePath: String? {
        switch self {
        case .override(let p), .user(let p), .auto(let p): p
        case .notFound, .userPathMissing: nil
        }
    }
}

public enum DriverResolution {
    /// override (исключительно, locator и путь пользователя не смотрятся; "none" → `.notFound`) →
    /// путь из настроек → `DriverLocator`. Функция сама ничего не загружает.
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
