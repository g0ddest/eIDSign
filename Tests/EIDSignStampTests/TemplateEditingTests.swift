import CoreGraphics
import Foundation
import Testing

@testable import EIDSignStamp

@Suite struct TemplateEditingTests {
    private let canvas = StampSize(width: 200, height: 70)

    @Test func resizeCanvasKeepsAbsoluteGeometry() {
        var t = StampTestEnv.template(
            canvas: StampSize(width: 200, height: 70), frames: [StampRect(x: 0.5, y: 0.2, width: 0.25, height: 0.5)],
            fontSize: 9)
        t.resizeCanvas(to: StampSize(width: 400, height: 70))
        #expect(t.elements[0].frame == StampRect(x: 0.25, y: 0.2, width: 0.125, height: 0.5))
        #expect(t.textContent(0)?.fontSize == 9)
        #expect(t.canvas == StampSize(width: 400, height: 70))
    }

    @Test func shrinkingCanvasMarksOverflow() {
        var t = StampTestEnv.template(canvas: canvas, frames: [StampRect(x: 0.6, y: 0, width: 0.3, height: 1)])
        let id = t.elements[0].id
        #expect(t.overflowingElementIDs().isEmpty)
        t.resizeCanvas(to: StampSize(width: 100, height: 70))
        #expect(t.overflowingElementIDs() == [id])
        #expect(t.frameInPoints(id) == CGRect(x: 120, y: 0, width: 60, height: 70))
        #expect(t.frameInPoints(UUID()) == nil)
    }

    @Test func canvasSizeIsClamped() {
        var t = StampTestEnv.template(canvas: canvas, frames: [])
        t.resizeCanvas(to: StampSize(width: 10, height: 10))
        #expect(t.canvas == StampSize(width: 20, height: 20))
        t.resizeCanvas(to: StampSize(width: 5000, height: 70))
        #expect(t.canvas == StampSize(width: 2000, height: 70))
    }

    @Test func defaultsFollowSpec() {
        let qr = ElementDefaults.qr(in: canvas)
        guard case .qr(let code) = qr.content else { Issue.record("not a QR"); return }
        #expect(code.text == "{name} · {date} {time}" && code.color == .black)
        // A square of 0.8 of the height (56 pt), 0.05 of the width from the right edge, 0.1 from the top.
        var t = StampTestEnv.template(canvas: canvas, frames: [])
        t.insert(qr, above: nil)
        #expect(t.frameInPoints(qr.id) == CGRect(x: 134, y: 7, width: 56, height: 56))

        let text = ElementDefaults.text(in: canvas)
        guard case .text(let content) = text.content else { Issue.record("not text"); return }
        #expect(content.text == "{name}" && content.fontFamily == nil && content.fontSize == 12)
        #expect(content.color == .navy && content.alignment == .left)
        #expect(text.frame == StampRect(x: 0.1, y: 0.35, width: 0.8, height: 0.3))

        let line = ElementDefaults.shape(.line, in: canvas)
        guard case .shape(let stroke) = line.content else { Issue.record("not a shape"); return }
        #expect(stroke.kind == .line && stroke.strokeColor == .navy && stroke.strokeWidth == 1)
        #expect(line.frame == StampRect(x: 0.1, y: 0.48, width: 0.8, height: 0.04))

        let box = ElementDefaults.shape(.rectangle, in: canvas)
        guard case .shape(let rectangle) = box.content else { Issue.record("not a shape"); return }
        #expect(rectangle.kind == .rectangle && rectangle.strokeColor == .navy && rectangle.strokeWidth == 1)
        #expect(rectangle.cornerRadius == 4 && rectangle.fillColor == nil)
        #expect(box.frame == StampRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
    }

    @Test func imageDefaultKeepsAspect() {
        let e = ElementDefaults.image(
            fileName: "s.png", pixelSize: CGSize(width: 400, height: 200), in: StampSize(width: 200, height: 70),
            centeredAt: nil)
        var t = StampTestEnv.template(canvas: StampSize(width: 200, height: 70), frames: [])
        t.insert(e, above: nil)
        #expect(t.frameInPoints(e.id) == CGRect(x: 58, y: 14, width: 84, height: 42))
        guard case .image(let content) = e.content else { Issue.record("not an image"); return }
        #expect(content.fileName == "s.png" && content.mode == .fit)
    }

