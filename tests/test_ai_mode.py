# -*- coding: utf-8 -*-
"""Unit and API tests for core AI Mode (config, LLM client, store, orchestration, routes)."""

from __future__ import annotations

import asyncio
import json

import httpx
import pytest
from fastapi.testclient import TestClient

from api.main import app
from api.routers import ai as ai_router_module
from api.services.ai_config import AiConfig
from api.services import ai_llm
from api.services.ai_mode import AiConflictError, AiModeService, AiValidationError, _FollowupStreamFilter
from api.services.ai_store import AiStore


def _identity_cipher(value: str, decrypt: bool = False) -> str:
    return value


def _sample_result(platform: str, content_id: str, title: str, likes: int = 100):
    return {
        "platform": platform,
        "content_id": content_id,
        "content_type": "note" if platform == "xhs" else "video" if platform in {"douyin", "bilibili"} else "answer",
        "title": title,
        "author": f"{platform}_author",
        "url": f"https://example.com/{platform}/{content_id}?xsec_token=secret",
        "snippet": f"{title} 摘要",
        "cover_url": None,
        "metrics": {"like_count": likes, "comment_count": 20},
        "rank": 1,
    }


# ── AiConfig ────────────────────────────────────────────────────────────

def test_ai_config_save_mask_preserve_key_and_legacy_fallback(tmp_path):
    legacy = tmp_path / "research-ai.json"
    legacy.write_text(json.dumps({"base_url": "https://legacy.example/v1", "model": "m1", "key": "old-secret"}), encoding="utf-8")

    cfg = AiConfig(path=tmp_path / "ai-config.json", cipher=_identity_cipher, legacy_path=legacy)
    pub = cfg.public()
    assert pub["configured"] is True
    assert pub["has_key"] is True
    assert pub["key_mask"] == "••••••••"
    assert "old-secret" not in json.dumps(pub)

    # Save without api_key preserves existing encrypted key
    updated = cfg.save("https://api.deepseek.com/v1/", "deepseek-chat", api_key=None, reasoning_effort="low")
    assert updated["base_url"] == "https://api.deepseek.com/v1"
    assert cfg.credentials()["api_key"] == "old-secret"
    assert cfg.credentials()["reasoning_effort"] == "low"

    # Reject endpoint suffixes and invalid URLs
    with pytest.raises(ValueError, match="不要包含"):
        cfg.save("https://api.deepseek.com/v1/chat/completions", "deepseek-chat", "k")
    with pytest.raises(ValueError, match="有效的服务基础地址"):
        cfg.save("ftp://bad.example", "deepseek-chat", "k")

    cleared = cfg.delete()
    assert cleared["has_key"] is False
    assert cleared["configured"] is False
    with pytest.raises(ValueError, match="请先在设置中配置"):
        cfg.credentials()


# ── ai_llm ──────────────────────────────────────────────────────────────

def test_extract_json_object_variants():
    assert ai_llm.extract_json_object('{"queries": ["咖啡机"]}') == {"queries": ["咖啡机"]}
    assert ai_llm.extract_json_object("好的：\n```json\n{\"need_search\": false}\n```\n") == {"need_search": False}
    assert ai_llm.extract_json_object("not json") is None


@pytest.mark.asyncio
async def test_llm_chat_json_and_stream_downgrade_reasoning_effort(monkeypatch):
    seen_payloads = []

    class FakeAsyncClient:
        def __init__(self, *args, **kwargs):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *args):
            return False

        async def post(self, url, headers=None, json=None):
            seen_payloads.append(dict(json))
            if "reasoning_effort" in json:
                return httpx.Response(400, json={"error": "unsupported reasoning_effort"})
            return httpx.Response(200, json={"choices": [{"message": {"content": '{"queries": ["意式咖啡机"]}'}}]})

        def stream(self, method, url, headers=None, json=None):
            seen_payloads.append(dict(json))

            class _Resp:
                status_code = 200
                headers = {"content-type": "text/event-stream"}

                async def __aenter__(self):
                    return self

                async def __aexit__(self, *args):
                    return False

                async def aiter_lines(self):
                    for line in (
                        'data: {"choices":[{"delta":{"content":"推荐"}}]}',
                        'data: {"choices":[{"delta":{"content":"买这款 [S1]"}}]}',
                        "data: [DONE]",
                    ):
                        yield line

            return _Resp()

    monkeypatch.setattr("api.services.ai_llm.httpx.AsyncClient", FakeAsyncClient)
    creds = {"base_url": "https://llm.example/v1", "model": "test-model", "api_key": "sk-test", "reasoning_effort": "high"}

    res = await ai_llm.chat_json(creds, [{"role": "user", "content": "hi"}])
    assert res == {"queries": ["意式咖啡机"]}
    assert "reasoning_effort" in seen_payloads[0]
    assert "reasoning_effort" not in seen_payloads[1]

    chunks = []
    full = await ai_llm.stream_chat(creds, [{"role": "user", "content": "hi"}], lambda d: chunks.append(d))
    assert full == "推荐买这款 [S1]"
    assert chunks == ["推荐", "买这款 [S1]"]

    ping = await ai_llm.test_connection({**creds, "reasoning_effort": ""})
    assert ping["ok"] is True and ping["model"] == "test-model"


