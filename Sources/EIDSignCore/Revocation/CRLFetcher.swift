import Foundation
import SwiftASN1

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

    /// True when `crl` was issued by `cert`'s issuer (same Name) and lists the certificate's serial number.
    /// TBSCertList ::= SEQUENCE { [version], signature, issuer, thisUpdate, [nextUpdate], [revokedCertificates], ... }
    static func lists(_ cert: CertificateFacts, in crl: Data) -> Bool {
        guard let root = try? DER.parse([UInt8](crl)), case .constructed(let top) = root.content,
              let tbs = Array(top).first, case .constructed(let tbsNodes) = tbs.content else { return false }
        var fields = Array(tbsNodes)
        if fields.first?.identifier == .integer { fields.removeFirst() }
        guard fields.count >= 4, Data(fields[1].encodedBytes) == cert.issuerDER,
              let revoked = fields.dropFirst(3).first(where: { $0.identifier == .sequence }),
              case .constructed(let entries) = revoked.content else { return false }
        let wanted = cert.serialBytes.drop(while: { $0 == 0 })
        for entry in entries {
            guard case .constructed(let parts) = entry.content, let serialNode = Array(parts).first,
                  serialNode.identifier == .integer, case .primitive(let serial) = serialNode.content else { continue }
            if serial.drop(while: { $0 == 0 }).elementsEqual(wanted) { return true }
        }
        return false
    }
}
