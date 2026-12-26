import CryptoKit
import Foundation
import Security

/// An identity found in the macOS Keychain: certificate, private key reference and the chain macOS found for it.
public struct KeychainItem: @unchecked Sendable {   // SecKey is an immutable, thread-safe CF reference
    public let certificateDER: Data
    public let privateKey: SecKey
    /// The certificates macOS found above the certificate, issuer first, without the certificate itself. A self-signed
    /// root is kept: `CertificateChainBuilder` reaches a root only through AIA otherwise, and an internal CA often has
    /// no HTTP AIA.
    public let chainDER: [Data]
    /// The key lives on a CryptoTokenKit token (smart card), not in a keychain file.
    public let isTokenBacked: Bool

    public init(certificateDER: Data, privateKey: SecKey, chainDER: [Data], isTokenBacked: Bool) {
        self.certificateDER = certificateDER
        self.privateKey = privateKey
        self.chainDER = chainDER
        self.isTokenBacked = isTokenBacked
    }
}

/// The private key of one keychain identity, found without building its chain.
public struct KeychainKey: @unchecked Sendable {   // SecKey is an immutable, thread-safe CF reference
    public let privateKey: SecKey
    /// The key lives on a CryptoTokenKit token (smart card), not in a keychain file.
    public let isTokenBacked: Bool

    public init(privateKey: SecKey, isTokenBacked: Bool) {
        self.privateKey = privateKey
        self.isTokenBacked = isTokenBacked
    }
}

/// Where `KeychainProvider` reads identities from; tests supply items without touching a keychain.
public protocol KeychainSource: Sendable {
    /// Every identity with its chain (the chain building makes this the slow call).
    func items() throws -> [KeychainItem]
    /// The private key of the identity whose certificate DER has this SHA-1 hash, or nil when there is none. Builds
    /// no chain.
    func key(certificateSHA1: Data) throws -> KeychainKey?
}

/// Signs with identities whose private key is in the macOS Keychain (for example an organisation's own, possibly
/// self-signed, certificate). macOS itself asks the user for permission when the key's access control requires it;
/// the `PinSource` is never called. Token-backed identities are skipped: the card is reached through PKCS#11.
public final class KeychainProvider: SigningProvider {
    public static let providerID = "keychain"

    private let source: any KeychainSource
    private let showAll: @Sendable () -> Bool

    /// `showAll` returning true also lists certificates that `DocumentSigningSuitability` hides.
    public init(source: any KeychainSource = SystemKeychainSource(), showAll: @escaping @Sendable () -> Bool = { false }) {
        self.source = source
        self.showAll = showAll
    }

    public var id: String { Self.providerID }

    public func identities() async throws -> [SigningIdentity] {
        let includeAll = showAll()
        let identities = try source.items().compactMap { item -> SigningIdentity? in
            guard !item.isTokenBacked,
                  let fields = try? CertificateInfo.identityFields(der: item.certificateDER),
                  includeAll || DocumentSigningSuitability.isSuitable(certificateDER: item.certificateDER)
            else { return nil }
            // A CA certificate is kept: an organisation's self-signed certificate often has CA:TRUE.
            return SigningIdentity(
                providerID: Self.providerID, tokenLabel: "Keychain", slotID: 0, keyID: Self.keyID(item.certificateDER),
                certificateDER: item.certificateDER, chainDER: item.chainDER, keyAlgorithm: fields.keyAlgorithm,
                subjectCommonName: fields.cn, isNonRepudiation: fields.nonRepudiation, notAfter: fields.notAfter)
        }
        return identities.sorted { a, b in
            if a.isNonRepudiation != b.isNonRepudiation { return a.isNonRepudiation }
            if a.notAfter != b.notAfter { return a.notAfter > b.notAfter }
            return a.subjectCommonName < b.subjectCommonName
        }
    }

    public func sign(
        digest: Data, algorithm: SignatureAlgorithm, identity: SigningIdentity, pin: PinSource
    ) async throws -> Data {
        let secAlgorithm: SecKeyAlgorithm
        switch (algorithm, identity.keyAlgorithm) {
        case (.rsaPKCS1v15SHA256, .rsa): secAlgorithm = .rsaSignatureDigestPKCS1v15SHA256
        case (.ecdsaSHA256, .ecP256), (.ecdsaSHA256, .ecP384): secAlgorithm = .ecdsaSignatureDigestX962SHA256
        default: throw SigningProviderError.unsupportedKey
        }
        guard digest.count == 32 else { throw SigningProviderError.unsupportedKey }

        // Looked up afresh: the item may have been deleted since the list was shown. Only its key, no chain building.
        guard let key = try source.key(certificateSHA1: identity.keyID), !key.isTokenBacked
        else { throw SigningProviderError.keyNotFound }

        // SecKeyCreateSignature blocks, for as long as macOS shows its permission dialog: it runs on a queue of its
        // own, never on a thread of the cooperative pool.
        return try await withCheckedThrowingContinuation { continuation in
            Self.signingQueue.async {
                continuation.resume(with: Result { try Self.createSignature(key: key, algorithm: secAlgorithm, digest: digest) })
            }
        }
    }

    private static let signingQueue = DispatchQueue(label: "md.eidsign.keychain-signing", qos: .userInitiated)

    /// RSA: a PKCS#1 v1.5 signature; EC: already a DER ECDSA-Sig-Value.
    private static func createSignature(key: KeychainKey, algorithm: SecKeyAlgorithm, digest: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key.privateKey, algorithm, digest as CFData, &error) else {
            let status = error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? Int(errSecInternalComponent)
            throw Self.error(status: Int32(truncatingIfNeeded: status))
        }
        return signature as Data
    }

    static func keyID(_ certificateDER: Data) -> Data { Data(Insecure.SHA1.hash(data: certificateDER)) }

    static func error(status: Int32) -> SigningProviderError {
        switch status {
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed: .userCancelled
        case errSecItemNotFound: .keyNotFound
        default: .keychain(status: status)
        }
    }
}

extension SigningIdentity {
    /// The identity comes from `KeychainProvider`.
    public var isKeychain: Bool { providerID == KeychainProvider.providerID }
}
