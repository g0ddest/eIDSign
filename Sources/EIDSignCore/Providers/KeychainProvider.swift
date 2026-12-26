import CryptoKit
import Foundation
import Security

/// An identity found in the macOS Keychain: certificate, private key reference and the intermediates macOS found for it.
public struct KeychainItem: @unchecked Sendable {   // SecKey is an immutable, thread-safe CF reference
    public let certificateDER: Data
    public let privateKey: SecKey
    /// Intermediate certificates macOS found for the certificate, without the certificate itself and without a self-signed root.
    public let intermediatesDER: [Data]
    /// The key lives on a CryptoTokenKit token (smart card), not in a keychain file.
    public let isTokenBacked: Bool

    public init(certificateDER: Data, privateKey: SecKey, intermediatesDER: [Data], isTokenBacked: Bool) {
        self.certificateDER = certificateDER
        self.privateKey = privateKey
        self.intermediatesDER = intermediatesDER
        self.isTokenBacked = isTokenBacked
    }
}

/// Where `KeychainProvider` reads identities from; tests supply items without touching a keychain.
public protocol KeychainSource: Sendable {
    func items() throws -> [KeychainItem]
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
                certificateDER: item.certificateDER, chainDER: item.intermediatesDER, keyAlgorithm: fields.keyAlgorithm,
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

        // Looked up afresh: the item may have been deleted since the list was shown.
        guard let item = try source.items().first(where: { !$0.isTokenBacked && Self.keyID($0.certificateDER) == identity.keyID })
        else { throw SigningProviderError.keyNotFound }

        // SecKeyCreateSignature blocks while macOS shows its permission dialog: keep it off the cooperative pool.
        return try await Task.detached {
            var error: Unmanaged<CFError>?
            guard let signature = SecKeyCreateSignature(item.privateKey, secAlgorithm, digest as CFData, &error) else {
                let status = error.map { CFErrorGetCode($0.takeRetainedValue()) } ?? Int(errSecInternalComponent)
                throw Self.error(status: Int32(truncatingIfNeeded: status))
            }
            // RSA: PKCS#1 v1.5 signature; EC: already a DER ECDSA-Sig-Value.
            return signature as Data
        }.value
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