    @Test func imageDefaultStaysInsideTheCanvas() {
        // Dropped near the bottom right corner: the frame is pushed back inside.
        let dropped = ElementDefaults.image(
            fileName: "s.png", pixelSize: CGSize(width: 400, height: 200), in: canvas, centeredAt: CGPoint(x: 195, y: 68))
        var t = StampTestEnv.template(canvas: canvas, frames: [])
        t.insert(dropped, above: nil)
        #expect(t.frameInPoints(dropped.id) == CGRect(x: 116, y: 28, width: 84, height: 42))
        // A wide image is limited to 0.9 of the canvas width.
        let wide = ElementDefaults.image(
            fileName: "w.png", pixelSize: CGSize(width: 1000, height: 100), in: canvas, centeredAt: nil)
        t.insert(wide, above: nil)
        #expect(t.frameInPoints(wide.id) == CGRect(x: 10, y: 26, width: 180, height: 18))
    }

    @Test func duplicateOffsetsAndGoesAbove() throws {
        var t = StampTestEnv.template(
            canvas: canvas,
            frames: [StampRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), StampRect(x: 0.5, y: 0.5, width: 0.2, height: 0.2)])
        let original = t.elements[0]
        let duplicated = t.duplicate(original.id)
        let copyID = try #require(duplicated)
        #expect(copyID != original.id)
        #expect(t.elements.map(\.id) == [original.id, copyID, t.elements[2].id])
        #expect(t.elements[1].content == original.content && t.elements[1].opacity == original.opacity)
        let before = try #require(t.frameInPoints(original.id))
        #expect(t.frameInPoints(copyID) == before.offsetBy(dx: 4, dy: 4))
        let unknown = t.duplicate(UUID())
        #expect(unknown == nil)
    }

    @Test func insertGoesAboveTheGivenElement() {
        var t = StampTestEnv.template(
            canvas: canvas, frames: [StampRect(x: 0, y: 0, width: 1, height: 1), StampRect(x: 0, y: 0, width: 1, height: 1)])
        let (a, b) = (t.elements[0].id, t.elements[1].id)
        let e = ElementDefaults.text(in: canvas)
        #expect(t.insert(e, above: a) == e.id)
        #expect(t.elements.map(\.id) == [a, e.id, b])
        // An element whose id is already taken gets a fresh one.
        let again = t.insert(e, above: nil)
        #expect(again != e.id && t.elements.last?.id == again)
        t.remove(e.id)
        #expect(t.elements.map(\.id) == [a, b, again])
    }

    @Test func layersMoveInListOrder() {
        var t = StampTestEnv.template(
            canvas: canvas,
            frames: Array(repeating: StampRect(x: 0, y: 0, width: 1, height: 1), count: 3))
        let (a, b, c) = (t.elements[0].id, t.elements[1].id, t.elements[2].id)
        // The layer list shows [C, B, A]; moving C to the end of the list puts it at the bottom.
        t.moveLayers(fromOffsets: [0], toOffset: 3)
        #expect(t.elements.map(\.id) == [c, a, b])
        // List [B, A, C]: move C to the top of the list.
        t.moveLayers(fromOffsets: [2], toOffset: 0)
        #expect(t.elements.map(\.id) == [a, b, c])
        // List [C, B, A]: move C and A together to the end of the list → [B, C, A].
        t.moveLayers(fromOffsets: [0, 2], toOffset: 3)
        #expect(t.elements.map(\.id) == [a, c, b])
    }

    @Test func nudgeInPoints() {
        var t = StampTestEnv.template(canvas: canvas, frames: [StampRect(x: 0.5, y: 0.5, width: 0.1, height: 0.1)])
        let id = t.elements[0].id
        t.nudge(id, by: CGSize(width: 1, height: 0))
        #expect(abs(t.elements[0].frame.x - 0.505) < 1e-12)
        #expect(t.elements[0].frame.y == 0.5)
        t.nudge(id, by: CGSize(width: 0, height: -7))
        #expect(abs(t.elements[0].frame.y - 0.4) < 1e-12)
    }

    @Test func minimumElementSize() {
        var t = StampTestEnv.template(canvas: canvas, frames: [StampRect(x: 0.5, y: 0.5, width: 0.1, height: 0.1)])
        let id = t.elements[0].id
        t.setFrame(id, points: CGRect(x: 10, y: 20, width: 1, height: 0.5))
        #expect(t.frameInPoints(id) == CGRect(x: 10, y: 20, width: 4, height: 4))
        t.setFrame(id, points: CGRect(x: 30, y: 7, width: 100, height: 35))
        #expect(t.elements[0].frame == StampRect(x: 0.15, y: 0.1, width: 0.5, height: 0.5))
    }

    @Test func lineMinimumIsOnItsLengthOnly() throws {
        var t = StampTestEnv.template(canvas: canvas, frames: [])
        let line = t.insert(ElementDefaults.shape(.line, in: canvas), above: nil)
        // The default line is 2.8 pt thick on a 70 pt canvas and stays so when moved through setFrame.
        let frame = try #require(t.frameInPoints(line))
        #expect(frame == CGRect(x: 20, y: 33.6, width: 160, height: 2.8))
        t.setFrame(line, points: frame.offsetBy(dx: 5, dy: 0))
        #expect(t.frameInPoints(line) == CGRect(x: 25, y: 33.6, width: 160, height: 2.8))
        // Too short a horizontal line grows in length only; a vertical one in height only.
        t.setFrame(line, points: CGRect(x: 10, y: 10, width: 1, height: 0.5))
        #expect(t.frameInPoints(line) == CGRect(x: 10, y: 10, width: 4, height: 0.5))
        t.setFrame(line, points: CGRect(x: 10, y: 10, width: 0.5, height: 2))
        #expect(t.frameInPoints(line) == CGRect(x: 10, y: 10, width: 0.5, height: 4))
        // A rectangle keeps the minimum on both sides.
        let box = t.insert(ElementDefaults.shape(.rectangle, in: canvas), above: nil)
        t.setFrame(box, points: CGRect(x: 10, y: 10, width: 100, height: 1))
        #expect(t.frameInPoints(box) == CGRect(x: 10, y: 10, width: 100, height: 4))
    }

    @Test func topmostHitTest() {
        var t = StampTestEnv.template(
            canvas: canvas,
            frames: [StampRect(x: 0, y: 0, width: 0.5, height: 1), StampRect(x: 0.25, y: 0, width: 0.5, height: 1)])
        let (bottom, top) = (t.elements[0].id, t.elements[1].id)
        #expect(t.topmostElement(at: CGPoint(x: 60, y: 35)) == top)
        #expect(t.topmostElement(at: CGPoint(x: 10, y: 35)) == bottom)
        #expect(t.topmostElement(at: CGPoint(x: 190, y: 35)) == nil)
        t.bringToFront(bottom)
        #expect(t.topmostElement(at: CGPoint(x: 60, y: 35)) == bottom)
    }

    @Test func snapToCenterAndEdges() {
        let size = CGSize(width: 200, height: 70)
        let r = SnapGuides.snap(CGRect(x: 48.5, y: 10, width: 100, height: 20), canvas: size, threshold: 2, moving: .all)
        #expect(r.frame.midX == 100)
        #expect(r.frame.size == CGSize(width: 100, height: 20) && r.frame.minY == 10)
        #expect(r.verticalGuides == [100])
        #expect(r.horizontalGuides.isEmpty)
        // 5 pt away from the centre: unchanged, no guides.
        let far = CGRect(x: 45, y: 10, width: 100, height: 20)
        let none = SnapGuides.snap(far, canvas: size, threshold: 2, moving: .all)
        #expect(none == SnapResult(frame: far, verticalGuides: [], horizontalGuides: []))
        // Edges: the left edge and the vertical centre.
        let edges = SnapGuides.snap(CGRect(x: 1.5, y: 26, width: 50, height: 20), canvas: size, threshold: 2, moving: .all)
        #expect(edges.frame == CGRect(x: 0, y: 25, width: 50, height: 20))
        #expect(edges.verticalGuides == [0] && edges.horizontalGuides == [35])
        // Resizing: the moving edge snaps on its own (the size changes) and the centre does not snap.
        let resized = SnapGuides.snap(CGRect(x: 10, y: 10, width: 188.5, height: 20), canvas: size, threshold: 2, moving: [.maxX])
        #expect(resized.frame == CGRect(x: 10, y: 10, width: 190, height: 20))
        #expect(resized.verticalGuides == [200] && resized.horizontalGuides.isEmpty)
        let centred = CGRect(x: 48.5, y: 10, width: 100, height: 20)
        #expect(SnapGuides.snap(centred, canvas: size, threshold: 2, moving: [.minX, .maxX]).frame == centred)
        // The left edge sits at 0 while the right edge is dragged: only the right edge shows a guide.
        let fromZero = SnapGuides.snap(CGRect(x: 0, y: 10, width: 198.5, height: 20), canvas: size, threshold: 2, moving: [.maxX])
        #expect(fromZero.frame == CGRect(x: 0, y: 10, width: 200, height: 20))
        #expect(fromZero.verticalGuides == [200])
        // An edge that does not move stays put even near a line.
        let still = SnapGuides.snap(CGRect(x: 1.5, y: 10, width: 100, height: 26.5), canvas: size, threshold: 2, moving: [.maxY])
        #expect(still.frame == CGRect(x: 1.5, y: 10, width: 100, height: 25))
        #expect(still.verticalGuides.isEmpty && still.horizontalGuides == [35])
    }

    @Test func insertPlaceholderAtCaret() {
        let appended = PlaceholderInsertion.insert("{date}", into: "Data: ", replacing: nil)
        #expect(appended.text == "Data: {date}" && appended.caret == appended.text.endIndex)

        let text = "Data: XX!"
        let range = text.range(of: "XX")!
        let replaced = PlaceholderInsertion.insert("{date}", into: text, replacing: range)
        #expect(replaced.text == "Data: {date}!")
        #expect(replaced.text[..<replaced.caret] == "Data: {date}")

        let caretOnly = text.index(text.startIndex, offsetBy: 6)
        let atCaret = PlaceholderInsertion.insert("{name}", into: text, replacing: caretOnly..<caretOnly)
        #expect(atCaret.text == "Data: {name}XX!")
        #expect(atCaret.text[atCaret.caret...] == "XX!")
    }

    @Test func qrCapacity() {
        #expect(StampRenderer.canEncodeQR("Ion Popescu · 2026.11.20 12:00"))
        #expect(!StampRenderer.canEncodeQR(String(repeating: "A", count: 5000)))
    }

    @Test func duplicateTemplateCopiesImages() throws {
        let dir = StampTestEnv.tmpDir()
        let store = TemplateStore(directory: dir)
        var original = StampTestEnv.template(name: "Original")
        original.seedID = "default-en"
        try store.save(original)
        let fileName = try store.saveImage(StampTestEnv.imageData(png: true), preferredName: "sig.png", templateID: original.id)
        original.elements = [StampTestEnv.imageElement(fileName)]
        try store.save(original)
        let other = StampTestEnv.template(name: "Other")
        try store.save(other)

        let copy = try store.duplicate(id: original.id, newName: "Копия")
        #expect(copy.id != original.id && copy.name == "Копия" && copy.seedID == nil)
        #expect(copy.elements == original.elements)
        let loaded = store.load()
        #expect(loaded.index.order == [original.id, copy.id, other.id])
        let loadedCopy = try #require(loaded.templates.first { $0.template.id == copy.id })
        #expect(loadedCopy.problems.isEmpty && loadedCopy.images[fileName] != nil)
        #expect(loadedCopy.template == copy)

        // The copy has its own file: replacing it leaves the original's bytes alone.
        let originalFile = dir.appendingPathComponent(original.id.uuidString).appendingPathComponent(fileName)
        let copyFile = dir.appendingPathComponent(copy.id.uuidString).appendingPathComponent(fileName)
        let bytes = try Data(contentsOf: originalFile)
        #expect(try Data(contentsOf: copyFile) == bytes)
        try StampTestEnv.imageData(png: true, side: 16).write(to: copyFile)
        #expect(try Data(contentsOf: originalFile) == bytes)

        #expect(throws: TemplateStoreError.templateNotFound) { try store.duplicate(id: UUID(), newName: "x") }
    }

    @Test func frontAndBack() {
        var t = StampTestEnv.template(
            canvas: canvas, frames: Array(repeating: StampRect(x: 0, y: 0, width: 1, height: 1), count: 3))
        let (a, b, c) = (t.elements[0].id, t.elements[1].id, t.elements[2].id)
        t.sendToBack(c)
        #expect(t.elements.map(\.id) == [c, a, b])
        t.bringToFront(c)
        #expect(t.elements.map(\.id) == [a, b, c])
    }
}
