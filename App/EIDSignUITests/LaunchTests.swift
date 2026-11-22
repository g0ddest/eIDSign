import XCTest

@MainActor final class LaunchTests: EIDSignUITestCase {
    func testLaunchShowsOnlyStartWindow() {
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10))
        XCTAssertEqual(app.windows.count, 1)
        XCTAssertEqual(app.dialogs.count, 0)
        XCTAssertEqual(app.sheets.count, 0)
    }

    func testMenus() {
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10))
        let bar = app.menuBars

        bar.menuBarItems["Подпись"].click()
        let sign = bar.menuItems["Подписать…"]
        XCTAssertTrue(sign.exists)
        XCTAssertFalse(sign.isEnabled)
        XCTAssertTrue(bar.menuItems["Редактор шаблонов…"].exists)
        app.typeKey(.escape, modifierFlags: [])

        bar.menuBarItems["Файл"].click()
        XCTAssertTrue(bar.menuItems["Открыть…"].exists)
        XCTAssertTrue(bar.menuItems["Открытие недавних"].exists)
        XCTAssertTrue(bar.menuItems["Закрыть"].exists)
        app.typeKey(.escape, modifierFlags: [])

        bar.menuBarItems["Вид"].click()
        for title in ["Увеличить", "Уменьшить", "Реальный размер"] {
            XCTAssertTrue(bar.menuItems[title].exists, title)
        }
        app.typeKey(.escape, modifierFlags: [])
    }

    func testTemplateEditorOpens() {
        let app = launch()
        XCTAssertTrue(app.windows[AXID.Start.window].waitForExistence(timeout: 10))
        app.menuBars.menuBarItems["Подпись"].click()
        app.menuBars.menuItems["Редактор шаблонов…"].click()
        XCTAssertTrue(app.windows[AXID.Editor.window].waitForExistence(timeout: 10))
    }
}
