import AppKit
import SwiftUI

/// The thumbnail strip of the sidebar, built from SwiftUI views only (ruling A38). PDFKit's own strip was made of image
/// views, created lazily, that register for file drags and refuse PDFs, so a PDF dropped on them was lost. Here no view
/// registers drag types except the strip's own drop destination, which opens the PDF like the page and the window do.
///
/// The current page is highlighted and kept in view; a click shows that page in the stage, and ↑/↓ step through the
/// pages while the strip has focus.
struct ThumbnailSidebar: View {
    let model: DocumentWindowModel
    /// PDF files dropped on the strip; true if any was opened.
    let onDropFiles: ([URL]) -> Bool

    @FocusState private var focused: Bool

    var body: some View {
        let thumbnails = model.thumbnails
        let count = thumbnails.pageCount
        let current = model.currentPageIndex
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(0..<count, id: \.self) { index in
                        ThumbnailCell(thumbnails: thumbnails, index: index, pageCount: count,
                                      isCurrent: index == current, emphasized: focused)
                            .id(index)
                            .onTapGesture {
                                focused = true
                                model.goToPage(index)
                            }
                            .accessibilityAction { model.goToPage(index) }
                    }
                }
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
            }
            .onAppear { proxy.scrollTo(current) }
            .onChange(of: current) { _, page in proxy.scrollTo(page) }
        }
        .accessibilityIdentifier(AXID.Doc.thumbnails)
        .focusable(interactions: .edit)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { urls, _ in onDropFiles(urls) }
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        model.goToPage(model.currentPageIndex + delta)
        return .handled
    }
}

/// One page: its picture in a fixed box (so every cell has the same height and the strip scrolls exactly to any page)
/// and its label; the current page has a rounded highlight, in the accent colour while the strip has focus.
private struct ThumbnailCell: View {
    let thumbnails: PageThumbnails
    let index: Int
    let pageCount: Int
    let isCurrent: Bool
    let emphasized: Bool

    private struct Request: Equatable {
        let revision: Int
        let index: Int
    }

    @State private var loaded: (revision: Int, image: CGImage)?

    var body: some View {
        let revision = thumbnails.revision
        // A cached picture is drawn at once, so a page that scrolls back into view does not flash its placeholder.
        let image = loaded.flatMap { $0.revision == revision ? $0.image : nil } ?? thumbnails.cachedImage(index)
        let highlight = emphasized ? Color.accentColor : Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
        VStack(spacing: 3) {
            Group {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .shadow(color: .black.opacity(0.3), radius: 1, y: 0.5)
                } else {
                    Rectangle()
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.6))
                        .aspectRatio(612.0 / 792.0, contentMode: .fit)
                }
            }
            .frame(width: PageThumbnails.size.width, height: PageThumbnails.size.height)
            .padding(5)
            .background {
                if isCurrent { RoundedRectangle(cornerRadius: 5).fill(highlight) }
            }
            Text(verbatim: thumbnails.label(index))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(isCurrent && emphasized ? Color.white : Color.primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background {
                    if isCurrent { RoundedRectangle(cornerRadius: 4).fill(highlight) }
                }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Messages.pageIndicator(index + 1, of: pageCount))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(AXID.Doc.thumbnail(page: index + 1))
        .task(id: Request(revision: revision, index: index)) {
            if let image = await thumbnails.image(index) { loaded = (revision, image) }
        }
        // The cache keeps what is worth keeping; a cell that scrolled away holds nothing.
        .onDisappear { loaded = nil }
    }
}
