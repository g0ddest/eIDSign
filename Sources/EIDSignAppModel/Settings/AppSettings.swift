import Foundation
import EIDSignCore
import Observation

public enum SaveLocation: String, Codable, Sendable, CaseIterable { case nextToOriginal, ask }
public enum TimestampFailurePolicy: String, Codable, Sendable, CaseIterable { case ask, continueWithout }
public enum InterfaceLanguage: String, Codable, Sendable, CaseIterable { case system, ru, ro, en }

/// User settings in `UserDefaults`; the keys are the property names. Invalid values are not saved.
@MainActor @Observable
public final class AppSettings {
    public static let defaultTSA = "http://tsp.pki.gov.md/moldsign2/"
    private static let appleLanguagesKey = "AppleLanguages"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let languageDefaults: UserDefaults

    /// `set` writes `AppleLanguages = [code]` to `languageDefaults`; `.system` removes the key.
    public var language: InterfaceLanguage {
        didSet {
            defaults.set(language.rawValue, forKey: "language")
            writeLanguage()
        }
    }
    public var saveLocation: SaveLocation {
        didSet { defaults.set(saveLocation.rawValue, forKey: "saveLocation") }
    }
    public var fileSuffix: String {
        didSet {
            if Self.isValidSuffix(fileSuffix) { defaults.set(fileSuffix, forKey: "fileSuffix") } else { fileSuffix = oldValue }
        }
    }
    public var tsaURL: String {
        didSet {
            if Self.isValidTSA(tsaURL) { defaults.set(tsaURL, forKey: "tsaURL") } else { tsaURL = oldValue }
        }
    }
    public var includeOCSP: Bool {
        didSet { defaults.set(includeOCSP, forKey: "includeOCSP") }
    }
    public var includeCRLs: Bool {
        didSet { defaults.set(includeCRLs, forKey: "includeCRLs") }
    }
    public var timestampFailurePolicy: TimestampFailurePolicy {
        didSet { defaults.set(timestampFailurePolicy.rawValue, forKey: "timestampFailurePolicy") }
    }
    /// `nil` = automatic.
    public var driverPath: String? {
        didSet { defaults.set(driverPath, forKey: "driverPath") }
    }
    /// Stored as JSON.
    public var placementMemory: PlacementMemory? {
        didSet {
            defaults.set(placementMemory.flatMap { try? JSONEncoder().encode($0) }, forKey: "placementMemory")
        }
    }

    /// Off: only certificates suitable for document signing are offered from the keychain.
    public var showAllKeychainCertificates: Bool {
        didSet { defaults.set(showAllKeychainCertificates, forKey: "showAllKeychainCertificates") }
    }
    /// The `SigningIdentity.id` the person chose last; nil = none yet.
    public var rememberedIdentityID: String? {
        didSet { defaults.set(rememberedIdentityID, forKey: "rememberedIdentityID") }
    }

    private static let storedKeys = ["language", "saveLocation", "fileSuffix", "tsaURL", "includeOCSP", "includeCRLs",
                                     "timestampFailurePolicy", "driverPath", "placementMemory",
                                     "showAllKeychainCertificates", "rememberedIdentityID"]

    public init(defaults: UserDefaults, languageDefaults: UserDefaults) {
        self.defaults = defaults
        self.languageDefaults = languageDefaults
        language = defaults.string(forKey: "language").flatMap(InterfaceLanguage.init) ?? .system
        saveLocation = defaults.string(forKey: "saveLocation").flatMap(SaveLocation.init) ?? .nextToOriginal
        fileSuffix = defaults.string(forKey: "fileSuffix").flatMap { Self.isValidSuffix($0) ? $0 : nil } ?? "-signed"
        tsaURL = defaults.string(forKey: "tsaURL").flatMap { Self.isValidTSA($0) ? $0 : nil } ?? Self.defaultTSA
        includeOCSP = defaults.object(forKey: "includeOCSP") as? Bool ?? true
        includeCRLs = defaults.object(forKey: "includeCRLs") as? Bool ?? true
        timestampFailurePolicy = defaults.string(forKey: "timestampFailurePolicy")
            .flatMap(TimestampFailurePolicy.init) ?? .ask
        driverPath = defaults.string(forKey: "driverPath")
        placementMemory = defaults.data(forKey: "placementMemory")
            .flatMap { try? JSONDecoder().decode(PlacementMemory.self, from: $0) }
        showAllKeychainCertificates = defaults.object(forKey: "showAllKeychainCertificates") as? Bool ?? false
        rememberedIdentityID = defaults.string(forKey: "rememberedIdentityID")
    }

    /// Not empty after trimming, without "/" and ":".
    public static func isValidSuffix(_ s: String) -> Bool {
        !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !s.contains("/") && !s.contains(":")
    }

    /// Only http/https with a host.
    public static func isValidTSA(_ s: String) -> Bool {
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    public func signingOptions() -> SigningOptions {
        var options = SigningOptions()
        options.tsaURL = URL(string: tsaURL)
        options.includeOCSP = includeOCSP
        options.includeCRLs = includeCRLs
        options.addLTV = includeOCSP || includeCRLs
        return options
    }

    /// Removes all of its own keys (for `EIDSIGN_RESET_STATE`) and returns the default values.
    public func reset() {
        for key in Self.storedKeys { defaults.removeObject(forKey: key) }
        language = .system   // didSet also removes AppleLanguages
        saveLocation = .nextToOriginal
        fileSuffix = "-signed"
        tsaURL = Self.defaultTSA
        includeOCSP = true
        includeCRLs = true
        timestampFailurePolicy = .ask
        driverPath = nil
        placementMemory = nil
        showAllKeychainCertificates = false
        rememberedIdentityID = nil
        for key in Self.storedKeys { defaults.removeObject(forKey: key) }
    }

    private func writeLanguage() {
        if language == .system {
            languageDefaults.removeObject(forKey: Self.appleLanguagesKey)
        } else {
            languageDefaults.set([language.rawValue], forKey: Self.appleLanguagesKey)
        }
    }
}
