import Foundation

/// Downloads the CRLs named in a certificate's CRL distribution points (http/https only; ldap and other schemes
/// are skipped). DER, PEM and PKCS#7-wrapped CRLs are accepted by content and returned as DER CertificateLists.
public struct CRLFetcher: Sendable {
    private let http: HTTPClient

    public init(http: HTTPClient) {
        self.http = http
    }

    /// CRLs from every distribution point that answers; throws only when none does (the first error).
    public func fetch(certDER: Data) async throws -> [Data] {
        guard let facts = try? CertificateFacts(der: certDER) else { throw RevocationError.badResponse }
        guard !facts.crlURLs.isEmpty else { throw RevocationError.noURL }
        var crls: [Data] = []
        var firstError: RevocationError?
        for url in facts.crlURLs {
            do {
                for crl in try await fetch(url: url) where !crls.contains(crl) { crls.append(crl) }
            } catch let error as RevocationError {
                firstError = firstError ?? error
            }
        }
        if crls.isEmpty, let firstError { throw firstError }
        return crls
    }

    func fetch(url: URL) async throws -> [Data] {
        let response: HTTPResponse
        do {
            response = try await http.send(HTTPRequest(url: url))
        } catch {
            throw RevocationError.network(error.localizedDescription)
        }
        guard response.status == 200 else { throw RevocationError.http(response.status) }
        let crls = PKIContainer.crls(in: response.body)
        guard !crls.isEmpty else { throw RevocationError.badResponse }
        return crls
    }
}
