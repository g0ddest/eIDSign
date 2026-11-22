import CryptoKit
import Darwin
import XCTest

/// The «Подписать» sheet, its progress and in-sheet errors, and the result mode of the document window (spec UI §3–4).
/// Texts are the Russian ones (the tests launch in ru). Card safety: SoftHSM only, and «1234» is the SoftHSM test
/// token's PIN. A test that enters a wrong PIN works on a copy of the token, so the shared token's flags stay clean.
@MainActor final class SigningTests: MDSignUITestCase {
    private static let pin = "1234"

    // MARK: Tests

    func testSignGoldenPath() throws {
        requireTestEnv()
        let original = document("multipage", as: "golden")
        let originalHash = try sha256(original)
        let app = launch(open: original)
        let window = app.windows["golden.pdf"]
        XCTAssertTrue(window.waitForExistence(timeout: 15), "document window did not open")
        waitForDocument(app)
        let frame = window.frame

        // «Подпись → Подписать…» (⌘↩): typeKey can't send it on the Russian layout, so the menu item is clicked.
        openSheetFromMenu(app)
        assertVisible(app, AXID.Sheet.summary, minHeight: 40)
        let summary = element(app, AXID.Sheet.summary).label
        for text in ["Ion Popescu Ș", "стр. 5, видимая", "127.0.0.1", "golden-signed.pdf"] {
            XCTAssertTrue(summary.contains(text), "summary '\(summary)' lacks '\(text)'")
        }
        XCTAssertEqual(element(app, AXID.Sheet.title).label, "Подписать «golden.pdf»")
        assertVisible(app, AXID.Sheet.pinNote)
        XCTAssertEqual(element(app, AXID.Sheet.pinNote).label, "PIN никуда не сохраняется.")
        XCTAssertFalse(element(app, AXID.Sheet.hint).exists, "a normal hint shows no attempts warning")
        let pin = element(app, AXID.Sheet.pin)
        assertVisible(app, AXID.Sheet.pin)
        XCTAssertTrue(waitUntil { self.hasFocus(pin) }, "the PIN field is not focused")
        XCTAssertFalse(app.buttons[AXID.Sheet.sign].isEnabled, "«Подписать» is enabled without a PIN")
        attachScreenshot(app, "sheet-normal")

        pin.typeText(Self.pin)
        XCTAssertTrue(app.buttons[AXID.Sheet.sign].isEnabled)
        app.buttons[AXID.Sheet.sign].click()

        // The window switches to the signed file, in the same place.
        let signed = app.windows["golden-signed.pdf"]
        XCTAssertTrue(signed.waitForExistence(timeout: 60), "the signed document did not open")
        XCTAssertTrue(window.waitForNonExistence(timeout: 10), "the original's window stayed open")
        XCTAssertTrue(waitUntil { abs(signed.frame.minX - frame.minX) <= 2 && abs(signed.frame.minY - frame.minY) <= 2 },
                      "signed window \(signed.frame), original was \(frame)")
        XCTAssertLessThanOrEqual(abs(signed.frame.width - frame.width), 2)
        XCTAssertLessThanOrEqual(abs(signed.frame.height - frame.height), 2)

        // Green banner (L1), only the signatures on the right, no stamp overlay, «Подписать…» unavailable.
        assertVisible(app, AXID.Result.banner, minHeight: 30)
        let banner = element(app, AXID.Result.banner).label
        XCTAssertTrue(banner.contains("✓ Подписано · Сохранено как golden-signed.pdf"), "banner '\(banner)'")
        XCTAssertTrue(banner.contains("подпись с меткой времени и долгосрочной проверкой"), "banner '\(banner)'")
        assertVisible(app, AXID.Result.reveal)
        XCTAssertEqual(app.buttons[AXID.Result.reveal].label, "Показать в Finder")
        assertVisible(app, AXID.Result.signAnother)
        XCTAssertEqual(app.buttons[AXID.Result.signAnother].label, "Подписать другой…")
        waitForLabel(app, AXID.Inspector.signatures, contains: "Ion Popescu Ș")
        XCTAssertFalse(element(app, AXID.Inspector.visibility).exists, "the signing inspector is still shown")
        XCTAssertFalse(element(app, AXID.Inspector.signer).exists)
        XCTAssertFalse(element(app, AXID.Doc.stamp).exists, "the stamp overlay is still shown")
        XCTAssertFalse(element(app, AXID.Result.rotatedNote).exists)
        XCTAssertFalse(app.buttons[AXID.Doc.sign].isEnabled, "«Подписать…» is enabled in result mode")
        attachScreenshot(app, "result-green")
        XCTAssertFalse(signMenuItem(app).isEnabled, "«Подписать…» menu item is enabled in result mode")
        app.typeKey(.escape, modifierFlags: [])

        // The signed copy is next to the original; the original is byte-for-byte the same.
        let signedFile = runDir.appendingPathComponent("docs/golden-signed.pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: signedFile.path), "no \(signedFile.path)")
        XCTAssertEqual(try sha256(original), originalHash, "the original changed")
    }

    /// Ruling A47 (T18): «Добавить подпись» leaves result mode in the signed file's window; the new stamp avoids the first.
    func testAddSecondSignature() throws {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "twice"))
        waitForDocument(app)
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 15), "no stamp")
        let first = stampValue(app)
        openSheet(app)
        signWithPIN(app)

        let signed = app.windows["twice-signed.pdf"]
        XCTAssertTrue(signed.waitForExistence(timeout: 60), "the signed document did not open")
        waitForLabel(app, AXID.Result.banner, contains: "✓ Подписано · Сохранено как twice-signed.pdf")
        assertVisible(app, AXID.Result.addSignature)
        XCTAssertEqual(app.buttons[AXID.Result.addSignature].label, "Добавить подпись")
        XCTAssertFalse(app.buttons[AXID.Doc.sign].isEnabled, "«Подписать…» is enabled in result mode")
        attachScreenshot(app, "t18-result-add-signature")

        app.buttons[AXID.Result.addSignature].click()
        XCTAssertTrue(element(app, AXID.Result.banner).waitForNonExistence(timeout: 10), "the result banner stayed")
        XCTAssertFalse(element(app, AXID.Result.addSignature).exists)
        XCTAssertTrue(waitUntil(timeout: 15) { app.buttons[AXID.Doc.sign].isEnabled }, "«Подписать…» stayed disabled")
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 10), "the stamp did not come back")
        XCTAssertTrue(element(app, AXID.Inspector.visibility).exists, "the signing inspector did not come back")
        waitForLabel(app, AXID.Inspector.signatures, contains: "Ion Popescu Ș")
        waitForLabel(app, AXID.Doc.signaturesHint, contains: "В документе уже 1 подпись")
        let second = stampValue(app)
        XCTAssertEqual(second.page, first.page)
        let firstRect = CGRect(x: first.x, y: first.y, width: first.w, height: first.h)
        let secondRect = CGRect(x: second.x, y: second.y, width: second.w, height: second.h)
        XCTAssertFalse(firstRect.intersects(secondRect), "the new stamp \(secondRect) covers the first \(firstRect)")
        attachScreenshot(app, "t18-second-stamp-placed")

        openSheet(app)
        XCTAssertTrue(element(app, AXID.Sheet.summary).label.contains("twice-signed-signed.pdf"))
        signWithPIN(app)
        let twice = app.windows["twice-signed-signed.pdf"]
        XCTAssertTrue(twice.waitForExistence(timeout: 60), "the twice-signed document did not open")
        XCTAssertTrue(signed.waitForNonExistence(timeout: 10), "the first result's window stayed open")
        waitForLabel(app, AXID.Result.banner, contains: "✓ Подписано · Сохранено как twice-signed-signed.pdf")
        let banner = element(app, AXID.Result.banner).label
        XCTAssertTrue(banner.contains("подпись с меткой времени и долгосрочной проверкой"), "banner '\(banner)'")
        waitForLabel(app, AXID.Inspector.signatures, contains: "Ion Popescu Ș")
        let lines = element(app, AXID.Inspector.signatures).label.split(separator: "\n")
        XCTAssertEqual(lines.count, 2, "signatures '\(lines)'")
        XCTAssertTrue(lines.allSatisfy { $0.contains("Ion Popescu Ș") }, "signatures '\(lines)'")
        attachScreenshot(app, "t18-two-signatures-result")
        XCTAssertTrue(fileExists("docs/twice-signed-signed.pdf"))
    }

    /// After «Добавить подпись» the stamp overlay follows the session by itself (no scrolling, no resizing): a template
    /// switch reshapes it, «Невидимая» hides it and «Видимая» brings it back in the same place.
    func testOverlayFollowsTheSessionAfterAddSignature() {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "follow"))
        waitForDocument(app)
        openSheet(app)
        signWithPIN(app)
        XCTAssertTrue(app.windows["follow-signed.pdf"].waitForExistence(timeout: 60), "the signed document did not open")
        assertVisible(app, AXID.Result.addSignature)
        app.buttons[AXID.Result.addSignature].click()
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 10), "the stamp did not come back")
        XCTAssertTrue(waitUntil { self.element(app, AXID.Doc.stamp).label.hasPrefix("Digitally signed by") },
                      "stamp is '\(element(app, AXID.Doc.stamp).label)'")
        let before = stampValue(app)

        // MoldSign (196 × 56) → «Semnat electronic de» (200 × 70): same width and centre, taller.
        let ro = element(app, AXID.Inspector.template(1))
        XCTAssertTrue(ro.waitForExistence(timeout: 10), "no gallery")
        ro.click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Doc.stamp).label.hasPrefix("Semnat electronic de") },
                      "stamp is '\(element(app, AXID.Doc.stamp).label)'")
        XCTAssertTrue(waitUntil { self.stampValue(app).h > before.h }, "stamp \(stampValue(app)), before \(before)")
        let switched = stampValue(app)
        XCTAssertEqual(switched.page, before.page)
        XCTAssertEqual(switched.w, before.w)
        XCTAssertLessThanOrEqual(abs((switched.x + switched.w / 2) - (before.x + before.w / 2)), 1)

        let visibility = element(app, AXID.Inspector.visibility)
        visibility.radioButtons["Невидимая"].click()
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForNonExistence(timeout: 5), "the stamp stayed for «Невидимая»")
        visibility.radioButtons["Видимая"].click()
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 5), "the stamp did not come back")
        let back = stampValue(app)
        XCTAssertEqual([back.page, back.x, back.y, back.w, back.h],
                       [switched.page, switched.x, switched.y, switched.w, switched.h])
    }

    /// «Добавить подпись» describes the file as it is on disk now: here it was replaced after the window read it.
    func testAddSignatureReadsTheFileAsItIsNow() throws {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "replaced"))
        waitForDocument(app)
        openSheet(app)
        signWithPIN(app)
        XCTAssertTrue(app.windows["replaced-signed.pdf"].waitForExistence(timeout: 60), "the signed document did not open")
        assertVisible(app, AXID.Result.addSignature)
        XCTAssertEqual(element(app, AXID.Doc.pageIndicator).label, "стр. 5 из 5")

        // Another signed PDF (one page, pyHanko's stamp at 40,600 – 240,660) takes the file's place.
        let signedFile = runDir.appendingPathComponent("docs/replaced-signed.pdf")
        try FileManager.default.removeItem(at: signedFile)
        try FileManager.default.copyItem(
            at: Self.repo.appendingPathComponent("Tests/MDSignCoreTests/Fixtures/pdf/already-signed.pdf"), to: signedFile)
        app.buttons[AXID.Result.addSignature].click()

        XCTAssertTrue(element(app, AXID.Result.banner).waitForNonExistence(timeout: 10), "the result banner stayed")
        XCTAssertTrue(waitUntil { self.element(app, AXID.Doc.pageIndicator).label == "стр. 1 из 1" },
                      "page indicator '\(element(app, AXID.Doc.pageIndicator).label)'")
        XCTAssertTrue(waitUntil(timeout: 15) { app.buttons[AXID.Doc.sign].isEnabled }, "«Подписать…» stayed disabled")
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 10), "the stamp did not come back")
        // The page view scrolled to the new stamp: it lies inside the stage.
        XCTAssertTrue(waitUntil { self.element(app, AXID.Doc.stage).frame.contains(self.element(app, AXID.Doc.stamp).frame) },
                      "the stamp \(element(app, AXID.Doc.stamp).frame) is outside the page view \(element(app, AXID.Doc.stage).frame)")
        waitForLabel(app, AXID.Inspector.signatures, contains: "Ion Popescu Ș")
        let stamp = stampValue(app)
        XCTAssertEqual(stamp.page, 1)
        XCTAssertFalse(CGRect(x: stamp.x, y: stamp.y, width: stamp.w, height: stamp.h)
                        .intersects(CGRect(x: 40, y: 600, width: 200, height: 60)), "stamp \(stamp)")
        XCTAssertEqual(app.descendants(matching: .any)[AXID.Doc.thumbnail(page: 2)].exists, false, "old thumbnails stayed")
    }

    func testWrongPINKeepsSheet() throws {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "wrong"), softHSMConf: try copiedSoftHSMConf())
        waitForDocument(app)
        openSheet(app)
        let pin = element(app, AXID.Sheet.pin)
        XCTAssertTrue(waitUntil { self.hasFocus(pin) }, "the PIN field is not focused")
        pin.typeText("0000")
        app.buttons[AXID.Sheet.sign].click()

        waitForLabel(app, AXID.Sheet.message, contains: "Неверный PIN", timeout: 30)
        assertVisible(app, AXID.Sheet.message, minHeight: 30)
        let message = element(app, AXID.Sheet.message).label
        // G1: a wrong PIN never reassures; it always carries the caution sentence.
        XCTAssertTrue(message.contains("«Отмена»") || message.contains("карта блокирует PIN"), "message '\(message)'")
        XCTAssertTrue(element(app, AXID.Sheet.summary).exists, "the sheet closed")
        XCTAssertTrue(pin.exists, "no PIN field after a wrong PIN")
        XCTAssertEqual(fieldText(pin), "", "the PIN field was not cleared")
        XCTAssertTrue(waitUntil { self.hasFocus(pin) }, "the PIN field is not focused after the error")
        XCTAssertFalse(fileExists("docs/wrong-signed.pdf"))
        attachScreenshot(app, "sheet-wrong-pin")

        pin.typeText(Self.pin)
        app.buttons[AXID.Sheet.sign].click()
        XCTAssertTrue(app.windows["wrong-signed.pdf"].waitForExistence(timeout: 60), "the signed document did not open")
        assertVisible(app, AXID.Result.banner, minHeight: 30)
    }

    func testFinalTryWarning() {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "final"), tokenFlags: "0x20000")
        waitForDocument(app)
        openSheet(app)
        waitForLabel(app, AXID.Sheet.hint, contains: "Последняя попытка: неверный PIN заблокирует карту")
        assertVisible(app, AXID.Sheet.hint, minHeight: 30)
        let hint = element(app, AXID.Sheet.hint).label
        XCTAssertTrue(hint.contains("«Отмена»"), "hint '\(hint)'")   // G1
        // Q2: the field is not focused and «Подписать» is not the default button.
        let pin = element(app, AXID.Sheet.pin)
        assertVisible(app, AXID.Sheet.pin)
        XCTAssertFalse(hasFocus(pin), "the PIN field is focused on the last attempt")
        attachScreenshot(app, "sheet-final-try")

        pin.click()
        pin.typeText(Self.pin)
        XCTAssertTrue(app.buttons[AXID.Sheet.sign].isEnabled)
        app.typeKey(.return, modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        XCTAssertTrue(pin.exists, "Return left the PIN entry")
        XCTAssertFalse(element(app, AXID.Sheet.progress).exists, "Return started signing")
        XCTAssertFalse(fileExists("docs/final-signed.pdf"), "Return signed on the last attempt")
        app.buttons[AXID.Sheet.cancel].click()
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForNonExistence(timeout: 5), "the sheet stayed open")
    }

    func testCountLowWarning() {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "low"), tokenFlags: "0x10000")
        waitForDocument(app)
        openSheet(app)
        waitForLabel(app, AXID.Sheet.hint, contains: "Осталось мало попыток")
        assertVisible(app, AXID.Sheet.hint, minHeight: 30)
        XCTAssertTrue(element(app, AXID.Sheet.hint).label.contains("«Отмена»"))   // G1
        assertVisible(app, AXID.Sheet.pinNote)
        XCTAssertTrue(waitUntil { self.hasFocus(self.element(app, AXID.Sheet.pin)) }, "the PIN field is not focused")
        attachScreenshot(app, "sheet-count-low")
    }

    /// Ruling A41: a PIN blocked before signing is a blocker (no sheet); one that blocks between the click and the sheet's
    /// card check gives the locked sheet (P4).
    func testLockedCardHasNoPINField() {
        requireTestEnv()
        // 1. A blocked PIN known before signing: «Подписать…» is unavailable, the inspector says why (§3.1), no sheet.
        let app = launch(open: document("multipage", as: "locked"), tokenFlags: "0x40000")
        waitForDocument(app, signable: false)
        waitForLabel(app, AXID.Inspector.blocker, contains: "PIN заблокирован, разблокировка — в ASP")
        XCTAssertFalse(app.buttons[AXID.Doc.sign].isEnabled)
        XCTAssertFalse(signMenuItem(app).isEnabled)
        app.typeKey(.escape, modifierFlags: [])
        app.buttons[AXID.Doc.sign].click()
        XCTAssertFalse(element(app, AXID.Sheet.summary).waitForExistence(timeout: 2), "a sheet opened for a blocked PIN")
        app.terminate()

        // 2. The PIN blocks between the click and the sheet's card check. SoftHSM can't block a PIN, so the DEBUG-only
        // MDSIGN_SHEET_TOKEN_FLAGS_OR shows the block to the sheet's check only: no PIN field, the spec's text, «Закрыть».
        let second = launch(open: document("multipage", as: "locked-later"),
                            environment: ["MDSIGN_SHEET_TOKEN_FLAGS_OR": "0x40000"])
        waitForDocument(second)
        clickSign(second)
        waitForLabel(second, AXID.Sheet.message, contains: "PIN заблокирован, разблокировка — в ASP")
        assertVisible(second, AXID.Sheet.message, minHeight: 20)
        XCTAssertFalse(element(second, AXID.Sheet.pin).exists, "a PIN field for a blocked PIN")
        XCTAssertFalse(second.buttons[AXID.Sheet.sign].exists)
        XCTAssertFalse(second.buttons[AXID.Sheet.cancel].exists)
        assertVisible(second, AXID.Sheet.close)
        XCTAssertEqual(second.buttons[AXID.Sheet.close].label, "Закрыть")
        attachScreenshot(second, "sheet-locked")
        second.buttons[AXID.Sheet.close].click()
        XCTAssertTrue(element(second, AXID.Sheet.summary).waitForNonExistence(timeout: 5), "the sheet stayed open")
        XCTAssertFalse(fileExists("docs/locked-later-signed.pdf"))
    }

    func testTimestampFailureContinueWithout() {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "nots"), tsa: "http://127.0.0.1:18099")
        waitForDocument(app)
        openSheet(app)
        signWithPIN(app)
        XCTAssertTrue(app.buttons[AXID.Sheet.retry].waitForExistence(timeout: 30), "no timestamp-failure choice")
        assertVisible(app, AXID.Sheet.retry)
        assertVisible(app, AXID.Sheet.continueWithout)
        XCTAssertEqual(app.buttons[AXID.Sheet.retry].label, "Повторить")
        XCTAssertEqual(app.buttons[AXID.Sheet.continueWithout].label, "Сохранить без метки времени")
        XCTAssertFalse(element(app, AXID.Sheet.pin).exists, "the PIN is asked again")
        waitForLabel(app, AXID.Sheet.message, contains: "Сервер меток времени недоступен")
        XCTAssertTrue(element(app, AXID.Sheet.message).label.contains("PIN больше не нужен"))
        assertVisible(app, AXID.Sheet.details)
        XCTAssertTrue(element(app, AXID.Sheet.details).label.hasPrefix("127.0.0.1"))
        attachScreenshot(app, "sheet-timestamp-failed")
        // The card has signed: Escape doesn't discard that signature.
        app.typeKey(.escape, modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(app.buttons[AXID.Sheet.continueWithout].exists, "Escape closed the timestamp-failure choice")

        app.buttons[AXID.Sheet.continueWithout].click()
        XCTAssertTrue(app.windows["nots-signed.pdf"].waitForExistence(timeout: 60), "the signed document did not open")
        waitForLabel(app, AXID.Result.banner, contains: "Подписано без метки времени · Сохранено как nots-signed.pdf")
        assertVisible(app, AXID.Result.banner, minHeight: 30)
        attachScreenshot(app, "result-yellow-no-timestamp")
    }

    func testTimestampRetryAsksAgainWithoutPIN() {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "retry"), tsa: "http://127.0.0.1:18099")
        waitForDocument(app)
        openSheet(app)
        signWithPIN(app)
        XCTAssertTrue(app.buttons[AXID.Sheet.retry].waitForExistence(timeout: 30), "no timestamp-failure choice")
        app.buttons[AXID.Sheet.retry].click()
        // The retry fails again: the same choice, still without the PIN field.
        XCTAssertTrue(waitUntil(timeout: 30) { app.buttons[AXID.Sheet.retry].exists && app.buttons[AXID.Sheet.retry].isEnabled },
                      "the choice did not come back")
        XCTAssertTrue(app.buttons[AXID.Sheet.continueWithout].exists)
        XCTAssertFalse(element(app, AXID.Sheet.pin).exists, "the PIN is asked again after a retry")
        waitForLabel(app, AXID.Sheet.message, contains: "Сервер меток времени недоступен")
        // «Отмена» discards the signature: no file.
        app.buttons[AXID.Sheet.cancel].click()
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForNonExistence(timeout: 5), "the sheet stayed open")
        XCTAssertFalse(fileExists("docs/retry-signed.pdf"))
    }

    func testCancelWritesNothing() throws {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "cancel"))
        waitForDocument(app)
        openSheet(app)
        assertVisible(app, AXID.Sheet.cancel)
        XCTAssertEqual(app.buttons[AXID.Sheet.cancel].label, "Отмена")
        element(app, AXID.Sheet.pin).typeText(Self.pin)
        app.buttons[AXID.Sheet.cancel].click()
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForNonExistence(timeout: 5), "the sheet stayed open")
        let docs = try FileManager.default.contentsOfDirectory(atPath: runDir.appendingPathComponent("docs").path)
        XCTAssertEqual(docs, ["cancel.pdf"], "files after «Отмена»: \(docs)")
        // The PIN is not kept: a new sheet starts empty.
        openSheet(app)
        XCTAssertEqual(fieldText(element(app, AXID.Sheet.pin)), "")
        app.buttons[AXID.Sheet.cancel].click()
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons[AXID.Doc.sign].isEnabled)
    }

    func testInvisibleSignature() {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "invisible"))
        waitForDocument(app)
        let segment = element(app, AXID.Inspector.visibility).radioButtons["Невидимая"]
        XCTAssertTrue(segment.waitForExistence(timeout: 10))
        segment.click()
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForNonExistence(timeout: 5))
        openSheet(app)
        let summary = element(app, AXID.Sheet.summary).label
        XCTAssertTrue(summary.contains("невидимая"), "summary '\(summary)'")
        XCTAssertFalse(summary.contains("стр."), "summary '\(summary)'")
        signWithPIN(app)
        XCTAssertTrue(app.windows["invisible-signed.pdf"].waitForExistence(timeout: 60), "the signed document did not open")
        waitForLabel(app, AXID.Result.banner, contains: "✓ Подписано · Сохранено как invisible-signed.pdf")
        assertVisible(app, AXID.Result.banner, minHeight: 30)
        XCTAssertFalse(element(app, AXID.Result.rotatedNote).exists)
    }

    func testSignAnotherOpensPanel() {
        requireTestEnv()
        let app = launch(open: document("multipage", as: "another"))
        waitForDocument(app)
        openSheet(app)
        signWithPIN(app)
        XCTAssertTrue(app.windows["another-signed.pdf"].waitForExistence(timeout: 60), "the signed document did not open")
        assertVisible(app, AXID.Result.signAnother)
        app.buttons[AXID.Result.signAnother].click()
        let panel = app.sheets.firstMatch
        let dialog = app.dialogs.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10) || dialog.waitForExistence(timeout: 2), "no open panel")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitUntil { !panel.exists && !dialog.exists }, "the open panel stayed")
        XCTAssertTrue(app.windows["another-signed.pdf"].exists)
    }

    /// A10: PDFKit's offscreen drawing leaves signatures on rotated pages out, so the result says the stamp is in the file.
    func testRotatedPageResultNote() {
        requireTestEnv()
        let app = launch(open: document("rotated"))
        waitForDocument(app)
        XCTAssertTrue(element(app, AXID.Doc.stamp).waitForExistence(timeout: 15), "no stamp")
        app.buttons[AXID.Doc.previousPage].click()
        XCTAssertTrue(waitUntil { self.element(app, AXID.Doc.pageIndicator).label == "стр. 2 из 3" })
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))   // the page view settles on page 2
        // Page 2 is landscape and starts at the top of the view: the upper third is on it.
        element(app, AXID.Doc.stage).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).doubleClick()
        XCTAssertTrue(waitUntil(timeout: 5) { self.stampValue(app).page == 2 }, "stamp is on page \(stampValue(app).page)")
        openSheet(app)
        XCTAssertTrue(element(app, AXID.Sheet.summary).label.contains("стр. 2, видимая"))
        signWithPIN(app)
        XCTAssertTrue(app.windows["rotated-signed.pdf"].waitForExistence(timeout: 60), "the signed document did not open")
        assertVisible(app, AXID.Result.banner, minHeight: 30)
        assertVisible(app, AXID.Result.rotatedNote, minHeight: 16)
        let note = element(app, AXID.Result.rotatedNote).label
        XCTAssertTrue(note.hasPrefix("Штамп в файле есть"), "note '\(note)'")
        XCTAssertTrue(note.contains("Acrobat"), "note '\(note)'")
        attachScreenshot(app, "result-rotated-note")
    }

    /// G14 (S3, S4): in «ask every time» mode the panel comes first; the original can't be chosen.
    func testAskModeRefusesTheOriginal() throws {
        requireTestEnv()
        let suite = try XCTUnwrap(UserDefaults(suiteName: "md.mdsign.uitest"))
        suite.set("ask", forKey: "saveLocation")
        defer { suite.removeObject(forKey: "saveLocation") }
        // A digits-only name: on the Russian layout, Latin letters typed into the panel's name field act as Return
        // (the panel then saves at once), while digits type normally.
        let original = document("multipage", as: "2026")
        let originalHash = try sha256(original)
        let app = launch(open: original, reset: false)
        waitForDocument(app)
        clickSign(app)

        let panel = app.sheets.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "no save panel")
        XCTAssertTrue(waitUntil { self.panelText(panel, contains: "Оригинал не изменится. PIN спросим после выбора места.") },
                      "the panel has no S3 message")
        let name = panel.textFields["saveAsNameTextField"]
        XCTAssertTrue(waitUntil { (name.value as? String) == "2026-signed.pdf" }, "name field '\(name.value ?? "")'")
        // The base name is selected: Delete removes it, leaving «.pdf»; typing names the original.
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitUntil { (name.value as? String) == ".pdf" }, "name field '\(name.value ?? "")'")
        name.typeText("2026")
        XCTAssertTrue(waitUntil { (name.value as? String) == "2026.pdf" }, "name field '\(name.value ?? "")'")
        panel.buttons["Сохранить"].click()
        // The panel first asks to replace the existing file; the delegate's check comes after that.
        let replace = app.buttons["Заменить"]
        XCTAssertTrue(replace.waitForExistence(timeout: 10), "no replace confirmation")
        replace.click()
        XCTAssertTrue(waitUntil { self.panelText(panel, contains: "Нельзя сохранить поверх оригинала.") },
                      "no S4 error in the panel")
        attachScreenshot(app, "save-panel-original-refused")
        app.buttons.matching(NSPredicate(format: "title IN %@", ["ОК", "OK"])).firstMatch.click()
        XCTAssertTrue(panel.exists, "the panel closed on the original")
        app.typeKey(.escape, modifierFlags: [])   // the panel's Cancel
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "the panel stayed")
        XCTAssertFalse(element(app, AXID.Sheet.summary).exists, "the sheet opened after cancelling the panel")

        // A good choice: the sheet names the file and its folder.
        clickSign(app)
        XCTAssertTrue(panel.waitForExistence(timeout: 10), "no save panel")
        XCTAssertTrue(waitUntil { (name.value as? String) == "2026-signed.pdf" })
        panel.buttons["Сохранить"].click()
        assertVisible(app, AXID.Sheet.summary, minHeight: 40)
        let summary = element(app, AXID.Sheet.summary).label
        XCTAssertTrue(summary.contains("2026-signed.pdf") && summary.contains("в папке «docs»"), "summary '\(summary)'")
        app.buttons[AXID.Sheet.cancel].click()
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForNonExistence(timeout: 5))

        let docs = try FileManager.default.contentsOfDirectory(atPath: runDir.appendingPathComponent("docs").path)
        XCTAssertEqual(docs, ["2026.pdf"], "files: \(docs)")
        XCTAssertEqual(try sha256(original), originalHash, "the original changed")
    }

    /// G3 (S1) and G16: a failed save keeps the signature for «Сохранить как…»; a quit attempt meanwhile doesn't lose it.
    func testSaveFailureOffersSaveAs() throws {
        requireTestEnv()
        let docs = runDir.appendingPathComponent("docs")
        let app = launch(open: document("multipage", as: "readonly"))
        waitForDocument(app)
        XCTAssertEqual(chmod(docs.path, 0o555), 0)
        addTeardownBlock { _ = chmod(docs.path, 0o755) }
        openSheet(app)
        signWithPIN(app)

        waitForLabel(app, AXID.Sheet.message, contains: "Не удалось сохранить подписанный файл.", timeout: 30)
        assertVisible(app, AXID.Sheet.message, minHeight: 30)
        XCTAssertTrue(element(app, AXID.Sheet.message).label.contains("PIN не понадобится"))
        assertVisible(app, AXID.Sheet.saveAs)
        assertVisible(app, AXID.Sheet.dontSave)
        XCTAssertEqual(app.buttons[AXID.Sheet.saveAs].label, "Сохранить как…")
        XCTAssertEqual(app.buttons[AXID.Sheet.dontSave].label, "Не сохранять")
        XCTAssertFalse(app.buttons[AXID.Sheet.close].exists)
        assertVisible(app, AXID.Sheet.details)
        attachScreenshot(app, "sheet-save-failed")
        // Escape never throws the signed bytes away.
        app.typeKey(.escape, modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertTrue(app.buttons[AXID.Sheet.saveAs].exists, "Escape closed the save-failed sheet")

        // The signed PDF exists only in memory: a quit attempt must not lose it.
        attemptQuit(app)
        assertQuitRefused(app, keeping: AXID.Sheet.saveAs)

        XCTAssertEqual(chmod(docs.path, 0o755), 0)
        app.buttons[AXID.Sheet.saveAs].click()
        XCTAssertTrue(waitUntil { self.anyPanelText(app, contains: "Оригинал не изменится.") }, "no save panel with the S3 text")
        XCTAssertFalse(anyPanelText(app, contains: "PIN спросим"), "«Сохранить как…» promises a PIN")
        app.buttons["Сохранить"].firstMatch.click()
        XCTAssertTrue(app.windows["readonly-signed.pdf"].waitForExistence(timeout: 30), "the signed document did not open")
        waitForLabel(app, AXID.Result.banner, contains: "Сохранено как readonly-signed.pdf")
        XCTAssertTrue(fileExists("docs/readonly-signed.pdf"))
    }

    /// Item 9 and G16: while signing, the sheet can't be dismissed, the window can't close and quitting refuses.
    func testSigningCannotBeDismissedOrQuit() throws {
        requireTestEnv()
        let silent = try XCTUnwrap(SilentServer(), "no silent TCP listener")
        defer { silent.close() }
        let app = launch(open: document("multipage", as: "busy"), tsa: "http://127.0.0.1:\(silent.port)")
        let window = app.windows["busy.pdf"]
        waitForDocument(app)
        openSheet(app)
        signWithPIN(app)

        // The TSA never answers: the timestamp step runs for the client's 15 s deadline.
        let progress = element(app, AXID.Sheet.progress)
        XCTAssertTrue(waitUntil(timeout: 15) { progress.exists && progress.label.contains("Метка времени… — идёт") },
                      "steps are '\(progress.exists ? progress.label : "absent")'")
        assertVisible(app, AXID.Sheet.progress, minHeight: 40)
        for step in ["Подпись картой… — готово", "Метка времени… — идёт", "Проверка статуса сертификата… — ожидает"] {
            XCTAssertTrue(progress.label.contains(step), "steps '\(progress.label)' lack '\(step)'")
        }
        XCTAssertFalse(element(app, AXID.Sheet.keepCard).exists, "«Не вынимайте карту» after the card step")
        XCTAssertFalse(element(app, AXID.Sheet.pin).exists)
        XCTAssertFalse(app.buttons[AXID.Sheet.cancel].isEnabled, "«Отмена» is enabled while signing")
        XCTAssertFalse(app.buttons[AXID.Sheet.sign].isEnabled)
        attachScreenshot(app, "sheet-steps")

        app.typeKey(.escape, modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(element(app, AXID.Sheet.summary).exists, "Escape closed the sheet while signing")
        app.menuBars.menuBarItems["Файл"].click()
        let close = app.menuBars.menuItems.matching(identifier: "performClose:").firstMatch
        if close.isEnabled { close.click() } else { app.typeKey(.escape, modifierFlags: []) }
        let closeButton = window.buttons[XCUIIdentifierCloseWindow]
        if closeButton.exists, closeButton.isEnabled { closeButton.click() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(window.exists, "the window closed while signing")
        XCTAssertTrue(element(app, AXID.Sheet.progress).exists)

        attemptQuit(app)
        assertQuitRefused(app, keeping: AXID.Sheet.progress)

        // The deadline passes: the choice. The signed PDF is in memory only; a quit attempt must not lose it.
        XCTAssertTrue(app.buttons[AXID.Sheet.retry].waitForExistence(timeout: 30), "no timestamp-failure choice")
        attemptQuit(app)
        assertQuitRefused(app, keeping: AXID.Sheet.retry)

        app.buttons[AXID.Sheet.continueWithout].click()
        XCTAssertTrue(app.windows["busy-signed.pdf"].waitForExistence(timeout: 60), "the signed document did not open")
        // Nothing is pending and no sheet is open: the app quits without asking, so the counters are back at zero
        // (applicationShouldTerminate would otherwise show an alert and refuse).
        attemptQuit(app)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "the app did not quit after the result")
    }

    // MARK: Helpers

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// The document window is open and, when `signable`, «Подписать…» is enabled (the card has been read).
    private func waitForDocument(_ app: XCUIApplication, signable: Bool = true, line: UInt = #line) {
        XCTAssertTrue(element(app, AXID.Doc.stage).waitForExistence(timeout: 15), "document window did not open", line: line)
        guard signable else { return }
        XCTAssertTrue(waitUntil(timeout: 15) { app.buttons[AXID.Doc.sign].isEnabled }, "«Подписать…» stayed disabled",
                      line: line)
    }

    private func clickSign(_ app: XCUIApplication, line: UInt = #line) {
        let button = app.buttons[AXID.Doc.sign]
        XCTAssertTrue(button.waitForExistence(timeout: 10), line: line)
        XCTAssertEqual(button.label, "Подписать…", line: line)
        button.click()
    }

    /// The toolbar's «Подписать…»; waits for the sheet.
    private func openSheet(_ app: XCUIApplication, line: UInt = #line) {
        clickSign(app, line: line)
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForExistence(timeout: 10), "the sheet did not open", line: line)
        XCTAssertTrue(element(app, AXID.Sheet.pin).waitForExistence(timeout: 10), "no PIN field", line: line)
    }

    /// «Подпись → Подписать…»; waits for the sheet.
    private func openSheetFromMenu(_ app: XCUIApplication, line: UInt = #line) {
        let item = signMenuItem(app)
        XCTAssertTrue(item.exists, "no «Подписать…» in the «Подпись» menu", line: line)
        XCTAssertTrue(item.isEnabled, "«Подписать…» menu item is disabled", line: line)
        item.click()
        XCTAssertTrue(element(app, AXID.Sheet.summary).waitForExistence(timeout: 10), "the sheet did not open", line: line)
        XCTAssertTrue(element(app, AXID.Sheet.pin).waitForExistence(timeout: 10), "no PIN field", line: line)
    }

    /// Opens the «Подпись» menu and returns its «Подписать…» item (the menu stays open).
    private func signMenuItem(_ app: XCUIApplication) -> XCUIElement {
        app.menuBars.menuBarItems["Подпись"].click()
        return app.menuBars.menuItems["Подписать…"]
    }

    private func signWithPIN(_ app: XCUIApplication, line: UInt = #line) {
        let pin = element(app, AXID.Sheet.pin)
        XCTAssertTrue(pin.waitForExistence(timeout: 10), "no PIN field", line: line)
        pin.click()
        pin.typeText(Self.pin)
        let sign = app.buttons[AXID.Sheet.sign]
        XCTAssertTrue(waitUntil { sign.isEnabled }, "«Подписать» stayed disabled", line: line)
        sign.click()
    }

    private func attemptQuit(_ app: XCUIApplication) {
        app.menuBars.menuBarItems["MDSign"].click()
        app.menuBars.menuItems.matching(identifier: "terminate:").firstMatch.click()
    }

    /// A quit attempt with the sheet attached: AppKit aborts the termination itself ("App termination blocked by modal
    /// sheet", before the app delegate is asked), so the app keeps running and the sheet keeps its state.
    private func assertQuitRefused(_ app: XCUIApplication, keeping id: String, line: UInt = #line) {
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(app.state, .runningForeground, "the app quit with the sheet open", line: line)
        XCTAssertTrue(element(app, id).exists, "\(id) is gone after the quit attempt", line: line)
    }

    private func panelText(_ panel: XCUIElement, contains text: String) -> Bool {
        panel.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text)).count > 0
    }

    private func anyPanelText(_ app: XCUIApplication, contains text: String) -> Bool {
        app.sheets.staticTexts.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text)).count > 0
    }

    private func hasFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }

    private func fieldText(_ element: XCUIElement) -> String {
        (element.value as? String) ?? ""
    }

    private func fileExists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: runDir.appendingPathComponent(relative).path)
    }

    private func sha256(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    /// The element is really on screen: hittable, with a real size, inside its window.
    private func assertVisible(_ app: XCUIApplication, _ id: String, minHeight: CGFloat = 12, line: UInt = #line) {
        let item = element(app, id)
        XCTAssertTrue(item.waitForExistence(timeout: 10), "\(id) does not exist", line: line)
        XCTAssertTrue(waitUntil { item.isHittable }, "\(id) is not hittable, frame \(item.frame)", line: line)
        XCTAssertGreaterThanOrEqual(item.frame.height, minHeight, "\(id) is collapsed: \(item.frame)", line: line)
        let windows = app.windows.allElementsBoundByIndex.map(\.frame) + app.sheets.allElementsBoundByIndex.map(\.frame)
        XCTAssertTrue(windows.contains { $0.contains(item.frame) }, "\(id) \(item.frame) is outside every window \(windows)",
                      line: line)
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

    private func waitForLabel(_ app: XCUIApplication, _ id: String, contains text: String, timeout: TimeInterval = 10,
                              line: UInt = #line) {
        let item = element(app, id)
        XCTAssertTrue(waitUntil(timeout: timeout) { item.exists && item.label.contains(text) },
                      "\(id) is '\(item.exists ? item.label : "absent")', expected it to contain '\(text)'", line: line)
    }

    /// A SoftHSM configuration over a copy of the test token, so a wrong PIN (SoftHSM then sets COUNT_LOW) stays here.
    private func copiedSoftHSMConf() throws -> URL {
        let dir = runDir.appendingPathComponent("softhsm-copy")
        let tokens = dir.appendingPathComponent("tokens")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.repo.appendingPathComponent(".build/softhsm/tokens"), to: tokens)
        let conf = dir.appendingPathComponent("softhsm2.conf")
        try "directories.tokendir = \(tokens.path)\nobjectstore.backend = file\nlog.level = ERROR\n"
            .write(to: conf, atomically: true, encoding: .utf8)
        return conf
    }
}
