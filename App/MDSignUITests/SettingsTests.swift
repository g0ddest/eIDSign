import AppKit
import XCTest

/// The Settings window: General, Signing and Card tabs. Texts are the Russian ones (the tests launch in ru). Settings
/// open through the app menu: typeKey can't send ⌘, on the Russian layout. Card safety: the driver is always the
/// launch override, so «Выбрать…» is disabled and no test can load a library from here.
@MainActor final class SettingsTests: MDSignUITestCase {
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

    /// The window shows in the Settings menu item of the app menu; returns the Settings window.
    @discardableResult
    private func openSettings(_ app: XCUIApplication, line: UInt = #line) -> XCUIElement {
        app.menuBars.menuBarItems["MDSign"].click()
        let item = app.menuBars.menuItems["Настройки…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no «Настройки…» in the app menu", line: line)
        item.click()
        let window = app.windows[AXID.Settings.window]
        XCTAssertTrue(window.waitForExistence(timeout: 10), "the Settings window did not open", line: line)
        return window
    }

    private func tabButton(_ window: XCUIElement, _ title: String) -> XCUIElement {
        window.toolbars.buttons[title]
    }

    private func selectTab(_ window: XCUIElement, _ title: String, line: UInt = #line) {
        let button = tabButton(window, title)
        XCTAssertTrue(button.waitForExistence(timeout: 5), "no tab «\(title)»", line: line)
        button.click()
    }

