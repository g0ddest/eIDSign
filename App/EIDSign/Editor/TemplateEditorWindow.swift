import AppKit
import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// «Шаблоны штампа» (spec UI §5): templates and layers on the left, the canvas in the middle with the add buttons and
/// ↶ / ↷ in the toolbar, «Данные для превью» above it and the default size and «Готово» below; the element's
/// properties on the right. Every change is saved at once; the steps are on the window's undo manager.
struct TemplateEditorWindow: View {
    @Environment(\.undoManager) private var undoManager
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var model: TemplateEditorModel
    /// An image that could not be stored (the coat of arms): shown like a failed save.
    @State private var actionError: TemplateStoreError?
    /// Bumped when the undo manager's stacks change, so ↶ / ↷ follow `canUndo` / `canRedo`.
    @State private var undoRevision = 0
    private let app: AppModel

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: TemplateEditorModel(library: app.library, card: app.card,
                                                         actionName: Messages.undoName))
    }

    var body: some View {
        NavigationSplitView {
            EditorSidebar(model: model, library: app.library, select: select)
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            VStack(spacing: 0) {
                PreviewSourceBar(model: model)
                Divider()
                EditorCanvasPreview(model: model)
                Divider()
                footer
            }
            .inspector(isPresented: .constant(true)) {
                EditorInspectorShell(model: model)
                    .inspectorColumnWidth(min: 220, ideal: 260, max: 360)
            }
            .toolbar { toolbarContent }
        }
        .frame(minWidth: 900, minHeight: 520)
        .background(WindowAnchor(kind: .editor, presence: app.presence, identifier: AXID.Editor.window))
        .background(EditorUndoBridge(undo: undo, redo: redo, manager: { undoManager }))
        .onAppear { showRoute(appearing: true) }
        .onChange(of: app.editorRoute.templateID) { _, id in
            if id != nil { showRoute(appearing: false) }
        }
        .onDisappear { model.endPreview(.editText, undoManager: undoManager) }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup)) { undoChanged($0) }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)) { undoChanged($0) }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)) { undoChanged($0) }
        .alert(Messages.templateNotSaved, isPresented: errorShown, presenting: shownError) { _ in
            Button(Messages.ok) {}
        } message: { error in
            Text(verbatim: Messages.storeErrorDetail(error))
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { model.addText(undoManager: undoManager) } label: { Label("Text", systemImage: "plus") }
                .labelStyle(.titleAndIcon)
                .accessibilityIdentifier(AXID.Editor.addText)
            Menu {
                Button("Coat of Arms (MoldSign)") { addEmblem() }
            } label: {
                Label("Image", systemImage: "plus")
            }
            .labelStyle(.titleAndIcon)
            .accessibilityIdentifier(AXID.Editor.addImage)
            Menu {
                Button("Rectangle") { model.addShape(.rectangle, undoManager: undoManager) }
                    .accessibilityIdentifier(AXID.Editor.addRectangle)
                Button("Line") { model.addShape(.line, undoManager: undoManager) }
                    .accessibilityIdentifier(AXID.Editor.addLine)
            } label: {
                Label("Shape", systemImage: "plus")
            }
            .labelStyle(.titleAndIcon)
            .accessibilityIdentifier(AXID.Editor.addShape)
            Button { model.addQR(undoManager: undoManager) } label: {
                Label { Text(verbatim: "QR") } icon: { Image(systemName: "plus") }
            }
            .labelStyle(.titleAndIcon)
            .accessibilityIdentifier(AXID.Editor.addQR)
        }
        ToolbarItemGroup(placement: .navigation) {
            let _ = undoRevision
            let _ = app.library.revision   // a deletion clears the stack without a notification
            Button(action: undo) { Label("Undo", systemImage: "arrow.uturn.backward") }
                .labelStyle(.iconOnly)
                .help(undoManager?.undoMenuItemTitle ?? "")
                .disabled(undoManager?.canUndo != true)
                .accessibilityIdentifier(AXID.Editor.undo)
            Button(action: redo) { Label("Redo", systemImage: "arrow.uturn.forward") }
                .labelStyle(.iconOnly)
                .help(undoManager?.redoMenuItemTitle ?? "")
                .disabled(undoManager?.canRedo != true)
                .accessibilityIdentifier(AXID.Editor.redo)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text("Default stamp size:")
            Text(verbatim: model.draft.map { Messages.stampSize($0.canvas) } ?? "")
                .monospacedDigit()
            Spacer()
            Button("Done") { done() }
                .accessibilityIdentifier(AXID.Editor.done)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Actions

    private func select(_ id: UUID) {
        model.selectTemplate(id, undoManager: undoManager)
    }

    /// The template «Изменить шаблон…» asked for, or on opening the default; the route is used once.
    private func showRoute(appearing: Bool) {
        let route = app.editorRoute
        guard appearing || route.templateID != nil else { return }
        model.selectTemplate(app.library.template(route.templateID)?.template.id, undoManager: undoManager)
        route.templateID = nil
    }

    private func undo() { model.undo(undoManager: undoManager) }
    private func redo() { model.redo(undoManager: undoManager) }

    private func addEmblem() {
        do {
            try model.addEmblem(undoManager: undoManager)
        } catch {
            actionError = error as? TemplateStoreError ?? .io(error.localizedDescription)
        }
    }

    private func done() {
        model.endPreview(.editText, undoManager: undoManager)
        dismissWindow(id: SceneID.templateEditor)
    }

    private func undoChanged(_ note: Notification) {
        guard let manager = note.object as? UndoManager, manager === undoManager else { return }
        undoRevision &+= 1
    }

    private var shownError: TemplateStoreError? { actionError ?? model.saveError }

    private var errorShown: Binding<Bool> {
        Binding(get: { shownError != nil }, set: { shown in
            guard !shown else { return }
            actionError = nil
            model.dismissSaveError()
        })
    }
}

