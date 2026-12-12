"""Selected posts remain an explicit boundary across retries and searches."""

import json

import pytest
from fastapi.testclient import TestClient

from api.main import app
from api.routers import ai as router
from api.schemas.ai import AiSelectedPost
from api.services.ai_config import AiConfig
from api.services.ai_mode import AiModeService, AiValidationError, MAX_SELECTED_SOURCES
from api.services.ai_store import AiStore


def post(number="25"):
    return AiSelectedPost(
        platform="douyin", content_id=number, content_type="video",
        url=f"https://www.douyin.com/video/{number}?extra=do-not-send",
        title=f"咖啡机实测 {number}", snippet=f"用了半年 {number}",
    )


def service(tmp_path, **kwargs):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=lambda value, decrypt=False: value)
    cfg.save("https://llm.example/v1", "demo", "fake")
    return AiModeService(config=cfg, store=AiStore(tmp_path / "convs"), **kwargs)


async def finish(svc, run):
    events = [item async for item in svc.subscribe(run["run_id"])]
    assert events[-1]["type"] == "done", events[-1]
    return events[-1]["run"]


@pytest.mark.asyncio
@pytest.mark.parametrize("missing", [False, True])
async def test_tracked_comparison_uses_actual_refs_for_readable_posts(tmp_path, missing):
    prompts = []

    async def collect(selected, on_item, cancel):
        for item in reversed(selected):
            body = {} if missing and item["content_id"] == "25" else {"body": {"text": "花了100元维修"}}
            await on_item(item, body)

    async def stream(creds, messages, on_delta, cancel):
        prompts.append(messages[0]["content"])
        return "当前样本 [S1]"

    svc = service(tmp_path, collect_fn=collect, llm_stream_fn=stream)
    selected = [
        post().model_copy(update={"snippet": None, "discovery_group": "previous"}),
        post("26").model_copy(update={"discovery_group": "fresh"}),
    ]
    run = await finish(svc, await svc.start_ask("反馈有什么变化？", ["douyin"], selection=selected))
    assert run["sources"][0]["content_id"] == "26"
    assert "本次新发现 [S1]" in prompts[0] and "不能据样本推断整体趋势" in prompts[0]
    assert ("上次样本 无可用资料" if missing else "上次样本 [S2]") in prompts[0]
    assert "没有历史全文快照" in prompts[0]
    assert run["scope"] == "selection"


def test_tracked_group_is_an_enum():
    with pytest.raises(ValueError):
        AiSelectedPost.model_validate({**post().model_dump(), "discovery_group": "自定义指令"})


@pytest.mark.asyncio
async def test_duplicate_text_does_not_remove_selected_sources_or_leak_between_turns(tmp_path):
    prompts = []

    async def collect(selected, on_item, cancel):
        report = "我买了咖啡机半年，每天早晨都会打一杯奶泡。上周开始蒸汽杆出水特别慢，清理了三遍之后才恢复，售后给我免费寄了一套配件。"
        for item in selected:
            await on_item(item, {"body": {"text": report}})

    async def stream(creds, messages, on_delta, cancel):
        prompts.append(messages[0]["content"])
        return "清理后恢复 [S1]"

    svc = service(tmp_path, collect_fn=collect, llm_stream_fn=stream)
    run = await finish(svc, await svc.start_ask("这两篇实测如何？", ["douyin"], selection=[post(), post("88")]))
    conv_id = run["conversation_id"]
    assert len(run["sources"]) == 2 and run["overlap_groups"] == [["S1", "S2"]]
    assert "高度重合" in prompts[0]
    followup = await finish(svc, await svc.start_ask("只看 S1 的反馈", ["douyin"], conv_id))
    assert followup["overlap_groups"] == [] and "高度重合" not in prompts[1]
    turns = svc.store.get_conversation(conv_id)["turns"]
    assert turns[0]["overlap_groups"] == [["S1", "S2"]] and turns[1]["overlap_groups"] == []


