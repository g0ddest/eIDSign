import XCTest

/// The screenshot tour: every screen of the app in ru, ro, en and ru dark, as window-only attachments named
/// `<language>-<NN>-<screen>` (`scripts/app.sh screens <xcresult> <dir>` exports them). The steps use identifiers,
/// the toolbar and buttons only, so one script serves all three languages. Card safety: SoftHSM only, and «1234» is
/// the SoftHSM test token's PIN. The tour signs only copies of the fixtures, in its own run directory.
@MainActor final class ScreenshotTour: MDSignUITestCase {
    func testTour_ru() { tour(language: "ru", prefix: "ru", dark: false) }
    func testTour_ro() { tour(language: "ro", prefix: "ro", dark: false) }
    func testTour_en() { tour(language: "en", prefix: "en", dark: false) }
    func testTour_ruDark() { tour(language: "ru", prefix: "ruDark", dark: true) }

    private func tour(language: String, prefix: String, dark: Bool) {
        requireTestEnv()
        func shot(_ window: XCUIElement, _ number: String, _ screen: String) {
            // Let the last animation and the card poll settle before the capture.
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            let attachment = XCTAttachment(screenshot: window.screenshot())
            attachment.name = "\(prefix)-\(number)-\(screen)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        // 01 start window, then the three Settings tabs (07-09).
        var app = launch(language: language, dark: dark)
        let start = app.windows[AXID.Start.window]
        XCTAssertTrue(start.waitForExistence(timeout: 15), "no start window")
        let cardStatus = element(app, AXID.Start.cardStatus)
        XCTAssertTrue(waitUntil(timeout: 20) { cardStatus.exists && cardStatus.label.contains("Ion Popescu") },
                      "card status is '\(cardStatus.exists ? cardStatus.label : "absent")'")
        shot(start, "01", "start")

        // The Settings item of the app menu carries SwiftUI's generic action; its title depends on the language.
        let appMenu = app.menuBars.menuBarItems["MDSign"]
        appMenu.click()
        let openSettings = appMenu.menus.menuItems.matching(identifier: "menuAction:").firstMatch
        XCTAssertTrue(openSettings.waitForExistence(timeout: 5), "no Settings item in the app menu")
        openSettings.click()
        let settings = app.windows[AXID.Settings.window]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), "the Settings window did not open")
        XCTAssertTrue(element(app, AXID.Settings.language).waitForExistence(timeout: 5))
        shot(settings, "07", "settings-general")
        selectTab(settings, 1)
        XCTAssertTrue(element(app, AXID.Settings.tsa).waitForExistence(timeout: 5))
        shot(settings, "08", "settings-signing")
        selectTab(settings, 2)
        let cardState = element(app, AXID.Settings.cardState)
        XCTAssertTrue(waitUntil(timeout: 15) { cardState.exists && cardState.label.contains("MDSignTest") },
                      "card tab state is '\(cardState.exists ? cardState.label : "absent")'")
        shot(settings, "09", "settings-card")
        app.terminate()

        // 02 document, 03 inspector with another template, 04 sheet with a PIN typed then «Cancel», 06 result.
        let contract = document("multipage", as: "contract")
        app = launch(open: contract, language: language, dark: dark)
        var window = app.windows["contract.pdf"]
        waitForDocument(app, window)
        XCTAssertTrue(waitUntil(timeout: 15) { self.element(app, AXID.Inspector.template(0)).exists }, "no template gallery")
        shot(window, "02", "document")
        let second = element(app, AXID.Inspector.template(1))
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        second.click()
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        shot(window, "03", "inspector-gallery")

        openSheet(app)
        let pin = element(app, AXID.Sheet.pin)
        pin.click()
        pin.typeText(Self.pin)
        shot(window, "04", "sheet")
        app.buttons[AXID.Sheet.cancel].click()
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForNonExistence(timeout: 5), "the sheet stayed open")

        openSheet(app)
        pin.click()
        pin.typeText(Self.pin)
        XCTAssertTrue(waitUntil { app.buttons[AXID.Sheet.sign].isEnabled })
        app.buttons[AXID.Sheet.sign].click()
        window = app.windows["contract-signed.pdf"]
        XCTAssertTrue(window.waitForExistence(timeout: 60), "the signed document did not open")
        XCTAssertTrue(element(app, AXID.Result.banner).waitForExistence(timeout: 15), "no result banner")
        XCTAssertTrue(element(app, AXID.Inspector.signatures).waitForExistence(timeout: 10), "no signatures list")
        shot(window, "06", "result")
        app.terminate()

        // 05 the sheet on the last PIN attempt.
        app = launch(open: document("multipage", as: "last-try"), language: language, tokenFlags: "0x20000",
                     dark: dark)
        waitForDocument(app, app.windows["last-try.pdf"])
        openSheet(app)
        XCTAssertTrue(element(app, AXID.Sheet.hint).waitForExistence(timeout: 10), "no last-attempt warning")
        shot(app.windows["last-try.pdf"], "05", "sheet-final-try")
        app.buttons[AXID.Sheet.cancel].click()
        app.terminate()

        // 10 a password-protected document.
        app = launch(open: document("encrypted-user", as: "locked"), language: language, dark: dark)
        XCTAssertTrue(element(app, AXID.Doc.issueBanner).waitForExistence(timeout: 15), "no issue banner")
        shot(app.windows["locked.pdf"], "10", "unsignable")
        app.terminate()

        // 11 a document that is already signed.
        app = launch(open: document("already-signed", as: "signed-before"), language: language, dark: dark)
        XCTAssertTrue(element(app, AXID.Doc.signaturesHint).waitForExistence(timeout: 15), "no signatures hint")
        waitForDocument(app, app.windows["signed-before.pdf"])
        shot(app.windows["signed-before.pdf"], "11", "already-signed")
        app.terminate()
    }

    // MARK: Helpers

    private static let pin = "1234"

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func selectTab(_ window: XCUIElement, _ index: Int, line: UInt = #line) {
        let button = window.toolbars.buttons.element(boundBy: index)
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no tab \(index)", line: line)
        button.click()
    }

    /// The document window is open and «Sign…» is enabled (the card has been read).
    private func waitForDocument(_ app: XCUIApplication, _ window: XCUIElement, line: UInt = #line) {
        XCTAssertTrue(window.waitForExistence(timeout: 15), "document window did not open", line: line)
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "no document stage", line: line)
        XCTAssertTrue(waitUntil(timeout: 15) { app.buttons[AXID.Doc.sign].isEnabled }, "«Sign…» stayed disabled", line: line)
    }

    private func openSheet(_ app: XCUIApplication, line: UInt = #line) {
        let button = app.buttons[AXID.Doc.sign]
        XCTAssertTrue(waitUntil(timeout: 15) { button.exists && button.isEnabled }, "«Sign…» is not enabled", line: line)
        button.click()
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForExistence(timeout: 10), "the sheet did not open", line: line)
        XCTAssertTrue(element(app, AXID.Sheet.pin).waitForExistence(timeout: 10), "no PIN field", line: line)
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }
}
