import EIDSignCore
import Observation

/// Main-actor list of the signing identities found in the macOS keychain, for the UI.
@MainActor @Observable
public final class KeychainCertificates {
    public private(set) var identities: [SigningIdentity] = []
    /// True once a read has finished, successfully or not; tells "not read yet" from "nothing found".
    public private(set) var checked = false

    @ObservationIgnored private let load: @Sendable () async throws -> [SigningIdentity]

    public init(load: @escaping @Sendable () async throws -> [SigningIdentity] = { [] }) {
        self.load = load
    }

    /// A read error leaves the list empty: the keychain is an optional source, never a blocker.
    public func refresh() async {
        let found = (try? await load()) ?? []
        identities = found
        checked = true
    }

    /// Replaces the list without reading (tests).
    public func set(_ identities: [SigningIdentity]) {
        self.identities = identities
        checked = true
    }
}
