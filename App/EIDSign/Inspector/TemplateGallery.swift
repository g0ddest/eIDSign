import CoreGraphics
import EIDSignAppModel
import EIDSignCore
import EIDSignStamp
import SwiftUI

/// Thumbnails of the library's templates, drawn with the stamp renderer and the selected identity's data. They are
/// rendered again only when the library's revision or the identity changes: `StampData(identity:)` parses the
/// certificate, which must not happen on every frame. They are opaque (white): a stamp is printed on paper, and a
/// transparent one is unreadable on the dark theme's background.
@MainActor private final class ThumbnailCache {
    private struct Key: Equatable {
        let revision: Int
        let identityID: String?
    }

    /// Thumbnail width in points; rendered at twice that.
    static let width: CGFloat = 112

    private var key: Key?
    private var images: [UUID: CGImage] = [:]

    func images(for library: TemplateLibrary, identity: SigningIdentity?) -> [UUID: CGImage] {
        let wanted = Key(revision: library.revision, identityID: identity?.id)
        guard key != wanted else { return images }
        let base = StampData(identity: identity, reason: "", location: "", date: Date())
        images = [:]
        for loaded in library.templates {
            var values = base
            values.reason = loaded.template.reason ?? ""
            values.location = loaded.template.location ?? ""
            let pixels = CGSize(width: Self.width * 2, height: (Self.width * 2 / loaded.template.aspectRatio).rounded(.up))
            images[loaded.template.id] = StampRenderer.render(loaded.template, images: loaded.images, data: values,
                                                              pixelSize: pixels, opaque: true)
        }
        key = wanted
        return images
    }
}

/// "Template": a grid of thumbnails with names (the selected one outlined, a broken one with a warning and its
/// problem) and "Edit Template…".
struct TemplateGallery: View {
    @Bindable var session: DocumentSession
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var cache = ThumbnailCache()

    var body: some View {
        let library = app.library
        let images = cache.images(for: library, identity: session.signingIdentity)
        let selectedID = session.template?.template.id
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader("Template")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 10, alignment: .top)], spacing: 10) {
                ForEach(Array(library.templates.enumerated()), id: \.element.template.id) { index, loaded in
                    TemplateCell(loaded: loaded, image: images[loaded.template.id], selected: loaded.template.id == selectedID,
                                 index: index) { session.selectedTemplateID = loaded.template.id }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AXID.Inspector.gallery)
            Button("Edit Template…") {
                app.editorRoute.templateID = selectedID
                openWindow(id: SceneID.templateEditor)
            }
            .accessibilityIdentifier(AXID.Inspector.editTemplate)
        }
    }
}

private struct TemplateCell: View {
    let loaded: LoadedTemplate
    let image: CGImage?
    let selected: Bool
    let index: Int
    let choose: () -> Void

    var body: some View {
        let caption = loaded.problems.first.map(Messages.caption(for:))
        let name = loaded.template.name
        Button(action: choose) {
            VStack(spacing: 5) {
                thumbnail
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)   // one height for every template, so the captions of a row line up
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selected ? Color.accentColor : Color(nsColor: .separatorColor),
                                          lineWidth: selected ? 2.5 : 1)
                    }
                Text(verbatim: name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                if let caption {
                    Label { Text(verbatim: caption) } icon: { Image(systemName: "exclamationmark.triangle") }
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption.map { "\(name). \($0)" } ?? name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(AXID.Inspector.template(index))
    }

    @ViewBuilder private var thumbnail: some View {
        if let image {
            Image(decorative: image, scale: 2)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
        } else {
            Rectangle().fill(.clear).aspectRatio(loaded.template.aspectRatio, contentMode: .fit)
        }
    }
}
