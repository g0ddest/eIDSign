import XCTest

/// The document window: the page, the stamp overlay, banners, zoom. Offsets on screen are in points;
/// the zoom comes from `AXID.Doc.zoomLabel`, an offset in page points is the screen offset divided by the zoom.
@MainActor final class DocumentWindowTests: EIDSignUITestCase {
    private let tolerance = 3

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func openDocument(_ fixture: String, as name: String? = nil, reset: Bool = true) -> XCUIApplication {
        let app = launch(open: document(fixture, as: name), reset: reset)
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open")
        return app
    }

    /// The element is really on screen: hittable, with a real size, inside the window (an element can exist in the
    /// accessibility tree while it is clipped, collapsed or outside the window).
    private func assertVisible(_ app: XCUIApplication, _ id: String, minHeight: CGFloat = 20, line: UInt = #line) {
        let item = element(app, id)
        XCTAssertTrue(item.waitForExistence(timeout: 10), "\(id) does not exist", line: line)
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(item.isHittable, "\(id) is not hittable, frame \(item.frame)", line: line)
        XCTAssertGreaterThanOrEqual(item.frame.height, minHeight, "\(id) is collapsed: \(item.frame)", line: line)
        XCTAssertTrue(window.contains(item.frame), "\(id) \(item.frame) is outside the window \(window)", line: line)
    }

    /// A red banner: visible, with a visible «Открыть другой…» button.
    private func assertIssueBanner(_ app: XCUIApplication, contains text: String, line: UInt = #line) {
        assertVisible(app, AXID.Doc.issueBanner, minHeight: 30, line: line)
        XCTAssertTrue(element(app, AXID.Doc.issueBanner).label.contains(text), line: line)
        assertVisible(app, AXID.Doc.openAnother, line: line)
        XCTAssertEqual(element(app, AXID.Doc.openAnother).label, "Открыть другой…", line: line)
    }

