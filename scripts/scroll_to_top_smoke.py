"""Check back-to-top on long search and history lists with simulated responses."""

import threading
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import expect, sync_playwright


ROOT = Path(__file__).resolve().parents[1]


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


results = [
    {"platform": "xhs", "content_id": str(i), "title": f"测试结果 {i}",
     "url": f"https://www.xiaohongshu.com/explore/{i}", "author": "测试",
     "snippet": "模拟列表内容", "content_type": "note", "metrics": {}, "rank": 0}
    for i in range(60)
]
job = {
    "job_id": "mock-search", "keyword": "测试", "overall": "completed",
    "created_at": "2026-09-23T00:00:00Z", "completed_at": "2026-09-23T00:00:00Z",
    "hydration_status": "completed",
    "platforms": {"xhs": {"status": "succeeded", "result_count": len(results)}},
    "results": results,
}
views = {"items": [
    {"id": i, "key": f"xhs|{i}", "result": result,
     "first_viewed_at": "2026-09-23T00:00:00Z", "last_viewed_at": "2026-09-23T00:00:00Z",
     "view_count": 1}
    for i, result in enumerate(results)
]}


def main():
    server = ThreadingHTTPServer(("127.0.0.1", 0), partial(QuietHandler, directory=str(ROOT / "webui/dist")))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    origin = f"http://127.0.0.1:{server.server_port}"

    history_writes = []

    def route_request(route):
        request = route.request
        url = urlsplit(request.url)
        if not request.url.startswith(origin + "/"):
            return route.abort()
        if url.path in ("/api/search/jobs/current", "/api/search/jobs/mock-search"):
            return route.fulfill(json=job)
        if url.path.startswith("/api/history/views"):
            if request.method != "GET":
                history_writes.append((request.method, url.path))
                if request.method == "DELETE":
                    views["items"] = views["items"][1:] if url.path != "/api/history/views" else []
                return route.fulfill(json={"ok": True})
            return route.fulfill(json=views)
        if url.path == "/api/search/accounts":
            return route.fulfill(json={"accounts": []})
        if url.path == "/api/health":
            return route.fulfill(json={"status": "ok", "environment_status": "ok"})
        if url.path.startswith("/api/"):
            return route.fulfill(status=404, json={"detail": "mock unavailable"})
        return route.continue_()

    try:
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(channel="msedge", headless=True)
            context = browser.new_context(viewport={"width": 1280, "height": 900}, reduced_motion="reduce")
            context.add_init_script(
                "localStorage.setItem('mediacrawler_license_accepted','true');"
                "localStorage.setItem('siye_onboarding_preference_v1','completed');"
                "sessionStorage.setItem('aggregate_search_job_id','mock-search')"
            )
            context.route("**/*", route_request)
            page = context.new_page()
            errors = []
            page.on("pageerror", lambda error: errors.append(str(error)))

            for route in ("search", "history"):
                page.goto(f"{origin}/#/{route}")
                page.evaluate("() => document.fonts.ready")
                expect(page.locator(".local-content-card:visible")).to_have_count(60)
                page.get_by_role("button", name="列表", exact=True).press("Enter")
                expect(page.locator(".result-row:visible")).to_have_count(60)
                for view, selector in (("网格", ".local-content-card"), ("列表", ".result-row")):
                    switch = page.get_by_role("button", name=view, exact=True)
                    switch.focus()
                    page.evaluate("window.scrollTo(0, 200)")
                    page.evaluate("() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))")
                    before_scroll = page.evaluate("window.scrollY")
                    # DOM activation isolates layout changes from the browser scrolling a focused control into view.
                    switch.evaluate("el => el.click()")
                    expect(page.locator(selector + ":visible")).to_have_count(60)
                    page.evaluate("() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))")
                    after_scroll = page.evaluate("window.scrollY")
                    assert abs(after_scroll - before_scroll) <= 2, (route, view, before_scroll, after_scroll)
                    expect(switch).to_be_focused()
                expect(page.locator(".result-title:visible").first).to_have_text("测试结果 0")
                page.get_by_role("button", name="查看内容信息：测试结果 0", exact=True).press("Enter")
                list_drawer = page.get_by_role("dialog", name="内容信息", exact=True)
                expect(list_drawer).to_contain_text("模拟列表内容")
                page.keyboard.press("/")
                assert list_drawer.evaluate("el => el.contains(document.activeElement)")
                page.keyboard.press("Escape")
                expect(page.get_by_role("button", name="查看内容信息：测试结果 0", exact=True)).to_be_focused()
                page.screenshot(path=str(ROOT / f"build/content-list-{route}-desktop.png"))
                page.set_viewport_size({"width": 390, "height": 844})
                assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
                page.screenshot(path=str(ROOT / f"build/content-list-{route}-mobile.png"))
                page.reload()
                expect(page.get_by_role("button", name="列表", exact=True)).to_have_attribute("aria-pressed", "true")
                expect(page.locator(".result-row:visible")).to_have_count(60)
                page.get_by_role("button", name="网格", exact=True).click()
                page.set_viewport_size({"width": 1280, "height": 900})

                if route == "search":
                    # Header navigation keeps the same search view, controls and scroll position.
                    search_input = page.locator(".search-zone input").first
                    last_results = page.get_by_role("button", name="查看上次搜索（60 条）", exact=True)
                    search_input.fill("保留输入")
                    page.get_by_role("textbox", name="结果内关键词", exact=True).fill("测试结果")
                    latest_sort = page.get_by_role("group", name="结果排序").get_by_role("button", name="最新", exact=True)
                    latest_sort.click()
                    xhs_tab = page.get_by_role("tab").filter(has_text="小红书")
                    xhs_tab.click()
                    search_input.evaluate("el => { window.savedSearchInput = el; }")
                    page.evaluate("window.scrollTo(0, 234)")
                    page.wait_for_function("window.scrollY === 234")
                    page.keyboard.press("/")
                    expect(search_input).to_be_focused()
                    expect(search_input).to_be_in_viewport()
                    assert search_input.evaluate("el => el.selectionStart === 0 && el.selectionEnd === el.value.length")
                    page.evaluate("window.scrollTo(0, 234)")
                    page.get_by_role("button", name="历史", exact=True).evaluate("el => el.click()")
                    expect(page.locator(".history-page")).to_be_visible()
                    expect(page.locator(".space-edge-left")).not_to_be_visible()
                    page.get_by_role("button", name="首页", exact=True).evaluate("el => el.click()")
                    expect(page.locator(".search-shell")).to_be_visible()
                    page.wait_for_function("window.scrollY === 234")
                    expect(search_input).to_have_value("保留输入")
                    assert search_input.evaluate("el => el === window.savedSearchInput")
                    expect(page.get_by_role("textbox", name="结果内关键词", exact=True)).to_have_value("测试结果")
                    expect(latest_sort).to_have_attribute("aria-pressed", "true")
                    expect(xhs_tab).to_have_attribute("aria-selected", "true")
                    page.get_by_role("button", name="选择", exact=True).click()
                    pick = page.get_by_role("checkbox", name="选择 测试结果 0", exact=True)
                    pick.check()
                    page.evaluate("window.scrollTo(0, 1234)")
                    page.get_by_role("button", name="首页", exact=True).evaluate("el => el.click()")
                    expect(page.locator(".home")).to_be_visible()
                    expect(page.locator(".result-selection-bar")).not_to_be_visible()
                    last_results.click()
                    expect(page.locator(".search-shell")).to_be_visible()
                    expect(page).to_have_url(f"{origin}/#/search")
                    page.wait_for_function("window.scrollY === 1234")
                    expect(pick).to_be_checked()
                    expect(xhs_tab).to_have_attribute("aria-selected", "true")
                    page.go_back()
                    expect(page.locator(".home")).to_be_visible()
                    page.go_forward()
                    expect(page.locator(".search-shell")).to_be_visible()
                    page.wait_for_function("window.scrollY === 1234")
                    expect(pick).to_be_checked()
                    page.get_by_role("button", name="取消选择", exact=True).click()
                    page.get_by_role("button", name="返回首页", exact=True).click()
                    expect(page.locator(".home")).to_be_visible()
                    expect(page).to_have_url(f"{origin}/#/")
                    page.get_by_role("button", name="历史", exact=True).click()
                    expect(page.locator(".history-page")).to_be_visible()
                    page.get_by_role("button", name="首页", exact=True).click()
                    expect(page.locator(".home")).to_be_visible()
                    expect(search_input).to_have_value("保留输入")
                    last_results.click()
                    expect(page.locator(".search-shell")).to_be_visible()
                    expect(page.get_by_role("textbox", name="结果内关键词", exact=True)).to_have_value("测试结果")
                    expect(xhs_tab).to_have_attribute("aria-selected", "true")
                trigger = page.locator(".local-content-open:visible").first
                trigger.press("Enter")
                drawer = page.get_by_role("dialog", name="内容信息", exact=True)
                expect(drawer).to_contain_text("模拟列表内容")
                expect(drawer).to_contain_text("暂无互动数据")
                assert not history_writes, "Opening details must not record a view"
                if route == "history":
                    expect(drawer.locator(".local-content-actions")).to_have_count(0)
                page.keyboard.press("Shift+Tab")
                assert drawer.evaluate("el => el.contains(document.activeElement)")
                page.keyboard.press("Escape")
                expect(trigger).to_be_focused()
                trigger.press("Enter")
                expect(drawer.locator(".reader-pager > span")).to_have_text("1 / 60")
                page.keyboard.press("ArrowLeft")
                expect(drawer.locator(".reader-pager > span")).to_have_text("1 / 60")
                drawer.get_by_role("button", name="下一条", exact=True).click()
                expect(drawer).to_contain_text("测试结果 1")
                page.keyboard.press("ArrowRight")
                expect(drawer).to_contain_text("测试结果 2")
                page.keyboard.press("ArrowLeft")
                expect(drawer.locator(".reader-pager > span")).to_have_text("2 / 60")
                page.keyboard.press("Escape")
                expect(page.locator(".local-content-open:visible").nth(1)).to_be_focused()
                assert not history_writes, "Switching between info-only cards must not record views"
                page.screenshot(path=str(ROOT / f"build/content-grid-{route}-desktop.png"))
                page.evaluate("window.scrollTo(0, 0)")
                button = page.get_by_role("button", name="返回顶部", include_hidden=True)
                expect(button).to_be_hidden()
                page.evaluate("window.scrollTo(0, 120)")
                expect(button).to_be_hidden()
                page.evaluate("window.scrollTo(0, 200)")
                expect(button).to_be_visible()
                button.click()
                page.wait_for_function("window.scrollY < 5")
                expect(button).to_be_hidden()

                page.set_viewport_size({"width": 390, "height": 844})
                assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
                page.evaluate("window.scrollTo(0, 200)")
                expect(button).to_be_visible()
                (ROOT / "build").mkdir(exist_ok=True)
                page.screenshot(path=str(ROOT / f"build/back-to-top-{route}-mobile.png"))
                button.click()
                page.wait_for_function("window.scrollY < 5")
                page.set_viewport_size({"width": 1280, "height": 900})

            page.get_by_role("button", name="列表", exact=True).click()
            page.locator(".result-row:visible").first.get_by_role("button", name="从历史中移除").click()
            expect(page.locator(".result-row:visible")).to_have_count(59)
            page.get_by_role("button", name="网格", exact=True).click()
            trigger = page.locator(".local-content-open:visible").first
            trigger.click()
            drawer = page.get_by_role("dialog", name="内容信息", exact=True)
            with page.expect_popup() as opened:
                drawer.get_by_role("link", name="在原平台打开").click()
            opened.value.close()
            assert history_writes[-1] == ("POST", "/api/history/views")
            drawer.get_by_role("button", name="从历史中移除").click()
            expect(drawer).to_have_count(0)
            expect(page.locator(".local-content-card:visible")).to_have_count(58)
            page.get_by_role("button", name="清空历史").click()
            confirm = page.get_by_role("dialog", name="清空全部 58 条观看历史？")
            confirm.get_by_role("button", name="清空历史").click()
            expect(page.get_by_role("heading", name="还没有观看历史")).to_be_visible()

            # The drawer can cross a render batch without fetching another platform page.
            job["results"] = [{**results[0], "title": f"长列表 {i}", "content_id": str(i),
                               "url": f"https://www.xiaohongshu.com/explore/{i}"} for i in range(101)]
            job["platforms"]["xhs"]["result_count"] = 101
            page.goto(f"{origin}/#/search")
            page.reload()
            cards = page.locator(".local-content-open:visible")
            expect(cards).to_have_count(100)
            cards.last.click()
            expect(drawer.locator(".reader-pager > span")).to_have_text("100 / 101")
            drawer.get_by_role("button", name="下一条", exact=True).click()
            expect(drawer.locator(".reader-pager > span")).to_have_text("101 / 101")
            expect(drawer.get_by_role("button", name="下一条", exact=True)).to_be_disabled()
            page.keyboard.press("Escape")
            expect(cards).to_have_count(101)
            expect(cards.last).to_be_focused()
            expect(cards.last).to_be_in_viewport()
            assert not errors, errors
            browser.close()
    finally:
        server.shutdown()
        server.server_close()
    print("PASS search/history list/grid views and persisted preferences, unsaved details, history recording/delete/clear, keyboard and 390px back-to-top")


if __name__ == "__main__":
    main()
