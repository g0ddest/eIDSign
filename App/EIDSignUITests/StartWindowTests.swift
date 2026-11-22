import XCTest

@MainActor final class StartWindowTests: EIDSignUITestCase {
    private func status(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[AXID.Start.cardStatus].firstMatch
    }

    /// The «Настройки…» link-style button is exposed as an AX link, not a button.
    private func settingsLink(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)[AXID.Start.openSettings].firstMatch
    }

    /// The status text changes after the first poll; wait until its label satisfies `condition`.
    private func waitForStatus(_ app: XCUIApplication, _ condition: String, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "label \(condition)")
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: status(app))], timeout: 15)
        XCTAssertEqual(result, .completed, "status label is '\(status(app).label)'", file: file, line: line)
    }

    func testCardStatusShowsSoftHSMSigner() {
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10))
        waitForStatus(app, "== 'Карта: Ion Popescu Ș · подпись до 15.11.2046'")
        let zone = app.descendants(matching: .any)[AXID.Start.dropZone].firstMatch
        XCTAssertTrue(zone.exists)
        XCTAssertEqual(zone.label, "Перетащите PDF сюда")
        XCTAssertTrue(app.buttons[AXID.Start.chooseFile].exists)
        XCTAssertFalse(settingsLink(app).exists)
        attachScreenshot(app, "start")
    }

    /// «As in the system»: the system language when it is ru, ro or en; Romanian for any other.
    func testInterfaceLanguageFollowsTheSystemElseRomanian() {
        let cases = [("de", "Trageți aici un PDF", "Alege fișierul…"), ("fr-FR", "Trageți aici un PDF", "Alege fișierul…"),
                     ("uk", "Trageți aici un PDF", "Alege fișierul…"), ("en-US", "Drop a PDF here", "Choose File…"),
                     ("ru", "Перетащите PDF сюда", "Выбрать файл…"), ("ro", "Trageți aici un PDF", "Alege fișierul…")]
        for (language, dropZone, chooseFile) in cases {
            let app = launch(language: language)
            XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10), language)
            let zone = app.descendants(matching: .any)[AXID.Start.dropZone].firstMatch
            XCTAssertEqual(zone.label, dropZone, "drop zone with system language \(language)")
            XCTAssertEqual(app.buttons[AXID.Start.chooseFile].label, chooseFile, "button with system language \(language)")
            app.terminate()
        }
    }

    func testNoCard() {
        let app = launch(softHSMConf: emptySoftHSMConf())
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10))
        waitForStatus(app, "== 'Вставьте карту'")
        XCTAssertFalse(settingsLink(app).exists)
    }

    func testNoDriver() {
        let app = launch(library: "none")
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10))
        waitForStatus(app, "BEGINSWITH 'Не найден драйвер карты'")
        let settings = settingsLink(app)
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertEqual(settings.label, "Настройки…")
        settings.click()
        // The Settings window opens on the "Карта" tab (the tab content arrives with the settings task; the window is what we can see).
        XCTAssertTrue(app.windows.matching(NSPredicate(format: "title != ''")).count >= 1)
        XCTAssertTrue(app.windows.count >= 2)
    }

    func testDriverFailed() {
        let missing = runDir.appendingPathComponent("missing.dylib").path
        let app = launch(library: missing)
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10))
        waitForStatus(app, "BEGINSWITH 'Не удалось загрузить драйвер карты'")
        XCTAssertTrue(settingsLink(app).exists)
    }

    func testOpenAtLaunchReplacesStartWindow() {
        let app = launch(open: document("classic", as: "start"))
        XCTAssertTrue(app.windows["start.pdf"].waitForExistence(timeout: 15))
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                             object: app.windows[AXID.Start.window])
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
    }

    func testChooseFileShowsOpenPanel() {
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10))
        app.buttons[AXID.Start.chooseFile].click()
        let panel = app.sheets.firstMatch
        let dialog = app.dialogs.firstMatch
        let appeared = panel.waitForExistence(timeout: 10) || dialog.waitForExistence(timeout: 2)
        XCTAssertTrue(appeared, "no open panel")
        app.typeKey(.escape, modifierFlags: [])
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: panel)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed)
    }

    /// A Dock click with no window open shows the start window: SwiftUI does it for the `Window` scene, so no
    /// `applicationShouldHandleReopen` is needed. `open` on the running bundle sends the same "reopen" event the Dock
    /// sends. Checked after the start window itself was closed, and after the last document window was closed.
    func testReopenWithNoWindowsShowsStartWindow() throws {
        let app = launch()
        let start = app.windows[AXID.Start.window]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(start.waitForNonExistence(timeout: 5), "the start window stayed open")
        XCTAssertEqual(app.windows.count, 0)
        try sendReopen()
        XCTAssertTrue(start.waitForExistence(timeout: 10), "the reopen did not show the start window")
        app.terminate()

        let withDocument = launch(open: document("classic", as: "reopen"))
        let window = withDocument.windows["reopen.pdf"]
        XCTAssertTrue(window.waitForExistence(timeout: 15))
        window.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(window.waitForNonExistence(timeout: 5), "the document window stayed open")
        XCTAssertEqual(withDocument.windows.count, 0)
        try sendReopen()
        XCTAssertTrue(withDocument.windows[AXID.Start.window].waitForExistence(timeout: 10),
                      "the reopen after the last document did not show the start window")
    }

    private func sendReopen() throws {
        let bundle = try XCTUnwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "md.eidsign.app.debug").first?.bundleURL,
                                   "no running eIDSign")
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [bundle.path]   // no -n: the running instance gets the reopen event
        try open.run()
        open.waitUntilExit()
    }
}