def test_followup_stream_filter_hides_trailing_marker():
    f = _FollowupStreamFilter()
    out = []
    for ch in ("答案正文 [S1]\n", "<!--", "FOLLOWUPS:[\"追问1\"", ",\"追问2\"]-->"):
        part = f.feed(ch)
        if part:
            out.append(part)
    tail = f.flush()
    if tail:
        out.append(tail)
    assert "".join(out) == "答案正文 [S1]\n"


# ── AiStore ─────────────────────────────────────────────────────────────

def test_ai_store_crud_and_corrupt_tolerance(tmp_path):
    store = AiStore(tmp_path / "convs")
    c1 = store.new_conversation("咖啡机怎么选", ["xhs", "zhihu"])
    c1["turns"].append({"id": "t1", "question": "咖啡机", "answer": "回答"})
    store.save_conversation(c1)

    c2 = store.new_conversation("成都旅游攻略", ["douyin"])
    store.save_conversation(c2)

    # Corrupt file should not break index rebuild
    (tmp_path / "convs" / "broken9999.json").write_text("{broken", encoding="utf-8")
    (tmp_path / "convs" / "index.json").unlink()

    all_rows = store.list_conversations()
    assert {r["id"] for r in all_rows} == {c1["id"], c2["id"]}
    assert len(store.list_conversations(query="咖啡")) == 1

    loaded = store.get_conversation(c1["id"])
    assert loaded is not None and loaded["title"] == "咖啡机怎么选"
    assert store.delete_conversation(c1["id"]) is True
    assert store.get_conversation(c1["id"]) is None


# ── AiModeService orchestration ─────────────────────────────────────────

@pytest.mark.asyncio
async def test_ai_mode_full_flow_and_followup_without_research(tmp_path):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    store = AiStore(tmp_path / "convs")

    search_calls = []
    collect_calls = []

    async def fake_search(keyword, platforms, cancel_ev):
        search_calls.append((keyword, list(platforms)))
        return {
            "platforms": {p: {"status": "succeeded"} for p in platforms},
            "results": [
                _sample_result("xhs", "x1", "百元vs三千咖啡机测评", likes=500),
                _sample_result("zhihu", "z1", "新手意式咖啡机避坑指南", likes=800),
            ],
        }

    async def fake_collect(selected, on_item, cancel_ev):
        for item in selected:
            collect_calls.append(item["content_id"])
            await on_item(
                item,
                {
                    "body": {"state": "ok", "text": f"{item['title']} 的详细正文"},
                    "comments": {"state": "ok", "entries": [{"id": "c1", "text": "热评避坑：注意温控", "like_count": 66}]},
                    "subtitles": {"state": "not_applicable", "entries": []},
                    "ocr": {"state": "not_applicable", "entries": []},
                },
            )

    async def fake_llm_json(creds, msgs):
        sys_txt = msgs[0]["content"]
        if "多轮追问" in sys_txt:
            return {"need_search": False, "queries": [], "reason": "已有资料足够"}
        return {"queries": ["3000 咖啡机 避坑"], "reason": "拆词"}

    async def fake_llm_stream(creds, msgs, on_delta, cancel_ev):
        user_msg = msgs[-1]["content"]
        assert "热评避坑：注意温控" in user_msg
        full = '建议考虑带 PID 温控的机型 [S1][S2]。\n<!--FOLLOWUPS:["清洗麻烦吗","配件还要买什么"]-->'
        await on_delta("建议考虑带 PID 温控的机型 [S1][S2]。")
        await on_delta('\n<!--FOLLOWUPS:["清洗麻烦吗","配件还要买什么"]-->')
        return full

    svc = AiModeService(
        config=cfg,
        store=store,
        search_fn=fake_search,
        collect_fn=fake_collect,
        llm_json_fn=fake_llm_json,
        llm_stream_fn=fake_llm_stream,
    )

    run1 = await svc.start_ask("预算 3000 买哪款咖啡机不踩坑？", ["xhs", "zhihu"])
    events = [ev async for ev in svc.subscribe(run1["run_id"])]
    assert events[0]["type"] == "snapshot"
    assert events[-1]["type"] == "done"

    final1 = events[-1]["run"]
    assert final1["status"] == "completed"
    assert final1["queries"] == ["3000 咖啡机 避坑"]
    assert len(final1["sources"]) == 2
    assert "xsec_token" not in final1["sources"][0]["url"]
    assert "FOLLOWUPS" not in final1["answer"]
    assert final1["followups"] == ["清洗麻烦吗", "配件还要买什么"]
    assert search_calls == [("3000 咖啡机 避坑", ["xhs", "zhihu"])]
    assert set(collect_calls) == {"x1", "z1"}

    # Follow-up reusing existing sources (need_search=False)
    run2 = await svc.start_ask("那清洗麻烦吗？", ["xhs", "zhihu"], conversation_id=final1["conversation_id"])
    events2 = [ev async for ev in svc.subscribe(run2["run_id"])]
    assert events2[-1]["type"] == "done"
    assert len(search_calls) == 1  # No extra platform search triggered


