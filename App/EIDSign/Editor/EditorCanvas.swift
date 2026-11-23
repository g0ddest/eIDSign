import AppKit
import EIDSignAppModel
import EIDSignStamp
import SwiftUI

/// The editor's canvas (spec «Редактор шаблона», UI §5): the selected template drawn by the stamp renderer, as large as
/// fits with 24 pt margins, on a checkerboard that shows the transparent background, with `CanvasChrome` on top.
///
/// A click selects the topmost element under it (nothing there: no selection); dragging moves it, a corner marker of
/// the selected element resizes it. While dragging, the moving edges stick to the canvas edges and centre lines within
/// 4 screen points (⌘ held: no snapping); the whole drag is one undo step, saved on release. With the canvas focused:
/// arrows move the selection by 1 pt (⇧: 10 pt), ⌫ / ⌦ (and Edit → Delete) delete it, Esc clears it; ⌘D is
/// Edit → Duplicate (R14).
/// PNG and JPEG files dropped on it are added centred on the drop point.
struct EditorCanvas: View {
    let model: TemplateEditorModel
    /// Bumped by the window after it added an element, so the keys act on it without a click on the canvas first.
    let focusRequest: Int
    /// A dropped file could not be added.
    let imageFailed: (TemplateStoreError) -> Void

    /// Screen points within which a dragged edge sticks to a canvas line.
    private static let snapDistance: CGFloat = 4
    /// How long the snapping lines stay after the drag that showed them.
    private static let guidesLinger: Duration = .seconds(1.2)

