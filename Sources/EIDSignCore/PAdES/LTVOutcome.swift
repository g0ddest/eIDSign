import Foundation
import X509

/// The pure decisions of the LTV stage, separate from `PAdESSigner.finish` so each case is testable without a network.
extension PAdESSigner {
    /// Throws when a revoked certificate makes the card signature invalid: the signer itself, or any other certificate
    /// of the signer's chain (an issuing CA). A revoked TSA-chain certificate is not refused (see `ltvOutcome`).
    static func refuseRevoked(_ revocation: RevocationData, signer: Data, signerChain: [Data]) throws {
        if revocation.revoked.contains(signer) { throw PAdESError.signerCertificateRevoked }
        if revocation.revoked.contains(where: signerChain.contains) { throw PAdESError.issuerCertificateRevoked }
    }

    /// The last certificate of every chain that does not end in a self-signed certificate: its issuer was not found, so
    /// neither a revocation request nor a path to a trust anchor can be established from the DSS.
    static func incompleteChainEnds(_ chains: [[Data]]) -> [Data] {
        chains.compactMap { chain in
            guard let last = chain.last, let facts = try? CertificateFacts(der: last), !facts.isSelfSigned else { return nil }
            return last
        }
    }

    /// B-LT only when a timestamp exists (the caller guarantees it) and every certificate is covered, nothing in a chain
    /// is revoked, the TSA chain was found and the DSS was written. Failures of redundant sources do not downgrade.
    static func ltvOutcome(revocation: RevocationData, incompleteChainEnds: [Data] = [], tsaChainFound: Bool,
                           dssFailure: String?) -> (level: PAdESLevel, warnings: [SigningWarning]) {
        var problems: [String] = []
        func add(_ problem: String) { if !problems.contains(problem) { problems.append(problem) } }
        for der in revocation.uncovered { add("\(name(of: der)): no revocation data") }
        for der in incompleteChainEnds { add("\(name(of: der)): issuer certificate not found") }
        revocation.failures.forEach(add)
        if !tsaChainFound { add("timestamp: the TSA certificate was not found in the token") }
        for der in revocation.revoked { add("revoked certificate in a chain: \(name(of: der))") }
        if let dssFailure { add(dssFailure) }

        let downgraded = !revocation.uncovered.isEmpty || !incompleteChainEnds.isEmpty || !tsaChainFound || !revocation.revoked.isEmpty || dssFailure != nil
        if downgraded { return (.bt, [.ltvIncomplete(problems)]) }
        return (.blt, revocation.failures.isEmpty ? [] : [.revocationSourceFailed(revocation.failures)])
    }

    private static func name(of der: Data) -> String {
        (try? CertificateFacts(der: der)).flatMap { CertificateInfo.commonName($0.certificate.subject) } ?? "?"
    }
}
