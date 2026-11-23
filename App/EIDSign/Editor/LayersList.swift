import EIDSignAppModel
import SwiftUI

/// The selected template's layers, top to bottom (spec UI §5), selected together with the canvas. A row can be dragged
/// to another place; «Выше» / «Ниже» move the selected layer by one and «…» (also the row's context menu) brings it to
/// the front or sends it to the back. Each is one undo step. A layer with a problem (a missing image, a QR code too
/// long) shows a warning sign.
struct LayersList: View {
    @Environment(\.undoManager) private var undoManager
    let model: TemplateEditorModel

    var body: some View {
        let layers = model.layers
        let selected = layers.firstIndex { $0.id == model.selection }
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.selection }, set: select)) {
                Section("Layers") {
                    ForEach(Array(layers.enumerated()), id: \.element.id) { index, layer in
                        LayerRow(layer: layer, index: index, isSelected: layer.id == model.selection)
                            .tag(layer.id)
                    }
                    .onMove { offsets, destination in
                        model.moveLayers(fromOffsets: offsets, toOffset: destination, undoManager: undoManager)
                    }
                }
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if ids.count == 1, let id = ids.first {
                    Button("Bring to Front") { arrange(id, toFront: true) }
                    Button("Send to Back") { arrange(id, toFront: false) }
                }
            }
            .accessibilityIdentifier(AXID.Editor.layers)
            Divider()
            HStack(spacing: 2) {
                Button { move(selected, by: -1) } label: { Label("Move Up", systemImage: "arrow.up") }
                    .help(String(localized: "Move Up"))
                    .disabled(selected.map { $0 == 0 } ?? true)
                    .accessibilityIdentifier(AXID.Editor.layerUp)
                Button { move(selected, by: 1) } label: { Label("Move Down", systemImage: "arrow.down") }
                    .help(String(localized: "Move Down"))
                    .disabled(selected.map { $0 == layers.count - 1 } ?? true)
                    .accessibilityIdentifier(AXID.Editor.layerDown)
                Spacer()
                Menu {
                    Button("Bring to Front") { model.bringSelectionToFront(undoManager: undoManager) }
                        .accessibilityIdentifier(AXID.Editor.bringToFront)
                    Button("Send to Back") { model.sendSelectionToBack(undoManager: undoManager) }
                        .accessibilityIdentifier(AXID.Editor.sendToBack)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(String(localized: "More"))
                .disabled(selected == nil)
                .accessibilityIdentifier(AXID.Editor.layerMenu)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
        }
    }

    /// Typing still pending in the inspector is its own step, saved before another element shows there.
    private func select(_ id: UUID?) {
        model.endPreview(.editText, undoManager: undoManager)
        model.selection = id
    }

    /// The layer at `index` (top to bottom) one place up (`by: -1`) or down (`by: 1`).
    private func move(_ index: Int?, by step: Int) {
        guard let index else { return }
        model.moveLayers(fromOffsets: [index], toOffset: step < 0 ? index - 1 : index + 2, undoManager: undoManager)
    }

    /// The context menu acts on the row it was opened on, which becomes the selection.
    private func arrange(_ id: UUID, toFront: Bool) {
        if model.selection != id { select(id) }
        if toFront {
            model.bringSelectionToFront(undoManager: undoManager)
        } else {
            model.sendSelectionToBack(undoManager: undoManager)
        }
    }
}

private struct LayerRow: View {
    let layer: LayerInfo
    let index: Int
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .frame(width: 18)
            Text(verbatim: layer.displayTitle).lineLimit(1)
            Spacer(minLength: 0)
            if layer.hasProblem {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)   // a role that carries the value (as the canvas elements)
        .accessibilityLabel(Text(verbatim: layer.displayTitle))
        .accessibilityValue(Text(verbatim: layer.hasProblem ? Messages.layerHasWarning : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(AXID.Editor.layer(index))
    }

    private var icon: String {
        switch layer.kind {
        case .text: "textformat"
        case .image: "photo"
        case .rectangle: "rectangle"
        case .line: "line.diagonal"
        case .qr: "qrcode"
        }
    }
}

extension LayerInfo {
    /// The layer's caption in the list and on the canvas: a text's first line, an image's file name, «Рамка»,
    /// «Линия», «QR-код».
    var displayTitle: String {
        switch kind {
        case .text, .image: title
        case .rectangle: String(localized: "Frame")
        case .line: String(localized: "Line")
        case .qr: String(localized: "QR Code")
        }
    }
}
