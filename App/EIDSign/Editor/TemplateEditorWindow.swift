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
    /// A file from «Из файла…» or dropped on the canvas that could not be added.
    @State private var imageError: TemplateStoreError?
    /// Bumped after an element is added, so the canvas takes the keys (arrows, ⌫) without a click first.
    @State private var canvasFocusRequest = 0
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
                EditorCanvas(model: model, focusRequest: canvasFocusRequest) { imageError = $0 }
                Divider()
                footer
            }
            .alert(Messages.imageNotAdded, isPresented: imageErrorShown, presenting: imageError) { _ in
                Button(Messages.ok) {}
            } message: { error in
                Text(verbatim: Messages.imageErrorDetail(error))
            }
            .inspector(isPresented: .constant(true)) {
                EditorInspector(model: model, defaultID: app.library.defaultID, replaceImage: replaceImage) {
                    actionError = $0
                }
                .inspectorColumnWidth(min: 260, ideal: 290, max: 380)
            }
            .toolbar { toolbarContent }
        }
        .frame(minWidth: 900, minHeight: 520)
        .background(WindowAnchor(kind: .editor, presence: app.presence, identifier: AXID.Editor.window))
        .background(EditorUndoBridge(undo: undo, redo: redo, manager: { undoManager }))
        .focusedSceneValue(\.templateEditor, EditorMenuActions(canDuplicate: model.selection != nil) {
            model.duplicateSelection(undoManager: undoManager)
        })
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
            Button { model.addText(undoManager: undoManager); added() } label: { Label("Text", systemImage: "plus") }
                .labelStyle(.titleAndIcon)
                .accessibilityIdentifier(AXID.Editor.addText)
            Menu {
                Button("From File…") { importImage() }
                Button("Coat of Arms (MoldSign)") { addEmblem() }
            } label: {
                Label("Image", systemImage: "plus")
            }
            .labelStyle(.titleAndIcon)
            .accessibilityIdentifier(AXID.Editor.addImage)
            Menu {
                Button("Rectangle") { model.addShape(.rectangle, undoManager: undoManager); added() }
                    .accessibilityIdentifier(AXID.Editor.addRectangle)
                Button("Line") { model.addShape(.line, undoManager: undoManager); added() }
                    .accessibilityIdentifier(AXID.Editor.addLine)
            } label: {
                Label("Shape", systemImage: "plus")
            }
            .labelStyle(.titleAndIcon)
            .accessibilityIdentifier(AXID.Editor.addShape)
            Button { model.addQR(undoManager: undoManager); added() } label: {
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

    /// «Размер штампа по умолчанию: [ширина] × [высота] pt»: taken on Return or when the field loses focus; a value
    /// outside 20…2000 pt goes back to the current one.
    private var footer: some View {
        HStack(spacing: 6) {
            Text("Default stamp size:")
            CanvasSizeField(model: model, axis: .width)
            Text(verbatim: "×")
            CanvasSizeField(model: model, axis: .height)
            Text(verbatim: "pt")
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
            added()
        } catch {
            actionError = error as? TemplateStoreError ?? .io(error.localizedDescription)
        }
    }

    /// The new element is selected; the canvas takes the keys for it.
    private func added() {
        canvasFocusRequest &+= 1
    }

    /// «+ Картинка → Из файла…»: a PNG or JPEG from the open panel (in UI tests, `AppEnvironment.testImportFile`).
    private func importImage() {
        chooseImage(then: addImage(from:))
    }

    /// «Заменить…» in the inspector: the image element `id` shows the chosen file instead.
    private func replaceImage(_ id: UUID) {
        chooseImage { url in
            do throws(TemplateStoreError) {
                try ImageImport.replace(id, with: url, in: model, undoManager: undoManager)
            } catch {
                imageError = error
            }
        }
    }

    /// The open panel for one PNG or JPEG (in UI tests, `AppEnvironment.testImportFile`).
    private func chooseImage(then use: @escaping (URL) -> Void) {
        if let url = app.environment.testImportFile {
            use(url)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let window = NSApp.keyWindow
        Task { @MainActor in
            let response = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
            guard response == .OK, let url = panel.url else { return }
            use(url)
        }
    }

    private func addImage(from url: URL) {
        do {
            try ImageImport.add(url, at: nil, to: model, undoManager: undoManager)
            added()
        } catch {
            imageError = error
        }
    }

    private var imageErrorShown: Binding<Bool> {
        Binding(get: { imageError != nil }, set: { shown in if !shown { imageError = nil } })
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
    @Environment(\.undoManager) private var undoManager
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
            List(selection: Binding(get: { model.selection }, set: { id in
                // Typing still pending in the inspector is its own step, saved before another element shows there.
                model.endPreview(.editText, undoManager: undoManager)
                model.selection = id
            })) {
                Section("Layers") {
                    ForEach(Array(model.layers.enumerated()), id: \.element.id) { index, layer in
                        LayerRow(layer: layer, index: index, isSelected: layer.id == model.selection)
                            .tag(layer.id)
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
    let isSelected: Bool

    var body: some View {
        Label {
            Text(verbatim: layer.displayTitle).lineLimit(1)
        } icon: {
            Image(systemName: icon)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: layer.displayTitle))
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

/// One side of the canvas in the footer. Return or leaving the field takes a value in `StampTemplate.canvasSizeRange`
/// (one undo step), anything else goes back. R15: leaving it takes the text only when the person typed since the value
/// last changed; a change from outside (↶, ↷) replaces the text at once, even while the field has focus.
private struct CanvasSizeField: View {
    enum Axis { case width, height }

    let model: TemplateEditorModel
    let axis: Axis
    @Environment(\.undoManager) private var undoManager
    @State private var text = ""
    /// The person typed since the text last came from the template.
    @State private var edited = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(axis == .width ? String(localized: "Width") : String(localized: "Height"),
                  text: Binding(get: { text }, set: { new in
                      if new != text { edited = true }
                      text = new
                  }))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 56)
            .focused($focused)
            .onSubmit {
                commit()
                focused = false
            }
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .onChange(of: current, initial: true) { _, value in
                text = Self.format(value)
                edited = false
            }
            .accessibilityIdentifier(axis == .width ? AXID.Editor.canvasWidth : AXID.Editor.canvasHeight)
    }

    private var current: Double? {
        guard let canvas = model.draft?.canvas else { return nil }
        return axis == .width ? canvas.width : canvas.height
    }

    private func commit() {
        defer {
            text = Self.format(current)
            edited = false
        }
        guard edited, let canvas = model.draft?.canvas,
            let value = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
            StampTemplate.canvasSizeRange.contains(value)
        else { return }
        let size = axis == .width ? StampSize(width: value, height: canvas.height)
            : StampSize(width: canvas.width, height: value)
        guard size != canvas else { return }
        model.setCanvasSize(size, undoManager: undoManager)
    }

    private static func format(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(0...2)).grouping(.never)) ?? ""
    }
}

/// Edit-menu actions of the editor window when it is key (R14: ⌘-letter shortcuts are menu items, so they work in
/// any keyboard layout).
struct EditorMenuActions {
    let canDuplicate: Bool
    let duplicate: @MainActor () -> Void
}

extension FocusedValues {
    @Entry var templateEditor: EditorMenuActions?
}

// MARK: - Preview data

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

