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
    fixtures = {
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
            )
            errors = []
            page = context.new_page()
            page.set_default_timeout(6000)
            page.on("pageerror", lambda error: errors.append(str(error)))
            page.goto(f"{origin}/#/favorites/local")
            page.locator('[data-local-folder="all"]').click()
            page.get_by_role("button", name="批量管理", exact=True).click()
            page.get_by_role("checkbox", name="选择当前全部结果").check()
            selected = page.locator(".library-batch").filter(has_text="从本机彻底删除")
            expect(selected).to_contain_text("已选 3 条")
            query = page.get_by_label("结果内关键词")
            query.fill("公路车")
            expect(selected).to_contain_text("已选 1 条")
            query.fill("没有匹配结果")
            expect(selected).to_have_count(0)
            query.fill("")
            expect(selected).to_contain_text("已选 3 条")
            assert not errors, errors
            browser.close()
    finally:
        server.shutdown()
        server.server_close()
    print("Retrieval filter checks passed")


if __name__ == "__main__":
    main()
