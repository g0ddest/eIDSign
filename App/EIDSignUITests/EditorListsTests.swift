import XCTest

/// The editor's sidebar: the template list with its tools (new, delete, duplicate, default, restore) and the files it
/// could not load, and the selected template's layers (order, front and back, warnings). Texts are the Russian ones
/// (the tests launch in ru).
@MainActor final class EditorListsTests: EIDSignUITestCase {
    private static let defaultNames = ["MoldSign", "Semnat electronic (ro)", "Подписано ЭП (ru)", "Digitally signed (en)"]
    private static let defaultSuffix = ", по умолч."
    /// «Подписано ЭП (ru)»: four layers (dates, name, the heading, the frame).
    private static let ruTemplate = 2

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

    /// Launches (with `open` as a document window when given) and opens the editor through «Подпись → Редактор
    /// шаблонов…»; `template`: the row to select (nil: the default, MoldSign).
    private func openEditor(template: Int? = nil, open: URL? = nil, reset: Bool = true, rows: Int = 4,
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
        XCTAssertTrue(waitUntil { self.templateRows(app).count == rows }, "\(templateRows(app).count) templates listed",
                      line: line)
        if let template { selectTemplate(app, template, line: line) }
        return app
    }

    private func selectTemplate(_ app: XCUIApplication, _ index: Int, line: UInt = #line) {
        let row = element(app, AXID.Editor.template(index))
        XCTAssertTrue(row.waitForExistence(timeout: 10), line: line)
        row.click()
        XCTAssertTrue(waitUntil { row.isSelected }, "template \(index) is not selected", line: line)
    }

