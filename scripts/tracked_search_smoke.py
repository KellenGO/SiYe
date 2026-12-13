"""Run the tracked-search UI through multiple checks without accessing real accounts."""

from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlsplit

from fastapi import FastAPI
from fastapi.staticfiles import StaticFiles
from fastapi.testclient import TestClient
from playwright.sync_api import expect, sync_playwright

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "build" / "search-flow"
ORIGIN = "http://127.0.0.1:5173"


def main():
    OUTPUT.mkdir(parents=True, exist_ok=True)
    when = datetime.now(timezone.utc).isoformat()
    rows = [
        {"platform": "douyin", "content_id": str(i), "content_type": "video", "author": "小舟",
         "url": f"https://www.douyin.com/video/{i}?secret=hidden", "title": title, "rank": i,
         "metrics": {}, "published_at": when}
        for i, title in enumerate(["通勤骑行实测", "骑行装备团购", "黄浦江畔骑行路线", "地铁体验"], 1)
    ]
    start = {"job_id": "first", "keyword": "通勤", "overall": "completed", "created_at": when,
             "completed_at": when, "hydration_status": "completed", "results": rows[:2],
             "platforms": {"douyin": {"status": "succeeded", "result_count": 2}}}
    fixtures = {
        "/api/search/jobs/current": start, "/api/search/jobs/first": start,
        "/api/search/accounts": {"accounts": []}, "/api/library/items": {"items": []},
        "/api/library/collections": {"collections": []}, "/api/library/stats": {"total": 0},
        "/api/health": {"status": "ok", "environment_status": "ok"},
        "/api/ai/conversations": {"items": []}, "/api/ai/config": {"configured": False, "profiles": []},
    }
    requests = []
    app = FastAPI()
    app.mount("/", StaticFiles(directory=ROOT / "webui" / "dist", html=True))
    with TestClient(app, base_url=ORIGIN) as client, sync_playwright() as pw:
        def respond(route):
            request = route.request
            if not request.url.startswith(ORIGIN + "/"):
                return route.abort()
            path = urlsplit(request.url).path
            if path == "/api/search/jobs" and request.method == "POST":
                requests.append(request.post_data_json)
                identity = f"check-{len(requests)}"
                job = {**start, "job_id": identity, "results": rows}
                if len(requests) == 2:
                    job.update(overall="cancelled", platforms={"douyin": {"status": "cancelled", "result_count": 0}})
                fixtures["/api/search/jobs/current"] = fixtures[path + "/" + identity] = job
                return route.fulfill(json={**job, "overall": "running", "results": []})
            if path in fixtures:
                return route.fulfill(json=fixtures[path])
            if path.startswith("/api/"):
                return route.fulfill(status=404, json={"detail": "unavailable"})
            res = client.get(path)
            return route.fulfill(status=res.status_code, body=res.content, content_type=res.headers.get("content-type"))

        browser = pw.chromium.launch(channel="msedge", headless=True)
        context = browser.new_context(viewport={"width": 1366, "height": 900}, reduced_motion="reduce")
        context.route("**/*", respond)
        context.add_init_script(
            "localStorage.setItem('mediacrawler_license_accepted','true');"
            "localStorage.setItem('siye_onboarding_preference_v1','completed');"
            "if (!sessionStorage.aggregate_search_job_id) sessionStorage.aggregate_search_job_id='first';"
        )
        errors = []
        page = context.new_page()
        page.set_default_timeout(6000)
        page.on("pageerror", lambda error: errors.append(str(error)))

        def report_render_error(message):
            if message.text.startswith("SiYe UI render failed"):
                errors.append(message.text)
                print(message.text, flush=True)

        page.on("console", report_render_error)

        def button(name):
            return page.get_by_role("button", name=name, exact=True)

        def saved():
            return page.evaluate("localStorage.siye_search_tracks_v1")

        page.goto(ORIGIN + "/#/search")
        expect(page.locator(".search-shell .search-destinations .search-local-entry")).to_be_visible()
        expect(page.locator(".search-shell .search-box .search-local-entry")).to_have_count(0)
        expect(page.locator(".search-shell .search-ai-mode")).to_have_count(0)
        page.evaluate("""localStorage.setItem('aggregate_search_history', JSON.stringify([
          {keyword:'骑行路线', platforms:['douyin'], searchedAt:new Date().toISOString()}
        ]))""")
        page.reload()
        primary = page.locator(".search-shell .search-box input")
        scope = page.locator(".search-shell .search-scope")
        before_scope = scope.bounding_box()
        primary.click()
        suggestions = page.locator(".search-shell .search-popover-card")
        expect(suggestions).to_be_visible()
        popup = suggestions.bounding_box()
        assert scope.bounding_box() == before_scope
        assert popup["y"] + popup["height"] > before_scope["y"]
        expect(page.get_by_role("button", name="搜本机", exact=True)).to_be_visible()
        primary.press("Escape")
        expect(suggestions).to_have_count(0)
        page.get_by_label("结果内关键词").fill("骑行")
        page.locator(".result-filter-toggle").click()
        page.get_by_label("排除词").fill("团购")
        button("最新").click()
        button("追踪搜索").click()
        expect(button("已追踪")).to_be_visible()
        assert "secret" not in saved()
        page.reload()
        button("返回首页").click()
        expect(page.locator(".track-row")).to_contain_text("通勤")
        shortcuts = page.locator(".home .search-destinations")
        for selector in (".search-local-entry", ".search-ai-mode", ".home-last-search"):
            expect(shortcuts.locator(selector)).to_be_visible()
        bounds = page.locator(".home .search-scope").bounding_box()
        assert shortcuts.bounding_box()["y"] >= bounds["y"] + bounds["height"]
        assert requests == []
        button("检查更新").click()
        expect(page.locator(".track-delta")).to_contain_text("新发现 1 个来源")
        for width in (320, 390, 1366):
            page.set_viewport_size({"width": width, "height": 860})
            expect(button("只看新发现")).to_be_visible()
            expect(button("AI 对比两次发现")).to_be_visible()
            page.screenshot(path=OUTPUT / f"updates-{width}.png")
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), width
            expect(page.locator(".local-content-card").first).to_be_in_viewport()
            platform_row_count = page.locator(".search-scope .platform-choice-group").evaluate_all(
                "groups => new Set(groups.map(group => group.getBoundingClientRect().top)).size"
            )
            assert platform_row_count == (2 if width == 320 else 1), width
            assert page.locator(".result-platform-row .tabs").evaluate(
                "el => el.scrollWidth <= el.clientWidth + 1"
            ), width
        assert len(requests) == 1 and requests[0]["bypass_cache"] and requests[0]["platforms"] == ["douyin"]
        expect(page.get_by_label("结果内关键词")).to_have_value("骑行")
        expect(button("最新")).to_have_attribute("aria-pressed", "true")
        button("只看新发现").click()
        expect(page.locator(".results-block")).to_contain_text("黄浦江畔骑行路线")
        expect(page.locator(".results-block")).not_to_contain_text("通勤骑行实测")
        button("查看全部匹配").click()
        expect(page.locator(".results-block")).to_contain_text("通勤骑行实测")
        expect(page.locator(".results-block")).not_to_contain_text("骑行装备团购")
        previous = saved()
        button("AI 对比两次发现").click()
        preview = page.locator(".ai-selection-preview")
        expect(preview.locator("li").first).to_contain_text("上次样本")
        expect(preview.locator("li").last).to_contain_text("本次新发现")
        draft = page.locator(".ai-composer textarea")
        assert "通勤" in draft.input_value()
        page.screenshot(path=OUTPUT / "tracked-compare.png")
        preview.locator("li button").first.click()
        expect(draft).to_have_value("")
        page.goto(ORIGIN + "/#/search")
        page.reload()
        expect(page.locator(".track-delta")).to_contain_text("新发现 1 个来源")
        expect(button("最新")).to_have_attribute("aria-pressed", "true")
        assert saved() == previous and len(requests) == 1
        button("返回首页").click()
        expect(page.locator(".track-row summary")).to_contain_text("抖音")
        expect(button("取消追踪")).to_have_count(0)
        button("AI 对比两次发现").click()
        expect(preview.locator("li").last).to_contain_text("本次新发现")
        assert saved() == previous and len(requests) == 1
        page.go_back()
        page.locator(".track-row summary").click()
        expect(page.locator(".track-row")).to_contain_text("排除 团购")
        expect(page.locator(".track-row a")).to_have_attribute("href", "https://www.douyin.com/video/3")
        for width in (1366, 390, 320):
            page.set_viewport_size({"width": width, "height": 860})
            page.locator(".track-row").scroll_into_view_if_needed()
            page.screenshot(path=OUTPUT / f"tracked-{width}.png")
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), width
        button("检查更新").click()
        expect(page.get_by_text("已取消", exact=False).first).to_be_visible()
        assert saved() == previous
        button("返回首页").click()
        button("检查更新").click()
        expect(page.locator(".track-delta")).to_contain_text("新发现 0 个来源")
        expect(button("AI 对比两次发现")).to_have_count(0)
        expect(button("只看新发现")).to_have_count(0)
        assert len(requests) == 3
        button("返回首页").click()
        page.locator(".track-row summary").click()
        button("取消追踪").click()
        page.get_by_role("dialog").get_by_role("button", name="取消追踪").click()
        expect(page.locator(".track-row")).to_have_count(0)
        assert saved() == "[]" and not errors, errors
        browser.close()
    print("Tracked search UI passed")


if __name__ == "__main__":
    main()
