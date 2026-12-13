"""Run the unified local search UI against real local stores without external access."""

from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from fastapi import FastAPI
from fastapi.staticfiles import StaticFiles
from fastapi.testclient import TestClient
from playwright.sync_api import expect, sync_playwright

from api.routers.local_search import local_search_router
from api.services.ai_mode import get_ai_store
from api.services.ai_store import AiStore
from api.services.library_store import LibraryStore, get_library_store
from api.services.remote_favorites_store import RemoteFavoritesStore, get_remote_favorites_store
from api.services.watch_history_store import ViewHistoryStore, get_history_store

OUTPUT = ROOT / "build" / "search-flow"
ORIGIN = "http://127.0.0.1:5173"


def _post(platform: str, content_id: str, title: str, **overrides: object) -> dict:
    base = {
        "platform": platform,
        "content_id": content_id,
        "content_type": "note",
        "title": title,
        "snippet": "实测体验记录",
        "author": "本地测试用户",
        "url": f"https://www.xiaohongshu.com/explore/{content_id}",
        "published_at": "2026-10-01T00:00:00Z",
        "cover_url": None,
        "metrics": {"like_count": 18},
    }
    base.update(overrides)
    return base


def main() -> None:
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        db_path = tmp_path / "local.db"
        library = LibraryStore(db_path)
        remote = RemoteFavoritesStore(db_path)
        history = ViewHistoryStore(db_path)
        ai_store = AiStore(tmp_path / "ai-conversations")

        col = library.create_collection("厨房电器")
        library.add_item(
            _post("xhs", "fav1", "半自动咖啡机长期使用清单"),
            note="水泵声音小，适合家用咖啡机",
            collection_ids=[col["id"]],
        )
        library.add_item(
            _post("douyin", "fav2", "咖啡机开箱测评", url="https://www.douyin.com/video/fav2"),
            note="开箱带货视频",
        )
        remote.save_platform(
            "zhihu",
            [
                _post(
                    "zhihu",
                    "sync1",
                    "家用咖啡机怎么选不踩坑",
                    content_type="answer",
                    url="https://www.zhihu.com/question/1/answer/sync1",
                    collection_names=["耐用品清单"],
                )
            ],
            status="succeeded",
            account_key="zhihu-1",
        )
        history.record_view(
            _post(
                "bilibili",
                "hist1",
                "咖啡机除垢教程",
                content_type="video",
                url="https://www.bilibili.com/video/BV1coffee",
            )
        )
        conv = ai_store.new_conversation("咖啡机对比分析", ["xhs", "zhihu"])
        conv["turns"] = [
            {"id": "t1", "question": "家用咖啡机买哪款？", "answer": "建议关注锅炉温控。"},
            {"id": "t2", "question": "咖啡机维修费用高吗？", "answer": "过保换水泵一般两百左右。"},
        ]
        ai_store.save_conversation(conv)

        app = FastAPI()
        app.include_router(local_search_router)
        app.dependency_overrides[get_library_store] = lambda: library
        app.dependency_overrides[get_remote_favorites_store] = lambda: remote
        app.dependency_overrides[get_history_store] = lambda: history
        app.dependency_overrides[get_ai_store] = lambda: ai_store
        app.mount("/", StaticFiles(directory=ROOT / "webui" / "dist", html=True))

        fixtures = {
            "/api/search/jobs/current": None,
            "/api/search/accounts": {"accounts": []},
            "/api/library/items": library.list_items(),
            "/api/library/collections": {"collections": library.list_collections(), "total": 1},
            "/api/library/stats": library.stats(),
            "/api/health": {"status": "ok", "environment_status": "ok"},
            "/api/ai/config": {"configured": False, "profiles": []},
            "/api/ai/conversations": {"items": ai_store.list_conversations()},
            f"/api/ai/conversations/{conv['id']}": conv,
        }

        with TestClient(app, base_url=ORIGIN) as client, sync_playwright() as pw:
            def respond(route):
                request = route.request
                if not request.url.startswith(ORIGIN + "/"):
                    return route.abort()
                parsed = urlsplit(request.url)
                path = parsed.path
                if path == "/api/local-search":
                    target = path + (f"?{parsed.query}" if parsed.query else "")
                    res = client.get(target, headers={"Host": "127.0.0.1:5173"})
                    return route.fulfill(
                        status=res.status_code,
                        body=res.content,
                        content_type=res.headers.get("content-type"),
                    )
                if path in fixtures:
                    data = fixtures[path]
                    if data is None:
                        return route.fulfill(status=404, json={"detail": "none"})
                    return route.fulfill(json=data)
                if path.startswith("/api/"):
                    return route.fulfill(status=404, json={"detail": "unavailable"})
                res = client.get(path)
                return route.fulfill(
                    status=res.status_code,
                    body=res.content,
                    content_type=res.headers.get("content-type"),
                )

            browser = pw.chromium.launch(channel="msedge", headless=True)
            context = browser.new_context(viewport={"width": 1366, "height": 900}, reduced_motion="reduce")
            context.route("**/*", respond)
            context.add_init_script(
                "localStorage.setItem('mediacrawler_license_accepted','true');"
                "localStorage.setItem('siye_onboarding_preference_v1','completed');"
                "const platforms = ['xhs','douyin','bilibili','zhihu'];"
                "localStorage.setItem('aggregate_search_platform_pref', JSON.stringify(platforms));"
                "localStorage.setItem('aggregate_search_history', JSON.stringify(["
                "{keyword:'咖啡机选购', platforms, searchedAt:new Date().toISOString()},"
                "...Array.from({length:9}, (_, i) => ({keyword:'测试历史 '+i, platforms, searchedAt:new Date().toISOString()}))]));"
            )
            errors = []
            outbound_actions = []
            page = context.new_page()
            page.on("request", lambda request: outbound_actions.append(request.url)
                    if request.method == "POST" and request.url.startswith((ORIGIN + "/api/search", ORIGIN + "/api/ai"))
                    else None)
            page.set_default_timeout(6000)
            page.on("pageerror", lambda error: errors.append(str(error)))

            page.goto(ORIGIN + "/")
            page.get_by_role("button", name="本机搜索", exact=True).click()
            expect(page.locator(".local-search-overview-grid")).to_contain_text("2 条")
            page.get_by_role("button", name="在相关备注中搜索").click()
            expect(page.get_by_label("搜索本机记录")).to_be_focused()
            expect(page.get_by_label("搜索本机记录")).to_have_attribute("placeholder", "在相关备注中搜索")
            page.screenshot(path=str(OUTPUT / "local-overview.png"))
            page.get_by_label("搜索本机记录").fill("咖啡机")
            expect(page.get_by_role("tab", name="相关备注 1")).to_have_attribute("aria-selected", "true")
            page.get_by_role("button", name="清除筛选条件").click()
            expect(page.get_by_label("搜索本机记录")).to_have_value("咖啡机")

            page.goto(ORIGIN + "/")
            primary = page.locator(".home .search-input-wrap input")
            suggestions = page.locator(".home .search-popover-card")
            quick = page.locator(".home .search-destinations")
            scope = page.locator(".home .search-scope")
            box = page.locator(".home .search-box")
            expect(page.locator(".home .search-box .search-destinations")).to_have_count(0)
            expect(quick.get_by_role("button", name="AI 模式")).to_be_visible()
            panels = page.locator(".home-panels")
            # Select a history word with the keyboard, keeping today's platform choices.
            douyin = scope.locator("[data-platform=douyin]")
            douyin.click()
            expect(douyin).to_have_attribute("aria-pressed", "false")
            expect(box.locator(".search-focus-key")).to_be_visible()
            douyin.dispatch_event("keydown", {"key": "/", "isComposing": True})
            expect(douyin).to_be_focused()
            page.keyboard.press("/")
            expect(primary).to_be_focused()
            expect(suggestions).to_be_visible()
            expect(box.locator(".search-focus-key")).to_be_hidden()
            primary.dispatch_event("keydown", {"key": "ArrowDown", "isComposing": True})
            expect(primary).to_be_focused()
            primary.dispatch_event("keydown", {"key": "Escape", "isComposing": True})
            expect(suggestions).to_be_visible()
            choices = suggestions.locator(".search-popover-item")
            page.keyboard.press("ArrowDown")
            expect(choices.first).to_be_focused()
            page.keyboard.press("ArrowUp")
            expect(primary).to_be_focused()
            page.keyboard.press("Escape")
            expect(suggestions).to_have_count(0)
            page.keyboard.press("ArrowUp")
            expect(choices.last).to_be_focused()
            expect(choices.last).to_be_in_viewport()
            page.keyboard.press("ArrowDown")
            expect(primary).to_be_focused()
            page.keyboard.press("ArrowDown")
            page.keyboard.press("ArrowDown")
            expect(choices.nth(1)).to_be_focused()
            expect(choices.nth(1)).to_be_in_viewport()
            page.screenshot(path=str(OUTPUT / "recent-keyboard.png"))
            page.keyboard.press("Enter")
            expect(primary).to_be_focused()
            expect(primary).to_have_value("测试历史 0")
            expect(suggestions).to_have_count(0)
            expect(douyin).to_have_attribute("aria-pressed", "false")
            douyin.focus()
            page.keyboard.press("/")
            expect(primary).to_be_focused()
            assert primary.evaluate("el => el.selectionStart === 0 && el.selectionEnd === el.value.length")
            page.keyboard.press("/")
            expect(primary).to_have_value("/")
            expect(suggestions).to_have_count(0)
            primary.fill("")
            recent = "JSON.parse(localStorage.getItem('aggregate_search_history'))"
            before_clear = page.evaluate(recent)
            page.keyboard.press("Tab")
            expect(suggestions.locator(".search-popover-clear")).to_be_focused()
            page.keyboard.press("Enter")
            clear_dialog = page.get_by_role("dialog", name="清空 10 条最近搜索？")
            cancel = clear_dialog.get_by_role("button", name="取消", exact=True)
            expect(cancel).to_be_focused()
            page.keyboard.press("/")
            expect(cancel).to_be_focused()
            page.keyboard.press("Enter")
            expect(primary).to_be_focused()
            expect(suggestions).to_be_visible()
            assert page.evaluate(recent) == before_clear
            page.keyboard.press("Escape")
            clear_panel = page.locator(".home-history").get_by_role("button", name="清空", exact=True)
            clear_panel.click()
            expect(cancel).to_be_focused()
            page.keyboard.press("Escape")
            expect(clear_panel).to_be_focused()
            assert page.evaluate(recent) == before_clear
            douyin.click()
            expect(douyin).to_have_attribute("aria-pressed", "true")
            for width, height in ((1366, 900), (390, 844), (320, 680)):
                page.set_viewport_size({"width": width, "height": height})
                primary.press("Escape")
                expect(suggestions).to_have_count(0)
                before = [element.bounding_box() for element in (box, quick, scope, panels)]
                primary.click()
                expect(suggestions).to_be_visible()
                source, shortcuts, platforms, _ = (element.bounding_box() for element in (box, quick, scope, panels))
                popup = suggestions.bounding_box()
                assert before == [element.bounding_box() for element in (box, quick, scope, panels)]
                assert abs(popup["x"] - source["x"]) <= 1 and abs(popup["width"] - source["width"]) <= 1
                assert abs(popup["y"] - (source["y"] + source["height"])) <= 1
                assert platforms["y"] + platforms["height"] <= shortcuts["y"]
                assert popup["y"] + popup["height"] > platforms["y"]
                assert suggestions.locator("ul").evaluate("el => el.scrollHeight > el.clientHeight")
                expect(quick.get_by_role("button", name="AI 模式")).to_be_in_viewport()
                if width < 768:
                    expect(suggestions.locator(".search-recent-keys")).to_be_hidden()
                assert page.evaluate("document.documentElement.scrollWidth <= window.innerWidth + 1")
                page.screenshot(path=str(OUTPUT / f"recent-search-{width}.png"))
            entry = suggestions.get_by_role("button", name="咖啡机选购", exact=False).first
            entry.focus()
            entry.press("Escape")
            expect(primary).to_be_focused()
            expect(suggestions).to_have_count(0)
            primary.click()  # Already focussed; a click must still reopen the suggestion panel.
            entry.click()
            expect(primary).to_have_value("咖啡机选购")
            expect(primary).to_be_focused()
            expect(suggestions).to_have_count(0)
            for button in scope.locator(".platform-choice").all():
                expect(button).to_have_attribute("aria-pressed", "true")
            primary.fill("咖啡机")
            expect(suggestions).to_have_count(0)
            for width in (1366, 390, 320):
                page.set_viewport_size({"width": width, "height": 844})
                expect(page.get_by_role("button", name="搜本机", exact=True)).to_be_in_viewport()
                assert page.locator(".home .platform-choice-group").evaluate_all(
                    "groups => groups.every(group => group.offsetTop === groups[0].offsetTop)"
                )
                assert page.evaluate("document.documentElement.scrollWidth <= window.innerWidth + 1")
                page.screenshot(path=str(OUTPUT / f"home-entry-{width}.png"))
            page.get_by_role("button", name="搜本机", exact=True).click()
            expect(page.get_by_label("搜索本机记录")).to_have_value("咖啡机")
            page.set_viewport_size({"width": 1366, "height": 900})
            local_tab = page.get_by_role("tab", name="相关备注 1")
            local_tab.focus()
            page.keyboard.press("/")
            expect(local_tab).to_be_focused()

            page.get_by_label("排除词").fill("开箱")
            expect(page.locator(".local-search-summary")).to_contain_text("全部命中5")
            expect(page.locator(".local-search-sections")).to_contain_text("半自动咖啡机长期使用清单")
            expect(page.locator(".local-search-sections")).not_to_contain_text("咖啡机开箱测评")
            expect(page.locator(".local-search-sections")).to_contain_text("水泵声音小，适合家用咖啡机")
            expect(page.locator(".local-search-sections")).to_contain_text("咖啡机除垢教程")
            expect(page.locator(".local-search-sections")).to_contain_text("家用咖啡机怎么选不踩坑")
            expect(page.locator(".local-search-sections")).to_contain_text("咖啡机对比分析")

            page.screenshot(path=str(OUTPUT / "local-search-all.png"))

            # Click into Notes tab and verify note card opens detail drawer
            page.get_by_role("tab", name="相关备注 1").click()
            page.locator(".local-search-note-card").first.click()
            expect(page.locator(".local-content-drawer")).to_be_visible()
            page.get_by_role("button", name="关闭内容详情").click()

            # Follow an AI match and return with the same local query and filters.
            page.get_by_role("tab", name="AI 对话 1").click()
            page.locator(".local-search-ai-card").first.click()
            expect(page.locator(".ai-mode-shell")).to_be_visible()
            expect(page.locator("[data-turn-id='t2']")).to_be_visible()

            page.go_back()
            expect(page.get_by_label("搜索本机记录")).to_have_value("咖啡机")
            expect(page.get_by_label("排除词")).to_have_value("开箱")
            expect(page.get_by_role("tab", name="AI 对话 1")).to_have_attribute("aria-selected", "true")
            page.get_by_role("tab", name="全部命中 5").click()
            page.set_viewport_size({"width": 390, "height": 844})
            expect(page.locator(".local-search-note-card")).to_be_visible()
            page.screenshot(path=str(OUTPUT / "local-search-mobile.png"))
            assert page.evaluate("document.documentElement.scrollWidth <= window.innerWidth + 1")
            page.goto(ORIGIN + "/")
            page.set_viewport_size({"width": 320, "height": 680})
            primary.click()
            suggestions.locator(".search-popover-clear").click()
            expect(cancel).to_be_focused()
            expect(clear_dialog).to_contain_text("我的追踪")
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth + 1")
            page.screenshot(path=str(OUTPUT / "clear-recent-mobile.png"))
            platform_key = "localStorage.getItem('aggregate_search_platform_pref')"
            before_platforms = page.evaluate(platform_key)
            clear_dialog.get_by_role("button", name="清空", exact=True).click()
            expect(primary).to_be_focused()
            expect(page.locator(".home-history-empty")).to_be_visible()
            expect(suggestions).to_have_count(0)
            page.wait_for_function("() => localStorage.getItem('aggregate_search_history') === '[]'")
            assert page.evaluate(platform_key) == before_platforms
            # The init script seeds the fixture again on reload, so test the panel independently.
            page.reload()
            clear_panel.click()
            clear_dialog.get_by_role("button", name="清空", exact=True).click()
            expect(page.locator("#home-history-heading")).to_be_focused()
            expect(page.locator(".home-history-empty")).to_be_visible()
            assert page.evaluate(recent) == []
            assert outbound_actions == [], outbound_actions

            assert errors == [], f"Unexpected page errors: {errors}"
            browser.close()


if __name__ == "__main__":
    main()
