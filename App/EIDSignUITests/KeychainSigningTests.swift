import XCTest

/// Signing with a certificate from the macOS Keychain. Texts are the Russian ones (the tests launch in ru).
/// Keychain safety: each test makes its own keychain file in $TMPDIR (`temporaryKeychain`) and the app reads only that
/// one. Card safety: the card driver is SoftHSM with no token, so there is no card at all.
@MainActor final class KeychainSigningTests: EIDSignUITestCase {
    /// signer-rsa.p12: the test PKI's RSA signer, issued by the test sub-CA (the local OCSP server answers for it).
    private static let keychainSigner = "Ion Popescu Ș"
    private static let keychainIssuer = "MDSign Test Sub CA"
    /// codesign-only.p12: a self-signed certificate meant only for code signing, hidden unless "show all" is on.
    private static let codeSigningName = "eIDSign Test Code Signing"

    /// No card, a keychain identity: it is never chosen by itself, so the inspector asks for the card and offers the
    /// picker; once the certificate is picked the inspector names it, the sheet has no PIN field, and signing makes
    /// the file.
    func testKeychainCertificateSignsWithoutCard() throws {
        requireTestEnv()
        let keychain = try temporaryKeychain(importing: "signer-rsa")
        let app = launch(open: document("multipage", as: "keychain"), softHSMConf: emptySoftHSMConf(), keychain: keychain)
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open")
        let picker = element(app, AXID.Inspector.identityPicker)
        XCTAssertTrue(picker.waitForExistence(timeout: 15), "no signer picker with a keychain identity")
        waitForLabel(app, AXID.Inspector.signer, contains: "Вставьте карту в ридер")
        XCTAssertFalse(element(app, AXID.Inspector.signer).label.contains(Self.keychainSigner),
                       "the keychain certificate was chosen without the person picking it")
        XCTAssertFalse(app.buttons[AXID.Doc.sign].isEnabled, "«Подписать…» is enabled with no signer")

        picker.click()
        let item = picker.menuItems[Self.keychainSigner]
        XCTAssertTrue(item.waitForExistence(timeout: 5),
                      "no '\(Self.keychainSigner)' in \(picker.menuItems.allElementsBoundByIndex.map(\.title))")
        item.click()
        waitForLabel(app, AXID.Inspector.signer, contains: Self.keychainSigner)
        waitForLabel(app, AXID.Inspector.signer, contains: Self.keychainIssuer)
        XCTAssertTrue(waitUntil(timeout: 15) { app.buttons[AXID.Doc.sign].isEnabled }, "«Подписать…» stayed disabled")
        attachScreenshot(app, "keychain-inspector")

        app.buttons[AXID.Doc.sign].click()
        let summary = element(app, AXID.Sheet.summary)
        XCTAssertTrue(summary.waitForExistence(timeout: 10), "the sheet did not open")
        XCTAssertTrue(summary.label.contains(Self.keychainSigner), "summary '\(summary.label)'")
        let note = element(app, AXID.Sheet.keychainNote)
        XCTAssertTrue(note.waitForExistence(timeout: 10), "no keychain note in the sheet")
        XCTAssertEqual(note.label, "macOS может попросить пароль связки ключей.")
        XCTAssertFalse(element(app, AXID.Sheet.pin).exists, "the sheet shows a PIN field for a keychain certificate")
        XCTAssertFalse(element(app, AXID.Sheet.pinNote).exists, "the sheet shows the PIN note for a keychain certificate")
        let sign = app.buttons[AXID.Sheet.sign]
        XCTAssertTrue(waitUntil { sign.isEnabled }, "«Подписать» stayed disabled")
        attachScreenshot(app, "keychain-sheet")
        sign.click()

        XCTAssertTrue(app.windows["keychain-signed.pdf"].waitForExistence(timeout: 60), "the signed document did not open")
        waitForLabel(app, AXID.Result.banner, contains: "Подписано · Сохранено как keychain-signed.pdf")
        waitForLabel(app, AXID.Inspector.signatures, contains: Self.keychainSigner)
        attachScreenshot(app, "keychain-result")
        let signed = runDir.appendingPathComponent("docs/keychain-signed.pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: signed.path), "no \(signed.path)")
    }

    /// A code-signing certificate is hidden until Settings → Signing → "Show all keychain certificates" is on.
    func testShowAllKeychainToggle() throws {
        let keychain = try temporaryKeychain(importing: "codesign-only")
        let app = launch(open: document("multipage", as: "toggle"), softHSMConf: emptySoftHSMConf(), keychain: keychain)
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open")
        waitForLabel(app, AXID.Inspector.signer, contains: "Вставьте карту в ридер")
        XCTAssertFalse(element(app, AXID.Inspector.identityPicker).exists, "a picker for a hidden certificate")
        XCTAssertFalse(element(app, AXID.Inspector.signer).label.contains(Self.codeSigningName))

        let settings = openSettings(app)
        let tab = settings.toolbars.buttons["Подпись"]
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "no tab «Подпись»")
        tab.click()
        let toggle = element(app, AXID.Settings.showAllKeychain)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "no «show all keychain certificates» switch")
        let title = "Показывать все сертификаты из связки ключей"
        // A grouped form draws the toggle as a switch with its title as a text of its own.
        XCTAssertTrue(toggle.label == title || settings.staticTexts[title].exists, "no «\(title)» next to the switch")
        XCTAssertFalse(isOn(toggle), "«show all» is on by default")
        attachScreenshot(app, "keychain-settings")
        toggle.click()
        XCTAssertTrue(waitUntil { self.isOn(toggle) }, "the switch did not turn on")

        // Shown, but never chosen by itself: it is in the picker, and the signer line still asks for the card.
        let picker = element(app, AXID.Inspector.identityPicker)
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "no signer picker once the certificate is shown")
        XCTAssertFalse(element(app, AXID.Inspector.signer).label.contains(Self.codeSigningName),
                       "the shown certificate was chosen without the person picking it")
        picker.click()
        let item = picker.menuItems[Self.codeSigningName]
        XCTAssertTrue(item.waitForExistence(timeout: 5),
                      "no '\(Self.codeSigningName)' in \(picker.menuItems.allElementsBoundByIndex.map(\.title))")
        item.click()
        waitForLabel(app, AXID.Inspector.signer, contains: Self.codeSigningName)
    }

    // MARK: Helpers

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Settings open through the app menu: typeKey can't send ⌘, on the Russian layout.
    private func openSettings(_ app: XCUIApplication) -> XCUIElement {
        app.menuBars.menuBarItems["eIDSign"].click()
        let item = app.menuBars.menuItems["Настройки…"]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no «Настройки…» in the app menu")
        item.click()
        let window = app.windows[AXID.Settings.window]
        XCTAssertTrue(window.waitForExistence(timeout: 10), "the Settings window did not open")
        return window
    }

    private func isOn(_ box: XCUIElement) -> Bool {
        if let number = box.value as? NSNumber { return number.intValue == 1 }
        return (box.value as? String) == "1"
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    private func waitForLabel(_ app: XCUIApplication, _ id: String, contains text: String, timeout: TimeInterval = 15,
                              line: UInt = #line) {
        let item = element(app, id)
        XCTAssertTrue(waitUntil(timeout: timeout) { item.exists && item.label.contains(text) },
                      "\(id) is '\(item.exists ? item.label : "absent")', expected it to contain '\(text)'", line: line)
    }
}
