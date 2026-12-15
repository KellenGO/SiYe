import XCTest

@MainActor
final class SiYeUISmokeTests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-siye.uiTestReset", "YES", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["acceptLicenseButton"].waitForExistence(timeout: 35))
        return app
    }

    private func accept(_ app: XCUIApplication) {
        app.buttons["acceptLicenseButton"].tap()
        XCTAssertTrue(app.textFields["searchField"].waitForExistence(timeout: 12))
    }

    private func select(_ tab: String, in app: XCUIApplication) {
        let button = app.tabBars.buttons[tab]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "找不到标签 \(tab)")
        button.tap()
        XCTAssertTrue(button.isSelected)
    }

    func testFirstLaunchAndTabs() {
        let app = launch()
        capture("01-license")
        app.buttons["declineLicenseButton"].tap()
        let review = app.buttons["返回查看"]
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        XCTAssertFalse(app.textFields["searchField"].exists)
        review.tap()
        accept(app)
        capture("02-home")
        for (tab, shot) in [("收藏", "03-library"), ("历史", "04-history"), ("账号", "05-accounts"),
                            ("设置", "06-settings"), ("搜索", "07-home-again")] {
            select(tab, in: app)
            capture(shot)
        }
    }

    func testSettingsAppearanceSwitches() {
        let app = launch()
        accept(app)
        select("设置", in: app)
        let dark = app.buttons["themeModeDark"]
        XCTAssertTrue(dark.waitForExistence(timeout: 10))
        dark.tap()
        capture("08-settings-dark")
        select("搜索", in: app)
        XCTAssertTrue(app.textFields["searchField"].waitForExistence(timeout: 8))
        capture("09-home-dark")
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
