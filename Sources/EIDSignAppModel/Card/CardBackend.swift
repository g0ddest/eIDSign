import Foundation
import EIDSignCore

/// What `CardMonitor` needs from the token: slots with tokens, the identities on them, and the provider that signs.
public protocol CardBackend: Sendable {
    func slots() async throws -> [PKCS11Slot]
    func identities() async throws -> [SigningIdentity]
    var signingProvider: any SigningProvider { get }
}

/// Module and provider are loaded on the same path, so they share the core's library registry (one C_Initialize).
public struct PKCS11CardBackend: CardBackend {
    private let module: PKCS11Module
    private let provider: PKCS11Provider

    public init(libraryPath: String) throws {
        module = try PKCS11Module(libraryPath: libraryPath)
        provider = try PKCS11Provider.load(libraryPath: libraryPath)
    }

    public func slots() async throws -> [PKCS11Slot] { try await module.slotsWithTokens() }
    public func identities() async throws -> [SigningIdentity] { try await provider.identities() }
    public var signingProvider: any SigningProvider { provider }
}

/// ORs extra bits into every token's flags (EIDSIGN_TOKEN_FLAGS_OR). Only the monitor's view changes: the wrapped
/// provider still reads real flags while signing.
public struct TokenFlagsOverlayBackend: CardBackend {
    private let base: any CardBackend
    private let extraFlags: UInt

    public init(base: any CardBackend, extraFlags: UInt) {
        self.base = base
        self.extraFlags = extraFlags
    }

    public func slots() async throws -> [PKCS11Slot] {
        try await base.slots().map { slot in
            let t = slot.token
            return PKCS11Slot(slotID: slot.slotID, slotDescription: slot.slotDescription, token: PKCS11TokenInfo(
                label: t.label, manufacturer: t.manufacturer, model: t.model, serial: t.serial,
                flags: t.flags | extraFlags, minPINLength: t.minPINLength, maxPINLength: t.maxPINLength))
        }
    }

    public func identities() async throws -> [SigningIdentity] { try await base.identities() }
    public var signingProvider: any SigningProvider { base.signingProvider }
}
