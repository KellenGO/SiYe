"""Exercise the built AI page with isolated local fixtures, without a key or platform calls."""

import threading
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from playwright.sync_api import expect, sync_playwright


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "build" / "ai-list-preview"


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def conversation():
    question = "通勤骑行 8 公里，折叠车还是平把公路车？"
    sources = []
    for index, (platform, title, author) in enumerate([
        ("xhs", "带折叠车坐地铁的第三个月", "岛上骑行"),
        ("zhihu", "每天通勤十六公里，怎样选车？", "山路以北"),
        ("bilibili", "通勤车半年使用记录", "游鱼"),
        ("douyin", "早高峰骑车的真实耗时", "路过小河"),
        ("bilibili", "半年骑了 1800 公里，上下班用平把车的四个理由", "骑行实验室"),
        ("xhs", "地铁换乘和骑车怎么选？", "转角"),
        ("douyin", "每天要爬三层楼，折叠车怎么搬？", "小满"),
        ("xhs", "通勤路上，哪些配件真的有用", "橘子汽水"),
        ("bilibili", "周末试骑两款通勤车", "山脊"),
        ("xhs", "骑行通勤一年的真实开销", "阿鸣"),
    ], 1):
        video = platform in {"bilibili", "douyin"}
        result = {"platform": platform, "content_id": str(index), "title": title, "author": author,
                  "url": f"https://example.org/post/{index}", "content_type": "video" if video else "answer" if platform == "zhihu" else "note",
                  "cover_url": None if platform == "zhihu" else f"/covers/{index}",
                  "duration_seconds": 147 * index if video else None,
                  "published_at": "2026-10-12", "snippet": "骑行体验",
                  "metrics": {"comment_count": 999, "view_count" if video else "like_count": 1248 * index}}
        sources.append({**result, "result": result, "ref": f"S{index}", "read_sections": ["body"]})
    sources[0]["result"]["cover_url"] = None  # Older snapshot with the cover on the source only.
    sources[0].update(read_sections=["body", "vision", "comments"], excerpt_section="body", comment_count=8,
                      media_excerpts={"vision": "图2: 折叠后的车把向外突出。"},
                      excerpt="到站后要扛两层楼，折起来容易，但每天上下楼还是得看重量。",
                      comment_reply_indexes=[1, 3, 6],
                      comment_previews=["我们站早高峰不能带车，买之前最好先问一下。", "我这边装袋后能进站，各站规定可能不同。",
                                        "车把折叠后推着走不太稳。", "同样的车，我换了辅助轮就好推多了。",
                                        "我住五楼，没有电梯，每天只想把车停在楼下。", "单程八公里，我后来改成全程骑了。",
                                        "如果下雨就不方便了。", "写字楼的电梯也要考虑进去。"])
    sources[1].update(excerpt="全程骑行的话，红灯多的路口起步、刹车的手感更重要。")
    sources[2].update(read_sections=[])
    turn = {
        "id": "turn1", "question": question, "platforms": ["xhs", "douyin", "bilibili", "zhihu"],
        "status": "completed", "queries": ["8公里 骑行通勤", "折叠车 地铁接驳"],
        "source_refs": [source["ref"] for source in sources],
        "overlap_groups": [["S5", "S7"]],
        "steps": [{"key": "search", "label": "搜索勾选的平台", "status": "completed", "detail": "已完成"}],
        "answer": ("如果全程骑，优先试**平把公路车** [S2]。需要带车坐地铁、上楼或放进工位，再考虑折叠车 [S1]。\n\n"
                   "## 先看每天最麻烦的那一段\n\n"
                   "- **需要换乘**。先确认早高峰能不能带车进站，再试试能不能单手拎上两层楼 [S1]。\n"
                   "- **全程骑行**。带着平时的背包试骑一段，留意频繁起步和刹车时手腕是否舒服 [S2]。"),
        "followups": ["怎么试出一辆车适不适合自己？", "上下楼多，折叠车该看哪些细节？"],
    }
    return {"id": "cycling", "title": question, "platforms": turn["platforms"], "turn_count": 1,
            "sources": sources, "turns": [turn]}