    @Environment(\.undoManager) private var undoManager
    @Environment(\.displayScale) private var displayScale
    @FocusState private var focused: Bool
    @State private var drag: DragSession?
    /// The current mouse-down has been handled (selection made, drag set up or not).
    @State private var pressHandled = false
    /// True while a drag gesture runs; its reset after a cancelled gesture ends the drag as well.
    @GestureState private var gestureActive = false
    @State private var guides = SnapLines()
    @State private var guidesGeneration = 0
    @State private var dropTargeted = false
    @State private var pointer: PointerStyle?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color(nsColor: .underPageBackgroundColor)
                if let draft = model.draft, let geometry = CanvasGeometry(area: proxy.size, canvas: draft.canvas) {
                    stamp(draft, geometry)
                    CanvasChrome(geometry: geometry, selection: model.selection.flatMap(draft.frameInPoints),
                                 overflowing: model.overflowing.compactMap(draft.frameInPoints), guides: guides)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(area: proxy.size))
            .dropDestination(for: URL.self) { urls, location in
                drop(urls, at: location, area: proxy.size)
            } isTargeted: { dropTargeted = $0 }
            .onContinuousHover { phase in hover(phase, area: proxy.size) }
            .pointerStyle(pointer)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat], action: nudge)
        // ⌫ / ⌦, and Edit → Delete while the canvas has focus.
        .onDeleteCommand { model.deleteSelection(undoManager: undoManager) }
        .onExitCommand { model.selection = nil }
        .onChange(of: gestureActive) { _, active in
            if !active { endDrag() }
        }
        .onChange(of: focusRequest) { focused = true }
    }

    // MARK: Stamp

    /// The stamp with its accessibility: the canvas element (label: the stamp's text) and, beside it, one invisible
    /// element per layer over its frame (`AXID.Editor.element(i)`, i as in `layers`). Siblings rather than children:
    /// a SwiftUI container element here takes the frame of the whole canvas area.
    private func stamp(_ draft: StampTemplate, _ geometry: CanvasGeometry) -> some View {
        let size = geometry.size
        // The time on the stamp is the current one, as in the document window.
        return TimelineView(.everyMinute) { _ in
            let data = model.previewData
            ZStack(alignment: .topLeading) {
                ZStack {
                    Checkerboard()
                    Image(decorative: render(draft, data: data, size: size), scale: displayScale)
                        .resizable()
                        .interpolation(.high)
                }
                .frame(width: size.width, height: size.height)
                .overlay(Rectangle().strokeBorder(dropTargeted ? Color.accentColor : Color(nsColor: .separatorColor),
                                                  lineWidth: dropTargeted ? 3 : 1))
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(Text(verbatim: draft.plainText(data: data)))
                .accessibilityIdentifier(AXID.Editor.canvas)
                elementAccessibility(draft, scale: geometry.scale)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
        }
        .frame(width: size.width, height: size.height)
        .placed(at: geometry.origin)
    }

    private func elementAccessibility(_ draft: StampTemplate, scale: CGFloat) -> some View {
        let overflowing = model.overflowing
        return ZStack(alignment: .topLeading) {
            ForEach(Array(model.layers.enumerated()), id: \.element.id) { index, layer in
                if let frame = draft.frameInPoints(layer.id) {
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: max(frame.width * scale, 1), height: max(frame.height * scale, 1))
                        .accessibilityElement()
                        .accessibilityAddTraits(.isImage)   // a role that carries the value
                        .accessibilityLabel(Text(verbatim: layer.displayTitle))
                        .accessibilityValue(Text(verbatim: Self.accessibilityValue(frame,
                                                                                   overflowing: overflowing.contains(layer.id))))
                        .accessibilityAddTraits(layer.id == model.selection ? .isSelected : [])
                        .accessibilityIdentifier(AXID.Editor.element(index))
                        // An offset, not a layout position: a negative one (an element past the left or top
                        // edge) would grow the stack to the left and shift every other element with it.
                        .offset(x: frame.minX * scale, y: frame.minY * scale)
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// "x X; y Y; w W; h H" in points of the base canvas, rounded, and "; overflow" for an element outside the canvas.
    /// Test plumbing, not user copy: the UI tests read the geometry from it, so it stays English and unlocalized.
    static func accessibilityValue(_ frame: CGRect, overflowing: Bool) -> String {
        func n(_ value: CGFloat) -> Int { Int(value.rounded()) }
        let value = "x \(n(frame.minX)); y \(n(frame.minY)); w \(n(frame.width)); h \(n(frame.height))"
        return overflowing ? value + "; overflow" : value
    }

    private func render(_ template: StampTemplate, data: StampData, size: CGSize) -> CGImage {
        let pixels = CGSize(width: (size.width * displayScale).rounded(.up), height: (size.height * displayScale).rounded(.up))
        return StampRenderer.render(template, images: model.loaded?.images ?? [:], data: data, pixelSize: pixels,
                                    opaque: false)
    }

    // MARK: Mouse

    private func dragGesture(area: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($gestureActive) { _, active, _ in active = true }
            .onChanged { value in dragChanged(value, area: area) }
            .onEnded { _ in endDrag() }
    }

    private func dragChanged(_ value: DragGesture.Value, area: CGSize) {
        guard let draft = model.draft, let geometry = CanvasGeometry(area: area, canvas: draft.canvas) else { return }
        if !pressHandled {
            pressHandled = true
            focused = true
            press(at: value.startLocation, draft: draft, geometry: geometry)
        }
        guard var session = drag else { return }
        let translation = value.translation
        if !session.moved {
            // A click only selects: no preview, no undo step.
            guard abs(translation.width) >= 1 || abs(translation.height) >= 1 else { return }
            session.moved = true
            // Typing still pending in the inspector becomes its own step, not part of this drag.
            model.endPreview(.editText, undoManager: undoManager)
        }
        let delta = CGSize(width: translation.width / geometry.scale, height: translation.height / geometry.scale)
        var frame = session.frame(moved: delta)
        var lines = SnapLines()
        if !Self.commandHeld {
            let snapped = SnapGuides.snap(frame, canvas: geometry.canvas, threshold: Self.snapDistance / geometry.scale,
                                          moving: session.edges)
            if session.allows(snapped.frame) {
                frame = snapped.frame
                lines = SnapLines(snapped)
            }
        }
        drag = session
        guides = lines
        let id = session.id
        model.preview { $0.setFrame(id, points: frame) }
    }

    /// Mouse down: a marker of the selected element starts a resize; otherwise the topmost element there is selected
    /// and a move starts; on nothing the selection is cleared.
    private func press(at location: CGPoint, draft: StampTemplate, geometry: CanvasGeometry) {
        // A click on the canvas ends typing in the inspector (one step), before the selection may change under it.
        model.endPreview(.editText, undoManager: undoManager)
        guidesGeneration &+= 1   // lines still lingering from the last drag go now
        guides = SnapLines()
        if let id = model.selection, let frame = draft.frameInPoints(id),
            let handle = CanvasChrome.handle(at: location, of: frame, in: geometry) {
            drag = DragSession(id: id, handle: handle, start: frame, isLine: Self.isLine(id, in: draft))
            return
        }
        guard let id = model.element(at: geometry.canvasPoint(location)), let frame = draft.frameInPoints(id) else {
            model.selection = nil
            drag = nil
            return
        }
        model.selection = id
        drag = DragSession(id: id, handle: nil, start: frame, isLine: Self.isLine(id, in: draft))
    }

    /// Mouse up, or the gesture was cancelled: a drag that moved anything is saved as one step.
    private func endDrag() {
        pressHandled = false
        guard let session = drag else { return }
        drag = nil
        if session.moved {
            model.endPreview(session.handle == nil ? .move : .resize, undoManager: undoManager)
        }
        guard !guides.isEmpty else { return }
        guidesGeneration &+= 1
        let generation = guidesGeneration
        Task { @MainActor in
            try? await Task.sleep(for: Self.guidesLinger)
            if guidesGeneration == generation { guides = SnapLines() }
        }
    }

    private func hover(_ phase: HoverPhase, area: CGSize) {
        guard case .active(let location) = phase, let id = model.selection, let draft = model.draft,
            let geometry = CanvasGeometry(area: area, canvas: draft.canvas), let frame = draft.frameInPoints(id),
            let handle = CanvasChrome.handle(at: location, of: frame, in: geometry)
        else {
            if pointer != nil { pointer = nil }
            return
        }
        pointer = .frameResize(position: handle.pointerPosition)
    }

    private static var commandHeld: Bool {
        NSEvent.modifierFlags.contains(.command) || NSApp.currentEvent?.modifierFlags.contains(.command) == true
    }

    private static func isLine(_ id: UUID, in draft: StampTemplate) -> Bool {
        guard case .shape(let shape) = draft.elements.first(where: { $0.id == id })?.content else { return false }
        return shape.kind == .line
    }

    // MARK: Keys

    private func nudge(_ press: KeyPress) -> KeyPress.Result {
        guard model.selection != nil, press.modifiers.isDisjoint(with: [.command, .option, .control]) else {
            return .ignored
        }
        let step: CGFloat = press.modifiers.contains(.shift) ? 10 : 1
        let offset: CGSize
        switch press.key {
        case .leftArrow: offset = CGSize(width: -step, height: 0)
        case .rightArrow: offset = CGSize(width: step, height: 0)
        case .upArrow: offset = CGSize(width: 0, height: -step)
        case .downArrow: offset = CGSize(width: 0, height: step)
        default: return .ignored
        }
        model.nudgeSelection(by: offset, undoManager: undoManager)
        return .handled
    }

    // MARK: Drop

    private func drop(_ urls: [URL], at location: CGPoint, area: CGSize) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty, let draft = model.draft,
            let geometry = CanvasGeometry(area: area, canvas: draft.canvas) else { return false }
        let point = geometry.canvasPoint(location)
        focused = true
        for file in files {
            do {
                try ImageImport.add(file, at: point, to: model, undoManager: undoManager)
            } catch {
                imageFailed(error)
                break
            }
        }
        return true
    }
}

private extension View {
    /// Puts the view's top left corner at `point` of the enclosing top-leading `ZStack` or overlay. Unlike `position`,
    /// the view keeps its own frame (for accessibility too); unlike `offset`, layout knows where it is.
    func placed(at point: CGPoint) -> some View {
        alignmentGuide(.leading) { _ in -point.x }.alignmentGuide(.top) { _ in -point.y }
    }
}

/// A drag on the canvas: a move (no handle) or a resize by a corner marker, from the frame at mouse down.
private struct DragSession {
    let id: UUID
    let handle: CanvasHandle?
    /// Canvas points.
    let start: CGRect
    /// A line's thickness may stay thin (`StampTemplate.setFrame`); everything else keeps `minimumElementSize`.
    let isLine: Bool
    var moved = false

    var edges: SnapEdges { handle?.edges ?? .all }

    /// The frame after the mouse moved by `delta` (canvas points): moved whole, or with the marker's edges moved, never
    /// past the opposite edge.
    func frame(moved delta: CGSize) -> CGRect {
        guard handle != nil else { return start.offsetBy(dx: delta.width, dy: delta.height) }
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        let edges = edges
        if edges.contains(.minX) { minX = min(start.minX + delta.width, maxX - minimumWidth) }
        if edges.contains(.maxX) { maxX = max(start.maxX + delta.width, minX + minimumWidth) }
        if edges.contains(.minY) { minY = min(start.minY + delta.height, maxY - minimumHeight) }
        if edges.contains(.maxY) { maxY = max(start.maxY + delta.height, minY + minimumHeight) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// A snapped resize that would go below the minimum size is not taken.
    func allows(_ frame: CGRect) -> Bool {
        handle == nil || (frame.width >= minimumWidth - 1e-9 && frame.height >= minimumHeight - 1e-9)
    }

    private var minimumWidth: CGFloat {
        isLine && start.width < start.height ? 0 : CGFloat(StampTemplate.minimumElementSize)
    }

    private var minimumHeight: CGFloat {
        isLine && start.width >= start.height ? 0 : CGFloat(StampTemplate.minimumElementSize)
    }
}

/// «+ Картинка → Из файла…» and files dropped on the canvas.
enum ImageImport {
    /// Adds the PNG or JPEG at `url` on top, centred on `point` (canvas points) or on the canvas. Files over the size
    /// limit are refused before they are read.
    @MainActor
    static func add(_ url: URL, at point: CGPoint?, to model: TemplateEditorModel, undoManager: UndoManager?)
        throws(TemplateStoreError)
    {
        let data = try read(url)
        do {
            try model.addImage(data: data, fileName: url.lastPathComponent, at: point, undoManager: undoManager)
        } catch let error as TemplateStoreError {
            throw error
        } catch {
            throw .io(error.localizedDescription)
        }
    }

    /// «Заменить…»: the image element `id` shows the PNG or JPEG at `url`; frame, mode and opacity stay.
    @MainActor
    static func replace(_ id: UUID, with url: URL, in model: TemplateEditorModel, undoManager: UndoManager?)
        throws(TemplateStoreError)
    {
        let data = try read(url)
        do {
            try model.replaceImage(id, data: data, fileName: url.lastPathComponent, undoManager: undoManager)
        } catch let error as TemplateStoreError {
            throw error
        } catch {
            throw .io(error.localizedDescription)
        }
    }

    /// The file's bytes; a file over the size limit is refused before it is read.
    private static func read(_ url: URL) throws(TemplateStoreError) -> Data {
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > TemplateStore.maxImageBytes {
            throw .imageTooLarge
        }
        do {
            return try Data(contentsOf: url)
        } catch {
            throw .io(error.localizedDescription)
        }
    }
}
