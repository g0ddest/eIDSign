import EIDSignAppModel
import SwiftUI
import UniformTypeIdentifiers

/// The window shown while no document is open: a drop zone, a file button and the card status.
struct StartWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openDocument) private var openDocument
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var targeted = false
    @State private var showingImporter = false
    /// What went wrong with the last file (F11, open failure); stays until the next drop or a successful open.
    @State private var notice: String?

    var body: some View {
        VStack(spacing: 14) {
            dropZone
            if let notice {
                Text(notice)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(AXID.Start.dropRejected)
            }
            Button("Choose File…") { showingImporter = true }
                .controlSize(.large)
                .accessibilityIdentifier(AXID.Start.chooseFile)
            Divider()
            CardStatusLine(identifier: AXID.Start.cardStatus, settingsButtonIdentifier: AXID.Start.openSettings)
        }
        .padding(24)
        .frame(width: 480)
        .background(WindowAnchor(kind: .start, presence: model.presence, identifier: AXID.Start.window))
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result { open(url) }
        }
        .onChange(of: model.presence.documentWindows) { _, count in
            if count > 0 { dismissWindow(id: SceneID.start) }
        }
        .task {
            if let url = model.takeOpenAtLaunch() { open(url) }
        }
    }

    private var dropZone: some View {
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(targeted ? Color.accentColor : Color.secondary,
                          style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            .background(RoundedRectangle(cornerRadius: 12).fill(targeted ? Color.accentColor.opacity(0.12) : .clear))
            .frame(height: 150)
            .overlay {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc").font(.system(size: 30)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(Messages.dropZoneTitle).font(.title3)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Messages.dropZoneTitle)
                .accessibilityIdentifier(AXID.Start.dropZone)
            }
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                if url.pathExtension.lowercased() == "pdf" || UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
                    open(url)
                } else {
                    notice = Messages.notAPDF(url.lastPathComponent)
                }
                return true
            } isTargeted: { targeted = $0 }
    }

    private func open(_ url: URL) {
        notice = nil
        Task {
            do { try await openDocument(at: url) } catch { notice = Messages.openFailed(url.lastPathComponent) }
        }
    }
}