def main():
    OUTPUT.mkdir(exist_ok=True, parents=True)
    server = ThreadingHTTPServer(("127.0.0.1", 0), partial(QuietHandler, directory=str(ROOT / "webui/dist")))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    origin = f"http://127.0.0.1:{server.server_port}"
    conv = conversation()
    fixtures = {
        "/api/health": {"status": "ok", "environment_status": "ok"},
        "/api/ai/config": {"configured": True, "model": "demo-model", "profiles": [
            {"id": "local", "name": "Demo", "model": "demo-model", "is_active": True, "reasoning_effort": "",
             "base_url": "https://llm.example/v1", "has_key": True, "vision_enabled": False}
        ]},
        "/api/ai/conversations": {"items": [conv]},
        "/api/ai/conversations/cycling": conv,
        "/api/ai/runs": {"items": []},
        "/api/library/items": {"items": []},
        "/api/library/stats": {"total": 0, "saved_count": 0},
        "/api/library/collections": {"collections": []},
        "/api/search/accounts": {"accounts": []},
    }

    asks = []

    def respond(route):
        url = route.request.url
        if not url.startswith(origin + "/"):
            return route.abort()
        path = urlsplit(url).path
        if path == "/api/ai/config/profiles/local" and route.request.method == "PUT":
            config = fixtures["/api/ai/config"]
            config["profiles"][0].update(route.request.post_data_json)
            return route.fulfill(json=config)
        if path == "/covers/10":
            return route.fulfill(status=404)
        if path.startswith("/covers/"):
            return route.fulfill(path=str(ROOT / "webui/dist/siye-icon.png"))
        if path == "/api/ai/conversations" and urlsplit(url).query:
            query = parse_qs(urlsplit(url).query).get("q", [""])[0]
            match = {"turn_id": "turn1", "field": "answer", "preview": "先确认早高峰能不能带车进站"}
            return route.fulfill(json={"items": [{**conv, "match": match}] if query == "早高峰" else []})
        if path == "/api/ai/ask":
            asks.append(route.request.post_data_json)
            if asks[-1]["question"] == "新问题":
                turn = {**conv["turns"][0], "question": "新问题", "answer": "已收到问题 [S1]"}
                fixtures["/api/ai/conversations/second"] = {**conv, "id": "second", "turns": [turn]}
                snapshot = {**turn, "run_id": "second", "conversation_id": "second", "turn_id": "turn1",
                            "sources": conv["sources"]}
                fixtures["/api/ai/runs/second"] = snapshot
                return route.fulfill(json=snapshot)
            return route.fulfill(status=409, json={"detail": "测试提交失败"})
        if path in fixtures:
            return route.fulfill(json=fixtures[path])
        if path.startswith("/api/"):
            return route.fulfill(status=404, json={"detail": "mock unavailable"})
        return route.continue_()

    try:
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(channel="msedge", headless=True)
            for width, height, theme in [(1366, 900, "light"), (390, 844, "dark"), (320, 680, "light")]:
                context = browser.new_context(viewport={"width": width, "height": height}, reduced_motion="reduce")
                context.route("**/*", respond)
                context.add_init_script(
                    "localStorage.setItem('mediacrawler_license_accepted','true');"
                    "localStorage.setItem('siye_onboarding_preference_v1','completed');"
                    f"localStorage.setItem('mediacrawler_theme','{theme}');"
                    "navigator.clipboard.writeText = async text => { window.copiedAnswer = text; };"
                )
                errors = []
                page = context.new_page()
                page.on("pageerror", lambda error: errors.append(str(error)))
                page.goto(f"{origin}/#/ai/cycling")
                toggle = page.locator(".ai-evidence-toggle")
                expect(toggle).to_contain_text("8 条评论")
                expect(toggle).not_to_contain_text("999")
                expect(page.locator(".ai-cite-badge")).to_have_count(4)
                page.screenshot(path=OUTPUT / f"answer-{width}.png")
                posters = page.locator(".ai-source-poster")
                expect(posters).to_have_count(0)
                page.get_by_role("button", name="核对原文").click()
                expect(posters).to_have_count(2)
                expect(posters.first).to_contain_text("S5")
                expect(posters.last).to_contain_text("S7")
                page.get_by_role("button", name="仅摘要 1", exact=True).click()
                expect(posters).to_have_count(1)
                expect(posters.first).to_contain_text("S3")
                page.get_by_role("button", name="全部 10", exact=True).click()
                expect(posters).to_have_count(10)
                expect(posters.first.locator("img")).to_have_attribute("src", "/covers/1")
                expect(posters.nth(1).locator(".local-content-topic")).to_be_visible()
                expect(posters.nth(1).locator(".local-content-topic-summary")).to_contain_text("起步、刹车")
                expect(posters.nth(2).locator(".local-content-duration")).to_have_text("07:21")
                expect(posters.last).to_contain_text("封面暂不可用")
                expect(posters.first.locator(".ai-poster-comments")).to_have_text("8")
                expect(page.locator(".ai-evidence-list .ai-excerpt")).to_have_count(0)
                columns = page.locator(".ai-evidence-list").evaluate("el => getComputedStyle(el).gridTemplateColumns.split(' ').length")
                assert columns == (4 if width == 1366 else 2)
                page.screenshot(path=OUTPUT / f"overlap-{width}.png")
                expect(posters.first).to_be_in_viewport(ratio=0.98)
                assert page.evaluate("""() => ['.ai-evidence-toolbar', '.ai-evidence-list', '.ai-chat-scroll'].every(sel => {
                    const el = document.querySelector(sel);
                    return el.scrollWidth <= el.clientWidth + 1;
                })""")
                page.screenshot(path=OUTPUT / f"grid-{width}.png")
                if width == 1366:
                    page.set_viewport_size({"width": 1000, "height": height})
                    assert page.locator(".ai-evidence-list").evaluate(
                        "el => getComputedStyle(el).gridTemplateColumns.split(' ').length") == 3
                    page.set_viewport_size({"width": width, "height": height})
                posters.first.press("Enter")
                expect(page.get_by_role("dialog")).to_contain_text("早高峰不能带车")
                expect(page.locator(".ai-source-preview")).to_contain_text("模型读图")
                expect(page.locator(".ai-source-preview .ai-media-excerpt")).to_contain_text("图2: 折叠后的车把")
                page.keyboard.press("Escape")
                expect(posters.first).to_be_focused()
                page.locator(".ai-evidence-list").evaluate("el => el.scrollTop = el.scrollHeight")
                page.get_by_role("button", name="已引用 2").click()
                expect(posters).to_have_count(2)
                assert page.locator(".ai-evidence-list").evaluate("el => el.scrollTop") == 0
                expect(page.locator(".ai-source-ref").first).to_have_text("S2")
                page.get_by_role("button", name="有讨论 1").click()
                expect(posters).to_have_count(1)
                page.get_by_role("button", name="列表", exact=True).click()
                rows = page.locator(".ai-source-row .result-row")
                expect(rows).to_have_count(1)
                expect(rows.locator(".result-number")).to_have_text("S1")
                expect(rows.locator(".result-number")).to_be_visible()
                expect(rows.locator(".result-cover img")).to_have_attribute("src", "/covers/1")
                expect(rows.locator(".result-description")).to_contain_text("到站后要扛两层楼")
                expect(rows.locator(".result-platform")).to_contain_text("小红书")
                expect(rows.locator(".result-byline")).to_contain_text("岛上骑行")
                expect(rows.locator(".result-metric")).to_have_count(2)
                expect(rows.locator("blockquote")).to_have_count(0)
                expect(rows.locator('[aria-label="从历史中移除"]')).to_have_count(0)
                for selector in (".result-reader-cover", ".result-title", ".details-toggle:not([aria-expanded])"):
                    trigger = rows.locator(selector)
                    trigger.click()
                    expect(page.get_by_role("dialog")).to_contain_text("早高峰不能带车")
                    page.keyboard.press("Escape")
                    expect(trigger).to_be_focused()
                rows.locator("button[aria-expanded=false]").click()
                expect(page.locator(".ai-source-row blockquote:visible")).to_have_count(2)
                expect(page.locator(".ai-source-row .ai-excerpt-type")).to_contain_text("正文节选")
                expect(page.locator(".ai-source-row .ai-media-excerpt")).to_contain_text("模型读图节选")
                replies = page.locator(".ai-source-row .ai-comment-reply")
                expect(replies.first).to_contain_text("装袋后能进站")
                page.screenshot(path=OUTPUT / f"sources-{width}.png")
                more = page.locator(".ai-source-row summary")
                expect(more).to_have_accessible_name("再看 6 条讨论")
                more.press("Enter")
                expect(page.locator(".ai-source-row blockquote:visible")).to_have_count(8)
                expect(replies).to_have_count(3)
                expect(more).to_have_accessible_name("收起后续讨论")
                if width == 1366:
                    page.screenshot(path=OUTPUT / "discussion-1366.png")
                assert page.evaluate("""() => ['.ai-chat-scroll', '.ai-composer', '.ai-evidence-list'].every(sel => {
                  const element = document.querySelector(sel);
                  return element.scrollWidth <= element.clientWidth + 1;
                })""")
                more.press("Space")
                expect(page.locator(".ai-source-row blockquote:visible")).to_have_count(2)
                rows.locator("button[aria-expanded=true]").click()
                expect(rows.locator("blockquote")).to_have_count(0)
                page.reload()
                toggle.click()
                expect(rows).to_have_count(10)
                expect(rows.nth(2).locator(".local-content-duration")).to_have_text("07:21")
                expect(rows.last.locator(".result-number")).to_have_text("S10")
                assert rows.first.evaluate("""(el, wide) => {
                  const image = el.querySelector('.result-cover').getBoundingClientRect();
                  const title = el.querySelector('.result-title').getBoundingClientRect();
                  return el.scrollWidth <= el.clientWidth + 1 && (wide ? image.right < title.left : image.bottom < title.top);
                }""", width > 700)
                page.screenshot(path=OUTPUT / f"list-{width}.png")
                page.get_by_role("button", name="已引用 2").click()
                expect(rows.first.locator(".result-number")).to_have_text("S2")
                page.get_by_role("button", name="网格", exact=True).click()
                expect(posters).to_have_count(2)
                page.get_by_role("button", name="全部 10").click()
                expect(posters).to_have_count(10)
                toggle.click()
                citation = page.locator(".ai-cite-badge").nth(1)
                citation.click()
                expect(page.get_by_role("dialog")).to_contain_text("早高峰不能带车")
                page.locator(".ai-source-preview summary").click()
                expect(page.locator(".ai-source-preview blockquote:visible")).to_have_count(8)
                page.keyboard.press("Escape")
                expect(citation).to_be_focused()
                page.get_by_role("button", name="复制回答").click()
                page.wait_for_function("window.copiedAnswer")
                links = page.evaluate("window.copiedAnswer")
                assert links.index("/post/2") < links.index("/post/1") and "/post/3" not in links
                draft = page.locator(".ai-composer textarea")
                draft.fill("上楼提车方便吗")
                draft.press("Enter")
                expect(page.locator(".ai-error-banner")).to_contain_text("测试提交失败")
                expect(draft).to_have_value("上楼提车方便吗")
                assert asks[-1]["conversation_id"] == "cycling"
                page.goto(f"{origin}/#/ai")
                expect(draft).to_have_value("")
                expect(page.locator(".ai-starter-card")).to_have_count(4)
                page.screenshot(path=OUTPUT / f"welcome-{width}.png")
                before = len(asks)
                page.locator(".ai-starter-card").first.click()
                expect(draft).to_be_focused()
                assert "8" in draft.input_value() and len(asks) == before
                page.goto(f"{origin}/#/ai/cycling")
                expect(draft).to_have_value("上楼提车方便吗")
                if width == 1366:
                    history = page.locator(".ai-history-search input")
                    history.fill("没有这条内容")
                    expect(page.locator(".ai-history-empty")).to_contain_text("没有匹配")
                    history.fill("早高峰")
                    expect(page.locator(".ai-history-match")).to_contain_text("早高峰")
                    page.locator(".ai-history-open").click()
                    expect(page.locator('[data-turn-id="turn1"]')).to_be_focused()
                    history.fill("")
                    page.goto(f"{origin}/#/ai")
                    draft.fill("新问题")
                    draft.press("Enter")
                    expect(page.locator(".ai-answer-prose")).to_contain_text("已收到问题")
                    expect(draft).to_have_value("")
                    assert page.url.endswith("#/ai/second")
                    assert sum(req["question"] == "新问题" for req in asks) == 1
                    page.goto(f"{origin}/#/ai/cycling")
                    expect(draft).to_have_value("上楼提车方便吗")
                    # Simulate a dropped SSE connection and further output via polling.
                    run = {**conv["turns"][0], "run_id": "live", "conversation_id": "cycling",
                           "turn_id": "turn1", "status": "running", "sources": conv["sources"],
                           "answer": "骑行体验 [S1]\n\n" * 60}
                    fixtures["/api/ai/runs"] = {"items": [run]}
                    fixtures["/api/ai/runs/live"] = run
                    page.reload()
                    panel = page.locator(".ai-chat-scroll")
                    page.wait_for_function("document.querySelector('.ai-chat-scroll')?.scrollTop > 100")
                    panel.evaluate("el => el.scrollTop = 50")
                    latest = page.locator(".ai-jump-latest")
                    expect(latest).to_be_visible()
                    run["answer"] += "补充讨论"
                    expect(page.locator(".ai-answer-prose")).to_contain_text("补充讨论")
                    assert panel.evaluate("el => el.scrollTop") == 50
                    latest.click()
                    expect(latest).not_to_be_visible()
                    assert panel.evaluate("el => el.scrollHeight - el.scrollTop - el.clientHeight < 2")
                    fixtures["/api/ai/runs"] = {"items": []}
                if width == 320:
                    conv["turns"][0].update(source_refs=["S3"], answer="只查到标题 [S1]")
                    page.reload()
                    expect(page.locator(".ai-evidence")).to_contain_text("只有搜索摘要")
                    expect(page.locator(".ai-evidence")).to_contain_text("未匹配本轮资料")
                    expect(page.locator(".ai-cite-badge")).to_have_count(0)
                    expect(page.locator(".ai-composer-platforms")).to_have_css("flex-wrap", "wrap")
                    assert page.locator(".ai-composer-platforms").evaluate("el => el.clientHeight < 45")
                page.goto(f"{origin}/#/settings/ai")
                profile = page.locator(".ai-profile-card")
                profile.get_by_role("button", name="编辑").click()
                vision = page.get_by_role("checkbox", name="图片理解")
                expect(vision).not_to_be_checked()
                vision.check()
                page.get_by_role("button", name="仅保存").click()
                expect(profile).to_contain_text("图片理解")
                profile.get_by_role("button", name="编辑").click()
                expect(vision).to_be_checked()
                page.get_by_placeholder("deepseek-chat", exact=True).fill(f"text-model-{width}")
                expect(vision).not_to_be_checked()
                page.get_by_role("button", name="仅保存").click()
                expect(profile).not_to_contain_text("图片理解")
                assert not errors, errors
                context.close()
            browser.close()
    finally:
        server.shutdown()
        server.server_close()
    print("AI evidence checks passed")


if __name__ == "__main__":
    main()
