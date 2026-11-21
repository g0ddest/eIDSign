import Foundation
import SwiftASN1
import X509

public enum PAdESLevel: String, Sendable {
    case bb = "B-B"
    case bt = "B-T"
    case blt = "B-LT"
}

public enum SigningWarning: Sendable, Equatable {
    case timestampSkipped
    /// Diagnostics (English, for logs) about revocation data that could not be collected.
    case ltvIncomplete([String])
}

public struct SigningResult: Sendable {
    public let pdf: Data
    public let level: PAdESLevel
    public let warnings: [SigningWarning]

    public init(pdf: Data, level: PAdESLevel, warnings: [SigningWarning]) {
        self.pdf = pdf
        self.level = level
        self.warnings = warnings
    }
}

/// A step of a signing run, reported through `SigningProgress` as it begins.
public enum SigningStage: Sendable, Equatable {
    case signingWithCard
    case timestamp
    case revocation
}

/// Called synchronously on the signing task; never receives PIN data.
public typealias SigningProgress = @Sendable (SigningStage) -> Void

public struct SigningOptions: Sendable {
    public var tsaURL: URL? = URL(string: "http://tsp.pki.gov.md/moldsign2/")
    public var addLTV = true
    public var includeOCSP = true
    public var includeCRLs = true
    public var reservedBytes = SignaturePreparer.defaultReservedBytes

    public init() {}
}

public enum PAdESError: Error {
    /// The timestamp request failed after the PIN was already used; the recovery re-uses the signed draft.
    case timestampFailed(TimestampRecovery)
    /// The signer's certificate is revoked (OCSP or CRL); no PDF is produced.
    case signerCertificateRevoked
}

/// Everything signed so far; a timestamp is the only thing missing.
struct PendingSignature: Sendable {
    let prepared: PreparedSignature
    let draft: CMSSignatureDraft
    let signerChain: [Data]
    let identity: SigningIdentity
    let options: SigningOptions
    let progress: SigningProgress?
}

public struct TimestampRecovery: Sendable {
    public let underlying: TSAError
    private let signer: PAdESSigner
    private let pending: PendingSignature

    init(underlying: TSAError, signer: PAdESSigner, pending: PendingSignature) {
        self.underlying = underlying
        self.signer = signer
        self.pending = pending
    }

    /// Asks the TSA again with the same signature value; the PIN is never requested again.
    /// A new failure throws `PAdESError.timestampFailed` again.
    public func retry() async throws -> SigningResult {
        try await signer.timestampAndFinish(pending)
    }

    /// B-B result: no timestamp, no DSS, `.timestampSkipped`.
    public func continueWithoutTimestamp() async throws -> SigningResult {
        try await signer.finish(pending, token: nil, skippedTimestamp: true)
    }
}

public final class PAdESSigner: Sendable {
    private let provider: SigningProvider
    private let http: HTTPClient

    public init(provider: SigningProvider, http: HTTPClient = URLSessionHTTPClient()) {
        self.provider = provider
        self.http = http
    }

    public func sign(pdf: Data, field: SignatureFieldSpec, identity: SigningIdentity,
                     options: SigningOptions, pin: PinSource) async throws -> SigningResult {
        try await sign(pdf: pdf, field: field, identity: identity, options: options, pin: pin, progress: nil)
    }

    public func sign(pdf: Data, field: SignatureFieldSpec, identity: SigningIdentity, options: SigningOptions,
                     pin: PinSource, progress: SigningProgress?) async throws -> SigningResult {
        let model = try PDFDocumentModel(data: pdf)
        let prepared = try SignaturePreparer.prepare(document: model, spec: field, reservedBytes: options.reservedBytes)
        // Network lookups for the chain happen before the PIN is requested.
        let signerChain = await CertificateChainBuilder(http: http)
            .buildChain(leafDER: identity.certificateDER, available: identity.chainDER)
        progress?(.signingWithCard)
        let draft = try await CAdESSigner.sign(
            contentDigest: prepared.signedBytesDigest(), identity: identity,
            chainDER: signerChain, provider: provider, pin: pin)
        let pending = PendingSignature(prepared: prepared, draft: draft, signerChain: signerChain,
                                       identity: identity, options: options, progress: progress)
        guard options.tsaURL != nil else { return try await finish(pending, token: nil, skippedTimestamp: false) }
        return try await timestampAndFinish(pending)
    }