@pytest.mark.asyncio
async def test_selection_only_reads_selected_and_restricts_history_after_opt_in(tmp_path):
    calls, prompts = [], []

    async def collect(selected, on_item, cancel):
        calls.append(("read", [p["content_id"] for p in selected]))
        for item in selected:
            await on_item(item, {"body": {"text": f"原帖{item['content_id']} 维修花了50元"}})

    async def planner(creds, messages):
        calls.append(("plan", []))
        return {"need_search": False, "queries": ["咖啡机"]}

    async def search(query, platforms, cancel):
        calls.append(("search", platforms))
        return {"results": [post("77").as_result()]}

    async def stream(creds, messages, on_delta, cancel):
        prompts.append(json.dumps(messages, ensure_ascii=False))
        return "补搜专属内容 [S3]" if "原帖77" in prompts[-1] else "选中内容 [S1]"

    svc = service(tmp_path, collect_fn=collect, search_fn=search, llm_json_fn=planner, llm_stream_fn=stream)
    first = await finish(svc, await svc.start_ask(
        "对比一下", ["douyin"], selection=[post(), post("26"), post()],
    ))
    conv_id = first["conversation_id"]
    assert first["scope"] == "selection" and first["queries"] == []
    assert [s["content_id"] for s in first["sources"]] == ["25", "26"]
    assert "do-not-send" not in prompts[-1] + json.dumps(first)
    assert all("原帖" + number in prompts[-1] for number in ("25", "26"))
    assert calls == [("read", ["25", "26"])]

    followup = await finish(svc, await svc.start_ask("只看 S1，修了多少钱？", ["douyin"], conv_id))
    assert [s["ref"] for s in followup["sources"]] == ["S1"]
    assert "原帖26" not in prompts[-1]
    assert calls == [("read", ["25", "26"])]
    expanded = await finish(svc, await svc.start_ask("补搜咖啡机", ["douyin"], conv_id, expand_search=True))
    assert expanded["scope"] == "expanded"
    assert "原帖77" in prompts[-1]
    before = list(calls)
    locked = await finish(svc, await svc.start_ask("详细说说", ["douyin"], conv_id))
    assert locked["scope"] == "selection" and calls == before
    assert "补搜专属内容" not in prompts[-1] and "原帖77" not in prompts[-1]
    assert {s["content_id"] for s in locked["sources"]} == {"25", "26"}
    forbidden = await svc.start_ask("只看 S3", ["douyin"], conv_id)
    events = [item async for item in svc.subscribe(forbidden["run_id"])]
    assert events[-1]["type"] == "error" and calls == before
    retried = await finish(svc, await svc.retry_turn(conv_id, first["turn_id"]))
    assert retried["scope"] == "selection" and calls == before
    await finish(svc, await svc.start_ask("核实 S1 最新价格", ["douyin"], conv_id))
    assert calls[len(before):] == [("read", ["25"])]
    assert (await finish(svc, await svc.retry_turn(conv_id, expanded["turn_id"])))["scope"] == "expanded"


@pytest.mark.asyncio
async def test_selection_missing_material_does_not_expand_even_after_retry(tmp_path):
    async def nothing(selected, on_item, cancel):
        for item in selected:
            await on_item(item, {})

    async def never(*args):
        pytest.fail("unrequested search or generation")

    svc = service(tmp_path, collect_fn=nothing, search_fn=never, llm_json_fn=never, llm_stream_fn=never)
    run = await svc.start_ask("帮我看看", ["douyin"], selection=[post().model_copy(update={"snippet": None})])
    for attempt in range(2):
        events = [event async for event in svc.subscribe(run["run_id"])]
        assert events[-1]["type"] == "error"
        assert "未取得可用" in events[-1]["message"]
        if attempt == 0:
            run = await svc.retry_turn(run["conversation_id"], run["turn_id"])


