import XCTest

/// The editor canvas: selecting, dragging, resizing, snapping, the keyboard, adding elements and the canvas size.
/// An element's value is "x X; y Y; w W; h H" in points of the base canvas, rounded, plus "; overflow" when it reaches
/// outside the canvas. Texts are the Russian ones (the tests launch in ru).
@MainActor final class EditorCanvasTests: EIDSignUITestCase {
    /// «Подписано ЭП (ru)», 200 × 70 pt: frame, «Подписано электронной подписью», «{name}», «Дата: {date} {time}».
    private static let ruTemplate = 2

    private struct Box: Equatable {
        var x, y, w, h: Int
        var overflow: Bool
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    /// Launches and opens the editor through «Подпись → Редактор шаблонов…»; `template`: the row to select.
    private func openEditor(template: Int? = ruTemplate, importFile: URL? = nil, line: UInt = #line) -> XCUIApplication {
        let app = launch(importFile: importFile)
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10), "no start window", line: line)
        app.menuBars.menuBarItems["Подпись"].click()
        app.menuBars.menuItems["Редактор шаблонов…"].click()
        XCTAssertTrue(app.windows[AXID.Editor.window].waitForExistence(timeout: 10), "the editor did not open", line: line)
        if let template {
            let row = element(app, AXID.Editor.template(template))
            XCTAssertTrue(row.waitForExistence(timeout: 10), line: line)
            row.click()
            XCTAssertTrue(waitUntil { row.isSelected }, "template \(template) is not selected", line: line)
        }
        XCTAssertTrue(waitUntil { self.elementCount(app) > 0 }, "no elements on the canvas", line: line)
        return app
    }

    private func elements(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.element."))
    }

    private func elementCount(_ app: XCUIApplication) -> Int { elements(app).count }

    private func layerCount(_ app: XCUIApplication) -> Int {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.layer.")).count
    }

    /// The canvas element `index` (as in the layer list, top to bottom).
    private func canvasElement(_ app: XCUIApplication, _ index: Int) -> XCUIElement {
        element(app, AXID.Editor.element(index))
    }

    /// The index of the topmost canvas element labelled `label`, or nil.
    private func index(of label: String, in app: XCUIApplication) -> Int? {
        let match = elements(app).matching(NSPredicate(format: "label == %@", label)).firstMatch
        guard match.exists else { return nil }
        return Int(match.identifier.dropFirst("editor.element.".count))
    }

    private func box(_ app: XCUIApplication, _ index: Int, line: UInt = #line) -> Box {
        let value = canvasElement(app, index).value as? String ?? ""
        func number(_ key: String) -> Int {
            guard let range = value.range(of: "(^|; )\(key) -?[0-9]+", options: .regularExpression),
                  let n = Int(value[range].split(separator: " ").last ?? "") else {
                XCTFail("element \(index) value '\(value)' has no \(key)", line: line)
                return 0
            }
            return n
        }
        return Box(x: number("x"), y: number("y"), w: number("w"), h: number("h"), overflow: value.hasSuffix("; overflow"))
    }

    /// Screen points per canvas point: the canvas's width on screen over its width in the footer.
    private func scale(_ app: XCUIApplication, line: UInt = #line) -> CGFloat {
        let width = Double(element(app, AXID.Editor.canvasWidth).value as? String ?? "") ?? 0
        XCTAssertGreaterThan(width, 0, "no canvas width", line: line)
        return element(app, AXID.Editor.canvas).frame.width / CGFloat(max(width, 1))
    }

    private func centre(of element: XCUIElement) -> XCUICoordinate {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    private func drag(_ start: XCUICoordinate, by offset: CGVector) {
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(offset))
    }

    /// Clicks the «{name}» text of the ru template and returns its index.
    private func selectName(_ app: XCUIApplication, line: UInt = #line) -> Int {
        guard let index = index(of: "{name}", in: app) else {
            XCTFail("no «{name}» on the canvas", line: line)
            return 0
        }
        centre(of: canvasElement(app, index)).click()
        XCTAssertTrue(waitUntil { self.canvasElement(app, index).isSelected }, "«{name}» is not selected", line: line)
        return index
    }

    private func toolbarMenuItem(_ app: XCUIApplication, _ menu: String, _ title: String) {
        element(app, menu).click()
        let item = app.menuItems[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no «\(title)» in \(menu)")
        item.click()
    }

    func testClickSelectsElement() {
        let app = openEditor()
        let index = selectName(app)
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.layer(index)).isSelected }, "the «{name}» layer is not selected")
        XCTAssertEqual(element(app, AXID.Editor.layer(index)).label, "{name}")
        for other in 0..<elementCount(app) where other != index {
            XCTAssertFalse(canvasElement(app, other).isSelected, "element \(other) is selected too")
            XCTAssertFalse(element(app, AXID.Editor.layer(other)).isSelected, "layer \(other) is selected too")
        }
        attachScreenshot(app, "выделен текст")
        // A click beside the canvas clears the selection.
        let canvas = element(app, AXID.Editor.canvas)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: -12)).click()
        XCTAssertTrue(waitUntil { !self.canvasElement(app, index).isSelected }, "a click beside the canvas kept the selection")
        // Esc clears it too.
        _ = selectName(app)
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil { !self.canvasElement(app, index).isSelected }, "Esc kept the selection")
    }

    func testDragMovesElement() {
        let app = openEditor()
        let index = selectName(app)
        let before = box(app, index), s = scale(app)
        drag(centre(of: canvasElement(app, index)), by: CGVector(dx: 40, dy: 0))
        let expected = Double(before.x) + 40 / Double(s)
        XCTAssertTrue(waitUntil { abs(Double(self.box(app, index).x) - expected) <= 1 },
                      "x is \(box(app, index).x), expected \(expected) (scale \(s))")
        XCTAssertEqual(box(app, index).y, before.y, "a horizontal drag moved the element vertically")
        XCTAssertEqual(box(app, index).w, before.w)
        // The whole drag is one step.
        editMenuItem(app, "undo:").click()
        XCTAssertTrue(waitUntil { self.box(app, index) == before }, "after ⌘Z the element is \(box(app, index)), was \(before)")
        // Past the left edge: it overflows, and its accessibility frame still sits over it.
        drag(centre(of: canvasElement(app, index)), by: CGVector(dx: -100, dy: 0))
        XCTAssertTrue(waitUntil { self.box(app, index).overflow }, "dragged past the left edge: \(box(app, index))")
        let moved = box(app, index), canvas = element(app, AXID.Editor.canvas).frame
        XCTAssertLessThan(moved.x, 0)
        XCTAssertEqual(canvasElement(app, index).frame.minX, canvas.minX + CGFloat(moved.x) * s, accuracy: s,
                       "the element's frame on screen does not follow x \(moved.x)")
    }

    func testDragSnapsToCentre() {
        let app = openEditor()
        let index = selectName(app)
        let before = box(app, index), s = scale(app)
        XCTAssertEqual(before.x * 2 + before.w, 200, "«{name}» is not centred: \(before)")
        // 3 px is inside the 4 px snapping distance: the centre sticks to the canvas centre line.
        drag(centre(of: canvasElement(app, index)), by: CGVector(dx: 3, dy: 0))
        attachScreenshot(app, "привязка к центру")
        XCTAssertEqual(box(app, index).x, before.x, "a 3 px drag did not snap back to the centre")
        // With ⌘ held there is no snapping.
        XCTAssertLessThan(s, 6, "the canvas is too large for 3 px to show as a point")
        XCUIElement.perform(withKeyModifiers: .command) {
            drag(centre(of: canvasElement(app, index)), by: CGVector(dx: 3, dy: 0))
        }
        XCTAssertTrue(waitUntil { self.box(app, index).x != before.x }, "⌘-drag still snapped: \(box(app, index))")
        // 8 px moves it away for real.
        editMenuItem(app, "undo:").click()
        XCTAssertTrue(waitUntil { self.box(app, index).x == before.x })
        drag(centre(of: canvasElement(app, index)), by: CGVector(dx: 8, dy: 0))
        XCTAssertTrue(waitUntil { self.box(app, index).x > before.x }, "an 8 px drag snapped: \(box(app, index))")
    }

    func testArrowKeysNudge() {
        let app = openEditor()
        let index = selectName(app)
        let before = box(app, index)
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil { self.box(app, index).x == before.x + 1 }, "→ gave \(box(app, index)), was \(before)")
        app.typeKey(.rightArrow, modifierFlags: .shift)
        XCTAssertTrue(waitUntil { self.box(app, index).x == before.x + 11 }, "⇧→ gave \(box(app, index)), was \(before)")
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitUntil { self.box(app, index).y == before.y + 1 }, "↓ gave \(box(app, index)), was \(before)")
        for _ in 0..<3 { editMenuItem(app, "undo:").click() }
        XCTAssertTrue(waitUntil { self.box(app, index) == before }, "after three ⌘Z the element is \(box(app, index)), was \(before)")
    }

    func testResizeHandle() {
        let app = openEditor()
        let index = selectName(app)
        let before = box(app, index)
        let corner = canvasElement(app, index).coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
        drag(corner, by: CGVector(dx: 30, dy: 30))
        XCTAssertTrue(waitUntil { self.box(app, index).w > before.w }, "the width did not grow: \(box(app, index)), was \(before)")
        let after = box(app, index)
        XCTAssertGreaterThan(after.h, before.h, "the height did not grow")
        XCTAssertEqual(after.x, before.x, "the bottom right handle moved the left edge")
        XCTAssertEqual(after.y, before.y, "the bottom right handle moved the top edge")
        editMenuItem(app, "undo:").click()
        XCTAssertTrue(waitUntil { self.box(app, index) == before }, "after ⌘Z the element is \(box(app, index)), was \(before)")
    }

    func testDeleteAndDuplicate() {
        let app = openEditor()
        let count = elementCount(app)
        _ = selectName(app)
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitUntil { self.elementCount(app) == count - 1 && self.index(of: "{name}", in: app) == nil },
                      "⌫ did not delete «{name}»")
        XCTAssertEqual(layerCount(app), count - 1)
        editMenuItem(app, "undo:").click()
        XCTAssertTrue(waitUntil { self.index(of: "{name}", in: app) != nil }, "⌘Z did not bring «{name}» back")
        XCTAssertEqual(elementCount(app), count)

        let original = selectName(app)
        let before = box(app, original)
        let duplicate = editMenuItem(app, "Дублировать")
        XCTAssertTrue(duplicate.isEnabled, "«Правка → Дублировать» is inactive with a selection")
        duplicate.click()
        XCTAssertTrue(waitUntil { self.elementCount(app) == count + 1 }, "«Дублировать» added no element")
        // The copy is just above the original: it takes the original's row, the original moves one down.
        XCTAssertEqual(canvasElement(app, original).label, "{name}")
        XCTAssertEqual(canvasElement(app, original + 1).label, "{name}")
        XCTAssertTrue(canvasElement(app, original).isSelected, "the copy is not selected")
        let copy = box(app, original)
        XCTAssertEqual(copy.x, before.x + 4)
        XCTAssertEqual(copy.y, before.y + 4)
        XCTAssertEqual(box(app, original + 1), before, "the original moved")
        // Nothing selected: «Дублировать» is inactive.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil { !self.canvasElement(app, original).isSelected })
        XCTAssertFalse(editMenuItem(app, "Дублировать").isEnabled, "«Правка → Дублировать» is active without a selection")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testAddButtons() {
        let app = openEditor()
        let count = elementCount(app)
        element(app, AXID.Editor.addText).click()
        XCTAssertTrue(waitUntil { self.elementCount(app) == count + 1 }, "«+ Текст» added nothing")
        XCTAssertEqual(canvasElement(app, 0).label, "{name}")
        toolbarMenuItem(app, AXID.Editor.addShape, "Прямоугольник")
        XCTAssertTrue(waitUntil { self.elementCount(app) == count + 2 }, "«+ Фигура → Прямоугольник» added nothing")
        XCTAssertEqual(canvasElement(app, 0).label, "Рамка")
        toolbarMenuItem(app, AXID.Editor.addShape, "Линия")
        XCTAssertTrue(waitUntil { self.elementCount(app) == count + 3 }, "«+ Фигура → Линия» added nothing")
        XCTAssertEqual(canvasElement(app, 0).label, "Линия")
        element(app, AXID.Editor.addQR).click()
        XCTAssertTrue(waitUntil { self.elementCount(app) == count + 4 }, "«+ QR» added nothing")
        XCTAssertEqual(canvasElement(app, 0).label, "QR-код")
        XCTAssertEqual(layerCount(app), count + 4)
        XCTAssertTrue(waitUntil { self.canvasElement(app, 0).isSelected }, "the new QR code is not selected")
        XCTAssertTrue(element(app, AXID.Editor.layer(0)).isSelected, "the new QR code's layer is not selected")
        for index in 1..<(count + 4) {
            XCTAssertFalse(canvasElement(app, index).isSelected, "element \(index) is selected too")
        }
        XCTAssertTrue(element(app, AXID.Editor.canvas).label.contains("Ion Popescu"),
                      "canvas is '\(element(app, AXID.Editor.canvas).label)'")
    }

    func testAddImage() {
        let app = openEditor(importFile: testImage(name: "sig"))
        let count = elementCount(app)
        toolbarMenuItem(app, AXID.Editor.addImage, "Из файла…")
        XCTAssertTrue(waitUntil { self.elementCount(app) == count + 1 }, "«Из файла…» added nothing")
        XCTAssertEqual(canvasElement(app, 0).label, "sig.png")
        XCTAssertEqual(element(app, AXID.Editor.layer(0)).label, "sig.png")
        let image = box(app, 0)
        XCTAssertEqual(image.w, 84, "\(image)")
        XCTAssertEqual(image.h, 42, "\(image)")
        XCTAssertTrue(canvasElement(app, 0).isSelected, "the new image is not selected")
    }

    /// Final review Minor: the image is stored but the template can't be saved (an unreadable list): one alert, the
    /// save error, not a second one about the image as well.
    func testStoredImageWithFailedSaveShowsOneAlert() throws {
        let app = openEditor(importFile: testImage(name: "sig"))
        try Data("{".utf8).write(to: runDir.appendingPathComponent("AppSupport/templates/library.json"))
        toolbarMenuItem(app, AXID.Editor.addImage, "Из файла…")
        let saveTitle = app.staticTexts["Не удалось сохранить шаблон."]
        let imageTitle = app.staticTexts["Не удалось добавить картинку."]
        XCTAssertTrue(saveTitle.waitForExistence(timeout: 10), "no save error alert (image alert: \(imageTitle.exists))")
        XCTAssertFalse(imageTitle.exists, "an image alert next to the save error")
        app.buttons["ОК"].firstMatch.click()
        XCTAssertTrue(waitUntil { !saveTitle.exists }, "the alert stayed")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(imageTitle.exists, "a second alert for the same failure")
    }

    func testAddEmblem() {
        let app = openEditor(template: nil)   // MoldSign
        let count = elementCount(app)
        toolbarMenuItem(app, AXID.Editor.addImage, "Герб (MoldSign)")
        XCTAssertTrue(waitUntil { self.elementCount(app) == count + 1 }, "«Герб (MoldSign)» added nothing")
        XCTAssertTrue(canvasElement(app, 0).label.hasSuffix(".png"), "the top layer is '\(canvasElement(app, 0).label)'")
        XCTAssertTrue(canvasElement(app, 0).isSelected, "the coat of arms is not selected")
        editMenuItem(app, "undo:").click()
        XCTAssertTrue(waitUntil { self.elementCount(app) == count }, "⌘Z did not remove the coat of arms")
    }

    func testCanvasShrinkHighlightsOverflow() {
        let app = openEditor()
        let count = elementCount(app)
        let before = (0..<count).map { box(app, $0) }
        XCTAssertFalse(before.contains { $0.overflow }, "\(before)")
        let width = element(app, AXID.Editor.canvasWidth)
        XCTAssertEqual(width.value as? String, "200")
        width.doubleClick()
        width.typeText("100\n")
        XCTAssertTrue(waitUntil { (0..<count).contains { self.box(app, $0).overflow } }, "nothing overflows at 100 pt")
        XCTAssertEqual(width.value as? String, "100")
        for (index, old) in before.enumerated() {
            let now = box(app, index)
            XCTAssertEqual(now.overflow, old.x + old.w > 100, "element \(index): \(now)")
            XCTAssertEqual(Box(x: now.x, y: now.y, w: now.w, h: now.h, overflow: false),
                           Box(x: old.x, y: old.y, w: old.w, h: old.h, overflow: false),
                           "element \(index) changed its frame in points")
        }
        attachScreenshot(app, "переполнение")
        editMenuItem(app, "undo:").click()
        XCTAssertTrue(waitUntil { (width.value as? String) == "200" }, "after ⌘Z the width is \(width.value ?? "")")
        XCTAssertFalse((0..<count).contains { box(app, $0).overflow }, "something still overflows after ⌘Z")

        // A size out of range is not taken: the field goes back to the current width.
        width.doubleClick()
        width.typeText("5\n")
        XCTAssertTrue(waitUntil { (width.value as? String) == "200" }, "the width field kept '\(width.value ?? "")'")
        XCTAssertFalse((0..<count).contains { box(app, $0).overflow })
    }
}
