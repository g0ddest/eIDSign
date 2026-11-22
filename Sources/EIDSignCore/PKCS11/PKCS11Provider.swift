import Foundation

extension Array where Element == UInt8 {
    /// Overwrites the bytes with zeros in a way the optimizer may not drop.
    public mutating func zeroize() {
        withUnsafeMutableBytes { raw in
            if let base = raw.baseAddress { _ = memset_s(base, raw.count, 0, raw.count) }
        }
    }
}

extension SigningIdentity {
    /// nonRepudiation, then the later notAfter, then the lower slot id, then the lower key id.
    public static func preferred(_ ids: [SigningIdentity]) -> SigningIdentity? {
        ids.min { a, b in
            if a.isNonRepudiation != b.isNonRepudiation { return a.isNonRepudiation }
            if a.notAfter != b.notAfter { return a.notAfter > b.notAfter }
            if a.slotID != b.slotID { return a.slotID < b.slotID }
            return a.keyID.lexicographicallyPrecedes(b.keyID)
        }
    }
}

public final class PKCS11Provider: SigningProvider {
    public let id: String
    private let backend: PKCS11Backend

    init(backend: PKCS11Backend, id: String) {
        self.backend = backend
        self.id = id
    }

    public static func load(libraryPath: String) throws -> PKCS11Provider {
        let module = try PKCS11Module(libraryPath: libraryPath)
        return PKCS11Provider(backend: module, id: "pkcs11:" + (libraryPath as NSString).lastPathComponent)
    }

    public func identities() async throws -> [SigningIdentity] {
        var result: [SigningIdentity] = []
        var firstFailure: SigningProviderError?
        for slot in try await backend.slotsWithTokens() {
            // A blank or foreign token holds no identities and its read errors are no news: skipped, not surfaced.
            guard slot.token.flags & PKCS11TokenFlag.tokenInitialized != 0 else { continue }
            let certificates: [PKCS11Certificate]
            do {
                certificates = try await backend.certificates(slot: slot.slotID)
            } catch let error as SigningProviderError {
                // Removed meanwhile, a foreign or uninitialized card in another reader, a device error...:
                // one unreadable token never hides the others.
                pkcs11Log.info("slot \(slot.slotID, privacy: .public) skipped: \(error.logDescription, privacy: .public)")
                firstFailure = firstFailure ?? error
                continue
            }
            // Certificates that do not parse or use an unsupported key are not identities.
            let parsed = certificates.compactMap { certificate in
                (try? CertificateInfo.identityFields(der: certificate.der)).map { (certificate, $0) }
            }
            let chain = parsed.filter { $0.1.isCA }.map(\.0.der)
            for (certificate, fields) in parsed where !fields.isCA {
                result.append(SigningIdentity(
                    providerID: id, tokenLabel: slot.token.label, slotID: slot.slotID, keyID: certificate.id,
                    certificateDER: certificate.der, chainDER: chain, keyAlgorithm: fields.keyAlgorithm,
                    subjectCommonName: fields.cn, isNonRepudiation: fields.nonRepudiation, notAfter: fields.notAfter))
            }
        }
        // Nothing found while an initialized token could not be read: that is the cause, not "no identity".
        if result.isEmpty, let firstFailure { throw firstFailure }
        return result
    }

    public func sign(
        digest: Data, algorithm: SignatureAlgorithm, identity: SigningIdentity, pin: PinSource
    ) async throws -> Data {
        let mechanism: PKCS11Mechanism
        switch (algorithm, identity.keyAlgorithm) {
        case (.rsaPKCS1v15SHA256, .rsa): mechanism = .rsaPKCS
        case (.ecdsaSHA256, .ecP256), (.ecdsaSHA256, .ecP384): mechanism = .ecdsa
        default: throw SigningProviderError.unsupportedKey
        }
        guard digest.count == 32 else { throw SigningProviderError.unsupportedKey }

        let token = try await backend.tokenInfo(slot: identity.slotID)
        // A locked card must not even prompt: every attempt is pointless.
        if token.isPINLocked { throw SigningProviderError.pinLocked }

        var pinBytes: [UInt8]
        do {
            pinBytes = try await pin(PinRequest(tokenLabel: token.label, hint: token.pinHint))
        } catch is CancellationError {
            throw SigningProviderError.userCancelled
        }
        defer { pinBytes.zeroize() }
        // Nothing entered is a cancellation; an empty PIN never reaches the token, which may count it as wrong.
        guard !pinBytes.isEmpty else { throw SigningProviderError.userCancelled }

        switch mechanism {
        case .rsaPKCS:
            return try await backend.sign(
                slot: identity.slotID, keyID: identity.keyID, mechanism: .rsaPKCS,
                data: DigestInfo.sha256(digest), pin: pinBytes)
        case .ecdsa:
            let raw = try await backend.sign(
                slot: identity.slotID, keyID: identity.keyID, mechanism: .ecdsa, data: digest, pin: pinBytes)
            return try ECDSASignature.der(fromRaw: raw)
        }
    }
}
