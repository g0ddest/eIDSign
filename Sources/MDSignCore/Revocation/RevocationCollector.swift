import Foundation

public struct RevocationData: Sendable, Equatable {
    public var certificates: [Data]
    public var ocsps: [Data]
    public var crls: [Data]
    /// DER of every chain certificate known to be revoked (OCSP `revoked`, or listed in a CRL from its issuer).
    /// Not a fetch problem, so never repeated in `failures`.
    public var revoked: [Data]
    /// Diagnostics for fetches that failed (English, for logs; not user-facing).
    public var failures: [String]

    public init(certificates: [Data] = [], ocsps: [Data] = [], crls: [Data] = [], revoked: [Data] = [], failures: [String] = []) {
        self.certificates = certificates
        self.ocsps = ocsps
        self.crls = crls
        self.revoked = revoked
        self.failures = failures
    }
}

/// Which revocation sources a collection may use.
public struct RevocationSources: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let ocsp = RevocationSources(rawValue: 1)
    public static let crl = RevocationSources(rawValue: 2)
    public static let all: RevocationSources = [.ocsp, .crl]
}

/// Collects certificates, OCSP responses and CRLs for chains (signer, TSA). Failures are recorded, never thrown.
public struct RevocationCollector: Sendable {
    private let ocsp: OCSPClient
    private let crl: CRLFetcher

    public init(http: HTTPClient) {
        ocsp = OCSPClient(http: http)
        crl = CRLFetcher(http: http)
    }

    public func collect(chains: [[Data]]) async -> RevocationData {
        await collect(chains: chains, sources: .all)
    }

    public func collect(chains: [[Data]], sources: RevocationSources) async -> RevocationData {
        var data = RevocationData()
        // Parsed once; entries that are not X.509 certificates are dropped.
        let parsedChains = chains.map { chain in chain.compactMap { der in (try? CertificateFacts(der: der)) } }
        let pool = parsedChains.flatMap { $0 }
        var seen = Set<Data>()

        for chain in parsedChains {
            for cert in chain {
                guard seen.insert(cert.der).inserted else { continue }
                data.certificates.append(cert.der)
                guard !cert.isSelfSigned else { continue }
                let issuer = Self.issuer(of: cert, in: chain, pool: pool)
                if sources.contains(.ocsp) { await collectOCSP(for: cert, issuer: issuer, into: &data) }
                if sources.contains(.crl) { await collectCRLs(for: cert, into: &data) }
                if let disabled = Self.onlyDisabledSource(of: cert, sources: sources) {
                    let name = CertificateInfo.commonName(cert.certificate.subject) ?? "?"
                    record(["\(name): \(disabled) disabled"], in: &data)
                }
            }
        }
        return data
    }

    /// "ocsp" / "crl" when the certificate's only revocation URLs belong to a source that is switched off.
    private static func onlyDisabledSource(of cert: CertificateFacts, sources: RevocationSources) -> String? {
        let usable = (sources.contains(.ocsp) && !cert.ocspURLs.isEmpty) || (sources.contains(.crl) && !cert.crlURLs.isEmpty)
        guard !usable else { return nil }
        if !cert.ocspURLs.isEmpty { return "ocsp" }
        return cert.crlURLs.isEmpty ? nil : "crl"
    }

    /// The issuer is found by name (and signature), never by position: the same chain first, then every certificate
    /// passed to `collect`; a candidate whose key verifies the child's signature wins.
    private static func issuer(of cert: CertificateFacts, in chain: [CertificateFacts], pool: [CertificateFacts]) -> CertificateFacts? {
        let candidates = (chain + pool).filter { $0.subjectDER == cert.issuerDER && $0.der != cert.der }
        return candidates.first { cert.isSigned(by: $0) } ?? candidates.first
    }

    private func collectOCSP(for cert: CertificateFacts, issuer: CertificateFacts?, into data: inout RevocationData) async {
        guard !cert.ocspURLs.isEmpty else { return }
        guard let issuer else {
            record(["ocsp \(cert.ocspURLs[0].absoluteString): issuer not found"], in: &data)
            return
        }
        // Policy: the first answering URL wins; failures of alternates it superseded are not recorded.
        var failures: [String] = []
        for url in cert.ocspURLs {
            do {
                let result = try await ocsp.query(certDER: cert.der, issuerDER: issuer.der, url: url)
                if !data.ocsps.contains(result.response) { data.ocsps.append(result.response) }
                if result.isRevoked { markRevoked(cert, in: &data) }
                return                                                        // alternates: one answer is enough
            } catch {
                failures.append("ocsp \(url.absoluteString): \(describe(error))")
            }
        }
        record(failures, in: &data)
    }

    private func collectCRLs(for cert: CertificateFacts, into data: inout RevocationData) async {
        guard !cert.crlURLs.isEmpty else { return }
        // Same policy as OCSP: the first answering distribution point wins.
        var failures: [String] = []
        for url in cert.crlURLs {
            do {
                for fetched in try await crl.fetch(url: url) {
                    if !data.crls.contains(fetched) { data.crls.append(fetched) }
                    if CRLFetcher.lists(cert, in: fetched) { markRevoked(cert, in: &data) }
                }
                return
            } catch {
                failures.append("crl \(url.absoluteString): \(describe(error))")
            }
        }
        record(failures, in: &data)
    }

    private func markRevoked(_ cert: CertificateFacts, in data: inout RevocationData) {
        if !data.revoked.contains(cert.der) { data.revoked.append(cert.der) }
    }

    private func record(_ failures: [String], in data: inout RevocationData) {
        for failure in failures where !data.failures.contains(failure) { data.failures.append(failure) }
    }

    private func describe(_ error: Error) -> String {
        if let error = error as? RevocationError { return String(describing: error) }
        return error.localizedDescription
    }
}
