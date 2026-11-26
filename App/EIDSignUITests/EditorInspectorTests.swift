import AppKit
import XCTest

/// The editor's property inspector (right column): the text with its placeholder chips, font, size, style, the frame
/// in % of the canvas, shapes, QR codes and, with nothing selected, the template's own properties. Element values on
/// the canvas are "x X; y Y; w W; h H" in points (see EditorCanvasTests). Texts are the Russian ones (the tests launch
/// in ru).
@MainActor final class EditorInspectorTests: EIDSignUITestCase {
    /// "Semnat electronic (ro)": frame, "Semnat electronic de", "{name}", "Data: {date} {time}"; 200 × 70 pt.
    private static let roTemplate = 1
    /// "Подписано ЭП (ru)": frame, "Подписано электронной подписью", "{name}", "Дата: {date} {time}"; 200 × 70 pt.
    private static let ruTemplate = 2
    private static let ruDateLine = "Дата: {date} {time}"
    private static let textDoesNotFit = "Текст не помещается в рамку — увеличьте рамку или включите «Вписать в рамку»"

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

    /// Launches (with `open` as a document window when given) and opens the editor through "Signature → Template Editor…"; `template`: the row to select (nil: the default, eIDSign).
    private func openEditor(template: Int? = ruTemplate, open: URL? = nil, reset: Bool = true,
                            line: UInt = #line) -> XCUIApplication {
        let app = launch(open: open, reset: reset)
        if open != nil {
            XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "no document window", line: line)
        } else {
            XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10), "no start window", line: line)
        }
        app.menuBars.menuBarItems["Подпись"].click()
        app.menuBars.menuItems["Редактор шаблонов…"].click()
        XCTAssertTrue(app.windows[AXID.Editor.window].waitForExistence(timeout: 10), "the editor did not open", line: line)
        if let template {
            let row = element(app, AXID.Editor.template(template))
            XCTAssertTrue(row.waitForExistence(timeout: 10), line: line)
            row.click()
            XCTAssertTrue(waitUntil { row.isSelected }, "template \(template) is not selected", line: line)
        }
        XCTAssertTrue(waitUntil { self.elements(app).count > 0 }, "no elements on the canvas", line: line)
        return app
    }

    private func elements(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.element."))
    }

    /// The index (as in the layer list) of the topmost canvas element labelled `label`.
    private func index(of label: String, in app: XCUIApplication, line: UInt = #line) -> Int {
        let match = elements(app).matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(match.exists, "no «\(label)» on the canvas", line: line)
        return Int(match.identifier.dropFirst("editor.element.".count)) ?? 0
    }

    /// Clicks the canvas element labelled `label` and returns its index.
    @discardableResult
    private func select(_ label: String, in app: XCUIApplication, line: UInt = #line) -> Int {
        let index = index(of: label, in: app, line: line)
        clickCentre(of: element(app, AXID.Editor.element(index)))
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.element(index)).isSelected }, "«\(label)» is not selected",
                      line: line)
        return index
    }

    /// Selects a layer through the layer list (for elements covered by others on the canvas).
    private func selectLayer(_ label: String, in app: XCUIApplication, line: UInt = #line) -> Int {
        let index = index(of: label, in: app, line: line)
        let row = element(app, AXID.Editor.layer(index))
        row.click()
        XCTAssertTrue(waitUntil { row.isSelected }, "layer «\(label)» is not selected", line: line)
        return index
    }

    private func clickCentre(of item: XCUIElement) {
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    private func value(_ app: XCUIApplication, _ id: String) -> String {
        element(app, id).value as? String ?? ""
    }

    /// A checkbox or toggle button is on (its value is 1).
    private func isOn(_ item: XCUIElement) -> Bool {
        if let number = item.value as? NSNumber { return number.intValue == 1 }
        return (item.value as? String) == "1"
    }

    /// The element's value as "x X; y Y; w W; h H": the number after `key`.
    private func box(_ app: XCUIApplication, _ index: Int, _ key: String, line: UInt = #line) -> Int {
        let value = element(app, AXID.Editor.element(index)).value as? String ?? ""
        guard let range = value.range(of: "(^|; )\(key) -?[0-9]+", options: .regularExpression),
              let n = Int(value[range].split(separator: " ").last ?? "") else {
            XCTFail("element \(index) value '\(value)' has no \(key)", line: line)
            return 0
        }
        return n
    }

    /// Replaces the whole content of a one-line field and presses Return. ⌘A is a ⌘-letter shortcut, which typeKey
    /// can't deliver under a non-Latin input source: the arrows select instead.
    private func enter(_ text: String, into id: String, in app: XCUIApplication, line: UInt = #line) {
        let field = element(app, id)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no field \(id)", line: line)
        field.click()
        field.typeKey(.rightArrow, modifierFlags: .command)
        field.typeKey(.leftArrow, modifierFlags: [.command, .shift])
        field.typeText(text + "\n")
    }

    /// Selects the whole text of a multi-line text view (caret at the end, then ⇧⌘↑).
    private func selectAllText(_ view: XCUIElement) {
        view.click()
        view.typeKey(.downArrow, modifierFlags: .command)
        view.typeKey(.upArrow, modifierFlags: [.command, .shift])
    }

    private func undo(_ app: XCUIApplication) { editMenuItem(app, "undo:").click() }
    private func redo(_ app: XCUIApplication) { editMenuItem(app, "redo:").click() }

    private func segment(_ app: XCUIApplication, _ id: String, _ title: String) -> XCUIElement {
        element(app, id).radioButtons[title]
    }

    private func isChosen(_ segment: XCUIElement) -> Bool { segment.exists && isOn(segment) }

    // MARK: Text

    func testChipInsertsPlaceholderAtCaret() {
        let app = openEditor(template: Self.roTemplate)
        select("Data: {date} {time}", in: app)
        let text = element(app, AXID.Editor.text)
        XCTAssertTrue(text.waitForExistence(timeout: 5), "no text view")
        XCTAssertEqual(text.value as? String, "Data: {date} {time}")
        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)   // the caret to the end
        element(app, AXID.Editor.chip("{location}")).click()
        XCTAssertTrue(waitUntil { (text.value as? String) == "Data: {date} {time}{location}" },
                      "text is '\(text.value ?? "")'")
        // The caret stays after the token: the next chip goes right behind it.
        element(app, AXID.Editor.chip("{seconds}")).click()
        XCTAssertTrue(waitUntil { (text.value as? String) == "Data: {date} {time}{location}{seconds}" },
                      "text is '\(text.value ?? "")'")
        // At the start.
        text.click()
        text.typeKey(.upArrow, modifierFlags: .command)
        element(app, AXID.Editor.chip("{name}")).click()
        XCTAssertTrue(waitUntil { (text.value as? String) == "{name}Data: {date} {time}{location}{seconds}" },
                      "text is '\(text.value ?? "")'")
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy.MM.dd"
        let today = formatter.string(from: Date())
        let canvas = element(app, AXID.Editor.canvas)
        XCTAssertTrue(waitUntil { canvas.label.contains(today) }, "canvas is '\(canvas.label)', no \(today)")
    }

    func testTypingIsOneUndoStep() {
        let app = openEditor()
        let index = select("{name}", in: app)
        let text = element(app, AXID.Editor.text)
        XCTAssertEqual(text.value as? String, "{name}")
        selectAllText(text)
        text.typeText("Sunt de acord")
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.element(index)).label == "Sunt de acord" },
                      "the canvas does not follow the typing: '\(element(app, AXID.Editor.element(index)).label)'")
        // A click on the canvas ends the edit.
        clickCentre(of: element(app, AXID.Editor.element(index)))
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.element(index)).isSelected })
        XCTAssertEqual(text.value as? String, "Sunt de acord")
        undo(app)
        XCTAssertTrue(waitUntil { (text.value as? String) == "{name}" }, "after ⌘Z the text is '\(text.value ?? "")'")
        XCTAssertEqual(element(app, AXID.Editor.element(index)).label, "{name}")
        redo(app)
        XCTAssertTrue(waitUntil { (text.value as? String) == "Sunt de acord" }, "after ⇧⌘Z the text is '\(text.value ?? "")'")
    }

    func testFontSizeAndStyle() {
        var app = openEditor()
        select(Self.ruDateLine, in: app)
        XCTAssertEqual(value(app, AXID.Editor.fontSize), "9")
        let bold = element(app, AXID.Editor.bold)
        let left = segment(app, AXID.Editor.alignment, "По левому краю")
        let centre = segment(app, AXID.Editor.alignment, "По центру")
        XCTAssertFalse(isOn(bold))
        XCTAssertTrue(isChosen(left), "the text is not left aligned")

        enter("11", into: AXID.Editor.fontSize, in: app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.fontSize) == "11" }, "size is '\(value(app, AXID.Editor.fontSize))'")
        bold.click()
        XCTAssertTrue(waitUntil { self.isOn(bold) }, "B did not turn on")
        centre.click()
        XCTAssertTrue(waitUntil { self.isChosen(centre) }, "«По центру» is not chosen")
        attachScreenshot(app, "инспектор текста")

        // One step each, newest first.
        undo(app)
        XCTAssertTrue(waitUntil { self.isChosen(left) }, "⌘Z did not undo the alignment")
        XCTAssertTrue(isOn(bold))
        XCTAssertEqual(value(app, AXID.Editor.fontSize), "11")
        undo(app)
        XCTAssertTrue(waitUntil { !self.isOn(bold) }, "⌘Z did not undo B")
        XCTAssertEqual(value(app, AXID.Editor.fontSize), "11")
        undo(app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.fontSize) == "9" }, "⌘Z did not undo the size")
        for _ in 0..<3 { redo(app) }
        XCTAssertTrue(waitUntil { self.isChosen(centre) && self.isOn(bold) && self.value(app, AXID.Editor.fontSize) == "11" },
                      "redo did not bring everything back")

        // Saved at once: a relaunch without a reset shows the same.
        app.terminate()
        app = openEditor(reset: false)
        select(Self.ruDateLine, in: app)
        XCTAssertEqual(value(app, AXID.Editor.fontSize), "11")
        XCTAssertTrue(isOn(element(app, AXID.Editor.bold)), "B is off after the relaunch")
        XCTAssertTrue(isChosen(segment(app, AXID.Editor.alignment, "По центру")), "not centred after the relaunch")
    }

    func testDecimalFontSizeKerningLineSpacing() {
        var app = openEditor()
        select(Self.ruDateLine, in: app)
        let kerning = element(app, AXID.Editor.kerning)
        XCTAssertTrue(isOn(kerning), "kerning is off by default")
        XCTAssertEqual(value(app, AXID.Editor.lineSpacing), "", "line spacing is not automatic")

        enter("7.8", into: AXID.Editor.fontSize, in: app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.fontSize) == "7.8" }, "size is '\(value(app, AXID.Editor.fontSize))'")
        kerning.click()
        XCTAssertTrue(waitUntil { !self.isOn(kerning) }, "«Кернинг» did not turn off")
        enter("9.5", into: AXID.Editor.lineSpacing, in: app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.lineSpacing) == "9.5" },
                      "line spacing is '\(value(app, AXID.Editor.lineSpacing))'")

        undo(app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.lineSpacing) == "" }, "⌘Z did not undo the line spacing")
        XCTAssertFalse(isOn(kerning))
        undo(app)
        XCTAssertTrue(waitUntil { self.isOn(kerning) }, "⌘Z did not undo «Кернинг»")
        XCTAssertEqual(value(app, AXID.Editor.fontSize), "7.8")
        undo(app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.fontSize) == "9" }, "⌘Z did not undo the size")
        for _ in 0..<3 { redo(app) }
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.lineSpacing) == "9.5" }, "redo did not bring everything back")

        app.terminate()
        app = openEditor(reset: false)
        select(Self.ruDateLine, in: app)
        XCTAssertEqual(value(app, AXID.Editor.fontSize), "7.8")
        XCTAssertFalse(isOn(element(app, AXID.Editor.kerning)), "kerning is on after the relaunch")
        XCTAssertEqual(value(app, AXID.Editor.lineSpacing), "9.5")
    }

    func testFramePercentFields() {
        let app = openEditor()
        let index = select("{name}", in: app)
        XCTAssertEqual(value(app, AXID.Editor.frameX), "6")
        XCTAssertEqual(value(app, AXID.Editor.frameW), "88")
        enter("10", into: AXID.Editor.frameX, in: app)
        XCTAssertTrue(waitUntil { self.box(app, index, "x") == 20 }, "X 10 % gave x \(box(app, index, "x")) on a 200 pt canvas")
        XCTAssertEqual(box(app, index, "w"), 176, "X changed the width")
        enter("10.25", into: AXID.Editor.frameX, in: app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.frameX) == "10.25" }, "X shows '\(value(app, AXID.Editor.frameX))'")
        // Height with a decimal. (A typed "," can't be tested: under the non-Latin input source XCUITest delivers it
        // as ⌘, and opens Settings — the same limit as for ⌘-letter shortcuts.)
        enter("30.5", into: AXID.Editor.frameH, in: app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.frameH) == "30.5" }, "H shows '\(value(app, AXID.Editor.frameH))'")
    }

    func testTextDoesNotFitWarning() {
        let app = openEditor()
        select("{name}", in: app)
        let fit = element(app, AXID.Editor.fit)
        let warnings = element(app, AXID.Editor.warnings)
        XCTAssertTrue(isOn(fit), "«Вписать в рамку» is off")
        XCTAssertFalse(warnings.exists, "a warning before anything changed: '\(warnings.exists ? warnings.label : "")'")
        // The frame keeps its 4 pt minimum: 3 % of 70 pt is less.
        enter("3", into: AXID.Editor.frameH, in: app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.frameH) == "5.71" }, "H shows '\(value(app, AXID.Editor.frameH))'")
        // 7 pt: too low for 13 pt, enough when fitted.
        enter("10", into: AXID.Editor.frameH, in: app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.frameH) == "10" })
        XCTAssertFalse(warnings.exists, "fitted text that fits is warned about: '\(warnings.exists ? warnings.label : "")'")
        fit.click()
        XCTAssertTrue(waitUntil { !self.isOn(fit) }, "«Вписать в рамку» did not turn off")
        XCTAssertTrue(waitUntil { warnings.exists && warnings.label.contains(Self.textDoesNotFit) },
                      "no S5 warning: '\(warnings.exists ? warnings.label : "")'")
        attachScreenshot(app, "инспектор текста — не помещается")
        fit.click()
        XCTAssertTrue(waitUntil { !warnings.exists }, "the S5 warning stayed with «Вписать в рамку» on")
    }

    // MARK: Shapes, QR

    func testShapeProperties() {
        let app = openEditor()
        selectLayer("Рамка", in: app)
        XCTAssertEqual(value(app, AXID.Editor.strokeWidth), "1.5")
        XCTAssertTrue(isOn(element(app, AXID.Editor.stroke)), "the frame has no stroke")
        enter("0.3", into: AXID.Editor.strokeWidth, in: app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.strokeWidth) == "0.3" },
                      "stroke width is '\(value(app, AXID.Editor.strokeWidth))'")
        let fill = element(app, AXID.Editor.fill)
        XCTAssertFalse(isOn(fill))
        fill.click()
        XCTAssertTrue(waitUntil { self.isOn(fill) }, "fill did not turn on")
        XCTAssertTrue(element(app, AXID.Editor.cornerRadius).exists, "no corner radius for a rectangle")
        attachScreenshot(app, "инспектор фигуры")
        // A line has neither fill nor corners.
        element(app, AXID.Editor.addShape).click()
        let item = app.menuItems["Линия"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.element(0)).label == "Линия" }, "no line added")
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.element(0)).isSelected })
        XCTAssertTrue(element(app, AXID.Editor.strokeWidth).waitForExistence(timeout: 5), "no stroke width for a line")
        XCTAssertFalse(element(app, AXID.Editor.fill).exists, "a line offers a fill")
        XCTAssertFalse(element(app, AXID.Editor.cornerRadius).exists, "a line offers corners")
    }

    func testQRShowsCapacityWarning() {
        let app = openEditor()
        element(app, AXID.Editor.addQR).click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.element(0)).label == "QR-код" }, "no QR code added")
        let text = element(app, AXID.Editor.qrText)
        XCTAssertTrue(text.waitForExistence(timeout: 5), "no QR content field")
        XCTAssertEqual(text.value as? String, "{name} · {date} {time}")
        let warnings = element(app, AXID.Editor.warnings)
        XCTAssertFalse(warnings.exists)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(repeating: "Sunt de acord. ", count: 334), forType: .string)
        selectAllText(text)
        editMenuItem(app, "paste:").click()
        XCTAssertTrue(waitUntil { ((text.value as? String) ?? "").count >= 5000 }, "nothing pasted")
        XCTAssertTrue(waitUntil { warnings.exists && warnings.label.contains("Слишком много текста для QR-кода") },
                      "no QR warning: '\(warnings.exists ? warnings.label : "")'")
    }

    /// A drag in the colour panel (many colours) is one undo step.
    func testColourDragIsOneUndoStep() {
        let app = openEditor()
        select("{name}", in: app)
        let well = element(app, AXID.Editor.color)
        XCTAssertTrue(well.waitForExistence(timeout: 5), "no colour well")
        let before = well.value as? String ?? ""
        XCTAssertFalse(editMenuItem(app, "undo:").isEnabled, "an undo step before anything changed")
        app.typeKey(.escape, modifierFlags: [])
        well.click()
        let panel = app.windows.matching(NSPredicate(format: "title == %@", "Цвета")).firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "the colour panel did not open")
        // Across the colour wheel (the panel's default mode): the panel sends a colour for every point of the drag.
        let start = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
        start.click(forDuration: 0.3, thenDragTo: panel.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.55)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(waitUntil { (well.value as? String ?? "") != before }, "the drag did not change the colour")
        let dragged = well.value as? String ?? ""
        undo(app)
        XCTAssertTrue(waitUntil { (well.value as? String ?? "") == before },
                      "one ⌘Z did not bring the colour back: '\(well.value ?? "")', was '\(before)'")
        XCTAssertFalse(editMenuItem(app, "undo:").isEnabled, "the drag left more than one undo step")
        app.typeKey(.escape, modifierFlags: [])
        redo(app)
        XCTAssertTrue(waitUntil { (well.value as? String ?? "") == dragged }, "⇧⌘Z did not bring the dragged colour back")
    }

    // MARK: Template

    func testTemplatePropertiesWithoutSelection() {
        let app = openEditor(template: nil, open: document("multipage", as: "multi"))
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.templateName) == "eIDSign" },
                      "name is '\(value(app, AXID.Editor.templateName))'")
        XCTAssertEqual(value(app, AXID.Editor.templateReason), "eIDSign Signature")
        XCTAssertEqual(value(app, AXID.Editor.templateLocation), "Moldova")
        XCTAssertFalse(element(app, AXID.Editor.templateMakeDefault).isEnabled, "eIDSign is already the default")
        attachScreenshot(app, "свойства шаблона")
        enter("Sunt de acord", into: AXID.Editor.templateReason, in: app)
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.templateReason) == "Sunt de acord" })

        // The document window takes the template's reason: its field stays empty with the template's value as hint.
        let reason = element(app, AXID.Inspector.reason)
        XCTAssertTrue(waitUntil { reason.placeholderValue == "Sunt de acord" },
                      "document reason hint is '\(reason.placeholderValue ?? "nil")'")
        XCTAssertEqual(reason.value as? String, "")
        let stamp = element(app, AXID.Doc.stamp)
        XCTAssertTrue(waitUntil { stamp.label.contains("Reason: Sunt de acord") }, "stamp is '\(stamp.label)'")

        // Another template can become the default from here.
        element(app, AXID.Editor.template(Self.ruTemplate)).click()
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.templateName) == "Подписано ЭП (ru)" })
        XCTAssertEqual(value(app, AXID.Editor.templateReason), "")
        let makeDefault = element(app, AXID.Editor.templateMakeDefault)
        XCTAssertTrue(makeDefault.isEnabled)
        makeDefault.click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.template(Self.ruTemplate)).label.contains("по умолч.") },
                      "the default mark did not move")
        XCTAssertFalse(element(app, AXID.Editor.template(0)).label.contains("по умолч."))
    }

    // MARK: Text that is not a value

    /// A field left with text that is not a value shows the value from before the typing — not the
    /// last half-typed one — and adds no undo step.
    func testInvalidTextRestoresTheValueBeforeTyping() {
        let app = openEditor()
        let index = select("{name}", in: app)
        enter("42", into: AXID.Editor.frameX, in: app)
        XCTAssertTrue(waitUntil { self.box(app, index, "x") == 84 }, "X 42 % gave x \(box(app, index, "x"))")
        let x = element(app, AXID.Editor.frameX)
        x.click()
        x.typeKey(.rightArrow, modifierFlags: .command)
        x.typeKey(.delete, modifierFlags: [])   // "4": 4 % previewed
        x.typeKey(.delete, modifierFlags: [])   // empty: not a value
        element(app, AXID.Editor.frameY).click()   // X loses focus
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.frameX) == "42" }, "X shows '\(value(app, AXID.Editor.frameX))'")
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(box(app, index, "x"), 84, "the half-typed X was kept")
        undo(app)
        XCTAssertTrue(waitUntil { self.box(app, index, "x") == 12 }, "one ⌘Z did not undo X 42 %: x \(box(app, index, "x"))")
        XCTAssertFalse(editMenuItem(app, "undo:").isEnabled, "the cleared field left an undo step")
        app.typeKey(.escape, modifierFlags: [])
    }

    // MARK: Edits are reported only after typing

    /// A focused field that the person has not edited since the last change leaves an undo alone when it loses focus.
    func testFocusedFieldKeepsAnUndo() {
        let app = openEditor()
        let width = element(app, AXID.Editor.canvasWidth)
        let redoButton = element(app, AXID.Editor.redo)
        enter("150", into: AXID.Editor.canvasWidth, in: app)
        XCTAssertTrue(waitUntil { (width.value as? String) == "150" })
        width.click()   // focused, nothing typed
        element(app, AXID.Editor.undo).click()
        XCTAssertTrue(waitUntil { (width.value as? String) == "200" }, "↶ left the width at \(width.value ?? "")")
        let index = select("{name}", in: app)   // the width field loses focus
        XCTAssertEqual(width.value as? String, "200", "the field put its old text back")
        XCTAssertTrue(redoButton.isEnabled, "↷ is inactive: the undone step was overwritten")

        // The same for an inspector field.
        enter("10", into: AXID.Editor.frameX, in: app)
        XCTAssertTrue(waitUntil { self.box(app, index, "x") == 20 })
        element(app, AXID.Editor.frameX).click()
        element(app, AXID.Editor.undo).click()
        XCTAssertTrue(waitUntil { self.box(app, index, "x") == 12 }, "↶ left x at \(box(app, index, "x"))")
        XCTAssertTrue(waitUntil { self.value(app, AXID.Editor.frameX) == "6" }, "X shows '\(value(app, AXID.Editor.frameX))'")
        clickCentre(of: element(app, AXID.Editor.element(index)))   // X loses focus
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.element(index)).isSelected })
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(box(app, index, "x"), 12, "the X field put its old value back")
        XCTAssertEqual(value(app, AXID.Editor.frameX), "6")
        XCTAssertTrue(redoButton.isEnabled, "↷ is inactive: the undone step was overwritten")
    }
}
