import Foundation
import EIDSignCore

/// What the sheet needs from the signing core. The PIN source and the progress callback are the only channels
/// between the sheet and the card.
public protocol SigningService: Sendable {
    func sign(pdf: Data, field: SignatureFieldSpec, identity: SigningIdentity, options: SigningOptions,
              pin: @escaping PinSource, progress: @escaping SigningProgress) async throws -> SigningResult
}

public protocol TimestampRecovering: Sendable {
    func retry() async throws -> SigningResult
    func continueWithoutTimestamp() async throws -> SigningResult
}

extension TimestampRecovery: TimestampRecovering {}

/// What the service turns `PAdESError.timestampFailed` into: the signature exists, only the timestamp is missing.
public struct TimestampUnavailable: Error {
    public let recovery: any TimestampRecovering
    /// English diagnostics for logs, never shown as is.
    public let detail: String

    public init(recovery: any TimestampRecovering, detail: String) {
        self.recovery = recovery
        self.detail = detail
    }
}

public struct PAdESSigningService: SigningService {
    private let signer: PAdESSigner

    /// The app passes one shared `URLSessionHTTPClient` for all signings.
    public init(provider: any SigningProvider, http: any HTTPClient = URLSessionHTTPClient()) {
        signer = PAdESSigner(provider: provider, http: http)
    }

    public func sign(pdf: Data, field: SignatureFieldSpec, identity: SigningIdentity, options: SigningOptions,
                     pin: @escaping PinSource, progress: @escaping SigningProgress) async throws -> SigningResult {
        do {
            return try await signer.sign(pdf: pdf, field: field, identity: identity, options: options,
                                         pin: pin, progress: progress)
        } catch PAdESError.timestampFailed(let recovery) {
            throw TimestampUnavailable(recovery: recovery, detail: String(describing: recovery.underlying))
        }
    }
}