    private func screenshot(_ window: XCUIElement, _ name: String) {
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Replaces the text of a field. `typeText` drops Latin letters on the Russian layout and ⌘A / ⌘V can't be sent, so
    /// the Edit menu does it: «Выделить все», then «Вставить» (the pasteboard is put back afterwards) or Delete for an
    /// empty text. Then Return.
    private func replaceText(_ app: XCUIApplication, _ field: XCUIElement, with text: String, submit: Bool = true,
                             line: UInt = #line) {
        XCTAssertTrue(field.waitForExistence(timeout: 5), "field does not exist", line: line)
        field.click()
        XCTAssertTrue(waitUntil(timeout: 5) { (field.value(forKey: "hasKeyboardFocus") as? Bool) ?? false },
                      "the field did not get the keyboard focus", line: line)
        func editMenu(_ action: String) {
            app.menuBars.menuBarItems["Правка"].click()
            let item = app.menuBars.menuItems.matching(identifier: action).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 5), "no \(action) in the Edit menu", line: line)
            item.click()
        }
        editMenu("selectAll:")
        if text.isEmpty {
            app.typeKey(.delete, modifierFlags: [])
        } else {
            let pasteboard = NSPasteboard.general
            let saved = pasteboard.string(forType: .string)
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            editMenu("paste:")
            pasteboard.clearContents()
            if let saved { pasteboard.setString(saved, forType: .string) }
        }
        if submit { app.typeKey(.return, modifierFlags: []) }
    }

    private func fieldValue(_ field: XCUIElement) -> String { (field.value as? String) ?? "" }

    private func isOn(_ box: XCUIElement) -> Bool {
        if let number = box.value as? NSNumber { return number.intValue == 1 }
        return (box.value as? String) == "1"
    }

    // MARK: Tests

    func testThreeTabs() {
        let app = launch()
        let window = openSettings(app)
        for title in ["Общие", "Подпись", "Карта"] {
            XCTAssertTrue(tabButton(window, title).waitForExistence(timeout: 5), "no tab «\(title)»")
        }
        XCTAssertEqual(window.toolbars.buttons.count, 3, "tabs: \(window.toolbars.buttons.allElementsBoundByIndex.map(\.label))")
        // Each tab shows its own content.
        XCTAssertTrue(element(app, AXID.Settings.language).waitForExistence(timeout: 5))
        selectTab(window, "Подпись")
        XCTAssertTrue(element(app, AXID.Settings.tsa).waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, AXID.Settings.language).exists)
        selectTab(window, "Карта")
        XCTAssertTrue(element(app, AXID.Settings.driverPath).waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, AXID.Settings.tsa).exists)
        screenshot(window, "card-tab")
    }

    func testDefaults() {
        let app = launch(tsa: nil)
        let window = openSettings(app)

        // General.
        let language = element(app, AXID.Settings.language)
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        XCTAssertEqual(language.value as? String, "Как в системе")
        let location = element(app, AXID.Settings.saveLocation)
        XCTAssertTrue(location.waitForExistence(timeout: 5))
        XCTAssertTrue(location.radioButtons["Рядом с оригиналом"].exists)
        XCTAssertTrue(location.radioButtons["Спрашивать каждый раз"].exists)
        XCTAssertTrue(isOn(location.radioButtons["Рядом с оригиналом"]), "default save location")
        XCTAssertFalse(isOn(location.radioButtons["Спрашивать каждый раз"]))
        XCTAssertEqual(fieldValue(element(app, AXID.Settings.suffix)), "-signed")
        XCTAssertFalse(element(app, AXID.Settings.restartNote).exists)
        XCTAssertFalse(element(app, AXID.Settings.suffixError).exists)
        screenshot(window, "general-tab")

        // Signing.
        selectTab(window, "Подпись")
        let tsa = element(app, AXID.Settings.tsa)
        XCTAssertTrue(tsa.waitForExistence(timeout: 5))
        XCTAssertEqual(fieldValue(tsa), "http://tsp.pki.gov.md/moldsign2/")
        XCTAssertFalse(element(app, AXID.Settings.tsaError).exists)
        XCTAssertTrue(isOn(element(app, AXID.Settings.ocsp)), "OCSP is off by default")
        XCTAssertTrue(isOn(element(app, AXID.Settings.crl)), "CRL is off by default")
        let policy = element(app, AXID.Settings.tsaPolicy)
        XCTAssertTrue(policy.waitForExistence(timeout: 5))
        XCTAssertTrue(isOn(policy.radioButtons["Спросить"]), "default timestamp failure policy")
        XCTAssertFalse(isOn(policy.radioButtons["Подписывать без метки (с предупреждением)"]))
        screenshot(window, "signing-tab")
    }

    func testSuffixValidation() {
        let app = launch(open: document("multipage", as: "multi"))
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open")
        let output = element(app, AXID.Inspector.output)
        XCTAssertTrue(waitUntil { output.exists && output.label.contains("multi-signed.pdf") }, "output line '\(output.label)'")

        let window = openSettings(app)
        let suffix = element(app, AXID.Settings.suffix)
        replaceText(app, suffix, with: "")
        let error = element(app, AXID.Settings.suffixError)
        XCTAssertTrue(error.waitForExistence(timeout: 5), "no error for an empty suffix")
        XCTAssertEqual(error.label, "Суффикс не может быть пустым и содержать «/» или «:».")
        screenshot(window, "suffix-error")
        // The document window keeps the last valid value.
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(output.label.contains("Сохранится рядом: multi-signed.pdf"), "output line '\(output.label)'")

        // «/» is not allowed either.
        replaceText(app, suffix, with: "a/b")
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(output.label.contains("multi-signed.pdf"), "output line '\(output.label)'")

        // A valid value is saved (trimmed) and the error goes away.
        replaceText(app, suffix, with: " -ok ")
        XCTAssertTrue(error.waitForNonExistence(timeout: 5), "the error stayed after a valid value")
        XCTAssertTrue(waitUntil { output.label.contains("multi-ok.pdf") }, "output line '\(output.label)'")
    }

    func testTSAChangeShowsInSheet() throws {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "tsa"))
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open")
        let window = openSettings(app)
        selectTab(window, "Подпись")
        let tsa = element(app, AXID.Settings.tsa)

        // An invalid address shows the error and is not saved.
        replaceText(app, tsa, with: "tsp.example.org")
        let error = element(app, AXID.Settings.tsaError)
        XCTAssertTrue(error.waitForExistence(timeout: 5), "no error for an address without a scheme")
        XCTAssertEqual(error.label, "Нужен адрес вида http://… или https://…")
        screenshot(window, "tsa-error")

        replaceText(app, tsa, with: "http://localhost:18083/")
        XCTAssertTrue(error.waitForNonExistence(timeout: 5))

        let sheet = openSheet(app)
        XCTAssertTrue(sheet.contains("localhost"), "summary '\(sheet)'")
        XCTAssertFalse(sheet.contains("127.0.0.1"), "summary '\(sheet)'")
    }

    func testLTVTogglesChangeStages() throws {
        requireTestEnv()
        // The timestamp server never answers, so the steps stay on screen while the timestamp step waits for the
        // client's deadline (a successful signing leaves the sheet in a moment).
        let silent = try XCTUnwrap(SilentServer(), "no silent TCP listener")
        defer { silent.close() }
        let app = launch(open: document("multipage", as: "ltv"), tsa: "http://127.0.0.1:\(silent.port)")
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open")

        // Both switches on: the revocation step is announced.
        _ = openSheet(app)
        var steps = signAndReadSteps(app)
        XCTAssertTrue(steps.contains("Проверка статуса сертификата… — ожидает"), "steps '\(steps)'")
        app.buttons[AXID.Sheet.cancel].click()
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForNonExistence(timeout: 5), "the sheet stayed open")

        // Both off: the step is gone, the others stay.
        let window = openSettings(app)
        selectTab(window, "Подпись")
        let ocsp = element(app, AXID.Settings.ocsp)
        let crl = element(app, AXID.Settings.crl)
        XCTAssertTrue(ocsp.waitForExistence(timeout: 5))
        ocsp.click()
        crl.click()
        XCTAssertTrue(waitUntil { !self.isOn(ocsp) && !self.isOn(crl) }, "the toggles did not switch off")
        screenshot(window, "signing-tab-ltv-off")

        _ = openSheet(app)
        steps = signAndReadSteps(app)
        XCTAssertTrue(steps.contains("Подпись картой…"), "steps '\(steps)'")
        XCTAssertTrue(steps.contains("Метка времени…"), "steps '\(steps)'")
        XCTAssertFalse(steps.contains("Проверка статуса сертификата"), "steps '\(steps)'")
        app.buttons[AXID.Sheet.cancel].click()
        XCTAssertFalse(FileManager.default.fileExists(atPath: runDir.appendingPathComponent("docs/ltv-signed.pdf").path))
    }

    func testCardTabShowsOverride() {
        let app = launch()
        let window = openSettings(app)
        selectTab(window, "Карта")
        let path = element(app, AXID.Settings.driverPath)
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        XCTAssertTrue(path.label.contains(Self.softHSM), "driver path '\(path.label)'")
        XCTAssertTrue(path.label.contains("переопределено для тестов"), "driver path '\(path.label)'")
        XCTAssertTrue(app.buttons[AXID.Settings.chooseDriver].exists)
        XCTAssertFalse(app.buttons[AXID.Settings.chooseDriver].isEnabled, "«Выбрать…» is enabled under the override")
        XCTAssertFalse(app.buttons[AXID.Settings.autoDriver].isEnabled, "«Автоматически» is enabled under the override")
        let state = element(app, AXID.Settings.cardState)
        XCTAssertTrue(waitUntil(timeout: 15) { state.exists && state.label.contains("MDSignTest") }, "card state '\(state.label)'")
        let pinState = element(app, AXID.Settings.pinState)
        XCTAssertTrue(pinState.waitForExistence(timeout: 5))
        XCTAssertTrue(pinState.label.contains("не заблокирован"), "PIN state '\(pinState.label)'")
        XCTAssertFalse(pinState.label.contains("в порядке"))
        let line = element(app, AXID.Settings.cardLine)
        XCTAssertTrue(waitUntil { line.exists && line.label.hasPrefix("Карта: Ion Popescu") }, "card line '\(line.label)'")
        screenshot(window, "card-tab-override")
    }

    func testCardTabWithoutDriver() {
        let app = launch(library: "none")
        let window = openSettings(app)
        selectTab(window, "Карта")
        let path = element(app, AXID.Settings.driverPath)
        XCTAssertTrue(path.waitForExistence(timeout: 5))
        XCTAssertTrue(path.label.contains("не найден"), "driver state '\(path.label)'")
        XCTAssertTrue(path.label.contains("переопределено для тестов"), "driver state '\(path.label)'")
        let line = element(app, AXID.Settings.cardLine)
        XCTAssertTrue(waitUntil { line.exists && line.label.hasPrefix("Не найден драйвер карты") }, "card line '\(line.label)'")
        XCTAssertFalse(app.buttons[AXID.Settings.chooseDriver].isEnabled)
        screenshot(window, "card-tab-no-driver")
    }

    func testLanguageChoicePersists() {
        // The choice writes AppleLanguages into the app's own defaults domain, which the real MDSign shares: a reset
        // launch puts it back, even when an assertion below fails.
        addTeardownBlock { [self] in launch().terminate() }
        let app = launch()
        let window = openSettings(app)
        let language = element(app, AXID.Settings.language)
        XCTAssertTrue(language.waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, AXID.Settings.restartNote).exists)
        language.click()
        language.menuItems["Română"].click()
        let note = element(app, AXID.Settings.restartNote)
        XCTAssertTrue(note.waitForExistence(timeout: 5), "no restart note")
        XCTAssertEqual(note.label, "Язык изменится после перезапуска MDSign")
        XCTAssertEqual(language.value as? String, "Română")
        screenshot(window, "language-restart-note")
        app.terminate()

        // The choice survives the restart (the launch argument keeps the interface Russian for the test).
        let again = launch(reset: false)
        _ = openSettings(again)
        let restored = element(again, AXID.Settings.language)
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        XCTAssertEqual(restored.value as? String, "Română")
        again.terminate()
    }

    /// Window-only captures of every tab in both appearances, for the review.
    func testTabScreenshots() {
        for dark in [false, true] {
            let app = launch(dark: dark)
            let window = openSettings(app)
            XCTAssertTrue(element(app, AXID.Settings.language).waitForExistence(timeout: 5))
            screenshot(window, "general-\(dark ? "dark" : "light")")
            selectTab(window, "Подпись")
            XCTAssertTrue(element(app, AXID.Settings.tsa).waitForExistence(timeout: 5))
            screenshot(window, "signing-\(dark ? "dark" : "light")")
            selectTab(window, "Карта")
            let state = element(app, AXID.Settings.cardState)
            XCTAssertTrue(waitUntil(timeout: 15) { state.exists && state.label.contains("MDSignTest") })
            screenshot(window, "card-\(dark ? "dark" : "light")")
            app.terminate()
        }
    }

    // MARK: Helpers

    /// Enters the SoftHSM test token's PIN, signs, and returns the steps' label while the timestamp step runs; then waits
    /// for the timestamp-failure choice, so the sheet can be cancelled.
    private func signAndReadSteps(_ app: XCUIApplication, line: UInt = #line) -> String {
        let pin = element(app, AXID.Sheet.pin)
        pin.click()
        pin.typeText("1234")
        app.buttons[AXID.Sheet.sign].click()
        let progress = element(app, AXID.Sheet.progress)
        XCTAssertTrue(waitUntil(timeout: 15) { progress.exists && progress.label.contains("Метка времени… — идёт") },
                      "steps are '\(progress.exists ? progress.label : "absent")'", line: line)
        let steps = progress.label
        XCTAssertTrue(app.buttons[AXID.Sheet.retry].waitForExistence(timeout: 30), "no timestamp-failure choice", line: line)
        return steps
    }

    /// Opens the signing sheet from the toolbar; returns the summary's label.
    private func openSheet(_ app: XCUIApplication, line: UInt = #line) -> String {
        // The document window comes back to the front over the Settings window.
        let button = app.buttons[AXID.Doc.sign]
        XCTAssertTrue(waitUntil(timeout: 15) { button.exists && button.isEnabled }, "«Подписать…» is not enabled", line: line)
        button.click()
        let summary = element(app, AXID.Sheet.summary)
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "the sheet did not open", line: line)
        XCTAssertTrue(element(app, AXID.Sheet.pin).waitForExistence(timeout: 10), "no PIN field", line: line)
        return summary.label
    }
}
