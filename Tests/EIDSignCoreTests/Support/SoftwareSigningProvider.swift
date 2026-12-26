import CryptoKit
import Foundation
@preconcurrency import Security
import Synchronization
import SwiftASN1
@testable import EIDSignCore

/// A `SigningProvider` backed by a Fixtures/pki software key; counts PIN requests.
final class SoftwareSigningProvider: SigningProvider, Sendable {
    let id = "software"
    private let name: String
    private let key: SecKey
    private let calls = Mutex(0)

    var pinCalls: Int { calls.withLock { $0 } }

    init(name: String) throws {
        self.name = name
        self.key = try Self.privateKey(name: name)
    }

    /// The Fixtures/pki `<name>.key.pem` private key as a `SecKey` (RSA or P-256).
    static func privateKey(name: String) throws -> SecKey {
        let pem = try String(contentsOf: TestEnv.fixtures.appendingPathComponent("pki/\(name).key.pem"), encoding: .utf8)
        let identity = try TestEnv.identity(name)
        let keyData: Data
        let keyType: CFString
        switch identity.keyAlgorithm {
        case .rsa:
            // SecKey wants PKCS#1 RSAPrivateKey: unwrap the PKCS#8 PrivateKeyInfo.
            let document = try PEMDocument(pemString: pem)
            keyData = try Self.pkcs1(fromPKCS8: document.derBytes)
            keyType = kSecAttrKeyTypeRSA
        case .ecP256:
            keyData = try P256.Signing.PrivateKey(pemRepresentation: pem).x963Representation
            keyType = kSecAttrKeyTypeECSECPrimeRandom
        case .ecP384:
            throw SigningProviderError.unsupportedKey
        }
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(
            keyData as CFData, [kSecAttrKeyType: keyType, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, &error)
        else { throw error!.takeRetainedValue() as Error }
        return key
    }

    func identities() async throws -> [SigningIdentity] { [try TestEnv.identity(name)] }

    func sign(digest: Data, algorithm: SignatureAlgorithm, identity: SigningIdentity, pin: PinSource) async throws -> Data {
        calls.withLock { $0 += 1 }
        var pinBytes = try await pin(PinRequest(tokenLabel: identity.tokenLabel, hint: .normal))
        defer { for i in pinBytes.indices { pinBytes[i] = 0 } }
        let secAlgorithm: SecKeyAlgorithm = switch algorithm {
        case .rsaPKCS1v15SHA256: .rsaSignatureDigestPKCS1v15SHA256
        case .ecdsaSHA256: .ecdsaSignatureDigestX962SHA256
        }
        var error: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, secAlgorithm, digest as CFData, &error) else {
            throw error!.takeRetainedValue() as Error
        }
        return signature as Data
    }

    private static func pkcs1(fromPKCS8 der: [UInt8]) throws -> Data {
        try DER.sequence(DER.parse(der), identifier: .sequence) { nodes in
            _ = try ArraySlice<UInt8>(derEncoded: &nodes)               // version
            _ = try ASN1Any(derEncoded: &nodes)                         // algorithm
            let inner = try ASN1OctetString(derEncoded: &nodes)
            return Data(inner.bytes)
        }
    }
}