    private func templateRows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.template."))
    }

    private func skippedRows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.skipped."))
    }

    /// The labels of the template rows, top to bottom (the default's ends with «, по умолч.»).
    private func templateLabels(_ app: XCUIApplication) -> [String] {
        (0..<templateRows(app).count).map { element(app, AXID.Editor.template($0)).label }
    }

    private func templateNames(_ app: XCUIApplication) -> [String] {
        templateLabels(app).map { label in
            label.hasSuffix(Self.defaultSuffix) ? String(label.dropLast(Self.defaultSuffix.count)) : label
        }
    }

    /// The labels of the layer rows, top to bottom.
    private func layerLabels(_ app: XCUIApplication) -> [String] {
        let count = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.layer.")).count
        return (0..<count).map { element(app, AXID.Editor.layer($0)).label }
    }

    private func elements(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "editor.element."))
    }

    private func canvasLabel(_ app: XCUIApplication) -> String {
        let canvas = element(app, AXID.Editor.canvas)
        return canvas.exists ? canvas.label : ""
    }

    /// Opens the menu `menu` («…» under a list) and clicks its item `title`.
    private func menuItem(_ app: XCUIApplication, _ menu: String, _ title: String, line: UInt = #line) {
        element(app, menu).click()
        let item = app.menuItems[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no «\(title)» in \(menu)", line: line)
        item.click()
    }

    /// Edit → Undo (R14: the menu item, not ⌘Z).
    private func undo(_ app: XCUIApplication, line: UInt = #line) {
        let item = editMenuItem(app, "undo:")
        XCTAssertTrue(item.isEnabled, "«Правка → Отменить» is inactive", line: line)
        item.click()
    }

    /// Selects the layer row `index` and waits until it is selected.
    private func selectLayer(_ app: XCUIApplication, _ index: Int, line: UInt = #line) {
        let row = element(app, AXID.Editor.layer(index))
        XCTAssertTrue(row.waitForExistence(timeout: 10), line: line)
        row.click()
        XCTAssertTrue(waitUntil { row.isSelected }, "layer \(index) is not selected", line: line)
    }

    /// The delete confirmation's button `title` («Удалить» / «Отмена»).
    private func dialogButton(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.sheets.buttons[title].exists ? app.sheets.buttons[title] : app.dialogs.buttons[title].firstMatch
    }

    /// Lets the app seed the default templates, then quits it; the next launch must pass `reset: false`.
    private func seedTemplates() {
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10), "no start window")
        app.terminate()
    }

    private var templatesFolder: URL { runDir.appendingPathComponent("AppSupport/templates") }

    /// The template.json of a seeded template.
    private func seededTemplateFile() throws -> URL {
        try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: templatesFolder, includingPropertiesForKeys: nil)
            .map { $0.appendingPathComponent("template.json") }
            .first { FileManager.default.fileExists(atPath: $0.path) }, "no seeded template")
    }

    /// Writes templates/<new uuid>/template.json with `data`.
    private func writeTemplateFolder(_ data: Data) throws {
        let folder = templatesFolder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent("template.json"))
    }

    // MARK: Templates

    func testNewTemplate() {
        let app = openEditor()
        element(app, AXID.Editor.newTemplate).click()
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 5 }, "\(templateRows(app).count) templates listed")
        let row = element(app, AXID.Editor.template(4))
        XCTAssertEqual(row.label, "Новый шаблон")
        XCTAssertTrue(waitUntil { row.isSelected }, "the new template is not selected")
        XCTAssertFalse(element(app, AXID.Editor.template(0)).isSelected, "MoldSign stayed selected")
        XCTAssertTrue(waitUntil { self.elements(app).count == 1 }, "\(elements(app).count) elements on the canvas")
        XCTAssertEqual(element(app, AXID.Editor.element(0)).label, "{name}")
        XCTAssertTrue(canvasLabel(app).contains("Ion Popescu"), "canvas is '\(canvasLabel(app))'")
        XCTAssertEqual(layerLabels(app), ["{name}"])
        attachScreenshot(app, "editor-template-list")

        // A double click on the row renames it: one undo step.
        row.doubleClick()
        let field = element(app, AXID.Editor.templateRename)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no rename field after a double click")
        field.typeKey(.rightArrow, modifierFlags: .command)
        field.typeKey(.leftArrow, modifierFlags: [.command, .shift])
        field.typeText("Mihai\n")
        XCTAssertTrue(waitUntil { row.label == "Mihai" }, "row is '\(row.label)' after renaming")
        XCTAssertFalse(field.exists, "the rename field stayed")
        undo(app)
        XCTAssertTrue(waitUntil { row.label == "Новый шаблон" }, "row is '\(row.label)' after «Отменить»")
    }

    /// Opens the rename field of template row `index` with a double click and types `name` without Return.
    private func typeRename(_ app: XCUIApplication, row index: Int, _ name: String, line: UInt = #line) {
        element(app, AXID.Editor.template(index)).doubleClick()
        let field = element(app, AXID.Editor.templateRename)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "no rename field on row \(index)", line: line)
        field.typeKey(.rightArrow, modifierFlags: .command)
        field.typeKey(.leftArrow, modifierFlags: [.command, .shift])
        field.typeText(name)
    }

    func testRenameIsKeptWhenSelectionChanges() {
        let app = openEditor()
        // Another row chosen while the name is being typed: the name is taken first.
        typeRename(app, row: 1, "X")
        element(app, AXID.Editor.template(2)).click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.template(2)).isSelected }, "row 2 is not selected")
        XCTAssertTrue(waitUntil { self.templateNames(app)[1] == "X" }, "names are \(templateNames(app))")
        XCTAssertFalse(element(app, AXID.Editor.templateRename).exists, "the rename field stayed")

        // «⧉» while typing: the copy is named after the new name.
        typeRename(app, row: 2, "Z")
        element(app, AXID.Editor.duplicateTemplate).click()
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 5 }, "\(templateRows(app).count) templates listed")
        XCTAssertEqual(Array(templateNames(app)[2...3]), ["Z", "Z (копия)"])
        XCTAssertTrue(element(app, AXID.Editor.template(3)).isSelected, "the copy is not selected")

        // «+» while typing.
        typeRename(app, row: 0, "W")
        element(app, AXID.Editor.newTemplate).click()
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 6 }, "\(templateRows(app).count) templates listed")
        XCTAssertEqual(templateLabels(app)[0], "W" + Self.defaultSuffix)
        XCTAssertEqual(templateNames(app)[5], "Новый шаблон")
        XCTAssertTrue(element(app, AXID.Editor.template(5)).isSelected, "the new template is not selected")
    }

    func testDuplicateTemplateAppearsInDocument() {
        let app = openEditor(template: 1, open: document("multipage", as: "multi"))
        element(app, AXID.Editor.duplicateTemplate).click()
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 5 }, "\(templateRows(app).count) templates listed")
        XCTAssertEqual(templateNames(app), ["MoldSign", "Semnat electronic (ro)", "Semnat electronic (ro) (копия)",
                                            "Подписано ЭП (ru)", "Digitally signed (en)"])
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.template(2)).isSelected }, "the copy is not selected")
        XCTAssertTrue(canvasLabel(app).hasPrefix("Semnat electronic de"), "canvas is '\(canvasLabel(app))'")
        // The open document window's gallery shows it at once.
        let thumbnails = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "inspector.template."))
        XCTAssertTrue(waitUntil { thumbnails.count == 5 }, "the gallery has \(thumbnails.count) templates")
        XCTAssertEqual(element(app, AXID.Inspector.template(2)).label, "Semnat electronic (ro) (копия)")
    }

    func testDeleteTemplateAsksConfirmation() {
        let app = openEditor(template: 1)
        // An edit of another template: deleting clears the whole undo stack, this step too.
        element(app, AXID.Editor.addText).click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.undo).isEnabled }, "↶ is inactive after an edit")
        let roLayers = layerLabels(app)
        selectTemplate(app, 0)

        element(app, AXID.Editor.deleteTemplate).click()
        let question = app.staticTexts["Удалить шаблон «MoldSign»? Это действие нельзя отменить."]
        XCTAssertTrue(question.waitForExistence(timeout: 5), "no confirmation")
        attachScreenshot(app, "editor-delete-confirmation")
        dialogButton(app, "Отмена").click()
        XCTAssertTrue(waitUntil { !question.exists }, "the confirmation stayed")
        XCTAssertEqual(templateNames(app), Self.defaultNames, "«Отмена» deleted something")

        element(app, AXID.Editor.deleteTemplate).click()
        XCTAssertTrue(question.waitForExistence(timeout: 5), "no confirmation the second time")
        dialogButton(app, "Удалить").click()
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 3 }, "\(templateRows(app).count) templates listed")
        XCTAssertEqual(templateNames(app), Array(Self.defaultNames.dropFirst()))
        XCTAssertEqual(templateLabels(app).first, "Semnat electronic (ro)" + Self.defaultSuffix,
                       "the default mark is not on the first template left")
        XCTAssertTrue(waitUntil { self.element(app, AXID.Editor.template(0)).isSelected }, "the new default is not selected")
        XCTAssertFalse(templateLabels(app).dropFirst().contains { $0.hasSuffix(Self.defaultSuffix) })

        // ⌘Z brings back nothing: neither the template nor the edit before.
        XCTAssertFalse(element(app, AXID.Editor.undo).isEnabled, "↶ is active after deleting")
        XCTAssertFalse(editMenuItem(app, "undo:").isEnabled, "«Правка → Отменить» is active after deleting")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(templateRows(app).count, 3)
        XCTAssertEqual(layerLabels(app), roLayers, "the ro template lost its edit")
    }

    func testSetDefault() {
        let app = openEditor(template: 3)
        menuItem(app, AXID.Editor.templateMenu, "Сделать шаблоном по умолчанию")
        let english = element(app, AXID.Editor.template(3))
        XCTAssertTrue(waitUntil { english.label == "Digitally signed (en)" + Self.defaultSuffix },
                      "row 3 is '\(english.label)'")
        XCTAssertEqual(element(app, AXID.Editor.template(0)).label, "MoldSign", "MoldSign kept the default mark")
        app.terminate()

        // A new document window starts with it.
        let document = launch(open: document("multipage", as: "multi"), reset: false)
        XCTAssertTrue(element(document, AXID.Doc.stage).waitForExistence(timeout: 15), "no document window")
        let thumbnail = element(document, AXID.Inspector.template(3))
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10))
        XCTAssertTrue(waitUntil { thumbnail.isSelected }, "«Digitally signed (en)» is not chosen in a new document")
        XCTAssertFalse(element(document, AXID.Inspector.template(0)).isSelected)
    }

    func testRestoreDefaults() {
        let app = openEditor(template: Self.ruTemplate)
        element(app, AXID.Editor.deleteTemplate).click()
        let delete = dialogButton(app, "Удалить")
        XCTAssertTrue(delete.waitForExistence(timeout: 5), "no confirmation")
        delete.click()
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 3 }, "\(templateRows(app).count) templates listed")
        XCTAssertFalse(templateNames(app).contains("Подписано ЭП (ru)"))

        menuItem(app, AXID.Editor.templateMenu, "Восстановить стандартные шаблоны")
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 4 }, "\(templateRows(app).count) templates listed")
        XCTAssertEqual(Set(templateNames(app)), Set(Self.defaultNames))
        XCTAssertEqual(templateLabels(app).first, "MoldSign" + Self.defaultSuffix, "the default mark moved")
        XCTAssertEqual(templateLabels(app).filter { $0.hasSuffix(Self.defaultSuffix) }.count, 1)
    }

    func testSkippedTemplateShownWithWarning() throws {
        seedTemplates()
        // A seeded template's file in a folder named otherwise: its id is not the folder's name.
        let seeded = try Data(contentsOf: seededTemplateFile())
        try writeTemplateFolder(seeded)
        try writeTemplateFolder(Data("{".utf8))

        let app = openEditor(reset: false)
        XCTAssertTrue(waitUntil { self.skippedRows(app).count == 2 }, "\(skippedRows(app).count) skipped rows")
        let unreadable = skippedRows(app).matching(NSPredicate(format: "label BEGINSWITH %@", "Файл шаблона не читается"))
            .firstMatch
        let mismatch = skippedRows(app)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Папка шаблона названа не по его номеру")).firstMatch
        XCTAssertTrue(unreadable.exists, "no «Файл шаблона не читается» row: \(skippedRows(app).allElementsBoundByIndex.map(\.label))")
        XCTAssertTrue(mismatch.exists, "no idMismatch row: \(skippedRows(app).allElementsBoundByIndex.map(\.label))")
        XCTAssertEqual(templateNames(app), Self.defaultNames)
        attachScreenshot(app, "editor-skipped-template")

        // It can't be selected: MoldSign stays.
        unreadable.click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(unreadable.isSelected, "the skipped row is selected")
        XCTAssertTrue(element(app, AXID.Editor.template(0)).isSelected, "MoldSign is no longer selected")
        XCTAssertFalse(element(app, AXID.Editor.indexUnreadable).exists)
    }

    func testUnreadableIndexShownWithRestore() throws {
        seedTemplates()
        try Data("{".utf8).write(to: templatesFolder.appendingPathComponent("library.json"))

        let app = openEditor(reset: false)
        let warning = element(app, AXID.Editor.indexUnreadable)
        XCTAssertTrue(warning.waitForExistence(timeout: 10), "no row for the unreadable list")
        XCTAssertTrue(warning.label.hasPrefix("Список шаблонов не читается"), "row is '\(warning.label)'")
        element(app, AXID.Editor.repairIndex).click()
        XCTAssertTrue(waitUntil { !warning.exists }, "the warning stayed after restoring")
        XCTAssertEqual(Set(templateNames(app)), Set(Self.defaultNames))
        XCTAssertEqual(templateLabels(app).filter { $0.hasSuffix(Self.defaultSuffix) }.count, 1)
    }

    // MARK: Layers

    func testLayerReorder() {
        let app = openEditor(template: Self.ruTemplate)
        let before = layerLabels(app)
        XCTAssertEqual(before.count, 4, "layers: \(before)")
        let swapped = [before[1], before[0], before[2], before[3]]
        selectLayer(app, 0)
        XCTAssertFalse(element(app, AXID.Editor.layerUp).isEnabled, "«Выше» is active for the top layer")
        element(app, AXID.Editor.layerDown).click()
        XCTAssertTrue(waitUntil { self.layerLabels(app) == swapped }, "layers are \(layerLabels(app)) after «Ниже»")
        XCTAssertTrue(element(app, AXID.Editor.layer(1)).isSelected, "the moved layer is not selected")
        XCTAssertTrue(element(app, AXID.Editor.element(1)).isSelected, "the canvas lost the selection")
        attachScreenshot(app, "editor-layer-list")
        undo(app)
        XCTAssertTrue(waitUntil { self.layerLabels(app) == before }, "layers are \(layerLabels(app)) after «Отменить»")

        // Dragging the top row between the second and the third does the same.
        let top = element(app, AXID.Editor.layer(0)).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let gap = (element(app, AXID.Editor.layer(1)).frame.midY + element(app, AXID.Editor.layer(2)).frame.midY) / 2
        top.click(forDuration: 0.4,
                  thenDragTo: top.withOffset(CGVector(dx: 0, dy: gap - element(app, AXID.Editor.layer(0)).frame.midY)))
        XCTAssertTrue(waitUntil { self.layerLabels(app) == swapped }, "layers are \(layerLabels(app)) after dragging")
        undo(app)
        XCTAssertTrue(waitUntil { self.layerLabels(app) == before }, "layers are \(layerLabels(app)) after «Отменить»")
    }

    func testSendToBackAndFront() {
        let app = openEditor(template: Self.ruTemplate)
        let before = layerLabels(app)
        XCTAssertEqual(before.count, 4, "layers: \(before)")
        let top = before[0]
        selectLayer(app, 0)
        menuItem(app, AXID.Editor.layerMenu, "На задний план")
        XCTAssertTrue(waitUntil { self.layerLabels(app).last == top }, "layers are \(layerLabels(app)) after «На задний план»")
        let atBack = layerLabels(app)
        XCTAssertTrue(element(app, AXID.Editor.layer(3)).isSelected, "the layer sent back is not selected")

        // The layer's context menu brings it to the front again.
        element(app, AXID.Editor.layer(3)).rightClick()
        let front = app.menuItems["На передний план"].firstMatch
        XCTAssertTrue(front.waitForExistence(timeout: 5), "no «На передний план» in the layer's context menu")
        front.click()
        XCTAssertTrue(waitUntil { self.layerLabels(app) == before }, "layers are \(layerLabels(app)) after «На передний план»")

        undo(app)
        XCTAssertTrue(waitUntil { self.layerLabels(app) == atBack }, "layers are \(layerLabels(app)) after one «Отменить»")
        undo(app)
        XCTAssertTrue(waitUntil { self.layerLabels(app) == before }, "layers are \(layerLabels(app)) after two «Отменить»")
    }

    func testMissingImageWarningInLayers() throws {
        seedTemplates()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: seededTemplateFile())) as? [String: Any])
        let id = UUID()
        json["id"] = id.uuidString
        json["name"] = "Сломанный"
        json.removeValue(forKey: "seedID")
        json["elements"] = [[
            "id": UUID().uuidString, "type": "image", "opacity": 1, "fileName": "missing.png", "mode": "fit",
            "frame": ["x": 0, "y": 0, "width": 1, "height": 1],
        ] as [String: Any]]
        let folder = templatesFolder.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json).write(to: folder.appendingPathComponent("template.json"))

        let app = openEditor(reset: false, rows: 5)
        let index = try XCTUnwrap(templateNames(app).firstIndex(of: "Сломанный"), "names: \(templateNames(app))")
        selectTemplate(app, index)
        let layer = element(app, AXID.Editor.layer(0))
        XCTAssertTrue(waitUntil { layer.exists && layer.label == "missing.png" }, "layer 0 is '\(layer.label)'")
        XCTAssertEqual(layer.value as? String, "Есть предупреждение", "the layer has no warning mark")
        selectLayer(app, 0)
        let warnings = element(app, AXID.Editor.warnings)
        XCTAssertTrue(warnings.waitForExistence(timeout: 5), "no warnings in the inspector")
        XCTAssertTrue(warnings.label.contains("missing.png"), "warnings are '\(warnings.label)'")
    }
}