// MARK: - Sidebar

/// Templates on top, the selected template's layers below (Task 6 adds the list operations and the layer tools).
private struct EditorSidebar: View {
    let model: TemplateEditorModel
    let library: TemplateLibrary
    let select: (UUID) -> Void

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { model.selectedTemplateID }, set: { id in if let id { select(id) } })) {
                Section("Templates") {
                    ForEach(Array(library.templates.enumerated()), id: \.element.template.id) { index, loaded in
                        let id = loaded.template.id
                        TemplateRow(name: loaded.template.name, isDefault: id == library.defaultID,
                                    isSelected: id == model.selectedTemplateID, index: index)
                            .tag(id)
                    }
                }
            }
            .accessibilityIdentifier(AXID.Editor.templateList)
            Divider()
            List {
                Section("Layers") {
                    ForEach(Array(model.layers.enumerated()), id: \.element.id) { index, layer in
                        LayerRow(layer: layer, index: index)
                    }
                }
            }
            .accessibilityIdentifier(AXID.Editor.layers)
            .frame(minHeight: 140, idealHeight: 200)
        }
    }
}

private struct TemplateRow: View {
    let name: String
    let isDefault: Bool
    let isSelected: Bool
    let index: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: name).lineLimit(1)
            if isDefault {
                Text(Messages.defaultMark)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().strokeBorder(Color.secondary.opacity(0.6)))
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: isDefault ? "\(name), \(Messages.defaultMark)" : name))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(AXID.Editor.template(index))
    }
}

private struct LayerRow: View {
    let layer: LayerInfo
    let index: Int

    var body: some View {
        Label {
            Text(verbatim: title).lineLimit(1)
        } icon: {
            Image(systemName: icon)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title))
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

    private var title: String {
        switch layer.kind {
        case .text, .image: layer.title
        case .rectangle: String(localized: "Frame")
        case .line: String(localized: "Line")
        case .qr: String(localized: "QR Code")
        }
    }
}

// MARK: - Preview data, canvas, inspector

/// «Данные для превью: С карты / Пример». «С карты» is inactive while the card offers no identity (R13).
private struct PreviewSourceBar: View {
    @Bindable var model: TemplateEditorModel

