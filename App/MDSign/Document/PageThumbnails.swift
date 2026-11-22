import AppKit
import Observation
import os
import PDFKit

/// The pictures of the thumbnail strip. Each page is rendered on demand with `PDFPage.thumbnail(of:for: .cropBox)`
/// (which turns the page by its /Rotate), off the main thread, and kept per page until the document changes. A request
/// whose cell has scrolled away before its turn comes is skipped, so fast scrolling through a long document does not
/// queue up pages nobody sees.
@MainActor @Observable
final class PageThumbnails {
    /// The box a thumbnail is fitted into, in points: a portrait page fills its height, a landscape page its width.
    static let size = CGSize(width: 80, height: 104)
    /// The picture taken out of `thumbnail(of:for:)` has as many pixels as the requested size has points, so the page
    /// is requested at twice the box: sharp on a Retina screen (the cell fits it into the box).
    private static let renderSize = CGSize(width: size.width * 2, height: size.height * 2)

    /// The pages of the strip; 0 for a locked or unreadable document.
    private(set) var pageCount = 0
    /// Changes with the document: a picture of an older revision is never shown or cached.
    private(set) var revision = 0

    /// The page view's document: labels only, read on the main thread.
    @ObservationIgnored private var document: PDFDocument?
    @ObservationIgnored private var renderer: ThumbnailRenderer?
    /// Bounded by memory (a thumbnail is up to 160 × 208 px, about 130 KB); NSCache also gives memory back under pressure.
    private let cache: NSCache<NSNumber, CGImage> = {
        let cache = NSCache<NSNumber, CGImage>()
        cache.totalCostLimit = 48 << 20
        return cache
    }()

    /// `data` are the bytes `document` was made from. A locked or unreadable document gets no thumbnails (the page
    /// view does not show it either).
    func setDocument(_ document: PDFDocument?, data: Data) {
        let readable = document.flatMap { $0.isLocked ? nil : $0 }
        self.document = readable
        renderer = readable == nil ? nil : ThumbnailRenderer(data: data)
        cache.removeAllObjects()
        revision += 1
        pageCount = readable?.pageCount ?? 0
    }

    /// The text under a thumbnail: the page's label, as PDFKit's own strip showed it (the number unless the document
    /// names its pages).
    func label(_ index: Int) -> String {
        document?.page(at: index)?.label ?? String(index + 1)
    }

    func cachedImage(_ index: Int) -> CGImage? {
        cache.object(forKey: NSNumber(value: index))
    }

    /// The thumbnail of a page, rendered now if it is not cached. nil when the calling task was cancelled before the
    /// page's turn came, or the document changed meanwhile.
    func image(_ index: Int) async -> CGImage? {
        if let cached = cachedImage(index) { return cached }
        guard let renderer else { return nil }
        let requested = revision
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let image = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
                renderer.render(page: index, fitting: Self.renderSize, unless: cancelled) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        guard requested == revision, let image else { return nil }
        cache.setObject(image, forKey: NSNumber(value: index), cost: image.bytesPerRow * image.height)
        return image
    }
}

/// Renders thumbnails on a serial queue from a `PDFDocument` of its own, made from the same bytes as the page view's
/// and touched only on that queue, so no PDFKit object is shared with the main thread.
private final class ThumbnailRenderer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "md.eidsign.thumbnails", qos: .userInitiated)
    private let data: Data
    private var document: PDFDocument?   // queue only
    private var opened = false           // queue only

    init(data: Data) {
        self.data = data
    }

    func render(page index: Int, fitting size: CGSize, unless cancelled: OSAllocatedUnfairLock<Bool>,
                completion: @escaping @Sendable (CGImage?) -> Void) {
        queue.async { [self] in
            guard !cancelled.withLock({ $0 }) else { return completion(nil) }
            if !opened {
                opened = true
                document = PDFDocument(data: data)
            }
            guard let page = document?.page(at: index) else { return completion(nil) }
            let thumbnail = page.thumbnail(of: size, for: .cropBox)
            completion(thumbnail.cgImage(forProposedRect: nil, context: nil, hints: nil))
        }
    }
}
