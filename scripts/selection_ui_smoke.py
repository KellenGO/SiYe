"""Exercise the built UI against the actual AI API with isolated platform and model fixtures."""

import json
import os
import sys
from datetime import datetime, timezone
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import urlsplit

from fastapi import FastAPI
from fastapi.staticfiles import StaticFiles
from fastapi.testclient import TestClient
from playwright.sync_api import expect, sync_playwright

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "build" / "search-flow"
ORIGIN = "http://127.0.0.1:5173"
sys.path.insert(0, str(ROOT))


def check(root):
    os.environ["SIYE_DATA_DIR"] = str(root)
    from api.routers import ai
    from api.routers.library import library_router
    from api.services.library_store import LibraryStore, get_library_store
    from api.services.ai_config import AiConfig
    from api.services.ai_mode import AiModeService
    from api.services.ai_store import AiStore

    OUTPUT.mkdir(parents=True, exist_ok=True)
    when = datetime.now(timezone.utc).isoformat()
    rows = [
        {"platform": p, "content_id": str(i), "content_type": kind, "author": author, "url": url,
         "title": title, "snippet": "维修实测", "rank": i, "metrics": {"like_count": i + 3}, "published_at": when}
        for i, (p, kind, title, author, url) in enumerate([
            ("douyin", "video", "扫地机器人维修费用，换水泵", "小舟", "https://www.douyin.com/video/1"),
            ("zhihu", "article", "扫地机器人维修费用，换主板", "小叶", "https://zhuanlan.zhihu.com/p/2"),
            ("bilibili", "video", "扫地机器人开箱", "小石", "https://www.bilibili.com/video/av3"),
        ], 1)
    ]
    job = {"job_id": "original", "keyword": "扫地机器人 维修费用", "overall": "completed", "created_at": when,
           "completed_at": when, "hydration_status": "completed", "results": rows,
           "platforms": {r["platform"]: {"status": "succeeded", "result_count": 1} for r in rows}}
    fixtures = {
        "/api/search/jobs/current": job, "/api/search/jobs/original": job,
        "/api/history/views": {"items": [
            {"id": i, "result": r, "last_viewed_at": when, "first_viewed_at": when, "view_count": 1}
            for i, r in enumerate(rows, 1)
        ]},
        "/api/search/accounts": {"accounts": []},
        "/api/health": {"status": "ok", "environment_status": "ok"},
    }
    asks, searches, reads, prompts = [], [], [], []

    async def collect(posts, on_item, cancel):
        reads.append([p["content_id"] for p in posts])
        for p in posts:
            await on_item(p, {"body": {"text": p["title"] + "，过保后维修花了两百元。"}})

    async def plan(creds, messages):
        return {"queries": ["扫地机器人 维修费用"]}

    async def search(query, platforms, cancel):
        searches.append(query)
        return {"results": [{**rows[0], "title": "补搜新发现", "url": "https://www.douyin.com/video/4", "content_id": "4"}]}

    async def stream(creds, messages, on_delta, cancel):
        prompts.append(json.dumps(messages, ensure_ascii=False))
        answer = "补搜新发现 [S3]" if "补搜新发现" in prompts[-1] else "维修项目不同，金额相同 [S1][S2]。"
        await on_delta(answer)
        return answer

    cfg = AiConfig(path=root / "config.json", cipher=lambda value, decrypt=False: value, legacy_path=root / "legacy.json")
    cfg.save("https://model.example/v1", "demo", "fake-key")
    ai.ai_config = cfg
    ai.ai_mode_service = AiModeService(config=cfg, store=AiStore(root / "convs"), search_fn=search, collect_fn=collect,
                                      llm_json_fn=plan, llm_stream_fn=stream)
    app = FastAPI()
    app.include_router(ai.ai_router)
    library = LibraryStore(root / "library.db")
    library.add_item(rows[0], note="私密备注", in_default=False)
    app.include_router(library_router)
    app.dependency_overrides[get_library_store] = lambda: library
    app.mount("/", StaticFiles(directory=ROOT / "webui" / "dist", html=True))

    with TestClient(app, base_url=ORIGIN) as client, sync_playwright() as pw:
        def respond(route):
            request = route.request
            if not request.url.startswith(ORIGIN + "/"):
                return route.abort()
            path = urlsplit(request.url).path
            if path in fixtures:
                return route.fulfill(json=fixtures[path])
            if path == "/api/ai/ask":
                asks.append(request.post_data_json)
            res = client.request(request.method, request.url[len(ORIGIN):], content=request.post_data_buffer,
                                 headers={"content-type": request.headers.get("content-type", "application/json")})
            return route.fulfill(status=res.status_code, body=res.content, content_type=res.headers.get("content-type"))

        browser = pw.chromium.launch(channel="msedge", headless=True)
        for width, height, origin in [(1366, 900, "search"), (390, 844, "favorites/local"), (320, 680, "history")]:
            context = browser.new_context(viewport={"width": width, "height": height}, reduced_motion="reduce")
            context.route("**/*", respond)
            context.add_init_script(
                "localStorage.setItem('mediacrawler_license_accepted','true');"
                "localStorage.setItem('siye_onboarding_preference_v1','completed');"
                "sessionStorage.setItem('aggregate_search_job_id','original');"
                + ("localStorage.setItem('mediacrawler_theme','dark');" if width == 390 else "")
            )
            errors = []
            page = context.new_page()
            page.set_default_timeout(5000)
            page.on("pageerror", lambda err: errors.append(str(err)))
            page.goto(f"{ORIGIN}/#/{origin}")
            if origin == "favorites/local":
                page.locator('[data-local-folder="all"]').click()
            block = page.locator(".results-block:visible")
            expect(block.locator(".result-batch-entry")).to_be_visible()
            page.screenshot(path=OUTPUT / f"entry-{width}.png")
            block.get_by_role("button", name="选择", exact=True).click()
            compare = block.get_by_role("button", name="AI 对比", exact=True)
            expect(compare).to_be_disabled()
            expect(block.get_by_role("button", name="导出", exact=True)).to_be_disabled()
            if origin == "search":
                cards = block.locator(".local-content-card .local-content-open")
                cards.first.click()
                expect(cards.first).to_have_attribute("aria-pressed", "true")
                expect(compare).to_be_disabled()
                cards.nth(1).click()
                expect(compare).to_be_enabled()
                block.get_by_role("button", name="导出", exact=True).click()
                expect(block.get_by_role("button", name="导出 CSV")).to_be_visible()
                page.keyboard.press("Escape")
                expect(block.locator(".is-selected")).to_have_count(2)
                expect(block.get_by_role("button", name="导出 CSV")).to_have_count(0)
                expect(compare).to_be_enabled()
                block.get_by_role("button", name="清空选择").click()
                expect(compare).to_be_disabled()
                block.get_by_role("button", name="退出多选").click()
                expect(block.locator(".result-selection-bar")).to_have_count(0)
                block.get_by_role("button", name="选择", exact=True).click()
            if origin == "history":
                block.get_by_role("button", name="列表", exact=True).click()
                entries = block.locator(".result-list-item")
                entries.first.locator(".result-title").click()
                entries.nth(1).locator(".result-cover").click()
                expect(block.locator(".is-selected")).to_have_count(2)
                expect(block.locator(".result-picker")).to_have_count(0)
                expect(block.get_by_role("button", name="从历史中移除")).to_have_count(0)
                expect(compare).to_be_enabled()
                for list_width in (1366, 390, 320):
                    page.set_viewport_size({"width": list_width, "height": 900})
                    expect(entries.first).to_have_css("outline-style", "none")
                    assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
                    page.screenshot(path=OUTPUT / f"history-list-{list_width}.png")
                block.get_by_role("button", name="网格", exact=True).click()
                expect(block.locator(".is-selected")).to_have_count(2)
                block.get_by_role("button", name="清空选择").click()
                page.set_viewport_size({"width": width, "height": height})
            block.get_by_role("checkbox", name="选择当前全部结果").check()
            block.get_by_label("结果内关键词").fill("维修费用")
            expect(block.locator(".selection-actions")).to_contain_text("向 AI 提问")
            if origin == "search":
                block.get_by_role("button", name="收藏所选", exact=True).click()
                expect(block.get_by_role("button", name="已全部收藏", exact=True)).to_be_disabled()
                previous = library.get_item("douyin", "1")
                assert previous["note"] == "私密备注" and not previous["in_default"]
                assert library.get_item("zhihu", "2")["in_default"]
                assert library.get_item("bilibili", "3") is None
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            page.screenshot(path=OUTPUT / f"select-{width}.png")
            before = len(asks)
            compare.click()
            draft = page.locator(".ai-composer textarea")
            expect(page.locator(".ai-selection-preview li")).to_have_count(2)
            expect(page.locator(".ai-composer-send")).to_be_enabled()
            expect(draft).to_have_value("请对比这些资料的主要观点、适用条件和相互矛盾的地方。区分亲身经历和转述，标出各自的出处以及暂时无法确认的结论。")
            assert len(asks) == before
            page.screenshot(path=OUTPUT / f"preview-{width}.png")
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            if width == 320:
                page.locator(".ai-selection-preview button").first.click()
                expect(page.locator(".ai-selection-preview li")).to_have_count(1)
                expect(draft).to_have_value("")
                page.get_by_role("button", name="取消选择", exact=True).click()
                expect(page.locator(".ai-starter-grid")).to_be_visible()
                assert len(asks) == before
                context.close()
                continue
            draft.fill("实际费用有何不同？")
            draft.press("Enter")
            try:
                expect(page.locator(".ai-cite-badge")).to_have_count(2)
            except AssertionError:
                print("Selection run", width, len(asks), reads, errors, page.locator(".ai-chat-main").inner_text())
                raise
            expect(page.locator(".ai-selection-scope")).to_be_visible()
            expect(page.locator(".ai-process-summary")).to_contain_text("2/2")
            assert {r["content_id"] for r in asks[-1]["selection"]} == {"1", "2"}
            assert "私密备注" not in json.dumps(asks[-1], ensure_ascii=False) + prompts[-1]
            assert set(reads[-1]) == {"1", "2"}
            assert not asks[-1].get("expand_search") and "补搜新发现" not in prompts[-1]
            page.screenshot(path=OUTPUT / f"locked-{width}.png")
            if width == 1366:
                assert not searches
                toggle = page.get_by_label("本轮允许补搜")
                toggle.check()
                draft.fill("再搜一下")
                draft.press("Enter")
                expect(page.locator(".ai-turn").last).to_contain_text("补搜新发现")
                expect(toggle).not_to_be_checked()
                expect(toggle).to_be_enabled()
                assert searches and asks[-1]["expand_search"]
                count = len(searches)
                draft.fill("总结一下")
                draft.press("Enter")
                expect(page.locator(".ai-turn")).to_have_count(3)
                expect(page.locator(".ai-turn").last).to_contain_text("维修项目不同")
                assert "补搜新发现" not in prompts[-1] and len(searches) == count
            assert not errors, errors
            context.close()
        # A long list must keep selection controls reachable without scrolling back.
        job["results"] = [
            {**rows[0], "content_id": str(i), "url": f"https://www.douyin.com/video/{i}", "title": f"维修记录 {i}"}
            for i in range(11, 52)
        ]
        context = browser.new_context(viewport={"width": 1280, "height": 760}, reduced_motion="reduce")
        context.route("**/*", respond)
        context.add_init_script(
            "localStorage.setItem('mediacrawler_license_accepted','true');"
            "localStorage.setItem('siye_onboarding_preference_v1','completed');"
            "sessionStorage.setItem('aggregate_search_job_id','original');"
        )
        page = context.new_page()
        page.set_default_timeout(6000)
        page.goto(f"{ORIGIN}/#/search")
        page.get_by_role("button", name="选择").click()
        for width in (1280, 390, 320):
            page.set_viewport_size({"width": width, "height": 740})
            cards = page.locator(".local-content-card .local-content-open")
            cards.first.click()
            cards.nth(25).click()
            bar = page.locator(".result-selection-bar")
            expect(bar).to_be_in_viewport(ratio=0.99)
            expect(bar.get_by_role("button", name="AI 对比")).to_be_enabled()
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            page.screenshot(path=OUTPUT / f"selection-scroll-{width}.png")
            bar.get_by_role("button", name="清空选择").click()
        browser.close()


if __name__ == "__main__":
    with TemporaryDirectory(prefix="siye-selection-") as tmp:
        check(Path(tmp))
    print("Selection UI and AI API checks passed")