    var body: some View {
        HStack(spacing: 8) {
            Text("Preview data:")
            PreviewSourcePicker(selection: $model.previewSource, cardAvailable: model.canPreviewCard)
                .fixedSize()
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// An AppKit segmented control: SwiftUI's segmented picker cannot make one segment inactive.
private struct PreviewSourcePicker: NSViewRepresentable {
    @Binding var selection: PreviewSource
    let cardAvailable: Bool

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: [String(localized: "From Card"), String(localized: "Sample")],
                                         trackingMode: .selectOne, target: context.coordinator,
                                         action: #selector(Coordinator.changed(_:)))
        control.setAccessibilityLabel(String(localized: "Preview data:"))
        control.setAccessibilityIdentifier(AXID.Editor.previewSource)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        control.setEnabled(cardAvailable, forSegment: 0)
        control.selectedSegment = selection == .card ? 0 : 1
    }

    final class Coordinator: NSObject {
        var selection: Binding<PreviewSource>

        init(selection: Binding<PreviewSource>) {
            self.selection = selection
        }

        @objc func changed(_ control: NSSegmentedControl) {
            selection.wrappedValue = control.selectedSegment == 0 ? .card : .sample
        }
    }
}

/// The selected template drawn by the stamp renderer, as large as fits with 24 pt margins, on a checkerboard that
/// shows the transparent background. Task 4 makes it interactive.
private struct EditorCanvasPreview: View {
    let model: TemplateEditorModel
    @Environment(\.displayScale) private var displayScale
    private static let margin: CGFloat = 24

    var body: some View {
        GeometryReader { proxy in
            if let draft = model.draft, draft.canvas.width > 0, draft.canvas.height > 0 {
                let canvas = CGSize(width: draft.canvas.width, height: draft.canvas.height)
                let scale = max(0.01, min((proxy.size.width - 2 * Self.margin) / canvas.width,
                                          (proxy.size.height - 2 * Self.margin) / canvas.height))
                let size = CGSize(width: canvas.width * scale, height: canvas.height * scale)
                // The time on the stamp is the current one, as in the document window.
                TimelineView(.everyMinute) { _ in
                    let data = model.previewData
                    ZStack {
                        Checkerboard()
                        Image(decorative: render(draft, data: data, size: size), scale: displayScale)
                            .resizable()
                            .interpolation(.high)
                    }
                    .frame(width: size.width, height: size.height)
                    .overlay(Rectangle().strokeBorder(Color(nsColor: .separatorColor)))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(Text(verbatim: draft.plainText(data: data)))
                    .accessibilityIdentifier(AXID.Editor.canvas)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func render(_ template: StampTemplate, data: StampData, size: CGSize) -> CGImage {
        let pixels = CGSize(width: (size.width * displayScale).rounded(.up), height: (size.height * displayScale).rounded(.up))
        return StampRenderer.render(template, images: model.loaded?.images ?? [:], data: data, pixelSize: pixels,
                                    opaque: false)
    }
}

/// Light squares whatever the appearance: the stamp is printed on paper, so its ink is read against white.
private struct Checkerboard: View {
    private static let square: CGFloat = 8

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let shade = Color(white: 0.9)
            var row = 0
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = row.isMultiple(of: 2) ? 0 : Self.square
                while x < size.width {
                    context.fill(Path(CGRect(x: x, y: y, width: Self.square, height: Self.square)), with: .color(shade))
                    x += 2 * Self.square
                }
                y += Self.square
                row += 1
            }
        }
    }
}

/// The right column; Task 5 fills it with the element's and the template's properties.
private struct EditorInspectorShell: View {
    let model: TemplateEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: model.draft?.name ?? "")
                .font(.headline)
            Spacer()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Edit → Undo / Redo

/// Edit → Undo / Redo (⌘Z, ⇧⌘Z) in the editor window go through the model, which first saves an unfinished preview
/// as its own step (R11). A responder spliced in just before the window catches `undo:` / `redo:` from whatever has
/// focus in the window's content; NSWindow would otherwise undo with typing still pending and discard it. With
/// nothing focused NSWindow undoes directly; then only a gesture could be pending, and it ends on mouse-up.
private struct EditorUndoBridge: NSViewRepresentable {
    let undo: () -> Void
    let redo: () -> Void
    let manager: () -> UndoManager?

    func makeNSView(context: Context) -> BridgeView {
        BridgeView()
    }

    func updateNSView(_ view: BridgeView, context: Context) {
        view.responder.onUndo = undo
        view.responder.onRedo = redo
        view.responder.manager = manager
        view.splice()
    }

    final class BridgeView: NSView {
        let responder = UndoResponder()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            splice()
            // Selector-based observers are removed automatically when this view is deallocated.
            NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
                                                   name: NSWindow.didBecomeKeyNotification, object: window)
        }

        /// Puts the responder in the chain just before the window (after the content view and its hosting
        /// controller), once.
        func splice() {
            guard let window, let content = window.contentView else { return }
            var current: NSResponder = content
            while let next = current.nextResponder, next !== window {
                if next === responder { return }
                current = next
            }
            guard current.nextResponder === window else { return }
            responder.nextResponder = window
            current.nextResponder = responder
        }

        @objc private func windowBecameKey(_ note: Notification) { splice() }
    }

    final class UndoResponder: NSResponder, NSMenuItemValidation {
        var onUndo: () -> Void = {}
        var onRedo: () -> Void = {}
        var manager: () -> UndoManager? = { nil }

        @objc func undo(_ sender: Any?) { onUndo() }
        @objc func redo(_ sender: Any?) { onRedo() }

        func validateMenuItem(_ item: NSMenuItem) -> Bool {
            guard let manager = manager() else { return false }
            switch item.action {
            case #selector(undo(_:)):
                item.title = manager.undoMenuItemTitle
                return manager.canUndo
            case #selector(redo(_:)):
                item.title = manager.redoMenuItemTitle
                return manager.canRedo
            default:
                return true
            }
        }
    }
}

