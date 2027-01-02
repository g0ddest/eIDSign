import AppKit
import XCTest

/// The editor's sidebar: the template list with its tools (new, delete, duplicate, default, restore) and the files it
/// could not load, and the selected template's layers (order, front and back, warnings). Texts are the Russian ones
/// (the tests launch in ru).
@MainActor final class EditorListsTests: EIDSignUITestCase {
    private static let defaultNames = ["eIDSign", "Semnat electronic (ro)", "Подписано ЭП (ru)", "Digitally signed (en)"]
    private static let defaultSuffix = ", по умолч."
    /// "Подписано ЭП (ru)": four layers (dates, name, the heading, the frame).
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

    /// Launches (with `open` as a document window when given) and opens the editor through "Signature → Template Editor…"; `template`: the row to select (nil: the default, eIDSign).
    private func openEditor(template: Int? = nil, open: URL? = nil, reset: Bool = true, rows: Int = 4,
                            environment: [String: String] = [:], line: UInt = #line) -> XCUIApplication {
        let app = launch(open: open, reset: reset, environment: environment)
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

    /// The labels of the template rows, top to bottom (the default's ends with ", default").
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

    /// Opens the menu `menu` ("…" under a list) and clicks its item `title`.
    private func menuItem(_ app: XCUIApplication, _ menu: String, _ title: String, line: UInt = #line) {
        element(app, menu).click()
        let item = app.menuItems[title].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no «\(title)» in \(menu)", line: line)
        item.click()
    }

    /// Edit → Undo (the menu item, not ⌘Z).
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

    /// The delete confirmation's button `title` ("Delete" / "Cancel").
    private func dialogButton(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.sheets.buttons[title].exists ? app.sheets.buttons[title] : app.dialogs.buttons[title].firstMatch
    }

    /// The template.json of a seeded template.
    private func seededTemplateFile() throws -> URL {
        try XCTUnwrap(try FileManager.default.contentsOfDirectory(at: templatesFolder, includingPropertiesForKeys: nil)
            .map { $0.appendingPathComponent("template.json") }
            .first { FileManager.default.fileExists(atPath: $0.path) }, "no seeded template")
    }

    // MARK: Templates

    func testNewTemplate() {
        let app = openEditor()
        element(app, AXID.Editor.newTemplate).click()
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 5 }, "\(templateRows(app).count) templates listed")
        let row = element(app, AXID.Editor.template(4))
        XCTAssertEqual(row.label, "Новый шаблон")
        XCTAssertTrue(waitUntil { row.isSelected }, "the new template is not selected")
        XCTAssertFalse(element(app, AXID.Editor.template(0)).isSelected, "eIDSign stayed selected")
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