    func timestampAndFinish(_ pending: PendingSignature) async throws -> SigningResult {
        guard let url = pending.options.tsaURL else { return try await finish(pending, token: nil, skippedTimestamp: false) }
        let token: TimestampToken
        pending.progress?(.timestamp)
        do {
            token = try await TSAClient(url: url, http: http).timestamp(pending.draft.signatureValue)
        } catch let error as TSAError {
            throw PAdESError.timestampFailed(TimestampRecovery(underlying: error, signer: self, pending: pending))
        }
        return try await finish(pending, token: token, skippedTimestamp: false)
    }

    func finish(_ pending: PendingSignature, token: TimestampToken?, skippedTimestamp: Bool) async throws -> SigningResult {
        let cms = try pending.draft.encodedContentInfo(timestampToken: token?.der)
        let signed = try pending.prepared.embedding(cms: cms)
        var warnings: [SigningWarning] = skippedTimestamp ? [.timestampSkipped] : []
        guard let token else { return SigningResult(pdf: signed, level: .bb, warnings: warnings) }
        let options = pending.options
        guard options.addLTV, options.includeOCSP || options.includeCRLs else {
            return SigningResult(pdf: signed, level: .bt, warnings: warnings)
        }
        pending.progress?(.revocation)

        var chains = [pending.signerChain]
        var problems: [String] = []
        if let tsaChain = await Self.tsaChain(for: token, builder: CertificateChainBuilder(http: http)) {
            chains.append(tsaChain)
        } else {
            problems.append("timestamp: the TSA certificate was not found in the token")
        }
        var sources: RevocationSources = []
        if options.includeOCSP { sources.insert(.ocsp) }
        if options.includeCRLs { sources.insert(.crl) }
        let revocation = await RevocationCollector(http: http).collect(chains: chains, sources: sources)
        if revocation.revoked.contains(pending.identity.certificateDER) { throw PAdESError.signerCertificateRevoked }
        problems += revocation.failures
        for der in revocation.revoked {
            let name = (try? CertificateFacts(der: der)).flatMap { CertificateInfo.commonName($0.certificate.subject) } ?? "?"
            problems.append("revoked certificate in a chain: \(name)")
        }

        let pdf = try DSSWriter.addDSS(to: signed, revocation: revocation)
        if problems.isEmpty { return SigningResult(pdf: pdf, level: .blt, warnings: warnings) }
        warnings.append(.ltvIncomplete(problems))
        return SigningResult(pdf: pdf, level: .bt, warnings: warnings)
    }
}

// MARK: - TSA chain

extension PAdESSigner {
    /// The TSA signer chain (leaf first) built from the token's own certificates (which arrive in SET order,
    /// not chain order) and AIA; nil when the TSA certificate cannot be identified.
    static func tsaChain(for token: TimestampToken, builder: CertificateChainBuilder) async -> [Data]? {
        guard let leaf = tsaSignerCertificate(in: token) else { return nil }
        return await builder.buildChain(leafDER: leaf, available: token.certificatesDER)
    }

    /// The certificate with id-kp-timeStamping; failing that, the one named by the SignerInfo's sid.
    /// Entries that are not X.509 certificates are skipped.
    static func tsaSignerCertificate(in token: TimestampToken) -> Data? {
        let parsed = token.certificatesDER.compactMap { try? CertificateFacts(der: $0) }
        let timeStamping = parsed.first { facts in
            ((try? facts.certificate.extensions.extendedKeyUsage) ?? nil)?.contains(.timeStamping) == true
        }
        if let timeStamping { return timeStamping.der }
        guard let sid = signerIdentifier(in: token.der) else { return nil }
        return parsed.first { $0.issuerDER == sid.issuer && $0.serialBytes == sid.serial }?.der
    }

    /// IssuerAndSerialNumber of the first SignerInfo of a SignedData ContentInfo.
    private static func signerIdentifier(in contentInfo: Data) -> (issuer: Data, serial: Data)? {
        func children(_ node: ASN1Node) -> [ASN1Node]? {
            guard case .constructed(let nodes) = node.content else { return nil }
            return Array(nodes)
        }
        guard let root = try? DER.parse([UInt8](contentInfo)), let top = children(root), top.count == 2,
              let wrapped = children(top[1])?.first, let signedData = children(wrapped),
              let signerInfos = signedData.last, signerInfos.identifier == .set,
              let info = children(signerInfos)?.first, let fields = children(info), fields.count >= 2,
              fields[1].identifier == .sequence, let sid = children(fields[1]), sid.count == 2,
              case .primitive(let serial) = sid[1].content else { return nil }
        return (Data(sid[0].encodedBytes), Data(serial))
    }
}
