import XCTest

/// The template editor next to a document window: each window keeps its own undo steps, an edit reaches the open
/// document at once, and the screenshot tour of the editor in ru, ro, en and ru dark. The tour's attachments are named
/// `editor-<language>-<NN>-<screen>` (`scripts/app.sh screens <xcresult> <dir>` exports them); its steps use
/// identifiers only, so one script serves all three languages. Card safety: SoftHSM only, nothing is signed.
@MainActor final class EditorTour: EIDSignUITestCase {
    /// «Подписано ЭП (ru)»: frame, «Подписано электронной подписью», «{name}», «Дата: {date} {time}»; 200 × 70 pt.
    private static let ruTemplate = 2
    /// «Semnat electronic (ro)»: frame, «Semnat electronic de», «{name}», «Data: {date} {time}».
    private static let roTemplate = 1
    private static let documentTitle = "contract.pdf"
    private static let editorTitle = "Шаблоны штампа"

    // MARK: Undo, live updates

    func testEditorUndoIsIsolated() {
        let app = openDocumentAndEditor(template: Self.ruTemplate)
        let stampBefore = stampText(app)

        // A move in the editor…
        let index = canvasIndex(of: "{name}", in: app)
        let item = element(app, AXID.Editor.element(index))
        let elementBefore = item.value as? String ?? ""
        drag(centre(of: item), by: CGVector(dx: 40, dy: 0))
        XCTAssertTrue(waitUntil { (item.value as? String ?? "") != elementBefore }, "the drag did not move «{name}»")
        let elementMoved = item.value as? String ?? ""

        // …is not undone from the document window: it has nothing of its own to undo.
        bringToFront(app, Self.documentTitle)
        let documentUndo = editMenuItem(app, "undo:")
        XCTAssertFalse(documentUndo.isEnabled, "«Правка → \(documentUndo.title)» is active in the document window")
        if documentUndo.isEnabled { documentUndo.click() } else { app.typeKey(.escape, modifierFlags: []) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(stampText(app), stampBefore, "the document's stamp moved")
        XCTAssertEqual(item.value as? String, elementMoved, "the editor's move was undone from the document window")

        // A stamp move in the document window…
        dragStamp(app, by: CGVector(dx: -150, dy: 0))
        XCTAssertTrue(waitUntil { self.stampText(app) != stampBefore }, "the drag did not move the stamp")
        let stampMoved = stampText(app)

        // …is not undone from the editor: Undo there takes back the editor's own move.
        bringToFront(app, Self.editorTitle)
        let editorUndo = editMenuItem(app, "undo:")
        XCTAssertTrue(editorUndo.isEnabled, "«Правка → Отменить» is inactive in the editor")
        editorUndo.click()
        XCTAssertTrue(waitUntil { (item.value as? String ?? "") == elementBefore },
                      "after Undo in the editor «{name}» is '\(item.value ?? "")', was '\(elementBefore)'")
        XCTAssertEqual(stampText(app), stampMoved, "Undo in the editor moved the document's stamp")

        // The document window still undoes its own move.
        bringToFront(app, Self.documentTitle)
        let stampUndo = editMenuItem(app, "undo:")
        XCTAssertTrue(stampUndo.isEnabled, "«Правка → Отменить» is inactive after the stamp move")
        stampUndo.click()
        XCTAssertTrue(waitUntil { self.stampText(app) == stampBefore }, "the stamp is '\(stampText(app))' after Undo")
        XCTAssertEqual(item.value as? String, elementBefore, "Undo in the document window changed the editor")
    }

    /// Closing the editor with «Готово» clears its undo steps: they belonged to that session of the window.
    func testClosingEditorClearsItsUndo() {
        let app = openDocumentAndEditor(template: Self.ruTemplate)
        let index = canvasIndex(of: "{name}", in: app)
        let item = element(app, AXID.Editor.element(index))
        let before = item.value as? String ?? ""
        drag(centre(of: item), by: CGVector(dx: 40, dy: 0))
        XCTAssertTrue(waitUntil { (item.value as? String ?? "") != before }, "the drag did not move «{name}»")
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.undo).isEnabled }, "↶ is inactive after a move")

        element(app, AXID.Editor.done).click()
        XCTAssertTrue(waitUntil { !app.windows[AXID.Editor.window].exists }, "«Готово» did not close the editor")
        openEditorFromMenu(app)
        XCTAssertFalse(element(app, AXID.Editor.undo).isEnabled, "↶ is active in the reopened editor")
        XCTAssertFalse(element(app, AXID.Editor.redo).isEnabled, "↷ is active in the reopened editor")
        XCTAssertFalse(editMenuItem(app, "undo:").isEnabled, "«Правка → Отменить» is active in the reopened editor")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// The same for the window's close button: the steps go with the window.
    func testClosingEditorWindowClearsItsUndo() {
        let app = openDocumentAndEditor(template: Self.ruTemplate)
        let index = canvasIndex(of: "{name}", in: app)
        let item = element(app, AXID.Editor.element(index))
        let before = item.value as? String ?? ""
        drag(centre(of: item), by: CGVector(dx: 40, dy: 0))
        XCTAssertTrue(waitUntil { (item.value as? String ?? "") != before }, "the drag did not move «{name}»")
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.undo).isEnabled }, "↶ is inactive after a move")

        editorWindow(app).buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(waitUntil { !self.editorWindow(app).exists }, "the close button did not close the editor")
        openEditorFromMenu(app)
        XCTAssertFalse(element(app, AXID.Editor.undo).isEnabled, "↶ is active in the reopened editor")
        XCTAssertFalse(element(app, AXID.Editor.redo).isEnabled, "↷ is active in the reopened editor")
        XCTAssertFalse(editMenuItem(app, "undo:").isEnabled, "«Правка → Отменить» is active in the reopened editor")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// Final review T3: after the close button and reopening, Edit → Undo with typing pending still saves the typing
    /// first and undoes only it (R11): the reopened window's undo bridge answers, not one left from the closed window.
    func testUndoWithTypingAfterReopening() {
        let app = openDocumentAndEditor(template: Self.ruTemplate)
        editorWindow(app).buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(waitUntil { !self.editorWindow(app).exists }, "the close button did not close the editor")
        openEditorFromMenu(app, template: Self.ruTemplate)

        let index = canvasIndex(of: "{name}", in: app)
        let item = element(app, AXID.Editor.element(index))
        let before = item.value as? String ?? ""
        drag(centre(of: item), by: CGVector(dx: 40, dy: 0))
        XCTAssertTrue(waitUntil { (item.value as? String ?? "") != before }, "the drag did not move «{name}»")
        let moved = item.value as? String ?? ""
        let x = element(app, AXID.Editor.frameX)
        XCTAssertTrue(x.waitForExistence(timeout: 5), "no X field")
        x.click()
        x.typeKey(.rightArrow, modifierFlags: .command)
        x.typeKey(.leftArrow, modifierFlags: [.command, .shift])
        x.typeText("40")   // previewed, not ended
        XCTAssertTrue(waitUntil { (item.value as? String ?? "") != moved }, "the typing did not move «{name}»")

        editMenuItem(app, "undo:").click()
        XCTAssertTrue(waitUntil { (item.value as? String ?? "") == moved },
                      "Undo with typing pending left «{name}» at '\(item.value ?? "")', the move left it at '\(moved)'")
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.redo).isEnabled }, "↷ is inactive: the typing was not a step")
    }

    func testLiveUpdateInDocument() {
        let app = launch(open: document("multipage", as: "contract"))
        waitForDocument(app)
        let thumbnail = element(app, AXID.Inspector.template(Self.roTemplate))
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), "no «Semnat electronic (ro)» in the gallery")
        thumbnail.click()
        let stamp = element(app, AXID.Doc.stamp)
        XCTAssertTrue(waitUntil { stamp.label.contains("Semnat electronic de") }, "stamp is '\(stamp.label)'")

        openEditorFromMenu(app, template: Self.roTemplate)
        let index = canvasIndex(of: "Semnat electronic de", in: app)
        let item = element(app, AXID.Editor.element(index))
        centre(of: item).click()
        XCTAssertTrue(waitUntil { item.isSelected }, "«Semnat electronic de» is not selected")
        let text = element(app, AXID.Editor.text)
        XCTAssertTrue(text.waitForExistence(timeout: 5), "no text view")
        text.click()
        text.typeKey(.downArrow, modifierFlags: .command)
        text.typeKey(.upArrow, modifierFlags: [.command, .shift])
        text.typeText("Semnat de")
        // A click on the canvas ends the edit.
        centre(of: item).click()
        XCTAssertTrue(waitUntil { item.label == "Semnat de" }, "the canvas shows '\(item.label)'")

        XCTAssertTrue(waitUntil { stamp.label.contains("Semnat de") && !stamp.label.contains("Semnat electronic de") },
                      "the document's stamp is '\(stamp.label)'")
    }

    // MARK: Tour

    func testTour_ru() { tour(language: "ru", prefix: "ru", template: 2, dark: false) }
    func testTour_ro() { tour(language: "ro", prefix: "ro", template: 1, dark: false) }
    func testTour_en() { tour(language: "en", prefix: "en", template: 3, dark: false) }
    func testTour_ruDark() { tour(language: "ru", prefix: "ruDark", template: 2, dark: true) }

    /// `template`: the default template in the tour's language (frame, heading, «{name}», the date line).
    private func tour(language: String, prefix: String, template: Int, dark: Bool) {
        func shot(_ window: XCUIElement, _ number: String, _ screen: String) {
            // Let the last animation and the card poll settle before the capture.
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.name = "editor-\(prefix)-\(number)-\(screen)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let contract = document("multipage", as: "contract")

        // 08 first: a library with a file that can't be read.
        seedTemplates()
        XCTAssertNoThrow(try writeTemplateFolder(Data("{".utf8)))
        var app = launch(open: contract, language: language, reset: false, dark: dark)
        openEditorFromInspector(app)
        let skipped = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.skipped."))
        XCTAssertTrue(waitUntil { skipped.count == 1 }, "\(skipped.count) skipped rows")
        shot(editorWindow(app), "08", "skipped-warning")
        app.terminate()

        app = launch(open: contract, language: language, dark: dark,
                     importFile: testImage(name: "signature"))
        openEditorFromInspector(app)
        let editor = editorWindow(app)
        XCTAssertTrue(waitUntil(timeout: 15) { self.element(app, AXID.Editor.canvas).label.contains(Self.softHSMSigner) },
                      "the canvas does not show the card's signer")
        shot(editor, "01", "editor-default")

        // 02 the heading of the template in the tour's language.
        selectTemplate(app, template)
        selectLayer(app, 2)
        XCTAssertTrue(element(app, AXID.Editor.text).waitForExistence(timeout: 5), "no text inspector")
        shot(editor, "02", "text-selected")

        // 03 an image from a file.
        let count = layerCount(app)
        element(app, AXID.Editor.addImage).click()
        let fromFile = app.menuItems[AXID.Editor.addImageFile].firstMatch
        XCTAssertTrue(fromFile.waitForExistence(timeout: 5), "no «From File…» item")
        fromFile.click()
        XCTAssertTrue(waitUntil { self.layerCount(app) == count + 1 }, "«From File…» added nothing")
        XCTAssertTrue(element(app, AXID.Editor.imageMode).waitForExistence(timeout: 5), "no image inspector")
        shot(editor, "03", "image")

        // 04 the frame (the bottom layer).
        selectLayer(app, count)
        XCTAssertTrue(element(app, AXID.Editor.strokeWidth).waitForExistence(timeout: 5), "no shape inspector")
        shot(editor, "04", "shape")

        // 05 a new QR code.
        element(app, AXID.Editor.addQR).click()
        XCTAssertTrue(waitUntil { self.layerCount(app) == count + 2 }, "«+ QR» added nothing")
        XCTAssertTrue(element(app, AXID.Editor.qrText).waitForExistence(timeout: 5), "no QR inspector")
        shot(editor, "05", "qr")

        // 06 nothing selected: the template's own properties.
        let canvas = element(app, AXID.Editor.canvas)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: -12)).click()
        XCTAssertTrue(element(app, AXID.Editor.templateName).waitForExistence(timeout: 5), "no template properties")
        shot(editor, "06", "template-props")

        // 07 a canvas too narrow for its elements.
        let width = element(app, AXID.Editor.canvasWidth)
        width.doubleClick()
        width.typeText("100\n")
        let overflowing = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value ENDSWITH %@", "editor.element.", "; overflow"))
        XCTAssertTrue(waitUntil { overflowing.count > 0 }, "nothing overflows at 100 pt")
        shot(editor, "07", "overflow")

        // 09 MoldSign's block of lines: line spacing and kerning.
        selectTemplate(app, 0)
        selectLayer(app, 2)
        XCTAssertTrue(element(app, AXID.Editor.lineSpacing).waitForExistence(timeout: 5), "no line spacing field")
        XCTAssertEqual(element(app, AXID.Editor.lineSpacing).value as? String, "9.5")
        XCTAssertTrue(element(app, AXID.Editor.kerning).exists, "no kerning toggle")
        shot(editor, "09", "moldsign-block")

        // 10 the document window with the reason left out.
        element(app, AXID.Editor.done).click()
        XCTAssertTrue(waitUntil { !editor.exists }, "«Done» did not close the editor")
        let stamp = element(app, AXID.Doc.stamp)
        XCTAssertTrue(waitUntil { stamp.label.contains("Reason:") }, "stamp is '\(stamp.label)'")
        element(app, AXID.Inspector.reasonOmit).click()
        XCTAssertTrue(waitUntil { !stamp.label.contains("Reason:") }, "the stamp kept its reason line: '\(stamp.label)'")
        shot(app.windows[Self.documentTitle], "10", "reason-omitted")
    }

    // MARK: Helpers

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

    private func editorWindow(_ app: XCUIApplication) -> XCUIElement { app.windows[AXID.Editor.window] }

    /// The document window is open with its stamp.
    private func waitForDocument(_ app: XCUIApplication, line: UInt = #line) {
        XCTAssertTrue(app.windows[Self.documentTitle].waitForExistence(timeout: 15), "no document window", line: line)
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 15), "no stamp", line: line)
    }

    /// «Изменить шаблон…» in the document's inspector (the same in every language).
    private func openEditorFromInspector(_ app: XCUIApplication, line: UInt = #line) {
        waitForDocument(app, line: line)
        let button = element(app, AXID.Inspector.editTemplate)
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no «Edit Template…»", line: line)
        button.click()
        XCTAssertTrue(editorWindow(app).waitForExistence(timeout: 10), "the editor did not open", line: line)
        XCTAssertTrue(waitUntil { self.layerCount(app) > 0 }, "no layers", line: line)
    }

    /// «Подпись → Редактор шаблонов…» (ru); `template`: the row to select.
    private func openEditorFromMenu(_ app: XCUIApplication, template: Int? = nil, line: UInt = #line) {
        app.menuBars.menuBarItems["Подпись"].click()
        app.menuBars.menuItems["Редактор шаблонов…"].click()
        XCTAssertTrue(editorWindow(app).waitForExistence(timeout: 10), "the editor did not open", line: line)
        if let template { selectTemplate(app, template, line: line) }
        XCTAssertTrue(waitUntil { self.layerCount(app) > 0 }, "no layers", line: line)
    }

    /// A document window and the editor on top of it (ru), the template row `template` selected.
    private func openDocumentAndEditor(template: Int, line: UInt = #line) -> XCUIApplication {
        let app = launch(open: document("multipage", as: "contract"))
        waitForDocument(app, line: line)
        openEditorFromMenu(app, template: template, line: line)
        return app
    }

    private func selectTemplate(_ app: XCUIApplication, _ index: Int, line: UInt = #line) {
        let row = element(app, AXID.Editor.template(index))
        XCTAssertTrue(row.waitForExistence(timeout: 10), line: line)
        row.click()
        XCTAssertTrue(waitUntil { row.isSelected }, "template \(index) is not selected", line: line)
    }

    private func selectLayer(_ app: XCUIApplication, _ index: Int, line: UInt = #line) {
        let row = element(app, AXID.Editor.layer(index))
        XCTAssertTrue(row.waitForExistence(timeout: 10), line: line)
        row.click()
        XCTAssertTrue(waitUntil { row.isSelected }, "layer \(index) is not selected", line: line)
    }

    private func layerCount(_ app: XCUIApplication) -> Int {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.layer.")).count
    }

    /// The index of the topmost canvas element labelled `label`.
    private func canvasIndex(of label: String, in app: XCUIApplication, line: UInt = #line) -> Int {
        let match = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@", "editor.element.", label)).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 10), "no «\(label)» on the canvas", line: line)
        return Int(match.identifier.dropFirst("editor.element.".count)) ?? 0
    }

    private func centre(of item: XCUIElement) -> XCUICoordinate {
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    private func drag(_ start: XCUICoordinate, by offset: CGVector) {
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(offset))
    }

    private func dragStamp(_ app: XCUIApplication, by offset: CGVector) {
        drag(centre(of: element(app, AXID.Doc.stamp)), by: offset)
    }

    /// The stamp's place: "page=<n> x=<n> y=<n> w=<n> h=<n>".
    private func stampText(_ app: XCUIApplication) -> String {
        element(app, AXID.Doc.stamp).value as? String ?? ""
    }

    /// Makes the window titled `title` the key window through «Окно» (a click could land on the other window).
    private func bringToFront(_ app: XCUIApplication, _ title: String, line: UInt = #line) {
        let windowMenu = app.menuBars.menuBarItems["Окно"]
        windowMenu.click()
        let item = windowMenu.menus.firstMatch.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no «\(title)» in «Окно»", line: line)
        item.click()
        XCTAssertTrue(waitUntil { app.windows.firstMatch.title == title },
                      "the front window is «\(app.windows.firstMatch.title)», not «\(title)»", line: line)
    }
}
