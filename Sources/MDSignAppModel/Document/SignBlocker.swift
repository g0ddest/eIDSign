import Foundation
import MDSignStamp

/// A reason why "Подписать…" is unavailable.
public enum SignBlocker: Sendable, Equatable {
    case document(DocumentIssue)
    case noDriver, driverFailed, noCard, noCertificate, cardError
    case certificateExpired(Date)
    /// The card's PIN is blocked; only unblocking at ASP helps.
    case pinLocked
    case noTemplate
    case templateProblem(templateName: String, TemplateProblem)
}

public enum OutputPreview: Sendable, Equatable {
    case nextToOriginal(fileName: String)
    case askOnSigning
}