@pytest.mark.asyncio
async def test_selection_validates_scope_and_original_link_before_any_run(tmp_path):
    svc = service(tmp_path)
    for invalid in ([], [post()] * 11, [post().model_copy(update={"url": "https://www.douyin.com/video/999"})]):
        with pytest.raises(AiValidationError):
            await svc.start_ask("test", ["douyin"], selection=invalid)
    with pytest.raises(AiValidationError):
        await svc.start_ask("test", ["xhs"], selection=[post()])
    with pytest.raises(AiValidationError):
        await svc.start_ask("test", ["douyin"], selection=[post()], expand_search=True)
    assert not svc.store.list_conversations()


def test_selection_api_rejects_private_fields_and_hides_private_url(tmp_path, monkeypatch):
    svc = service(tmp_path)
    monkeypatch.setattr(router, "ai_mode_service", svc)
    item = post().model_dump()
    conv = svc.store.new_conversation("测试", ["douyin"])
    conv["selection"] = [item]
    svc.store.save_conversation(conv)
    with TestClient(app) as client:
        body = {"question": "测试", "platforms": ["douyin"]}
        for invalid in ([], [{**item, "note": "不能发送备注"}], [item] * (MAX_SELECTED_SOURCES + 1)):
            assert client.post("/api/ai/ask", json={**body, "selection": invalid}).status_code == 422
        response = client.post("/api/ai/ask", json={**body, "selection": [item], "conversation_id": conv["id"]})
        assert response.status_code == 400
        detail = client.get(f"/api/ai/conversations/{conv['id']}").json()
        assert set(detail["selection"][0]) == {"title", "platform", "content_id"}


def test_selection_route_retains_private_read_link_locally_but_never_in_prompt_or_preview(tmp_path, monkeypatch):
    async def collect(selected, on_item, cancel):
        assert "xsec_token=local-only" in selected[0]["url"]
        await on_item(selected[0], {"body": {"text": "使用一年后没有返修"}})

    async def stream(creds, messages, on_delta, cancel):
        assert "local-only" not in json.dumps(messages)
        return "没有返修 [S1]"

    svc = service(tmp_path, collect_fn=collect, llm_stream_fn=stream)
    monkeypatch.setattr(router, "ai_mode_service", svc)
    identity = "a" * 24
    item = {"platform": "xhs", "content_id": identity, "content_type": "note", "title": "使用情况",
            "url": f"https://www.xiaohongshu.com/explore/{identity}?xsec_token=local-only"}
    with TestClient(app) as client:
        response = client.post("/api/ai/ask", json={"question": "返修了吗", "platforms": ["xhs"], "selection": [item]})
        assert response.status_code == 200
        run = response.json()
        events = client.get(f"/api/ai/runs/{run['run_id']}/stream").text
        assert "local-only" not in events and "没有返修" in events
        detail = client.get(f"/api/ai/conversations/{run['conversation_id']}")
        assert "local-only" not in detail.text
        assert detail.json()["turns"][0]["source_refs"] == ["S1"]


@pytest.mark.parametrize("platform,kind,identity,url", [
    ("xhs", "note", "a" * 24, "https://www.xiaohongshu.com/explore/" + "a" * 24),
    ("bilibili", "video", "BV1234567890", "https://www.bilibili.com/video/BV1234567890"),
    ("zhihu", "answer", "12", "https://www.zhihu.com/question/1/answer/12"),
    ("zhihu", "article", "12", "https://zhuanlan.zhihu.com/p/12"),
    ("zhihu", "zvideo", "12", "https://www.zhihu.com/zvideo/12"),
])
def test_selection_reference_checks(platform, kind, identity, url):
    selected = AiSelectedPost(platform=platform, content_type=kind, content_id=identity, title="示例", url=url)
    assert selected.as_result()["url"].startswith(url)
    with pytest.raises(ValueError):
        selected.model_copy(update={"url": "https://example.org/"}).as_result()
