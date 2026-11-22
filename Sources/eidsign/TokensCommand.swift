import ArgumentParser
import Foundation
import EIDSignCore

struct TokensCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "tokens", abstract: "List PKCS#11 slots, tokens and certificates.")

    @Option(name: .long, help: "Path to the PKCS#11 library (default: the first known Bit4id driver path).")
    var lib: String?

    func run() async throws {
        try await reportingFailures {
            let module = try PKCS11Module(libraryPath: try resolveLibraryPath(lib))
            let slots = try await module.slotsWithTokens()
            guard !slots.isEmpty else {
                print("No token present.")
                return
            }
            for slot in slots {
                let token = slot.token
                print("Slot \(slot.slotID): \(slot.slotDescription)")
                print("  Token: \(token.label) (\(token.manufacturer), \(token.model), serial \(token.serial))")
                print("  PIN: \(pinState(token))")
                // Informational: the driver's values are not verified and are not enforced anywhere.
                let range = [token.minPINLength, token.maxPINLength].map { $0.map(String.init) ?? "?" }
                print("  PIN length reported by the token: \(range.joined(separator: "-"))")
                do {
                    for certificate in try await module.certificates(slot: slot.slotID) {
                        print(line(for: certificate))
                    }
                } catch let error as SigningProviderError {
                    print("  Certificates unavailable: \(describe(error))")
                }
            }
        }
    }

    private func pinState(_ token: PKCS11TokenInfo) -> String {
        if token.isPINLocked { return "blocked" }
        switch token.pinHint {
        case .normal: return "ok"
        case .countLow: return "few attempts remaining"
        case .finalTry: return "final try (the next wrong PIN blocks the card)"
        }
    }

    private func line(for certificate: PKCS11Certificate) -> String {
        let id = certificate.id.map { String(format: "%02x", $0) }.joined()
        let head = "  Certificate id=\(id.isEmpty ? "-" : id) label=\"\(certificate.label)\""
        guard let summary = CertificateSummary(der: certificate.der) else {
            return head + " (not parseable as X.509)"
        }
        let date = summary.notAfter.formatted(.iso8601.year().month().day())
        return head
            + " CN=\"\(summary.subjectCommonName ?? "-")\""
            + " issuer=\"\(summary.issuerCommonName ?? "-")\""
            + " notAfter=\(date)"
            + " KU=[\(summary.keyUsage.joined(separator: ","))]"
            + " key=\(summary.keyAlgorithm.map(keyName) ?? "unsupported")"
            + (summary.isCA ? " CA" : "")
    }

    private func keyName(_ algorithm: KeyAlgorithm) -> String {
        switch algorithm {
        case .rsa(let bits): "RSA-\(bits)"
        case .ecP256: "EC-P256"
        case .ecP384: "EC-P384"
        }
    }
}
