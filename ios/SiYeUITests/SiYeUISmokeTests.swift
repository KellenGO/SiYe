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
        XCTAssertTrue(app.buttons["source.bilibili"].isSelected)
        XCTAssertFalse(app.buttons["source.xhs"].isSelected)
        tap(app.buttons["hotword.0"])
        XCTAssertTrue(app.buttons["open.\(article)"].waitForExistence(timeout: 15))
        capture("28-grid-dark")
    }

    private let article = "zhihu:article:12345"

    private func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 15), "未找到控件 \(element)", file: file, line: line)
        element.tap()
    }

    func testReadingSavingAndFindingTheSameArticle() {
        let app = launch()
        accept(app)
        tap(app.buttons["hotword.0"])
        XCTAssertTrue(app.buttons["toggleLayout"].waitForExistence(timeout: 15))
        capture("11-grid")
        XCTAssertFalse(app.buttons["favorite.\(article)"].exists)
        let quick = app.buttons["later.\(article)"]
        tap(quick)
        XCTAssertEqual(quick.label, "移出稍后再看")
        XCTAssertTrue(app.buttons["toggleLayout"].exists)
        tap(quick)
        XCTAssertEqual(quick.label, "加入稍后再看")
        tap(app.buttons["toggleLayout"])
        capture("10-results")
        tap(app.buttons["toggleLayout"])
        tap(app.buttons["source.zhihu"])
        tap(app.buttons["open.\(article)"])
        XCTAssertTrue(app.staticTexts["从地图上的一个点开始"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["readingImage"].firstMatch.waitForExistence(timeout: 12))
        capture("12-reading")
        tap(app.buttons["readingImage"].firstMatch)
        XCTAssertTrue(app.buttons["关闭大图"].waitForExistence(timeout: 12))
        capture("23-photo")
        tap(app.buttons["关闭大图"])
        tap(app.buttons["readerFont"])
        let done = app.buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 8))
        capture("19-font")
        done.tap()
        tap(app.buttons["readerComments"])
        XCTAssertTrue(app.staticTexts["我到桥边是六点半，雾还没散。"].waitForExistence(timeout: 12))
        capture("21-comments")
        tap(app.buttons["closeComments"])
        XCTAssertTrue(app.staticTexts["从地图上的一个点开始"].waitForExistence(timeout: 8))
        tap(app.buttons["favorite.\(article)"])
        tap(app.buttons["later.\(article)"])
        tap(app.buttons["readerDetails"])
        let edit = app.buttons["editFavorite.\(article)"]
        tap(edit)
        let note = app.textViews["favoriteNote"]
        tap(note)
        note.typeText("2026")
        tap(app.buttons["saveFavoriteEdits"])
        XCTAssertTrue(edit.waitForExistence(timeout: 12))
        capture("13-details")
        tap(edit)
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        XCTAssertEqual(note.value as? String, "2026")
        tap(app.buttons["取消"])
        tap(app.buttons["closeDetail"])
        tap(app.navigationBars.buttons.element(boundBy: 0))
        select("收藏", in: app)
        tap(app.buttons["folder.all"])
        XCTAssertTrue(app.buttons["open.\(article)"].waitForExistence(timeout: 12))
        capture("14-saved")
        select("历史", in: app)
        XCTAssertTrue(app.buttons["open.\(article)"].waitForExistence(timeout: 12))
        capture("15-history")
        tap(app.buttons["clearHistory"])
        tap(app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "清空浏览记录", "clearHistory")).firstMatch)
        XCTAssertTrue(app.staticTexts["还没有浏览记录"].waitForExistence(timeout: 12))
        select("收藏", in: app)
        XCTAssertTrue(app.buttons["open.\(article)"].waitForExistence(timeout: 10))
    }

    func testWatchLaterFromCardDefersTheVisitUntilReading() {
        let app = launch()
        accept(app)
        tap(app.buttons["hotword.0"])
        let clock = app.buttons["later.\(article)"]
        let card = app.buttons["open.\(article)"]
        tap(clock)
        XCTAssertEqual(clock.label, "移出稍后再看")
        XCTAssertTrue(app.buttons["toggleLayout"].exists)
        capture("26-quick-save")
        select("历史", in: app)
        XCTAssertTrue(app.staticTexts["还没有浏览记录"].waitForExistence(timeout: 10))
        select("收藏", in: app)
        tap(app.buttons["folder.later"])
        XCTAssertTrue(card.waitForExistence(timeout: 12))
        XCTAssertEqual(clock.label, "移出稍后再看")
        capture("27-later")
        tap(card)
        XCTAssertTrue(app.staticTexts["从地图上的一个点开始"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["favorite.\(article)"].label, "加入收藏")
        tap(app.navigationBars.buttons.element(boundBy: 0))
        select("历史", in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 12))
    }

    func testLoginFailureKeepsOtherResultsAndFilters() {
        let app = launch()
        accept(app)
        tap(app.buttons["source.xhs"])
        tap(app.buttons["hotword.0"])
        XCTAssertTrue(app.buttons["retry-xhs"].waitForExistence(timeout: 15))
        tap(app.buttons["toggleFilters"])
        tap(app.buttons["图文"])
        XCTAssertTrue(app.buttons["open.\(article)"].waitForExistence(timeout: 10))
        capture("16-filtered")
        tap(app.buttons["resetFilters"])
        tap(app.buttons["toggleFilters"])
        // 只验证引导入口和单平台重试。打开登录页会离开离线样本范围。
        XCTAssertTrue(app.buttons["去登录"].exists)
        tap(app.buttons["retry-xhs"])
        XCTAssertTrue(app.buttons["retry-xhs"].waitForExistence(timeout: 12))
        tap(app.buttons["backToSearch"])
        tap(app.buttons["reopenSearch"])
        XCTAssertTrue(app.buttons["retry-xhs"].waitForExistence(timeout: 12))
    }

    func testVideoDetailsRespectDisabledVisitHistory() {
        let app = launch()
        accept(app)
        select("设置", in: app)
        app.swipeUp()
        let visits = app.switches["rememberVisits"].firstMatch
        XCTAssertTrue(visits.waitForExistence(timeout: 12))
        // SwiftUI 表单的可访问控件可能覆盖整行，轻点右边的开关。
        visits.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        capture("20-privacy")
        select("搜索", in: app)
        tap(app.buttons["hotword.0"])
        let video = "bilibili:BV1111111111"
        tap(app.buttons["open.\(video)"])
        let player = app.webViews["inlinePlayer.ready"]
        XCTAssertTrue(player.waitForExistence(timeout: 45), "离线播放器尚未载入")
        XCTAssertTrue(app.buttons["readerOriginal"].isEnabled)
        XCTAssertFalse(app.buttons["readerFont"].exists)
        capture("18-video")
        tap(app.buttons["readerComments"])
        XCTAssertTrue(app.staticTexts["脚步声和风声都录进去了，好喜欢。"].waitForExistence(timeout: 12))
        capture("22-video-comments")
        tap(app.buttons["closeComments"])
        XCTAssertTrue(player.waitForExistence(timeout: 8))
        // 点系统视频控件，用真实画面复查从评论返回后能否继续播放。
        player.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let playing = app.webViews["inlinePlayer.playing"]
        XCTAssertTrue(playing.waitForExistence(timeout: 35), "点播放后没有收到实际显示的视频帧")
        capture("25-playback")
        tap(app.buttons["favorite.\(video)"])
        tap(app.navigationBars.buttons.element(boundBy: 0))
        select("历史", in: app)
        XCTAssertTrue(app.staticTexts["还没有浏览记录"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["open.\(video)"].exists)
    }

    func testXHSVideoRecoversFromMissingPageAndPlaysAfterViewingComments() {
        let app = launch()
        accept(app)
        tap(app.buttons["source.xhs"])
        tap(app.buttons["source.bilibili"])
        tap(app.buttons["source.zhihu"])
        tap(app.buttons["hotword.2"])
        tap(app.buttons["open.xhs:222222222222222222222222"])
        let player = app.webViews["inlinePlayer.ready"]
        XCTAssertTrue(player.waitForExistence(timeout: 45), "失效页没有切换到同一笔记的手机播放器")
        tap(app.buttons["readerComments"])
        XCTAssertTrue(app.staticTexts["海风 回复 长夏"].waitForExistence(timeout: 12))
        tap(app.buttons["closeComments"])
        XCTAssertTrue(player.waitForExistence(timeout: 10))
        player.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.webViews["inlinePlayer.playing"].waitForExistence(timeout: 35), "切换后未显示视频帧")
        capture("27-xhs-video-fallback")
    }

    func testNoteGalleryPreservesActivePhotoAndLoadsVisibleComments() {
        let app = launch()
        accept(app)
        tap(app.buttons["source.xhs"])
        tap(app.buttons["source.bilibili"])
        tap(app.buttons["source.zhihu"])
        tap(app.buttons["hotword.2"])
        tap(app.buttons["open.xhs:111111111111111111111111"])
        let first = app.buttons["galleryImage.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        capture("24-gallery")
        first.swipeLeft()
        let second = app.staticTexts["galleryIndex.1"].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 12))
        tap(app.buttons["galleryImage.1"])
        tap(app.buttons["关闭大图"])
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        tap(app.buttons["readerComments"])
        XCTAssertTrue(app.staticTexts["第二张的光真好。"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["海风 回复 长夏"].waitForExistence(timeout: 8))
        let toggle = app.buttons["toggleReplies.1"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        if !toggle.isHittable { app.swipeUp() }
        tap(toggle)
        XCTAssertTrue(app.staticTexts["下次一起走吧。"].waitForExistence(timeout: 8))
        capture("26-threaded-comments")
        tap(toggle)
        XCTAssertTrue(app.staticTexts["下次一起走吧。"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["仅显示网页已加载的评论"].exists)
    }

    func testCreateEmptyFolder() {
        let app = launch()
        accept(app)
        select("收藏", in: app)
        tap(app.buttons["newFolder"])
        let field = app.textFields["folderName"]
        tap(field)
        field.typeText("2026")
        tap(app.buttons["saveFolder"])
        XCTAssertTrue(app.navigationBars["2026"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["manageFolder"].exists)
        capture("17-folder")
    }

    private func capture(_ name: String) {
        // 仅在截图前等系统图标和外观切换动画结束，功能断言仍等待相应控件出现。
        Thread.sleep(forTimeInterval: 0.45)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