        // "⧉" while typing: the copy is named after the new name.
        typeRename(app, row: 2, "Z")
        element(app, AXID.Editor.duplicateTemplate).click()
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 5 }, "\(templateRows(app).count) templates listed")
        XCTAssertEqual(Array(templateNames(app)[2...3]), ["Z", "Z (копия)"])
        XCTAssertTrue(element(app, AXID.Editor.template(3)).isSelected, "the copy is not selected")

        // "+" while typing.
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
        XCTAssertEqual(templateNames(app), ["eIDSign", "Semnat electronic (ro)", "Semnat electronic (ro) (копия)",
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
        let question = app.staticTexts["Удалить шаблон «eIDSign»? Это действие нельзя отменить."]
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
        XCTAssertEqual(element(app, AXID.Editor.template(0)).label, "eIDSign", "eIDSign kept the default mark")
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
        XCTAssertEqual(templateLabels(app).first, "eIDSign" + Self.defaultSuffix, "the default mark moved")
        XCTAssertEqual(templateLabels(app).filter { $0.hasSuffix(Self.defaultSuffix) }.count, 1)
    }

    // MARK: Export and import

    /// "… → Import Template…" takes a ready .eidstamp: the template is added last and selected. "… → Export
    /// Template…" writes the selected one, named after it, into the folder the panel opens in. Both panels open in a
    /// folder of the test's own under $TMPDIR (`EIDSIGN_TEST_PANEL_DIR`); the library is the test's own too.
    func testImportAndExportTemplate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        // A digits-only file name: the panel's type-ahead and labels stay the same on any keyboard layout.
        try makeTemplateArchive(named: "Импорт 2027", at: folder.appendingPathComponent("2027.eidstamp"))
        let app = openEditor(environment: ["EIDSIGN_TEST_PANEL_DIR": folder.path])

        menuItem(app, AXID.Editor.templateMenu, "Импортировать шаблон…")
        let openPanel = panel(app)
        // The panel opens in the folder with the file list focused: type-ahead selects the file (digits type the same
        // on any keyboard layout; the column view's rows can't be hit-tested).
        RunLoop.current.run(until: Date().addingTimeInterval(1))   // the folder's contents load
        app.typeText("2027")
        let open = openPanel.buttons["Открыть"]
        XCTAssertTrue(waitUntil { open.isEnabled }, "«Открыть» stays inactive")
        open.click()
        XCTAssertTrue(openPanel.waitForNonExistence(timeout: 5), "the open panel stayed")
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 5 }, "\(templateRows(app).count) templates listed")
        let imported = element(app, AXID.Editor.template(4))
        XCTAssertEqual(imported.label, "Импорт 2027")
        XCTAssertTrue(waitUntil { imported.isSelected }, "the imported template is not selected")
        XCTAssertTrue(waitUntil { self.canvasLabel(app).contains("2027") }, "canvas is '\(canvasLabel(app))'")

        // eIDSign, with its coat of arms: the file holds the template and the image.
        selectTemplate(app, 0)
        menuItem(app, AXID.Editor.templateMenu, "Экспортировать шаблон…")
        let savePanel = panel(app)
        let name = savePanel.textFields["saveAsNameTextField"]
        XCTAssertTrue(waitUntil { (name.value as? String)?.hasPrefix("eIDSign") == true },
                      "name field '\(name.value ?? "")'")
        savePanel.buttons["Сохранить"].click()
        XCTAssertTrue(savePanel.waitForNonExistence(timeout: 5), "the save panel stayed")
        let exported = folder.appendingPathComponent("eIDSign.eidstamp")
        XCTAssertTrue(waitUntil { FileManager.default.fileExists(atPath: exported.path) }, "no eIDSign.eidstamp")
        let entries = try zipEntries(exported)
        XCTAssertTrue(entries.contains("template.json"), "entries \(entries)")
        XCTAssertTrue(entries.contains { $0.hasSuffix(".png") }, "entries \(entries)")
        XCTAssertEqual(templateRows(app).count, 5, "exporting changed the list")

        // The same two items in "File" while the editor is key.
        let file = app.menuBars.menuBarItems["Файл"]
        file.click()
        for title in ["Экспортировать шаблон…", "Импортировать шаблон…"] {
            let item = file.menus.firstMatch.menuItems[title]
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no «\(title)» in «Файл»")
            XCTAssertTrue(item.isEnabled, "«Файл → \(title)» is inactive")
        }
        app.typeKey(.escape, modifierFlags: [])
    }

    // MARK: Opening files with eIDSign (a double-click in Finder)

    /// A .eidstamp handed to the running app, as a double-click in Finder does: with only the start window open, the
    /// editor opens with the template added last and selected; with the editor open, the next file is added there;
    /// after "Done" closed the editor, the next file opens it again.
    func testOpeningStampFileImportsIntoEditor() async throws {
        let folder = try temporaryFolder()
        let first = folder.appendingPathComponent("2027.eidstamp"), second = folder.appendingPathComponent("2028.eidstamp")
        try makeTemplateArchive(named: "Импорт 2027", at: first)
        try makeTemplateArchive(named: "Импорт 2028", at: second, text: "Signed {name} 2028")
        let third = folder.appendingPathComponent("2029.eidstamp")
        try makeTemplateArchive(named: "Импорт 2029", at: third, text: "Signed {name} 2029")
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10), "no start window")

        try await openWithApp(first)
        XCTAssertTrue(app.windows[AXID.Editor.window].waitForExistence(timeout: 15), "the editor did not open")
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 5 }, "\(templateRows(app).count) templates listed")
        let imported = element(app, AXID.Editor.template(4))
        XCTAssertEqual(imported.label, "Импорт 2027")
        XCTAssertTrue(waitUntil { imported.isSelected }, "the imported template is not selected")
        XCTAssertTrue(waitUntil { self.canvasLabel(app).contains("2027") }, "canvas is '\(canvasLabel(app))'")
        XCTAssertEqual(app.dialogs.count + app.sheets.count, 0, "an alert came with the import")

        try await openWithApp(second)
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 6 }, "\(templateRows(app).count) templates listed")
        let next = element(app, AXID.Editor.template(5))
        XCTAssertEqual(next.label, "Импорт 2028")
        XCTAssertTrue(waitUntil { next.isSelected }, "the second imported template is not selected")
        XCTAssertEqual(app.windows.matching(identifier: AXID.Editor.window).count, 1, "a second editor window")

        // The editor closed with "Done": the next file opens it again.
        element(app, AXID.Editor.done).click()
        XCTAssertTrue(app.windows[AXID.Editor.window].waitForNonExistence(timeout: 10), "the editor stayed open")
        try await openWithApp(third)
        XCTAssertTrue(app.windows[AXID.Editor.window].waitForExistence(timeout: 15), "the editor did not open again")
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 7 }, "\(templateRows(app).count) templates listed")
        let last = element(app, AXID.Editor.template(6))
        XCTAssertEqual(last.label, "Импорт 2029")
        XCTAssertTrue(waitUntil { last.isSelected }, "the third imported template is not selected")
    }

    /// A .eidstamp that launches the app (a double-click in Finder while eIDSign is not running): the editor opens on
    /// the imported template. `EIDSIGN_TEST_LAUNCH_FILE` hands the file over where AppKit does, before the app has
    /// finished launching; LaunchServices itself can't launch the app the tests drive.
    func testStampFileAtLaunchImportsIntoEditor() throws {
        let file = try temporaryFolder().appendingPathComponent("2027.eidstamp")
        try makeTemplateArchive(named: "Импорт 2027", at: file)
        let app = launch(environment: ["EIDSIGN_TEST_LAUNCH_FILE": file.path])
        XCTAssertTrue(app.windows[AXID.Editor.window].waitForExistence(timeout: 15), "the editor did not open")
        XCTAssertTrue(waitUntil { self.templateRows(app).count == 5 }, "\(templateRows(app).count) templates listed")
        let imported = element(app, AXID.Editor.template(4))
        XCTAssertEqual(imported.label, "Импорт 2027")
        XCTAssertTrue(waitUntil { imported.isSelected }, "the imported template is not selected")
    }

    /// A damaged .eidstamp opened from Finder: an alert on the editor says which file and why, as "Import Template…"
    /// does; nothing is added.
    func testOpeningDamagedStampFileShowsAlert() async throws {
        let file = try temporaryFolder().appendingPathComponent("2029.eidstamp")
        try Data("not a zip".utf8).write(to: file)
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10), "no start window")

        try await openWithApp(file)
        XCTAssertTrue(app.windows[AXID.Editor.window].waitForExistence(timeout: 15), "the editor did not open")
        let shown = app.windows[AXID.Editor.window].sheets.firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 10), "no alert on the editor")
        XCTAssertTrue(shown.staticTexts["Не удалось импортировать «2029.eidstamp»"].exists, "alert title")
        XCTAssertTrue(shown.staticTexts["Это не файл шаблона eIDSign, или он повреждён."].exists, "alert detail")
        shown.buttons["ОК"].click()
        XCTAssertEqual(templateRows(app).count, 4, "a template was added")
    }

    /// A PDF handed to the running app still opens as a document window (DocumentGroup), not in the editor.
    func testOpeningPDFStillOpensDocumentWindow() async throws {
        let pdf = document("multipage", as: "multi")
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10), "no start window")
        try await openWithApp(pdf)
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "no document window")
        XCTAssertFalse(app.windows[AXID.Editor.window].exists, "the editor opened")
    }

    /// Hands `url` to the eIDSign these tests launched — the Debug build (md.eidsign.app.debug), never the person's
    /// own copy — through LaunchServices, as Finder does on a double-click.
    private func openWithApp(_ url: URL) async throws {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "md.eidsign.app.debug")
        let appURL = try XCTUnwrap(running.first?.bundleURL, "md.eidsign.app.debug is not running")
        let configuration = NSWorkspace.OpenConfiguration()
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration)
    }

    /// A folder of the test's own under $TMPDIR, removed when the test ends.
    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eidsign-ui-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    /// The save or open panel: a sheet on the editor, or a dialog of its own.
    private func panel(_ app: XCUIApplication, line: UInt = #line) -> XCUIElement {
        let sheet = app.sheets.firstMatch, dialog = app.dialogs.firstMatch
        XCTAssertTrue(waitUntil { sheet.exists || dialog.exists }, "no panel", line: line)
        return sheet.exists ? sheet : dialog
    }

    /// A .eidstamp holding one template with one text element, `text`, named `name`.
    private func makeTemplateArchive(named name: String, at url: URL, text: String = "Signed {name} 2027") throws {
        let source = runDir.appendingPathComponent("archive-source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let template: [String: Any] = [
            "version": 1, "id": UUID().uuidString, "name": name, "reason": "", "location": "",
            "canvas": ["width": 200, "height": 70],
            "elements": [[
                "type": "text", "id": UUID().uuidString, "text": text,
                "frame": ["x": 0.05, "y": 0.1, "width": 0.9, "height": 0.5],
                "fontFamily": "Helvetica", "fontSize": 12, "bold": false, "italic": false, "color": "#000000",
                "alignment": "left", "fitToFrame": true, "kerning": false, "opacity": 1,
            ]],
        ]
        let json = source.appendingPathComponent("template.json")
        try JSONSerialization.data(withJSONObject: template).write(to: json)
        try run("/usr/bin/zip", ["-j", "-q", url.path, json.path])
    }

    /// The names of the entries in the ZIP at `url`.
    private func zipEntries(_ url: URL) throws -> [String] {
        try run("/usr/bin/zipinfo", ["-1", url.path]).split(separator: "\n").map(String.init)
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: tool, code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "\(tool) exited \(process.terminationStatus)"])
        }
        return text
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

        // It can't be selected: eIDSign stays.
        unreadable.click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertFalse(unreadable.isSelected, "the skipped row is selected")
        XCTAssertTrue(element(app, AXID.Editor.template(0)).isSelected, "eIDSign is no longer selected")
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
