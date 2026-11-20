import ArgumentParser
import CryptoKit
import Foundation
import MDSignCore
import Security

struct TestSignCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "test-sign", abstract: "Sign random data with a card key and verify the signature.")

    @Option(name: .long, help: "Path to the PKCS#11 library (default: the first known Bit4id driver path).")
    var lib: String?

    @Option(name: .customLong("cert-id"), help: "Hex CKA_ID of the certificate to use (default: the preferred signing identity).")
    var certID: String?

    @Flag(name: .customLong("pin-stdin"), help: "Read the PIN as one line from stdin instead of prompting.")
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
            let identity = try select(from: identities)

            let algorithm: SignatureAlgorithm
            if case .rsa = identity.keyAlgorithm { algorithm = .rsaPKCS1v15SHA256 } else { algorithm = .ecdsaSHA256 }

            let random = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
            let digest = Data(SHA256.hash(data: random))
            let fromStdin = pinStdin
            let signature = try await provider.sign(digest: digest, algorithm: algorithm, identity: identity) { request in
                FileHandle.standardError.write(Data("Token: \(request.tokenLabel)\n".utf8))
                switch request.hint {
                case .finalTry:
                    printWarning("final PIN attempt: one more wrong PIN will block the card")
                case .countLow:
                    printWarning("only a few PIN attempts remain before the card is blocked")
                case .normal:
                    break
                }
                do {
                    return try PINInput.read(prompt: "PIN: ", fromStdin: fromStdin)
                } catch let failure as CLIFailure {
                    printError(failure.message)
                    throw CancellationError()
                }
            }

            guard verify(signature, digest: digest, algorithm: algorithm, certificateDER: identity.certificateDER) else {
                throw CLIFailure(message: "the signature does not verify against the certificate's public key")
            }
            print("OK \(algorithm) \(identity.subjectCommonName)")
        }
    }

    private func select(from identities: [SigningIdentity]) throws -> SigningIdentity {
        if let certID {
            let wanted = try parseHex(certID)
            guard let match = SigningIdentity.preferred(identities.filter { $0.keyID == wanted }) else {
                throw CLIFailure(message: "no identity with --cert-id \(certID) on the card")
            }
            return match
        }
        guard let preferred = SigningIdentity.preferred(identities) else {
            throw CLIFailure(message: "no signing identity found on the card")
        }
        return preferred
    }

    private func parseHex(_ text: String) throws -> Data {
        let digits = Array(text.utf8)
        guard !digits.isEmpty, digits.count % 2 == 0 else {
            throw CLIFailure(message: "--cert-id must be an even number of hex digits, e.g. 02")
        }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[index..<index + 2], as: UTF8.self), radix: 16) else {
                throw CLIFailure(message: "--cert-id must be hex digits, e.g. 02")
            }
            bytes.append(byte)
        }
        return Data(bytes)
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
