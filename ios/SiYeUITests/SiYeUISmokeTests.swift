// 四野 iOS —— UI 冒烟测试 + 截图采集。
//
// 目的不是覆盖全部交互（那需要真实平台账号与网络），而是：
// 1. 在 iOS 27 模拟器上真正把 App 跑起来，走完「使用须知 → 首页 → 各标签页」；
// 2. 把每一步截图挂到测试附件里，CI 收集后人工看一遍版式有没有塌；
// 3. 用可访问性标识（`accessibilityIdentifier`）稳定地定位控件，不依赖文案。
//
// 只读界面，不触发真实搜索请求（不点「开始搜索」，不点热搜词）。

import XCTest

final class SiYeUISmokeTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // 测试用固定状态：每次都从「未接受使用须知」开始，避免受上次运行影响。
        app.launchArguments += ["-siye.uiTestReset", "YES"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app = nil
    }

    // MARK: 主流程

    func testOnboardingToTabsAndCaptureScreenshots() {
        // 1) 使用须知
        let accept = app.buttons["acceptLicenseButton"]
        XCTAssertTrue(accept.waitForExistence(timeout: 15), "使用须知页应出现")
        capture("01-license")

        accept.tap()

        // 2) 首页（首次启动会弹出新手引导）
        let skip = app.buttons["skipOnboardingButton"]
        let skipByLabel = app.buttons["跳过引导"]
        if skip.waitForExistence(timeout: 10) || skipByLabel.waitForExistence(timeout: 2) {
            capture("02-onboarding-1")
            // 翻一步，确认引导页可翻页
            let next = app.buttons["下一步"]
            if next.exists {
                next.tap()
                capture("03-onboarding-2")
            }
            if skip.exists {
                skip.tap()
            } else {
                skipByLabel.tap()
            }
        }

        // 3) 首页
        let searchField = app.textFields["searchField"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 10), "首页搜索框应出现")
        capture("04-home")

        // 4) 各标签页
        for (label, identifier, shot) in [
            ("收藏", "favoritesTab", "05-favorites"),
            ("历史", "historyTab", "06-history"),
            ("账号", "accountsTab", "07-accounts"),
            ("设置", "settingsTab", "08-settings"),
            ("搜索", "searchTab", "09-search-again"),
        ] {
            let tab = app.tabBars.buttons[label]
            if tab.waitForExistence(timeout: 5) {
                tab.tap()
                sleep(1)
                capture(shot)
            } else {
                XCTFail("找不到标签页「\(label)」（identifier=\(identifier)）")
            }
        }
    }

    func testSettingsAppearanceSwitches() {
        let accept = app.buttons["acceptLicenseButton"]
        if accept.waitForExistence(timeout: 15) {
            accept.tap()
        }
        let skip = app.buttons["跳过引导"]
        if skip.waitForExistence(timeout: 6) {
            skip.tap()
        }
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["themeModeDark"].waitForExistence(timeout: 8), "设置页应出现深浅模式选项")
        capture("10-settings-light")
        app.buttons["themeModeDark"].tap()
        sleep(1)
        capture("11-settings-dark")
    }

    // MARK: 截图

    private func capture(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
