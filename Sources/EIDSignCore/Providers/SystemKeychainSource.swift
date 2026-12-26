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
        var query: [CFString: Any] = [
            kSecClass: kSecClassIdentity,
            kSecMatchLimit: kSecMatchLimitAll,
            kSecReturnRef: true,
            kSecReturnAttributes: true,
        ]
        let keychain = try keychainFile.map(Self.open)
        if let keychain { query[kSecMatchSearchList] = [keychain] }

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw SigningProviderError.keychain(status: status) }

        let entries = result as? [[CFString: Any]] ?? []
        // macOS looks for intermediates only in the search list; a keychain file outside it supplies its own.
        let candidates = keychain.map(Self.certificates) ?? []
        return entries.compactMap { entry in
            guard let ref = entry[kSecValueRef], CFGetTypeID(ref as CFTypeRef) == SecIdentityGetTypeID() else { return nil }
            let identity = ref as! SecIdentity   // type checked above
            var certificate: SecCertificate?
            var key: SecKey?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
                  SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, let key
            else { return nil }
            return KeychainItem(
                certificateDER: SecCertificateCopyData(certificate) as Data, privateKey: key,
                intermediatesDER: Self.intermediates(of: certificate, candidates: candidates),
                isTokenBacked: entry[kSecAttrTokenID] != nil)
        }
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

    /// The chain macOS builds for the certificate, without the certificate itself and without a self-signed root.
    /// Trust is not required: an organisation's own CA is usually not trusted by macOS, and the chain is still useful.
    /// `candidates` are extra certificates the chain may be built from, besides those macOS finds itself.
    private static func intermediates(of certificate: SecCertificate, candidates: [SecCertificate]) -> [Data] {
        var trust: SecTrust?
        let input = [certificate] + candidates
        guard SecTrustCreateWithCertificates(input as CFArray, SecPolicyCreateBasicX509(), &trust) == errSecSuccess,
              let trust else { return [] }
        _ = SecTrustEvaluateWithError(trust, nil)   // builds the chain; the verdict does not matter here
        let chain = (SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }
        var rest = Array(chain.dropFirst())
        if let last = rest.last, (try? CertificateFacts(der: last))?.isSelfSigned == true { rest.removeLast() }
        return rest
    }
}
