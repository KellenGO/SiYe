"""Exercise partial and failed searches in Edge with local, simulated jobs."""
from datetime import datetime, timedelta, timezone
from functools import partial
from http.server import ThreadingHTTPServer
from threading import Thread
from urllib.parse import urlsplit

from playwright.sync_api import expect, sync_playwright

from scroll_to_top_smoke import ROOT, QuietHandler, job, results


def main():
    dist = ROOT / "webui/dist"
    output = ROOT / "build/platform-status"
    output.mkdir(parents=True, exist_ok=True)
    server = ThreadingHTTPServer(("127.0.0.1", 0), partial(QuietHandler, directory=str(dist)))
    Thread(target=server.serve_forever, daemon=True).start()
    origin = f"http://127.0.0.1:{server.server_port}"
    errors, searches = [], []
    current = {}

    def respond(route):
        request = route.request
        if not request.url.startswith(origin + "/"):
            return route.abort()
        path = urlsplit(request.url).path
        if path.startswith("/api/search/jobs"):
            if request.method == "POST":
                searches.append(request.post_data_json)
            return route.fulfill(json=current)
        if path == "/api/search/accounts":
            return route.fulfill(json={"accounts": []})
        if path == "/api/health":
            return route.fulfill(json={"status": "ok", "environment_status": "ok"})
        if path.startswith("/api/library/"):
            return route.fulfill(json={"items": [], "collections": [], "total": 0, "saved_count": 0})
        if path.startswith("/api/"):
            return route.fulfill(status=404, json={})
        return route.continue_()

    try:
        with sync_playwright() as pw:
            browser = pw.chromium.launch(channel="msedge", headless=True)
            context = browser.new_context(reduced_motion="reduce")
            context.route("**/*", respond)
            context.add_init_script("""
                localStorage.setItem("mediacrawler_license_accepted", "true")
                localStorage.setItem("siye_onboarding_preference_v1", "completed")
                const selected = location.search === "?single" ? ["xhs"] : ["xhs","douyin","bilibili","zhihu"]
                localStorage.setItem("aggregate_search_platform_pref", JSON.stringify(selected))
                sessionStorage.setItem("aggregate_search_job_id", "mock-search")
            """)
            pref = "JSON.parse(localStorage.getItem('aggregate_search_platform_pref'))"
            for width in (1366, 320):
                page = context.new_page()
                page.set_default_timeout(5000)
                page.on("pageerror", lambda error: errors.append(str(error)))
                strip = page.locator(".progress-strip")
                notice = page.locator("[data-sonner-toast].siye-toast-info")
                page.set_viewport_size({"width": width, "height": 860})
                cooldown = datetime.now(timezone.utc) + timedelta(seconds=90)
                current = {**job, "overall": "partial", "results": results[:1], "platforms": {
                    "xhs": {"status": "succeeded", "result_count": 1},
                    "douyin": {"status": "empty", "result_count": 0, "error_summary": "平台暂时没有返回匹配内容"},
                    "bilibili": {"status": "timed_out", "result_count": 0},
                    "zhihu": {"status": "rate_limited", "result_count": 0, "cooldown_until": cooldown.isoformat()},
                }}
                page.goto(origin + "/#/search")
                expect(strip.locator(".progress-item")).to_have_count(3)
                page.wait_for_function(f"() => {pref}.length === 1")
                assert page.evaluate(pref) == ["xhs"]
                expect(notice).to_have_count(1)
                for summary in ("抖音 S05", "B站 S02", "知乎 S03", "已自动取消勾选"):
                    expect(notice).to_contain_text(summary)
                expect(notice).to_have_attribute("data-y-position", "bottom" if width <= 700 else "top")
                page.wait_for_timeout(400)
                page.screenshot(path=output / f"partial-{width}.png")
                print("width", width, "alerts", page.locator(".siye-toast-info").count(),
                      "strip", strip.bounding_box()["height"], "px", flush=True)
                expect(strip).to_contain_text("S05")
                expect(strip).to_contain_text("S02")
                expect(strip).to_contain_text("冷却")
                expect(strip.locator(".progress-item").first).to_have_attribute("title", "平台暂时没有返回匹配内容")
                expect(strip.locator("button").first).to_be_enabled()
                expect(strip.locator("button").last).to_be_disabled()
                body = page.locator("body").inner_text()
                for internal in ("page_requests", "duplicate_count", "error_summary", "排查", "worker", "平台暂时没有返回匹配内容"):
                    assert internal not in body, internal
                assert strip.bounding_box()["height"] <= (50 if width > 700 else 160)
                assert page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1")
                for viewport in ((1920, 1024, 701, width) if width > 700 else (width,)):
                    page.set_viewport_size({"width": viewport, "height": 860})
                    assert notice.evaluate("""note => {
                        const rect = note.getBoundingClientRect()
                        return ['.main-nav', '.search-box', '.home-back', '.search-local-entry'].every(selector => {
                            const target = document.querySelector(selector).getBoundingClientRect()
                            return rect.top >= target.bottom || rect.bottom <= target.top ||
                                rect.left >= target.right || rect.right <= target.left
                        })
                    }"""), f"Notice covers a search or navigation control at {viewport}px"
                notice.locator("[data-close-button]").click()
                expect(notice).to_have_count(0)
                page.locator(".home-back").click()
                page.locator(".home-last-search").click()
                expect(strip).to_be_visible()
                expect(notice).to_have_count(0)

                current = {**job, "overall": "failed", "results": [], "platforms": {
                    "xhs": {"status": "login_required", "result_count": 0, "error_summary": "请到设置更新登录"},
                    "zhihu": {"status": "failed", "result_count": 0, "error_summary": "仅用于状态条的提示"},
                }}
                page.reload()
                expect(page.get_by_text("所有平台搜索失败", exact=True)).to_be_visible()
                expect(strip).to_contain_text("S04")
                expect(strip).to_contain_text("S01")
                expect(strip).to_contain_text("未登录")
                expect(notice).to_have_count(1)
                expect(notice).to_contain_text("小红书 S04")
                expect(notice).to_contain_text("知乎 S01")
                expect(notice.locator("[data-button]")).to_contain_text("前往账号设置")
                expect(strip.get_by_role("button", name="前往账号设置", exact=True)).to_be_visible()
                page.wait_for_function(f"() => {pref}.length === 2")
                assert page.evaluate(pref) == ["douyin", "bilibili"]
                assert "仅用于状态条的提示" not in page.locator("body").inner_text()
                assert page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1")
                page.screenshot(path=output / f"failed-{width}.png")
                if width > 700:
                    notice.locator("[data-button]").click()
                else:
                    strip.get_by_role("button", name="前往账号设置", exact=True).click()
                expect(page).to_have_url(origin + "/#/settings/accounts")
                expect(page.locator(".accounts-page .settings-title h2").first).to_have_text("账号与登录")
                page.wait_for_load_state("networkidle")
                page.close()
            # Fetching a platform that was not selected must not claim to have unchecked it.
            current = {**job, "overall": "partial", "results": results[:1], "platforms": {
                "xhs": {"status": "succeeded", "result_count": 1},
                "douyin": {"status": "empty", "result_count": 0},
            }}
            page = context.new_page()
            page.on("pageerror", lambda error: errors.append(str(error)))
            page.goto(origin + "/?single#/search")
            notice = page.locator(".siye-toast-info")
            expect(notice).to_contain_text("这次没有取到内容")
            expect(notice).not_to_contain_text("取消")
            assert page.evaluate(pref) == ["xhs"]
            expect(notice).to_have_count(0, timeout=9000)
            assert not errors, errors
            assert not searches, searches
            browser.close()
    finally:
        server.shutdown()
        server.server_close()
    print("PASS platform statuses, saved selections, login link, cooldown and narrow layout")


if __name__ == "__main__":
    main()
