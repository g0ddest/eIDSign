import Foundation

/// What the signed document's window shows besides the outcome (spec UI §4). Taken from the original's session when
/// the PIN is sent.
struct ResultDetails: Equatable {
    /// The page of a visible stamp (0-based); nil for an invisible signature.
    var stampPage: Int?
    /// The stamp's rectangle in that page's own (unrotated) space: result mode scrolls it into view.
    var stampRect: CGRect?
    /// That page has /Rotate ≠ 0: PDFKit's offscreen drawing (thumbnails, Quick Look) leaves the stamp out there (A10).
    var stampPageRotated = false
    /// The signer certificate's end of validity, named by the yellow banners (L2, L3).
    var certificateExpiry: Date?
    /// The timestamp was skipped by the «sign without a timestamp» setting rather than chosen in the sheet (TS2).
    var timestampSkippedBySettings = false
}
