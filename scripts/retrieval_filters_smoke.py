"""Test local filtering and batch selection on the built web UI using only fixtures."""

import threading
from datetime import datetime, timedelta, timezone
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import expect, sync_playwright


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "build" / "retrieval-preview"


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def main():
    OUTPUT.mkdir(exist_ok=True, parents=True)
    now = datetime.now(timezone.utc)
    recent = (now - timedelta(days=1)).isoformat()
    older = (now - timedelta(days=60)).isoformat()
    items = [
        {"platform": platform, "content_id": str(index), "title": title, "author": author,
         "url": url, "content_type": kind, "published_at": published,
         "snippet": "通勤骑行体验", "metrics": metrics, "rank": index}
        for index, (platform, title, author, kind, published, metrics, url) in enumerate([
            ("xhs", "折叠车体验", "岛上骑行", "note", older, {"comment_count": 9}, "https://www.xiaohongshu.com/explore/1"),
            ("bilibili", "公路车实测", "游鱼", "video", recent, {"comment_count": 0}, "https://www.bilibili.com/video/BV2"),
            ("zhihu", "通勤车怎么选", "山路以北", "article", recent, {}, "https://zhuanlan.zhihu.com/p/3"),
        ], 1)
    ]
    job = {"job_id": "filter", "keyword": "通勤", "overall": "completed", "created_at": recent,
           "completed_at": recent, "hydration_status": "completed", "results": items,
           "platforms": {row["platform"]: {"status": "succeeded", "result_count": 1} for row in items}}
    fixtures = {
        "/api/search/jobs/current": job,
        "/api/search/jobs/filter": job,
        "/api/history/views": {"items": [
            {"id": i, "result": item, "last_viewed_at": recent if i < 3 else older,
             "first_viewed_at": older, "view_count": 1 if i == 2 else 3}
            for i, item in enumerate(items, 1)
        ]},
        "/api/library/stats": {"total": 3, "saved_count": 3},
        "/api/library/items": {"items": [
            {"id": i, "result": item, "saved": True, "saved_at": recent,
             "note": "地铁换乘" if i == 1 else "", "collections": [{"id": 1, "name": "出行"}]}
            for i, item in enumerate(items, 1)
        ]},
        "/api/library/collections": {"collections": [{"id": 1, "name": "出行", "item_count": 3}]},
        "/api/search/accounts": {"accounts": []},
        "/api/health": {"status": "ok", "environment_status": "ok"},
    }
    server = ThreadingHTTPServer(("127.0.0.1", 0), partial(QuietHandler, directory=str(ROOT / "webui/dist")))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    origin = f"http://127.0.0.1:{server.server_port}"

    def respond(route):
        url = route.request.url
        if not url.startswith(origin + "/"):
            return route.abort()
        path = urlsplit(url).path
        if path in fixtures:
            return route.fulfill(json=fixtures[path])
        if path.startswith("/api/"):
            return route.fulfill(status=404, json={"detail": "unavailable"})
        return route.continue_()

    try:
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(channel="msedge", headless=True)
            context = browser.new_context(viewport={"width": 1366, "height": 900}, reduced_motion="reduce")
            context.route("**/*", respond)
            context.add_init_script(
                "localStorage.setItem('mediacrawler_license_accepted','true');"
                "localStorage.setItem('siye_onboarding_preference_v1','completed');"
                "sessionStorage.setItem('aggregate_search_job_id','filter');"
            )
            errors = []
            page = context.new_page()
            page.set_default_timeout(6000)
            page.on("pageerror", lambda error: errors.append(str(error)))
            page.goto(f"{origin}/#/favorites/local")
            page.locator('[data-local-folder="all"]').click()
            page.get_by_role("button", name="查看内容信息：折叠车体验", exact=True).click()
            drawer = page.locator(".local-content-drawer")
            drawer.get_by_role("button", name="编辑备注 折叠车体验").click()
            note = drawer.locator("textarea")
            note.fill("暂存的草稿")
            position = drawer.locator(".reader-pager > span").inner_text()
            note.press("ArrowLeft")
            expect(note).to_be_focused()
            expect(drawer.locator(".reader-pager > span")).to_have_text(position)
            step = "下一条" if not position.startswith("3 /") else "上一条"
            drawer.get_by_role("button", name=step, exact=True).click()
            confirm = page.get_by_role("dialog", name="放弃未保存的备注并切换内容？")
            expect(confirm).to_be_visible()
            cancel = confirm.get_by_role("button", name="取消", exact=True)
            expect(cancel).to_be_focused()
            page.keyboard.press("Shift+Tab")
            expect(confirm.get_by_role("button", name="放弃并切换", exact=True)).to_be_focused()
            page.keyboard.press("Tab")
            expect(cancel).to_be_focused()
            cancel.dispatch_event("keydown", {"key": "Escape", "isComposing": True})
            expect(confirm).to_be_visible()
            page.keyboard.press("Escape")
            expect(note).to_have_value("暂存的草稿")
            expect(note).to_be_focused()
            drawer.get_by_role("button", name=step, exact=True).click()
            confirm.get_by_role("button", name="放弃并切换", exact=True).click()
            expect(drawer.locator(".reader-pager > span")).not_to_have_text(position)
            expect(note).to_have_count(0)
            expect(drawer).not_to_contain_text("暂存的草稿")
            page.keyboard.press("Escape")
            expect(drawer).to_have_count(0)
            page.get_by_role("button", name="选择", exact=True).click()
            page.get_by_role("checkbox", name="选择当前全部结果").check()
            selected = page.locator(".result-selection-info")
            expect(selected).to_contain_text("已选 3 条")
            query = page.locator(".results-block:visible").get_by_label("结果内关键词")
            query.fill("公路车")
            expect(selected).to_contain_text("已选 1 条")
            query.fill("没有匹配结果")
            expect(selected).to_contain_text("已选 0 条")
            expect(page.get_by_role("button", name="整理", exact=True)).to_be_disabled()
            query.fill("")
            expect(selected).to_contain_text("已选 3 条")
            toggle = page.locator(".result-filter-toggle:visible")
            filters = page.locator(".result-filters:visible")
            cards = page.locator(".local-content-card:visible")
            toggle.click()
            filters.get_by_text("有备注", exact=True).click()
            query.fill("换乘 出行 骑行")
            expect(selected).to_contain_text("已选 1 条")
            expect(cards).to_have_count(1)
            expect(cards.first).to_contain_text("折叠车体验")
            page.screenshot(path=OUTPUT / "filters-saved.png")
            page.goto(f"{origin}/#/history")
            expect(cards).to_have_count(3)
            toggle.click()
            filters.get_by_text("近 7 天").click()
            expect(cards).to_have_count(2)
            filters.get_by_text("看过多次").click()
            expect(cards).to_have_count(1)
            expect(cards.first).to_contain_text("折叠车体验")
            expect(cards.first).to_contain_text("共 3 次")
            page.screenshot(path=OUTPUT / "filters-history.png")
            page.goto(f"{origin}/#/search")
            expect(cards).to_have_count(3)
            toggle.click()
            filters.get_by_label("排除词").fill("公路车 山路")
            expect(cards).to_have_count(1)
            expect(cards.first).to_contain_text("折叠车体验")
            toggle.click()
            expect(cards).to_have_count(1)
            page.get_by_role("button", name="清除筛选").click()
            expect(cards).to_have_count(3)
            toggle.click()
            expect(filters.get_by_label("排除词")).to_have_value("")
            filters.get_by_text("有评论", exact=True).click()
            expect(cards).to_have_count(1)
            filters.get_by_text("近 7 天").click()
            expect(cards).to_have_count(0)
            toggle.click()
            suggestion = page.locator(".result-recovery:visible")
            expect(suggestion).to_contain_text("没有符合当前条件的内容")
            expect(suggestion.get_by_role("button")).to_have_count(2)
            expect(suggestion.get_by_role("button", name="不限时间")).to_contain_text("1 条")
            expect(suggestion.get_by_role("button", name="取消「有评论」")).to_contain_text("2 条")
            for width in (1366, 390, 320):
                page.set_viewport_size({"width": width, "height": 900})
                page.screenshot(path=OUTPUT / f"empty-{width}.png")
                assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), width
            suggestion.get_by_role("button", name="不限时间").click()
            expect(query).to_be_focused()
            expect(cards).to_have_count(1)
            page.get_by_role("button", name="移除筛选「有评论」").click()
            expect(cards).to_have_count(3)
            expect(toggle).to_be_focused()
            query.fill("公路车")
            page.get_by_role("tab", name="小红书").click()
            expect(cards).to_have_count(0)
            expect(suggestion).to_contain_text("小红书")
            suggestion.get_by_role("button", name="查看全部平台").click()
            expect(query).to_have_value("公路车")
            expect(cards).to_have_count(1)
            page.get_by_role("button", name="清除筛选").click()
            expect(cards).to_have_count(3)
            toggle.click()
            filters.get_by_text("视频", exact=True).click()
            expect(cards).to_have_count(1)
            expect(cards.first).to_contain_text("公路车实测")
            for width in (1366, 390, 320):
                page.set_viewport_size({"width": width, "height": 900})
                toggle.scroll_into_view_if_needed()
                page.screenshot(path=OUTPUT / f"filters-{width}.png")
                assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), width
            assert not errors, errors
            browser.close()
    finally:
        server.shutdown()
        server.server_close()
    print("Retrieval filter checks passed")


if __name__ == "__main__":
    main()
