import ArgumentParser
import CryptoKit
import Foundation
import EIDSignCore
import Security

struct TestSignCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "test-sign", abstract: "Sign random data with a card key and verify the signature.")

    @Option(name: .long, help: "Path to the PKCS#11 library (default: the first known Bit4id driver path).")
    var lib: String?

    @Option(name: .customLong("cert-id"), help: "Hex CKA_ID of the certificate to use (default: the preferred signing identity).")
    var certID: String?

    @Flag(name: .customLong("pin-stdin"), help: """
        For test tokens only: read the PIN as one line from stdin instead of prompting. Refused (no PIN is sent) \
        when the token reports few PIN attempts left.
        """)
    var pinStdin = false

    func run() async throws {
        try await reportingFailures {
            let path = try resolveLibraryPath(lib)
            // One module for the whole run: the driver is initialized once and finalized at the end.
            let module = try PKCS11Module(libraryPath: path)
            defer { withExtendedLifetime(module) {} }
            let slots = try await module.slotsWithTokens()
            guard !slots.isEmpty else {
                throw CLIFailure(message: "no token present; insert the card and check the reader")
            }
            let provider = try PKCS11Provider.load(libraryPath: path)
            let identities = try await provider.identities()
            let identity = try selectIdentity(from: identities, certID: certID)
            try requireValidCertificate(identity)   // before the PIN prompt

            let algorithm: SignatureAlgorithm
            if case .rsa = identity.keyAlgorithm { algorithm = .rsaPKCS1v15SHA256 } else { algorithm = .ecdsaSHA256 }

            let random = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
            let digest = Data(SHA256.hash(data: random))
            let signature = try await provider.sign(
                digest: digest, algorithm: algorithm, identity: identity, pin: makePinSource(fromStdin: pinStdin))

            guard verify(signature, digest: digest, algorithm: algorithm, certificateDER: identity.certificateDER) else {
                throw CLIFailure(message: "the signature does not verify against the certificate's public key")
            }
            print("OK \(algorithm) \(identity.subjectCommonName)")
        }
    }

    private func verify(_ signature: Data, digest: Data, algorithm: SignatureAlgorithm, certificateDER: Data) -> Bool {
        guard let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData),
              let key = SecCertificateCopyKey(certificate) else { return false }
        let secAlgorithm: SecKeyAlgorithm = switch algorithm {
        case .rsaPKCS1v15SHA256: .rsaSignatureDigestPKCS1v15SHA256
        case .ecdsaSHA256: .ecdsaSignatureDigestX962SHA256
        }
        var error: Unmanaged<CFError>?
        return SecKeyVerifySignature(key, secAlgorithm, digest as CFData, signature as CFData, &error)
    }
}