@pytest.mark.asyncio
async def test_ai_mode_cancel_and_empty_search_error(tmp_path):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    store = AiStore(tmp_path / "convs")

    started = asyncio.Event()

    async def slow_search(keyword, platforms, cancel_ev):
        started.set()
        await asyncio.sleep(10)
        return {"platforms": {}, "results": []}

    svc = AiModeService(
        config=cfg,
        store=store,
        search_fn=slow_search,
        llm_json_fn=lambda *_: asyncio.sleep(0, result={"queries": ["测试"]}),
    )

    run = await svc.start_ask("测试取消", ["xhs"])
    await started.wait()
    # Second concurrent request is rejected with AiConflictError
    with pytest.raises(AiConflictError):
        await svc.start_ask("并发请求", ["xhs"])

    assert await svc.cancel_run(run["run_id"]) is True
    assert svc.get_run(run["run_id"])["status"] == "cancelled"

    # All-empty search reports clear error
    async def empty_search(keyword, platforms, cancel_ev):
        return {"platforms": {"xhs": {"status": "login_required"}}, "results": []}

    svc_empty = AiModeService(
        config=cfg,
        store=store,
        search_fn=empty_search,
        llm_json_fn=lambda *_: asyncio.sleep(0, result={"queries": ["测试"]}),
    )
    run_e = await svc_empty.start_ask("找不到内容", ["xhs"])
    evs = [ev async for ev in svc_empty.subscribe(run_e["run_id"])]
    assert evs[-1]["type"] == "error"
    assert "小红书未登录" in evs[-1]["message"]


# ── FastAPI routes & local origin guard ─────────────────────────────────

def test_ai_routes_crud_and_guard(tmp_path, monkeypatch):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    store = AiStore(tmp_path / "convs")
    svc = AiModeService(config=cfg, store=store)
    monkeypatch.setattr(ai_router_module, "ai_config", cfg)
    monkeypatch.setattr(ai_router_module, "ai_mode_service", svc)

    with TestClient(app) as client:
        # Cross-site / untrusted Host blocked by local_request
        blocked = client.get("/api/ai/config", headers={"Host": "evil.example"})
        assert blocked.status_code == 403

        # Ask before configuring model returns 400
        r_unconf = client.post("/api/ai/ask", json={"question": "测试", "platforms": ["xhs"]})
        assert r_unconf.status_code == 400

        # Save config
        r_save = client.put(
            "/api/ai/config",
            json={"base_url": "https://api.deepseek.com/v1", "model": "deepseek-chat", "api_key": "sk-123"},
        )
        assert r_save.status_code == 200
        assert r_save.json()["configured"] is True
        assert "sk-123" not in r_save.text

        # Conversations list/delete
        conv = store.new_conversation("测试记录", ["xhs"])
        store.save_conversation(conv)
        assert len(client.get("/api/ai/conversations").json()["items"]) == 1
        assert client.get(f"/api/ai/conversations/{conv['id']}").status_code == 200
        assert client.delete(f"/api/ai/conversations/{conv['id']}").status_code == 200
        assert client.get(f"/api/ai/conversations/{conv['id']}").status_code == 404
