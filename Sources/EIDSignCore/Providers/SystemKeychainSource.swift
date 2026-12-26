import Foundation
import Security

/// Reads identities (certificate + private key) from the macOS Keychain.
public struct SystemKeychainSource: KeychainSource {
    private let keychainFile: URL?

    /// `nil` searches the user's keychain search list; a file restricts the search to that keychain alone.
    public init(keychainFile: URL? = nil) {
        self.keychainFile = keychainFile
    }

    public func items() throws -> [KeychainItem] {
        let keychain = try keychainFile.map(Self.open)
        let found = try Self.identities(in: keychain)
        // macOS looks for intermediates only in the search list; a keychain file outside it supplies its own.
        let candidates = keychain.map(Self.certificates) ?? []
        return found.map { identity in
            KeychainItem(certificateDER: identity.certificateDER, privateKey: identity.privateKey,
                         chainDER: Self.chain(of: identity.certificate, candidates: candidates),
                         isTokenBacked: identity.isTokenBacked)
        }
    }

    public func key(certificateSHA1: Data) throws -> KeychainKey? {
        let keychain = try keychainFile.map(Self.open)
        return try Self.identities(in: keychain)
            .first { KeychainProvider.keyID($0.certificateDER) == certificateSHA1 }
            .map { KeychainKey(privateKey: $0.privateKey, isTokenBacked: $0.isTokenBacked) }
    }

    private struct FoundIdentity {
        let certificate: SecCertificate
        let certificateDER: Data
        let privateKey: SecKey
        let isTokenBacked: Bool
    }

    /// Every identity in `keychain` (the search list when nil); no chain is built and no trust is evaluated.
    private static func identities(in keychain: SecKeychain?) throws -> [FoundIdentity] {
        var query: [CFString: Any] = [
            kSecClass: kSecClassIdentity,
            kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnRef: true,
            kSecReturnAttributes: true,
        ]
        if let keychain { query[kSecMatchSearchList] = [keychain] }

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw SigningProviderError.keychain(status: status) }

        let entries = result as? [[CFString: Any]] ?? []
        return entries.compactMap { entry in
            guard let ref = entry[kSecValueRef], CFGetTypeID(ref as CFTypeRef) == SecIdentityGetTypeID() else { return nil }
            let identity = ref as! SecIdentity   // type checked above
            var certificate: SecCertificate?
            var key: SecKey?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
                  SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key
            else { return nil }
            let keyAttributes = SecKeyCopyAttributes(key) as? [CFString: Any]
            return FoundIdentity(certificate: certificate, certificateDER: SecCertificateCopyData(certificate) as Data,
                                 privateKey: key,
                                 isTokenBacked: isTokenBacked(itemAttributes: entry, keyAttributes: keyAttributes))
        }
    }

    /// A CryptoTokenKit key (a smart card): the identity's attributes are mostly the certificate's, so the private
    /// key's own attributes are checked too, for a token ID or the token access group. Such a key must never be listed:
    /// signing with it would show a macOS PIN dialog outside eIDSign's PIN rules.
    static func isTokenBacked(itemAttributes: [CFString: Any], keyAttributes: [CFString: Any]?) -> Bool {
        if itemAttributes[kSecAttrTokenID] != nil { return true }
        guard let keyAttributes else { return false }
        if keyAttributes[kSecAttrTokenID] != nil { return true }
        return (keyAttributes[kSecAttrAccessGroup] as? String) == (kSecAttrAccessGroupToken as String)
    }

    /// `SecKeychainOpen` is deprecated but remains the only way to address one keychain file.
    private static func open(_ file: URL) throws -> SecKeychain {
        var keychain: SecKeychain?
        let status = SecKeychainOpen(file.path, &keychain)
        guard status == errSecSuccess, let keychain else { throw SigningProviderError.keychain(status: status) }
        return keychain
    }

    /// Every certificate stored in the keychain (none when it cannot be read).
    private static func certificates(in keychain: SecKeychain) -> [SecCertificate] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassCertificate,
            kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnRef: true,
            kSecMatchSearchList: [keychain],
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return [] }
        return result as? [SecCertificate] ?? []
    }

    /// The chain macOS builds for the certificate from what it has locally, without the certificate itself; a
    /// self-signed root it found is kept. Trust is not required: an organisation's own CA is usually not trusted by
    /// macOS, and the chain is still useful. No network: `CertificateChainBuilder` fetches AIA itself, through the
    /// app's HTTP client, and this runs at every refresh of the list. `candidates` are extra certificates the chain
    /// may be built from, besides those macOS finds itself.
    private static func chain(of certificate: SecCertificate, candidates: [SecCertificate]) -> [Data] {
        var trust: SecTrust?
        let input = [certificate] + candidates
        guard SecTrustCreateWithCertificates(input as CFArray, SecPolicyCreateBasicX509(), &trust) == errSecSuccess,
              let trust else { return [] }
        SecTrustSetNetworkFetchAllowed(trust, false)
        _ = SecTrustEvaluateWithError(trust, nil)   // builds the chain; the verdict does not matter here
        let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
        return chain.dropFirst().map { SecCertificateCopyData($0) as Data }
    }
}