    private func waitForStamp(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 15), "no stamp")
    }

    /// The zoom as a factor (1.0 = 100%).
    private func scale(_ app: XCUIApplication) -> Double {
        let label = element(app, AXID.Doc.zoomLabel).label
        guard let percent = Double(label.replacingOccurrences(of: "%", with: "")) else {
            XCTFail("zoom label '\(label)'")
            return 1
        }
        return percent / 100
    }

    private func dragStamp(_ app: XCUIApplication, by offset: CGVector) {
        let stamp = element(app, AXID.Doc.stamp)
        let start = stamp.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.2, thenDragTo: start.withOffset(offset))
    }

    private func assertNear(_ actual: Int, _ expected: Double, _ message: String, line: UInt = #line) {
        XCTAssertLessThanOrEqual(abs(Double(actual) - expected), Double(tolerance), "\(message): \(actual) vs \(expected)", line: line)
    }

    private func waitForIndicator(_ app: XCUIApplication, _ text: String) {
        let predicate = NSPredicate(format: "label == %@", text)
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element(app, AXID.Doc.pageIndicator))], timeout: 5)
        XCTAssertEqual(result, .completed, "page indicator is '\(element(app, AXID.Doc.pageIndicator).label)'")
    }

    /// The thumbnail of page `page` (1-based).
    private func thumbnail(_ app: XCUIApplication, _ page: Int) -> XCUIElement {
        element(app, AXID.Doc.thumbnail(page: page))
    }

    /// Thumbnail `page` becomes the only highlighted (selected) thumbnail.
    private func waitForCurrentThumbnail(_ app: XCUIApplication, _ page: Int, line: UInt = #line) {
        let selected = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND selected == true", "doc.thumbnail."))
        let expected = AXID.Doc.thumbnail(page: page)
        let highlighted = { selected.allElementsBoundByIndex.map(\.identifier) }
        XCTAssertTrue(waitUntil { highlighted() == [expected] }, "highlighted \(highlighted()), expected \(expected)", line: line)
    }

    func testStampOnLastPageAtDefaultPlace() {
        let app = openDocument("multipage", as: "multi")
        waitForStamp(app)
        let stamp = stampValue(app)
        XCTAssertEqual([stamp.page, stamp.x, stamp.y, stamp.w, stamp.h], [5, 372, 36, 196, 56])
        XCTAssertEqual(element(app, AXID.Doc.pageIndicator).label, "стр. 5 из 5")
        attachScreenshot(app, "multipage-p5")
        attachScreenshot(app, "moldsign-default")
    }

    func testDragMovesStampAndIsRemembered() {
        let app = openDocument("multipage", as: "multi")
        waitForStamp(app)
        let before = stampValue(app)
        let zoom = scale(app)
        dragStamp(app, by: CGVector(dx: -150, dy: 0))
        let after = stampValue(app)
        assertNear(after.x, Double(before.x) - 150 / zoom, "x after the drag")
        XCTAssertEqual(after.page, before.page)
        assertNear(after.y, Double(before.y), "y after the drag")
        app.terminate()

        let second = launch(open: document("classic", as: "start"), reset: false)
        XCTAssertTrue(element(second, AXID.Doc.stage).waitForExistence(timeout: 15))
        waitForStamp(second)
        let remembered = stampValue(second)
        XCTAssertEqual([remembered.page, remembered.x, remembered.y, remembered.w, remembered.h],
                       [1, after.x + 8, after.y, 196, 56])
    }

    func testDoubleClickPlacesStamp() {
        let app = openDocument("multipage", as: "multi")
        waitForStamp(app)
        let before = stampValue(app)
        let zoom = scale(app)
        let stamp = element(app, AXID.Doc.stamp)
        let target = stamp.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: -200, dy: -300))
        target.doubleClick()
        let after = stampValue(app)
        let centerBeforeX = Double(before.x) + Double(before.w) / 2
        let centerBeforeY = Double(before.y) + Double(before.h) / 2
        assertNear(after.x + after.w / 2, centerBeforeX - 200 / zoom, "centre x")
        assertNear(after.y + after.h / 2, centerBeforeY + 300 / zoom, "centre y")
    }

    func testUndoRestoresStamp() {
        let app = openDocument("multipage", as: "multi")
        waitForStamp(app)
        dragStamp(app, by: CGVector(dx: -150, dy: 0))
        XCTAssertNotEqual(stampValue(app).x, 372)
        // The Undo menu item, not ⌘Z (see testCloseAfterMoveDoesNotAskToSave); it also checks the item's title.
        app.menuBars.menuBarItems["Правка"].click()
        let undo = app.menuBars.menuItems.matching(identifier: "undo:").firstMatch
        XCTAssertTrue(undo.isEnabled)
        undo.click()
        let restored = stampValue(app)
        XCTAssertEqual([restored.page, restored.x, restored.y, restored.w, restored.h], [5, 372, 36, 196, 56])
    }

    func testCloseAfterMoveDoesNotAskToSave() {
        let app = openDocument("multipage", as: "multi")
        waitForStamp(app)
        dragStamp(app, by: CGVector(dx: -150, dy: 0))
        // The Close menu item, not ⌘W: typeKey does not match key equivalents on a non-Latin input source.
        app.menuBars.menuBarItems["Файл"].click()
        app.menuBars.menuItems.matching(identifier: "performClose:").firstMatch.click()
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForNonExistence(timeout: 5), "the window stayed open")
        XCTAssertEqual(app.sheets.count, 0)
    }

    func testUnsignableDocuments() throws {
        // Password to open: red banner, no stamp, "Подписать…" disabled.
        let locked = openDocument("encrypted-user")
        assertIssueBanner(locked, contains: "защищён паролем")
        XCTAssertFalse(locked.buttons[AXID.Doc.sign].isEnabled)
        XCTAssertFalse(element(locked, AXID.Doc.stamp).exists)
        // No pages: no page-navigation pill either.
        XCTAssertFalse(element(locked, AXID.Doc.pageIndicator).exists, "a page indicator for a document without pages")
        XCTAssertFalse(locked.buttons[AXID.Doc.nextPage].exists)
        XCTAssertFalse(locked.buttons[AXID.Doc.previousPage].exists)
        attachScreenshot(locked, "encrypted-user")
        locked.terminate()

        // Certified without changes.
        let certified = openDocument("docmdp-p1")
        assertIssueBanner(certified, contains: "сертифицирован")
        XCTAssertFalse(certified.buttons[AXID.Doc.sign].isEnabled)
        XCTAssertFalse(element(certified, AXID.Doc.stamp).exists)
        attachScreenshot(certified, "docmdp-p1")
        certified.terminate()

        // A text file named x.pdf.
        let text = Self.repo.appendingPathComponent(".build/uitest/\(UUID().uuidString)-x.pdf")
        try FileManager.default.createDirectory(at: text.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "this is not a PDF".write(to: text, atomically: true, encoding: .utf8)
        let notPDF = launch(open: text)
        assertIssueBanner(notPDF, contains: "не PDF")
        XCTAssertFalse(notPDF.buttons[AXID.Doc.sign].isEnabled)
        XCTAssertFalse(element(notPDF, AXID.Doc.stamp).exists)
        attachScreenshot(notPDF, "not-pdf")
    }

    func testOwnerPasswordIsProtectedFromChanges() {
        let app = openDocument("encrypted-owner")
        assertIssueBanner(app, contains: "защищён от изменений")
        XCTAssertFalse(element(app, AXID.Doc.stamp).exists)
        attachScreenshot(app, "encrypted-owner")
    }

    func testExistingSignaturesHint() {
        let app = openDocument("already-signed")
        let hint = element(app, AXID.Doc.signaturesHint)
        assertVisible(app, AXID.Doc.signaturesHint)
        XCTAssertTrue(hint.label.hasPrefix("В документе уже 1 подпись — новая будет добавлена, прежние сохранятся"),
                      "hint is '\(hint.label)'")
        attachScreenshot(app, "already-signed")
    }

    /// The grey and red strips sit above the page view, never over it: the stage starts under the last strip.
    func testBannersNeverCoverThePage() {
        let signed = openDocument("already-signed")
        assertVisible(signed, AXID.Doc.signaturesHint)
        XCTAssertGreaterThanOrEqual(element(signed, AXID.Doc.stage).frame.minY + 1,
                                    element(signed, AXID.Doc.signaturesHint).frame.maxY, "the strip covers the page")
        signed.terminate()
        let certified = openDocument("docmdp-p1")
        assertVisible(certified, AXID.Doc.issueBanner, minHeight: 30)
        XCTAssertGreaterThanOrEqual(element(certified, AXID.Doc.stage).frame.minY + 1,
                                    element(certified, AXID.Doc.issueBanner).frame.maxY, "the banner covers the page")
    }

    func testPDFANote() {
        let app = openDocument("pdfa1")
        let note = element(app, AXID.Doc.pdfaNote)
        assertVisible(app, AXID.Doc.pdfaNote)
        XCTAssertEqual(note.label, "PDF/A-1: прозрачность штампа отключена")
        attachScreenshot(app, "pdfa1")
    }

    func testRotatedPagesStampUpright() {
        let app = openDocument("rotated")
        waitForStamp(app)
        let stage = element(app, AXID.Doc.stage)
        // The stamp starts on the last page (3); step back to page 2 first.
        app.buttons[AXID.Doc.previousPage].click()
        waitForIndicator(app, "стр. 2 из 3")
        stage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        XCTAssertEqual(stampValue(app).page, 2)
        attachScreenshot(app, "rotated-p2")
        app.buttons[AXID.Doc.nextPage].click()
        waitForIndicator(app, "стр. 3 из 3")
        stage.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleClick()
        XCTAssertEqual(stampValue(app).page, 3)
        attachScreenshot(app, "rotated-p3")
    }

    func testThumbnailStrip() {
        let app = openDocument("multipage", as: "multi")
        waitForStamp(app)
        // One thumbnail per page.
        for page in 1...5 {
            XCTAssertTrue(thumbnail(app, page).waitForExistence(timeout: 5), "no thumbnail for page \(page)")
            XCTAssertEqual(thumbnail(app, page).label, "стр. \(page) из 5")
        }
        XCTAssertFalse(thumbnail(app, 6).exists)
        // The stamp's page is the current one at the start.
        waitForCurrentThumbnail(app, 5)
        // A click shows that page.
        thumbnail(app, 3).click()
        waitForIndicator(app, "стр. 3 из 5")
        waitForCurrentThumbnail(app, 3)
        // ↓/↑ step through the pages while the strip has focus.
        app.typeKey(.downArrow, modifierFlags: [])
        waitForIndicator(app, "стр. 4 из 5")
        waitForCurrentThumbnail(app, 4)
        app.typeKey(.upArrow, modifierFlags: [])
        waitForIndicator(app, "стр. 3 из 5")
        waitForCurrentThumbnail(app, 3)
        // The page buttons in the toolbar move the highlight.
        app.buttons[AXID.Doc.previousPage].click()
        waitForIndicator(app, "стр. 2 из 5")
        waitForCurrentThumbnail(app, 2)
        app.buttons[AXID.Doc.nextPage].click()
        app.buttons[AXID.Doc.nextPage].click()
        waitForIndicator(app, "стр. 4 из 5")
        waitForCurrentThumbnail(app, 4)
        // The toolbar's sidebar toggle hides the strip and shows it again.
        toggleSidebar(app)
        XCTAssertTrue(waitUntil { !self.thumbnail(app, 1).exists || !self.thumbnail(app, 1).isHittable }, "the strip is still shown")
        toggleSidebar(app)
        XCTAssertTrue(waitUntil { self.thumbnail(app, 1).exists && self.thumbnail(app, 1).isHittable }, "the strip did not come back")
        waitForCurrentThumbnail(app, 4)
        attachScreenshot(app, "thumbnails-p4")
    }

    /// Clicks the toolbar's sidebar toggle, «Скрыть / Показать боковое меню». While the sidebar is hidden the toolbar
    /// keeps the toggle in its overflow menu (»), so it is clicked there.
    private func toggleSidebar(_ app: XCUIApplication) {
        let button = app.toolbars.buttons.matching(NSPredicate(format: "label CONTAINS %@", "боковое меню")).firstMatch
        if button.exists {
            button.click()
            return
        }
        app.toolbars.popUpButtons.firstMatch.click()
        app.menuItems.matching(NSPredicate(format: "title CONTAINS %@", "боковое меню")).firstMatch.click()
    }

    /// Polls `condition` until it holds or `timeout` passes.
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    func testZoomCommands() {
        let app = openDocument("multipage", as: "multi")
        waitForStamp(app)
        app.menuBars.menuBarItems["Вид"].click()
        app.menuBars.menuItems["Реальный размер"].click()
        XCTAssertEqual(element(app, AXID.Doc.zoomLabel).label, "100%")
        app.menuBars.menuBarItems["Вид"].click()
        app.menuBars.menuItems["Увеличить"].click()
        XCTAssertGreaterThan(scale(app), 1.0)
    }
}
