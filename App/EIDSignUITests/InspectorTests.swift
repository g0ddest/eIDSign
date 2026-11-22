import XCTest

/// The signing inspector on the right of the document window: signer, visibility, templates, reason and location,
/// the output name and the signatures already in the document. Texts are the Russian ones (the tests launch in ru).
@MainActor final class InspectorTests: EIDSignUITestCase {
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func openDocument(_ fixture: String = "multipage", as name: String? = "multi", library: String = softHSM,
                              softHSMConf: URL? = nil, reset: Bool = true, at url: URL? = nil) -> XCUIApplication {
        let app = launch(open: url ?? document(fixture, as: name), library: library, softHSMConf: softHSMConf, reset: reset)
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open")
        return app
    }

    /// The element is really on screen: hittable, with a real size, inside the window.
    /// `hittable: false` for the pinned bottom block: XCUITest reports its static text as not hittable (the block sits in a
    /// safe-area inset over the scroll view) although it is drawn; its frame inside the window is checked instead.
    private func assertVisible(_ app: XCUIApplication, _ id: String, minHeight: CGFloat = 12, hittable: Bool = true,
                               line: UInt = #line) {
        let item = element(app, id)
        XCTAssertTrue(item.waitForExistence(timeout: 10), "\(id) does not exist", line: line)
        let window = app.windows.firstMatch.frame
        if hittable { XCTAssertTrue(item.isHittable, "\(id) is not hittable, frame \(item.frame)", line: line) }
        XCTAssertGreaterThanOrEqual(item.frame.height, minHeight, "\(id) is collapsed: \(item.frame)", line: line)
        XCTAssertTrue(window.contains(item.frame), "\(id) \(item.frame) is outside the window \(window)", line: line)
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

    private func waitForLabel(_ app: XCUIApplication, _ id: String, contains text: String, line: UInt = #line) {
        let item = element(app, id)
        XCTAssertTrue(waitUntil { item.exists && item.label.contains(text) },
                      "\(id) is '\(item.label)', expected it to contain '\(text)'", line: line)
    }

    private func templates(_ app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "inspector.template."))
    }

    private func waitForGallery(_ app: XCUIApplication, count: Int = 4, line: UInt = #line) {
        XCTAssertTrue(waitUntil { self.templates(app).count == count },
                      "gallery has \(templates(app).count) templates, expected \(count)", line: line)
    }

    private func selectVisibility(_ app: XCUIApplication, _ title: String) {
        let button = element(app, AXID.Inspector.visibility).radioButtons[title]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no segment '\(title)'")
        button.click()
    }

    func testSignerSectionShowsSoftHSMIdentity() {
        let app = openDocument()
        assertVisible(app, AXID.Inspector.signer)
        waitForLabel(app, AXID.Inspector.signer, contains: "Ion Popescu Ș")
        let signer = element(app, AXID.Inspector.signer).label
        XCTAssertTrue(signer.contains("MDSign Test Sub CA"), "signer is '\(signer)'")
        XCTAssertTrue(signer.contains("до 15.11.2046"), "signer is '\(signer)'")

        assertVisible(app, AXID.Inspector.identityPicker)
        let picker = element(app, AXID.Inspector.identityPicker)
        picker.click()
        let titles = picker.menuItems.allElementsBoundByIndex.map(\.title)
        XCTAssertEqual(titles.count, 2, "identity menu: \(titles)")
        XCTAssertTrue(titles.contains("Ion Popescu Ș"), "identity menu: \(titles)")
        XCTAssertTrue(titles.contains("Ion Popescu EC"), "identity menu: \(titles)")
        // Choosing the other identity changes the signer line.
        picker.menuItems["Ion Popescu EC"].click()
        waitForLabel(app, AXID.Inspector.signer, contains: "Ion Popescu EC")
        XCTAssertFalse(element(app, AXID.Inspector.signer).label.contains("Ion Popescu Ș"))
        attachScreenshot(app, "card-ready-two-identities")
    }

    func testNoCardDisablesSign() {
        let app = openDocument(softHSMConf: emptySoftHSMConf())
        waitForLabel(app, AXID.Inspector.signer, contains: "Вставьте карту в ридер")
        assertVisible(app, AXID.Inspector.signer)
        XCTAssertFalse(app.buttons[AXID.Doc.sign].isEnabled)
        assertVisible(app, AXID.Inspector.blocker, hittable: false)
        XCTAssertEqual(element(app, AXID.Inspector.blocker).label, "Чтобы подписать, вставьте карту в ридер.")
        // One identity or none: no picker. A visible signature without a card shows a sample name (TM4).
        XCTAssertFalse(element(app, AXID.Inspector.identityPicker).exists)
        assertVisible(app, AXID.Inspector.sampleNameHint)
        XCTAssertTrue(element(app, AXID.Inspector.sampleNameHint).label.hasPrefix("Пока карты нет"))
        attachScreenshot(app, "no-card")
    }

    func testNoDriverIsRedWithSettingsLink() {
        let app = openDocument(library: "none")
        waitForLabel(app, AXID.Inspector.signer, contains: "Драйвер карты не найден")
        assertVisible(app, AXID.Inspector.signer)
        assertVisible(app, AXID.Inspector.openSettings)
        XCTAssertFalse(app.buttons[AXID.Doc.sign].isEnabled)
        XCTAssertTrue(element(app, AXID.Inspector.blocker).label.hasPrefix("Чтобы подписать, нужен драйвер карты"))
        attachScreenshot(app, "no-driver")
    }

    func testInvisibleHidesStamp() {
        let app = openDocument()
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 15))
        let before = stampValue(app)
        assertVisible(app, AXID.Inspector.visibility, hittable: false)
        XCTAssertTrue(element(app, AXID.Inspector.visibility).radioButtons["Невидимая"].isHittable)
        assertVisible(app, AXID.Inspector.moveHint)
        XCTAssertTrue(element(app, AXID.Inspector.moveHint).label.hasPrefix("Перетащите штамп, чтобы сдвинуть"))

        selectVisibility(app, "Невидимая")
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForNonExistence(timeout: 5), "the stamp stayed on the page")
        XCTAssertTrue(element(app, AXID.Inspector.moveHint).waitForNonExistence(timeout: 5), "the move hint stayed")
        XCTAssertTrue(element(app, AXID.Inspector.template(0)).waitForNonExistence(timeout: 5), "the gallery stayed")
        XCTAssertFalse(element(app, AXID.Inspector.editTemplate).exists, "«Edit Template…» stayed")
        attachScreenshot(app, "invisible")

        selectVisibility(app, "Видимая")
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 5), "the stamp did not come back")
        assertVisible(app, AXID.Inspector.template(0), minHeight: 30)
        let after = stampValue(app)
        XCTAssertEqual([after.page, after.x, after.y, after.w, after.h], [before.page, before.x, before.y, before.w, before.h])
        assertVisible(app, AXID.Inspector.moveHint)
    }

    func testDoubleClickWhileInvisibleKeepsStamp() {
        let app = openDocument()
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 15))
        let before = stampValue(app)
        selectVisibility(app, "Невидимая")
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForNonExistence(timeout: 5), "the stamp stayed on the page")
        element(app, AXID.Doc.stage).coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).doubleClick()

        selectVisibility(app, "Видимая")
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 5), "the stamp did not come back")
        let after = stampValue(app)
        XCTAssertEqual([after.page, after.x, after.y, after.w, after.h], [before.page, before.x, before.y, before.w, before.h],
                       "a double-click in «Невидимая» moved the hidden stamp")
    }

    func testTemplateSwitch() {
        let app = openDocument()
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 15))
        waitForGallery(app)
        // MoldSign is the first and the selected one.
        for index in 0..<4 { assertVisible(app, AXID.Inspector.template(index), minHeight: 30) }
        XCTAssertTrue(element(app, AXID.Inspector.template(0)).isSelected)
        XCTAssertTrue(element(app, AXID.Inspector.template(0)).label.hasPrefix("MoldSign"))
        XCTAssertTrue(element(app, AXID.Doc.stamp).label.hasPrefix("Digitally signed by"))
        let before = stampValue(app)

        element(app, AXID.Inspector.template(1)).click()   // ro: «Semnat electronic de»
        XCTAssertTrue(waitUntil { self.element(app, AXID.Doc.stamp).label.hasPrefix("Semnat electronic de") },
                      "stamp is '\(element(app, AXID.Doc.stamp).label)'")
        XCTAssertTrue(element(app, AXID.Inspector.template(1)).isSelected)
        XCTAssertFalse(element(app, AXID.Inspector.template(0)).isSelected)
        let after = stampValue(app)
        XCTAssertEqual(after.page, before.page)
        // Centre and width stay (the height follows the new proportions).
        XCTAssertEqual(after.w, before.w)
        XCTAssertLessThanOrEqual(abs((after.x + after.w / 2) - (before.x + before.w / 2)), 1)
        XCTAssertLessThanOrEqual(abs((Double(after.y) + Double(after.h) / 2) - (Double(before.y) + Double(before.h) / 2)), 1)
        attachScreenshot(app, "template-ro")
    }

    func testReasonLocationAndOutputName() {
        let app = openDocument()
        waitForGallery(app)
        assertVisible(app, AXID.Inspector.reason)
        assertVisible(app, AXID.Inspector.location)
        // The placeholder is the template's value (MoldSign has one), or «необязательно» when it has none.
        XCTAssertEqual(element(app, AXID.Inspector.reason).placeholderValue, "eIDSign Signature")
        XCTAssertEqual(element(app, AXID.Inspector.location).placeholderValue, "Moldova")
        element(app, AXID.Inspector.template(1)).click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Inspector.reason).placeholderValue == "необязательно" },
                      "reason placeholder is '\(element(app, AXID.Inspector.reason).placeholderValue ?? "nil")'")
        XCTAssertEqual(element(app, AXID.Inspector.location).placeholderValue, "необязательно")

        element(app, AXID.Inspector.reason).click()
        element(app, AXID.Inspector.reason).typeText("Approved")
        element(app, AXID.Inspector.location).click()
        element(app, AXID.Inspector.location).typeText("Chisinau")
        // The input survives a template switch and a focus change.
        element(app, AXID.Inspector.template(2)).click()
        XCTAssertEqual(element(app, AXID.Inspector.reason).value as? String, "Approved")
        XCTAssertEqual(element(app, AXID.Inspector.location).value as? String, "Chisinau")

        assertVisible(app, AXID.Inspector.output, hittable: false)
        XCTAssertEqual(element(app, AXID.Inspector.output).label, "Сохранится рядом: multi-signed.pdf")
        attachScreenshot(app, "reason-location")
    }

    func testReasonCanBeLeftOut() {
        let app = openDocument()
        waitForGallery(app)
        let stamp = element(app, AXID.Doc.stamp)
        XCTAssertTrue(stamp.waitForExistence(timeout: 15), "no stamp")
        XCTAssertTrue(waitUntil { stamp.label.contains("Reason: eIDSign Signature") }, "stamp label '\(stamp.label)'")

        assertVisible(app, AXID.Inspector.reasonOmit)
        assertVisible(app, AXID.Inspector.locationOmit)
        XCTAssertTrue(element(app, AXID.Inspector.reason).isEnabled)
        element(app, AXID.Inspector.reasonOmit).click()
        XCTAssertTrue(waitUntil { !self.element(app, AXID.Inspector.reason).isEnabled }, "the reason field stayed enabled")
        XCTAssertTrue(element(app, AXID.Inspector.location).isEnabled)
        XCTAssertEqual(element(app, AXID.Inspector.reason).placeholderValue, "Не будет в подписи")
        XCTAssertEqual(element(app, AXID.Inspector.reason).value as? String, "", "the omitted field is empty")
        XCTAssertTrue(waitUntil { !stamp.label.contains("Reason:") }, "stamp label still has the reason: '\(stamp.label)'")
        XCTAssertTrue(stamp.label.contains("Location: Moldova"), "stamp label '\(stamp.label)'")
        attachScreenshot(app, "reason-left-out")

        element(app, AXID.Inspector.reasonOmit).click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Inspector.reason).isEnabled })
        XCTAssertTrue(waitUntil { stamp.label.contains("Reason: eIDSign Signature") }, "stamp label '\(stamp.label)'")
    }

    func testAskWhereToSaveLine() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "md.eidsign.uitest"))
        suite.set("ask", forKey: "saveLocation")
        defer { suite.removeObject(forKey: "saveLocation") }
        let app = openDocument(reset: false)
        assertVisible(app, AXID.Inspector.output, hittable: false)
        XCTAssertEqual(element(app, AXID.Inspector.output).label, "Куда сохранить — спросим при подписи")
        attachScreenshot(app, "ask-on-signing")
    }

    /// A document that can't be signed shows no signing controls and no "will be saved" line next to the reason why:
    /// only the signer and the blocker stay (and the signatures list, when the file has signatures).
    func testUnsignableDocumentHasNoSigningControls() {
        for fixture in ["docmdp-p1", "encrypted-user"] {
            let app = openDocument(fixture, as: nil)
            waitForLabel(app, AXID.Inspector.blocker, contains: "красной плашке")
            assertVisible(app, AXID.Inspector.signer)
            for id in [AXID.Inspector.visibility, AXID.Inspector.editTemplate, AXID.Inspector.reason,
                       AXID.Inspector.location, AXID.Inspector.reasonOmit, AXID.Inspector.locationOmit, AXID.Inspector.output, AXID.Inspector.moveHint,
                       AXID.Inspector.sampleNameHint, AXID.Inspector.template(0)] {
                XCTAssertFalse(element(app, id).exists, "\(id) is shown for \(fixture), which can't be signed")
            }
            XCTAssertEqual(templates(app).count, 0, "the gallery is shown for \(fixture)")
            attachScreenshot(app, "unsignable-\(fixture)")
            app.terminate()
        }
    }

    func testGalleryIsReadableInDarkMode() {
        let app = launch(open: document("multipage", as: "multi"), dark: true)
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open")
        waitForGallery(app)
        for index in 0..<4 { assertVisible(app, AXID.Inspector.template(index), minHeight: 30) }
        assertVisible(app, AXID.Inspector.signer)
        attachScreenshot(app, "dark-gallery")
    }

    func testEditTemplateOpensEditor() {
        let app = openDocument()
        assertVisible(app, AXID.Inspector.editTemplate)
        XCTAssertEqual(element(app, AXID.Inspector.editTemplate).label, "Изменить шаблон…")
        element(app, AXID.Inspector.editTemplate).click()
        XCTAssertTrue(element(app, AXID.Editor.window).waitForExistence(timeout: 10), "the template editor did not open")
    }

    func testSignaturesListForSignedDocument() {
        let app = openDocument("already-signed", as: nil)
        assertVisible(app, AXID.Inspector.signatures, minHeight: 20)
        let list = element(app, AXID.Inspector.signatures).label
        XCTAssertTrue(list.contains("Ion Popescu Ș"), "signatures are '\(list)'")
        XCTAssertTrue(list.contains("20.11.2026"), "signatures are '\(list)'")
        attachScreenshot(app, "already-signed")
    }

    func testNoSignaturesListForPlainDocument() {
        let app = openDocument()
        waitForGallery(app)
        XCTAssertFalse(element(app, AXID.Inspector.signatures).exists)
    }

    func testBrokenTemplateBlocksVisibleOnly() throws {
        let file = document("multipage", as: "multi")
        let first = openDocument(at: file)
        waitForGallery(first)
        first.terminate()

        try writeBrokenTemplate(named: "Сломанный", missingImage: "missing.png")
        let app = openDocument(reset: false, at: file)
        waitForGallery(app, count: 5)
        let broken = templates(app).matching(NSPredicate(format: "label CONTAINS %@", "Сломанный")).firstMatch
        XCTAssertTrue(broken.waitForExistence(timeout: 5))
        XCTAssertTrue(broken.label.contains("Нет картинки"), "thumbnail is '\(broken.label)'")
        XCTAssertTrue(broken.isHittable)
        broken.click()
        XCTAssertTrue(waitUntil { broken.isSelected })

        XCTAssertTrue(waitUntil { !app.buttons[AXID.Doc.sign].isEnabled }, "sign stayed enabled")
        waitForLabel(app, AXID.Inspector.blocker, contains: "missing.png")
        XCTAssertTrue(element(app, AXID.Inspector.blocker).label.contains("Сломанный"))
        attachScreenshot(app, "broken-template")

        selectVisibility(app, "Невидимая")
        XCTAssertTrue(waitUntil { app.buttons[AXID.Doc.sign].isEnabled }, "invisible signing stayed disabled")
        XCTAssertFalse(element(app, AXID.Inspector.blocker).exists)
    }

    func testBottomBlockStaysPutWhileTheInspectorScrolls() {
        // Without a card there are two more lines; a window shortened from below makes the sections overflow.
        let app = openDocument(softHSMConf: emptySoftHSMConf())
        waitForLabel(app, AXID.Inspector.signer, contains: "Вставьте карту в ридер")
        let window = app.windows.firstMatch
        let height = window.frame.height
        let edge = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1)).withOffset(CGVector(dx: 0, dy: 2))
        edge.click(forDuration: 0.2, thenDragTo: edge.withOffset(CGVector(dx: 0, dy: -300)))
        XCTAssertLessThan(window.frame.height, height - 100, "the window did not shrink: \(window.frame)")
        assertVisible(app, AXID.Inspector.output, hittable: false)
        assertVisible(app, AXID.Inspector.blocker, hittable: false)
        let outputBefore = element(app, AXID.Inspector.output).frame
        let scroll = element(app, AXID.Inspector.scroll)
        XCTAssertTrue(scroll.exists)
        let signerBefore = element(app, AXID.Inspector.signer).frame
        scroll.swipeUp()
        // The pinned block did not move; the content under it did.
        XCTAssertEqual(element(app, AXID.Inspector.output).frame, outputBefore)
        assertVisible(app, AXID.Inspector.output, hittable: false)
        XCTAssertNotEqual(element(app, AXID.Inspector.signer).frame.minY, signerBefore.minY, "the inspector did not scroll")
        attachScreenshot(app, "scrolled")
    }

    /// Writes templates/<uuid>/template.json with one image element naming a file that does not exist, built from a
    /// seeded template so the JSON stays valid.
    private func writeBrokenTemplate(named name: String, missingImage: String) throws {
        let root = runDir.appendingPathComponent("AppSupport/templates")
        let seeded = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .map { $0.appendingPathComponent("template.json") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: XCTUnwrap(seeded))) as? [String: Any])
        let id = UUID()
        json["id"] = id.uuidString
        json["name"] = name
        json.removeValue(forKey: "seedID")
        json["elements"] = [[
            "id": UUID().uuidString, "type": "image", "opacity": 1, "fileName": missingImage, "mode": "fit",
            "frame": ["x": 0, "y": 0, "width": 1, "height": 1],
        ] as [String: Any]]
        let directory = root.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json).write(to: directory.appendingPathComponent("template.json"))
    }
}
