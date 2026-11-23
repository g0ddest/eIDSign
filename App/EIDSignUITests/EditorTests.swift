import XCTest

/// The template editor window: how it opens, the template list, the preview data, undo and redo, save errors and
/// «Готово». Texts are the Russian ones (the tests launch in ru).
@MainActor final class EditorTests: EIDSignUITestCase {
    private static let defaultNames = ["MoldSign", "Semnat electronic (ro)", "Подписано ЭП (ru)", "Digitally signed (en)"]

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Polls `condition` until it holds or `timeout` passes.
    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    private func editorWindow(_ app: XCUIApplication) -> XCUIElement {
        app.windows[AXID.Editor.window]
    }

    /// Launches with the start window and opens the editor through «Подпись → Редактор шаблонов…».
    private func openFromMenu(softHSMConf: URL? = nil, line: UInt = #line) -> XCUIApplication {
        let app = launch(softHSMConf: softHSMConf)
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10), "no start window", line: line)
        app.menuBars.menuBarItems["Подпись"].click()
        app.menuBars.menuItems["Редактор шаблонов…"].click()
        XCTAssertTrue(editorWindow(app).waitForExistence(timeout: 10), "the editor did not open", line: line)
        return app
    }

    private func templateRows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.template."))
    }

    private func canvasLabel(_ app: XCUIApplication) -> String {
        let canvas = element(app, AXID.Editor.canvas)
        return canvas.exists ? canvas.label : ""
    }

    /// The canvas label without the times: MoldSign shows seconds, so every redraw changes them.
    private func canvasText(_ app: XCUIApplication) -> String {
        canvasLabel(app).replacingOccurrences(of: "[0-9]{2}:[0-9]{2}(:[0-9]{2})?", with: "", options: .regularExpression)
    }

    /// The SoftHSM card has been read and the canvas follows it (R13): its signer is on the stamp.
    private func waitForCardOnCanvas(_ app: XCUIApplication, line: UInt = #line) {
        XCTAssertTrue(waitUntil(timeout: 15) { self.canvasLabel(app).contains(Self.softHSMSigner) },
                      "canvas is '\(canvasLabel(app))'", line: line)
    }

    /// A segment of a segmented picker is chosen (its value is 1).
    private func isOn(_ segment: XCUIElement) -> Bool {
        if let number = segment.value as? NSNumber { return number.intValue == 1 }
        return (segment.value as? String) == "1"
    }

    private func occurrences(of text: String, in label: String) -> Int {
        label.components(separatedBy: text).count - 1
    }

    private func sourceButton(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        element(app, AXID.Editor.previewSource).radioButtons[title]
    }

    /// Template folders that can't be written: the next save fails. Put back when the test ends.
    private func makeTemplateFoldersReadOnly() throws {
        let templates = runDir.appendingPathComponent("AppSupport/templates")
        let folders = try FileManager.default.contentsOfDirectory(at: templates, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        XCTAssertFalse(folders.isEmpty, "no template folders in \(templates.path)")
        addTeardownBlock {
            for folder in folders { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        }
        for folder in folders { try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path) }
    }

    func testOpensFromMenuWithDefaultSelected() {
        let app = openFromMenu()
        XCTAssertEqual(editorWindow(app).title, "Шаблоны штампа")
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 4 }, "\(templateRows(app).count) templates listed")
        let first = element(app, AXID.Editor.template(0))
        XCTAssertTrue(first.label.hasPrefix("MoldSign"), "first row is '\(first.label)'")
        XCTAssertTrue(first.label.contains("по умолч."), "first row is '\(first.label)'")
        XCTAssertTrue(first.isSelected, "MoldSign is not selected")
        for index in 1..<4 {
            let row = element(app, AXID.Editor.template(index))
            XCTAssertFalse(row.isSelected, "row \(index) is selected")
            XCTAssertFalse(row.label.contains("по умолч."), "row \(index) is '\(row.label)'")
        }
        // The shell: toolbar, preview data, canvas, footer.
        for id in [AXID.Editor.addText, AXID.Editor.addImage, AXID.Editor.addShape, AXID.Editor.addQR, AXID.Editor.undo,
                   AXID.Editor.redo, AXID.Editor.previewSource, AXID.Editor.canvas, AXID.Editor.done] {
            XCTAssertTrue(element(app, id).exists, "\(id) is missing")
        }
        for (id, title) in [(AXID.Editor.addText, "Текст"), (AXID.Editor.addImage, "Картинка"), (AXID.Editor.addShape, "Фигура"),
                            (AXID.Editor.addQR, "QR"), (AXID.Editor.undo, "Отменить"), (AXID.Editor.redo, "Повторить")] {
            let item = element(app, id)
            XCTAssertTrue(item.label == title || item.title == title, "\(id) is '\(item.label)' / '\(item.title)'")
        }
        XCTAssertFalse(element(app, AXID.Editor.undo).isEnabled, "↶ is active with nothing to undo")
        XCTAssertFalse(element(app, AXID.Editor.redo).isEnabled, "↷ is active with nothing to redo")
        XCTAssertTrue(editorWindow(app).staticTexts["Размер штампа по умолчанию:"].exists, "no default size label")
        XCTAssertEqual(element(app, AXID.Editor.canvasWidth).value as? String, "196", "MoldSign is 196 × 56 pt")
        XCTAssertEqual(element(app, AXID.Editor.canvasHeight).value as? String, "56", "MoldSign is 196 × 56 pt")
        // 1100 × 640 by default; a frame saved by an earlier run wins, but never below the minimum content size.
        let frame = editorWindow(app).frame
        XCTAssertTrue(frame.width >= 900 && frame.height >= 520, "window \(frame)")
        attachScreenshot(app, "editor-shell")
    }

    func testOpensFromInspectorWithTemplateSelected() {
        let app = launch(open: document("multipage", as: "multi"))
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open")
        let english = element(app, AXID.Inspector.template(3))
        XCTAssertTrue(english.waitForExistence(timeout: 10))
        english.click()
        XCTAssertTrue(waitUntil { english.isSelected }, "«Digitally signed (en)» is not selected in the gallery")
        element(app, AXID.Inspector.editTemplate).click()
        XCTAssertTrue(editorWindow(app).waitForExistence(timeout: 10), "the editor did not open")
        let row = element(app, AXID.Editor.template(3))
        XCTAssertTrue(waitUntil { row.exists && row.isSelected }, "«Digitally signed (en)» is not selected in the editor")
        XCTAssertTrue(row.label.hasPrefix("Digitally signed (en)"), "row 3 is '\(row.label)'")
        XCTAssertFalse(element(app, AXID.Editor.template(0)).isSelected)
        XCTAssertTrue(canvasLabel(app).hasPrefix("Digitally signed by"), "canvas is '\(canvasLabel(app))'")

        // «Изменить шаблон…» again while the editor is open selects the document's new choice.
        let document = app.windows.matching(NSPredicate(format: "identifier != %@", AXID.Editor.window))
            .containing(.any, identifier: AXID.Doc.stage).firstMatch
        document.click()
        element(app, AXID.Inspector.template(1)).click()
        element(app, AXID.Inspector.editTemplate).click()
        let ro = element(app, AXID.Editor.template(1))
        XCTAssertTrue(waitUntil { ro.isSelected }, "«Semnat electronic (ro)» is not selected after the second «Изменить шаблон…»")
        XCTAssertFalse(element(app, AXID.Editor.template(3)).isSelected)
        XCTAssertEqual(app.windows.matching(identifier: AXID.Editor.window).count, 1, "a second editor window opened")
    }

    func testFourDefaultTemplatesListed() {
        let app = openFromMenu()
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 4 }, "\(templateRows(app).count) templates listed")
        for (index, name) in Self.defaultNames.enumerated() {
            let row = element(app, AXID.Editor.template(index))
            XCTAssertTrue(row.label.hasPrefix(name), "row \(index) is '\(row.label)', expected '\(name)'")
            XCTAssertTrue(row.isHittable, "row \(index) is not hittable")
        }
        // Choosing a row selects it and shows it on the canvas.
        element(app, AXID.Editor.template(2)).click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.template(2)).isSelected })
        XCTAssertTrue(waitUntil { self.canvasLabel(app).hasPrefix("Подписано электронной подписью") },
                      "canvas is '\(canvasLabel(app))'")
        XCTAssertTrue(waitUntil { (self.element(app, AXID.Editor.canvasWidth).value as? String) == "200" },
                      "the footer does not show the ru template's width")
        XCTAssertEqual(element(app, AXID.Editor.canvasHeight).value as? String, "70", "the footer does not show the ru template's height")
    }

    func testPreviewSource() {
        let app = openFromMenu()
        let card = sourceButton(app, "С карты"), sample = sourceButton(app, "Пример")
        XCTAssertTrue(card.waitForExistence(timeout: 10) && sample.exists, "no «С карты» / «Пример»")
        // The SoftHSM token is read within a few seconds; until then «С карты» is inactive.
        XCTAssertTrue(waitUntil(timeout: 15) { card.isEnabled }, "«С карты» stayed inactive with the SoftHSM card")
        card.click()
        XCTAssertTrue(waitUntil { self.canvasLabel(app).contains(Self.softHSMSigner) }, "canvas is '\(canvasLabel(app))'")
        sample.click()
        XCTAssertTrue(waitUntil { !self.canvasLabel(app).contains("Ș") }, "canvas is '\(canvasLabel(app))'")
        XCTAssertTrue(canvasLabel(app).contains("Ion Popescu"), "canvas is '\(canvasLabel(app))'")
        XCTAssertTrue(isOn(sample) && !isOn(card), "«Пример» is not the chosen segment")
        app.terminate()

        let noCard = openFromMenu(softHSMConf: emptySoftHSMConf())
        let noCardButton = sourceButton(noCard, "С карты"), noCardSample = sourceButton(noCard, "Пример")
        XCTAssertTrue(noCardButton.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(3))   // the first card check is over
        XCTAssertFalse(noCardButton.isEnabled, "«С карты» is active without a card")
        XCTAssertTrue(isOn(noCardSample) && !isOn(noCardButton), "«Пример» is not chosen without a card")
        XCTAssertTrue(canvasLabel(noCard).contains("Ion Popescu") && !canvasLabel(noCard).contains("Ș"),
                      "canvas is '\(canvasLabel(noCard))'")
    }

    func testUndoRedoButtons() {
        let app = openFromMenu()
        waitForCardOnCanvas(app)
        let before = canvasText(app)
        let names = occurrences(of: "Ion Popescu", in: before)
        element(app, AXID.Editor.addText).click()   // a new «{name}» text on top
        XCTAssertTrue(waitUntil { self.occurrences(of: "Ion Popescu", in: self.canvasLabel(app)) == names + 1 },
                      "canvas is '\(canvasLabel(app))' after «+ Текст»")
        let undo = element(app, AXID.Editor.undo), redo = element(app, AXID.Editor.redo)
        XCTAssertTrue(waitUntil { undo.isEnabled }, "↶ is inactive after an edit")
        undo.click()
        XCTAssertTrue(waitUntil { self.canvasText(app) == before }, "canvas is '\(canvasLabel(app))' after ↶")
        XCTAssertTrue(waitUntil { redo.isEnabled }, "↷ is inactive after ↶")
        redo.click()
        XCTAssertTrue(waitUntil { self.occurrences(of: "Ion Popescu", in: self.canvasLabel(app)) == names + 1 },
                      "canvas is '\(canvasLabel(app))' after ↷")
        // Edit → Undo / Redo go to the same steps (the menu items, not ⌘Z: typeKey does not match key equivalents on
        // a non-Latin input source).
        editMenuItem(app, "undo:").click()
        XCTAssertTrue(waitUntil { self.canvasText(app) == before }, "canvas is '\(canvasLabel(app))' after «Правка → Отменить»")
        let redoItem = editMenuItem(app, "redo:")
        XCTAssertTrue(redoItem.isEnabled, "«Правка → Повторить» is inactive after an undo")
        redoItem.click()
        XCTAssertTrue(waitUntil { self.occurrences(of: "Ion Popescu", in: self.canvasLabel(app)) == names + 1 },
                      "canvas is '\(canvasLabel(app))' after «Правка → Повторить»")
        XCTAssertFalse(editMenuItem(app, "redo:").isEnabled, "«Правка → Повторить» is active with nothing to redo")
        app.typeKey(.escape, modifierFlags: [])
    }

    func testSaveErrorIsShown() throws {
        let app = openFromMenu()
        waitForCardOnCanvas(app)
        let before = canvasText(app)
        try makeTemplateFoldersReadOnly()

        element(app, AXID.Editor.addText).click()
        let title = app.staticTexts["Не удалось сохранить шаблон."]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "no save error alert")
        attachScreenshot(app, "editor-save-error")
        app.buttons["ОК"].firstMatch.click()
        XCTAssertTrue(waitUntil { !title.exists }, "the alert stayed")
        XCTAssertEqual(canvasText(app), before, "the failed edit is shown")
        XCTAssertFalse(element(app, AXID.Editor.undo).isEnabled, "a failed edit can be undone")
    }

    /// Final review Important #1: «Готово» with typing that can't be saved keeps the window open and shows why (R12);
    /// after the alert «Готово» closes it.
    func testDoneWithUnsavedTypingKeepsWindowAndShowsError() throws {
        let app = openFromMenu()
        let reason = element(app, AXID.Editor.templateReason)
        XCTAssertTrue(reason.waitForExistence(timeout: 10), "no reason field")
        try makeTemplateFoldersReadOnly()
        reason.click()
        reason.typeText("Typed")   // previewed, not saved yet

        element(app, AXID.Editor.done).click()
        let title = app.staticTexts["Не удалось сохранить шаблон."]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "no save error alert")
        XCTAssertTrue(editorWindow(app).exists, "the editor closed with its typing unsaved")
        app.buttons["ОК"].firstMatch.click()
        XCTAssertTrue(waitUntil { !title.exists }, "the alert stayed")
        element(app, AXID.Editor.done).click()
        XCTAssertTrue(waitUntil { !self.editorWindow(app).exists }, "«Готово» did not close the editor after the alert")
    }

    /// The same with the close button. The field ends its typing as the window closes; whether the window then stays
    /// with the alert or closes and the alert comes after it, the save error is shown once, never dropped.
    func testCloseButtonWithUnsavedTypingShowsError() throws {
        let app = openFromMenu()
        let reason = element(app, AXID.Editor.templateReason)
        XCTAssertTrue(reason.waitForExistence(timeout: 10), "no reason field")
        try makeTemplateFoldersReadOnly()
        reason.click()
        reason.typeText("Typed")

        editorWindow(app).buttons[XCUIIdentifierCloseWindow].click()
        let title = app.staticTexts["Не удалось сохранить шаблон."]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "no save error alert after the close button")
        app.buttons["ОК"].firstMatch.click()
        XCTAssertTrue(waitUntil { !title.exists }, "the alert stayed")
        if editorWindow(app).exists { editorWindow(app).buttons[XCUIIdentifierCloseWindow].click() }
        XCTAssertTrue(waitUntil { !self.editorWindow(app).exists }, "the close button did not close the editor")
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(title.exists, "a second alert for the same failure")
    }

    /// Final review Important #1: typing that can't be saved when another template is clicked is reported (R12), not
    /// cleared by the switch.
    func testSwitchingTemplateWithUnsavedTypingShowsError() throws {
        let app = openFromMenu()
        let reason = element(app, AXID.Editor.templateReason)
        XCTAssertTrue(reason.waitForExistence(timeout: 10), "no reason field")
        try makeTemplateFoldersReadOnly()
        reason.click()
        reason.typeText("Typed")

        let row = element(app, AXID.Editor.template(2))
        row.click()
        let title = app.staticTexts["Не удалось сохранить шаблон."]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "no save error alert after switching template")
        app.buttons["ОК"].firstMatch.click()
        XCTAssertTrue(waitUntil { !title.exists }, "the alert stayed")
    }

    func testDoneClosesWindow() {
        let app = openFromMenu()
        element(app, AXID.Editor.done).click()
        XCTAssertTrue(waitUntil { !self.editorWindow(app).exists }, "the editor window stayed")
        XCTAssertTrue(app.windows[AXID.Start.window].exists, "the start window went away too")
    }
}
