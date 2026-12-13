# -*- coding: utf-8 -*-
"""Unit and API tests for core AI Mode (config, LLM client, store, orchestration, routes)."""

from __future__ import annotations

import asyncio
import json
from types import SimpleNamespace

import httpx
import pytest
from fastapi.testclient import TestClient

from api.main import app
from api.routers import ai as ai_router_module
from api.services.ai_config import AiConfig
from api.services import ai_llm
from api.services.ai_mode import (
    MAX_SELECTED_SOURCES,
    MAX_SOURCE_CONTEXT_CHARS,
    AiConflictError,
    AiModeService,
    AiValidationError,
    _FollowupStreamFilter,
    _build_answer_messages,
    _build_plan_messages,
    _build_select_messages,
    _combine_sources,
    _distinct_candidates,
    _followup_queries,
    _format_material_context,
    _heuristic_select,
    _needs_search,
    _relevance_score,
    _turn_sources,
)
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
    updated = cfg.save("https://LEGACY.example:443/v2/", "deepseek-chat", api_key=None, reasoning_effort="low")
    assert updated["base_url"] == "https://LEGACY.example:443/v2"
    assert cfg.credentials()["api_key"] == "old-secret"
    assert cfg.credentials()["reasoning_effort"] == "low"

    for changed_url in ("https://other.example/v1", "http://legacy.example/v1", "https://legacy.example:8443/v1"):
        with pytest.raises(ValueError, match="请重新填写"):
            cfg.save(changed_url, "different-model")
        assert cfg.credentials()["base_url"] == updated["base_url"]
        assert cfg.credentials()["api_key"] == "old-secret"

    cfg.save("https://other.example/v1", "different-model", "new-secret")
    assert cfg.credentials()["api_key"] == "new-secret"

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

def test_image_opt_in_per_profile_resets_when_destination_changes(tmp_path):
    config = AiConfig(path=tmp_path / "config.json", cipher=_identity_cipher)
    config.save("https://llm.example/v1", "first", "sk-test")
    assert config.credentials()["vision_enabled"] is False
    saved = config.save("https://llm.example/v1", "first", vision_enabled=True)
    assert saved["profiles"][0]["vision_enabled"] is True
    config.save("https://llm.example/v1", "first", reasoning_effort="low")
    assert config.credentials()["vision_enabled"] is True
    config.save("https://llm.example/v1", "second")
    assert config.credentials()["vision_enabled"] is False
    config.save("https://llm.example/v1", "second", vision_enabled=True)
    config.save("https://other.example/v1", "second", "another-key")
    assert config.credentials()["vision_enabled"] is False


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


def test_material_budget_preserves_discussion_and_keeps_replies_together():
    comments = [
        {"text": "蹲", "id": "c1"},
        {"text": "  清洗   拆下来很方便 ", "id": "c2"},
        {"text": "清洗拆下来很方便", "id": "c3"},
        {"text": "我这个型号不行", "parent_id": "c2", "author": "不展示昵称"},
        {"text": "缺少主评论", "parent_id": "missing"},
        {"text": "  "},
    ]
    evidence = _format_material_context({}, {
        "body": {"text": "正文" * 2000},
        "ocr": {"entries": [{"state": "ok", "text": "图" * 3000}]},
        "subtitles": {"entries": [{"text": "字幕" * 2000}]},
        "comments": {"entries": comments + [{"text": f"{i}" + "长" * 500} for i in range(18)]},
    }, "清洗麻烦吗")
    ctx = evidence["context_text"]
    assert len(ctx) <= MAX_SOURCE_CONTEXT_CHARS
    assert evidence["read_sections"] == ["body", "ocr", "subtitles", "comments"]
    assert "清洗 拆下来很方便\n  ↳ 我这个型号不行" in ctx
    assert "缺少主评论" not in ctx and "清洗拆下来很方便" not in ctx
    assert evidence["comment_count"] == ctx.count("\n- ") + ctx.count("\n  ↳ ")
    assert evidence["comment_previews"][:2] == ["清洗 拆下来很方便", "我这个型号不行"]
    assert evidence["comment_reply_indexes"] == [1]
    assert len(evidence["comment_previews"]) == evidence["comment_count"]
    assert evidence["comment_previews"][-1].endswith("…") and "不展示昵称" not in str(evidence)
    assert all(text in ctx for text in evidence["comment_previews"])
    assert evidence["excerpt"] in ctx


def test_discussion_prefers_experience_keeps_counterexample_and_rejects_spam():
    rows = [
        {"text": "蹲！"}, {"text": "求链接"}, {"text": "滤网优惠，私信我领券", "like_count": 9999},
        {"text": "滤网怎么样？", "like_count": 9999},
        {"text": "我买的新版不能拆", "parent_id": "a"},
        {"text": "我用了半年，滤网能拆。", "id": "a"},
        {"text": "我 用了半年，滤网能拆！", "id": "b"},
        {"text": "开箱" * 500 + "滤网更换花了35元", "id": "c"},
    ]
    data = _format_material_context({}, {"comments": {"entries": rows}}, "滤网")
    assert data["comment_previews"][:2] == ["我用了半年，滤网能拆。", "我买的新版不能拆"]
    assert data["comment_reply_indexes"] == [1]
    assert "滤网更换花了35元" in data["context_text"]
    assert "私信" not in data["context_text"] and data["comment_count"] == 4
    assert "滤网怎么样" in data["comment_previews"][-1]


def test_unanswered_questions_do_not_outrank_experience_or_hide_useful_replies():
    rows = [
        {"text": "咖啡机维修费用怎么样？", "like_count": 999},
        {"text": "操作时声音怎么样"},
        {"text": "杯子在哪里买的？"},
        {"text": "保多久呢？", "id": "warranty"},
        {"text": "我买的保修两年。", "parent_id": "warranty"},
        {"text": "过保后换泵花了380元。"},
        {"text": "用了一个月就漏水，怎么办？"},
    ]
    collected = {"comments": {"entries": rows}}
    evidence = _format_material_context({}, collected, "咖啡机维修费用怎么样？")
    previews = evidence["comment_previews"]
    assert "杯子在哪里买的？" not in previews
    assert "操作时声音怎么样" not in previews
    assert previews.index("过保后换泵花了380元。") < previews.index("咖啡机维修费用怎么样？")
    assert previews[previews.index("保多久呢？") + 1] == "我买的保修两年。"
    assert "用了一个月就漏水，怎么办？" in previews
    asked = _format_material_context({}, collected, "大家都在问什么？")
    assert "杯子在哪里买的？" in asked["comment_previews"]


def test_practical_feedback_beats_promotions_on_the_same_topic():
    ad = _sample_result("xhs", "a", "咖啡机 清洗", likes=999999)
    ad["snippet"] = "私信我领券下单"
    post = _sample_result("xhs", "b", "咖啡机 清洗", likes=0)
    post["snippet"] = "我用了半年，水垢很难去掉"
    assert _heuristic_select([ad, post], 1, "咖啡机 清洗") == [1]


def test_long_material_keeps_opening_and_late_feedback_without_displacing_replies():
    evidence = _format_material_context({}, {
        "body": {"text": "开箱笔记。" + "介绍参数。" * 800 + "半年后更新，清洗时必须拆下滤网。"},
        "ocr": {"entries": [{"state": "ok", "text": "安装步骤。" * 700 + "滤网不能进洗碗机。"}]},
        "subtitles": {"entries": [{"text": "片头。" * 900}, {"text": "清洗前要先晾凉。"}]},
        "comments": {"entries": [{"id": "root", "text": "我买的型号能拆。"},
                                 {"parent_id": "root", "text": "新款已经不能拆了。"}]},
    }, "半年后清洗滤网麻烦吗？")
    context = evidence["context_text"]
    assert len(context) <= MAX_SOURCE_CONTEXT_CHARS
    assert "开箱笔记。" in context and "半年后更新，清洗时必须拆下滤网。" in context
    assert "滤网不能进洗碗机。" in context and "清洗前要先晾凉。" in context
    assert context.count("\n…\n") == 3 and "↳ 新款已经不能拆了。" in context
    assert "半年后更新" in evidence["excerpt"] and evidence["excerpt"] in context


def test_media_excerpts_stay_in_context_and_retain_late_image_number():
    evidence = _format_material_context({}, {
        "body": {"text": "实测清洗滤网要拆开滚筒。"},
        "ocr": {"entries": [{"state": "ok", "image": 1, "text": "介绍产品" * 600},
                            {"state": "ok", "image": 7, "text": "操作说明" * 800 + "滤网不能浸泡。"}]},
        "vision": {7: "图示有两个卡扣"},
        "subtitles": {"entries": [{"text": "在水龙头下冲洗", "part": 2, "start": 70}]},
    }, "清洗滤网要拆开滚筒吗")
    context = evidence["context_text"]
    assert len(context) <= MAX_SOURCE_CONTEXT_CHARS and "图7: …" in context
    assert evidence["excerpt_section"] == "body"
    assert "滤网不能浸泡" in evidence["media_excerpts"]["ocr"]
    assert "[P2 01:10]" in evidence["media_excerpts"]["subtitles"]
    assert "图7: 图示有两个卡扣" in evidence["media_excerpts"]["vision"]
    assert all(text in context for text in evidence["media_excerpts"].values())


def test_material_preview_uses_a_contiguous_match_or_keeps_the_start():
    middle = "开场白" * 1100 + "维修记录在这里" + "片尾" * 1700
    evidence = _format_material_context({}, {
        "body": {"text": "视频简介"},
        "subtitles": {"entries": [{"text": middle}]},
    }, "维修记录")
    assert "维修记录" in evidence["excerpt"] and evidence["excerpt"] in middle
    assert evidence["excerpt"] in evidence["context_text"]
    assert evidence["excerpt_section"] == "subtitles"
    unrelated = _format_material_context({}, {"body": {"text": middle}}, "重量")
    assert unrelated["excerpt"] == middle[:180]
    assert unrelated["context_text"] == "【正文】\n" + middle[:2400]


def test_passage_finds_a_specific_constraint_after_a_generic_product_name():
    evidence = _format_material_context(
        {}, {"body": {"text": "扫地机器人开箱。" + "开机和配网。" * 1200 + "用了一年，清洗滤网要拆开滚筒。"}},
        "我想了解这款扫地机器人用了一年以后清洗滤网费不费劲", ["扫地机器人"],
    )
    assert "扫地机器人开箱" in evidence["context_text"]
    assert "清洗滤网要拆开滚筒" in evidence["excerpt"] and evidence["excerpt"] in evidence["context_text"]


def test_empty_material_is_not_reported_as_read():
    empty = {
        "comments": {"entries": [{"text": ""}, {"text": "!!!"}]},
        "subtitles": {"entries": [{"text": " "}], "metadata": {"chapters": [{"title": " "}]}},
        "body": {"reason": "受限"},
    }
    evidence = _format_material_context({"snippet": "摘要"}, empty)
    assert evidence["context_text"] == "【搜索摘要】\n摘要"
    assert evidence["read_sections"] == [] and evidence["comment_count"] == 0
    assert _format_material_context({}, empty)["context_text"] == ""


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

def test_history_search_finds_latest_visible_turn_and_keeps_index_small(tmp_path):
    store = AiStore(tmp_path / "convs")
    conv = store.new_conversation("通勤", ["xhs"])
    conv["turns"] = [
        {"id": "first", "question": "8km 骑行", "answer": "追问目标"},
        {"id": "next", "question": "早高峰换乘？", "answer": "路线" * 1000 + "８ＫＭ  骑行" + "答" * 100},
    ]
    conv["sources"] = [{"context_text": "PRIVATE", "result": {"url": "https://example.org/token"}}]
    store.save_conversation(conv)
    match = store.list_conversations("8km 骑行")[0]["match"]
    assert match["field"] == "answer" and match["turn_id"] == "next"
    assert "8KM 骑行" in match["preview"] and len(match["preview"]) < 60
    assert store.list_conversations("换乘")[0]["match"]["field"] == "question"
    assert store.list_conversations("追问目标")[0]["match"]["turn_id"] == "first"
    assert store.list_conversations("private") == store.list_conversations("token") == []
    assert "match" not in store.list_conversations()[0]
    assert "追问目标" not in store._index_path().read_text(encoding="utf-8")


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
                    "body": {"state": "ok", "text": f"{item['title']} 的详细正文，清洗时需拆滤网。"},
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


def test_followup_checks_coverage_and_deduplicates_queries():
    turns = [{"question": "咖啡机怎么选", "queries": ["咖啡机"], "platforms": ["xhs"]}]
    history = [{"context_text": "只讲了咖啡机温控", "read_sections": ["body"]}]
    plan = {"need_search": False}
    for question in ("咖啡机维修费用呢", "最新温控测试", "再搜一下温控", "那清洗呢？"):
        assert _needs_search(question, ["xhs"], turns, history, plan)
    assert _needs_search("温控", ["xhs", "zhihu"], turns, history, plan)
    assert _needs_search("温控", ["xhs"], turns, [{**history[0], "read_sections": []}], plan)
    assert not _needs_search("整理成表格", ["xhs"], turns, history, plan)
    assert not _needs_search("不要再搜，解释下温控", ["xhs"], turns, history, {})
    assert _followup_queries("那清洗呢？", turns, {}) == ["咖啡机 清洗"]
    assert _followup_queries("那清洗呢？", turns, {"queries": ["清洗", "咖啡机", None]}) == ["咖啡机 清洗"]
    assert _followup_queries("首问", [], {"queries": [1, "AI  Skill", "ai skill", "配置"]}) == ["AI Skill", "配置"]


def test_explicit_source_and_history_survive_a_full_batch_of_new_posts():
    rows = [{"ref": f"S{i}", "content_id": str(i), "platform": "xhs", "context_text": "内容"} for i in range(15)]
    sources = _combine_sources(rows[5:], rows[:5], ["xhs"], ["S4"])
    assert [s["ref"] for s in sources] == ["S4", "S0", *[f"S{i}" for i in range(5, 13)]]


def test_followup_shared_attribute_does_not_hide_a_new_subject():
    turns = [{"question": "家用咖啡机怎么选", "queries": ["X10 咖啡机 清洗费用"], "platforms": ["xhs"]}]
    history = [{"context_text": "清洗费用一次 100 元。", "read_sections": ["body"]}]
    question = "那维修费用呢？"
    for queries in ([], ["维修费用"], ["X10 咖啡机 清洗费用"]):
        plan = {"need_search": False, "queries": queries}
        assert _needs_search(question, ["xhs"], turns, history, plan)
        assert _followup_queries(question, turns, plan) == ["X10 咖啡机 维修费用"]
    mixed = "整理成表格，加上维修费用"
    assert _needs_search(mixed, ["xhs"], turns, history, {"need_search": False})
    assert _followup_queries(mixed, turns, {}) == ["X10 咖啡机 维修费用"]
    assert not _needs_search("它的费用呢？", ["xhs"], turns, history, {"need_search": False})
    assert not _needs_search("只用之前的资料，列出维修费用", ["xhs"], turns, history, {})
    history[0]["context_text"] += "维修花了 200 元。"
    assert not _needs_search(question, ["xhs"], turns, history, {"need_search": False})
    assert not _needs_search("清洗费用呢？", ["xhs"], turns, history, {"need_search": False})


def test_changed_budget_does_not_repeat_or_replace_a_model_number():
    turns = [{"question": "预算3000元，买哪款咖啡机？", "queries": ["3000 X3000 咖啡机"], "platforms": ["xhs"]}]
    for plan in ({}, {"queries": ["3000 X3000 咖啡机"]}):
        assert _followup_queries("预算改成2000元呢？", turns, plan) == ["2000 X3000 咖啡机"]
    assert _followup_queries("再帮我查查", turns, {}) == ["3000 X3000 咖啡机"]
    history = [{"context_text": "价格在预算内", "read_sections": ["body"]}]
    assert _needs_search("按2000元价格看", ["xhs"], turns, history, {"need_search": False})
    assert not _needs_search("整理成表格", ["xhs"], turns, history, {})
    assert _needs_search("只看 S24 手机", ["xhs"], [], [], {})


def test_long_conversation_keeps_corrections_in_planning_and_answer_without_middle_answers():
    turns = [
        {"question": "预算3000，家用咖啡机", "answer": "最初方案"},
        {"question": "预算改成2000，还要能打奶泡", "answer": "中途的冗长回答" * 400},
        {"question": "精简一下", "answer": "简化版"},
        {"question": "需要多大台面", "answer": "尺寸"},
        {"question": "清洗怎么做", "answer": "清洗"},
        {"question": "有替代机型吗", "answer": "替代"},
    ]
    for messages in (_build_plan_messages("哪台更合适", ["xhs"], turns, []),
                     _build_answer_messages("哪台更合适", ["xhs"], turns, [], [])):
        payload = str(messages)
        assert payload.index("预算3000") < payload.index("预算改成2000，还要能打奶泡") < payload.index("需要多大台面")
        assert "中途的冗长回答" not in payload and "简化版" not in payload


@pytest.mark.asyncio
async def test_incremental_search_keeps_original_constraints_and_resets_on_topic_change(tmp_path):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "model", "sk-test")
    searches, prompts = [], []

    async def plan(creds, messages):
        question = messages[-1]["content"].splitlines()[-1]
        if "预算" in question:
            return {"queries": ["X10 咖啡机"]}
        if "清洗" in question:
            assert "已搜：X10 咖啡机" in str(messages) and "温控实测" in str(messages)
            return {"need_search": False}
        if "换话题" in question:
            return {"new_topic": True, "queries": ["杭州旅游"]}
        return {"need_search": False}

    async def search(keyword, platforms, cancel):
        searches.append(keyword)
        if "最新" in keyword:
            return {"results": []}
        return {"results": [_sample_result("xhs", str(len(searches)), keyword)]}

    async def collect(items, publish, cancel):
        for row in items:
            await publish(row, {"body": {"text": row["title"] + ("温控实测" if len(searches) == 1 else "详细体验")}})

    async def answer(creds, messages, on_delta, cancel):
        prompts.append(messages)
        return "回答"

    svc = AiModeService(config=cfg, store=AiStore(tmp_path / "store"), search_fn=search,
                        collect_fn=collect, llm_json_fn=plan, llm_stream_fn=answer)
    conv_id = None

    async def ask(question):
        nonlocal conv_id
        run = await svc.start_ask(question, ["xhs"], conversation_id=conv_id)
        conv_id = run["conversation_id"]
        events = await _collect_events(svc.subscribe(run["run_id"]))
        assert events[-1]["type"] == "done"
        return events[-1]["run"]

    await ask("预算三千，X10 咖啡机如何？")
    second = await ask("那清洗呢？")
    assert searches == ["X10 咖啡机", "X10 咖啡机 清洗"]
    assert {s["ref"] for s in second["sources"]} == {"S1", "S2"}
    assert "此前资料" in str(prompts[-1]) and "本轮新增资料" in str(prompts[-1])
    only = await ask("只看 S1，总结一下")
    assert [s["ref"] for s in only["sources"]] == ["S1"]
    assert "清洗详细体验" not in str(prompts[-1]) and not any(m["role"] == "assistant" for m in prompts[-1])
    edited = await ask("整理成表格")
    assert edited["queries"] == [] and [s["ref"] for s in edited["sources"]] == ["S1"]
    for _ in range(3):
        assert (await ask("只根据已有资料总结"))["queries"] == []
    assert len(searches) == 2 and "预算三千" in str(prompts[-1])
    await ask("最新报价呢？")
    assert len(searches) == 3 and "没有新增可用资料" in str(prompts[-1])
    await ask("换话题，杭州旅游")
    await ask("只根据已有资料总结")
    assert searches[-1] == "杭州旅游"
    for prompt in prompts[-2:]:
        assert "杭州旅游" in str(prompt) and "咖啡机" not in str(prompt)


@pytest.mark.asyncio
async def test_refresh_of_named_post_checks_new_version_even_with_other_hits(tmp_path):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "model", "sk-test")
    searches, reads, prompts = [], [], []
    post = _sample_result("xhs", "original", "咖啡机")

    async def search(keyword, platforms, cancel):
        searches.append(keyword)
        if len(searches) == 1:
            return {"results": [post]}
        if len(searches) == 2:
            return {"results": [_sample_result("xhs", "other", "咖啡机"), post]}
        return {"results": []}

    async def collect(items, publish, cancel):
        reads.append([item["content_id"] for item in items])
        for item in items:
            await publish(item, {"body": {"text": f"价格记录{len(reads)}"}} if len(reads) < 3 else {})

    async def answer(creds, messages, on_delta, cancel):
        prompts.append(messages[-1]["content"])
        return "回答"

    svc = AiModeService(config=cfg, store=AiStore(tmp_path / "store"), search_fn=search,
                        collect_fn=collect, llm_json_fn=lambda *_: asyncio.sleep(0, result={}), llm_stream_fn=answer)
    conv_id = None
    for question in ("咖啡机", "请核实 S1 最新价格", "重新读取 S2"):
        run = await svc.start_ask(question, ["xhs"], conversation_id=conv_id)
        conv_id = run["conversation_id"]
        events = await _collect_events(svc.subscribe(run["run_id"]))
        assert events[-1]["type"] == "done"
    assert reads == [["original"], ["original", "other"], ["original"]]
    assert "S1" not in searches[1] and "S2" not in searches[2]
    assert "S1 已重读" in prompts[1] and "价格记录2" in prompts[1] and "价格记录1" not in prompts[1]
    assert "没有新增可用资料" in prompts[2] and "价格记录2" in prompts[2]
    conv = svc.store.get_conversation(conv_id)
    assert conv["turns"][0]["source_refs"] == ["S1"] and conv["turns"][1]["source_refs"] == ["S2", "S3"]
    assert "价格记录1" in conv["sources"][0]["context_text"]


@pytest.mark.asyncio
async def test_followup_limits_evidence_to_current_platform_and_keeps_old_snapshots(tmp_path):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    store = AiStore(tmp_path / "convs")
    prompts = []
    searches = []

    async def search(keyword, platforms, cancel):
        searches.append(keyword)
        return {"results": [
            _sample_result("zhihu", "z1", "知乎独有标题"),
            _sample_result("xhs", "x1", "笔记标题"),
        ]}

    async def collect(selected, on_item, cancel):
        for item in selected:
            await on_item(item, {"body": {"text": f"第{len(searches)}版{item['title']}"}})

    async def plan(creds, msgs):
        prompts.append(msgs)
        return {"need_search": True, "queries": ["检索词"]}

    async def answer(creds, msgs, on_delta, cancel):
        prompts.append(msgs)
        return "首答只讨论知乎 [S1]" if len(searches) == 1 else "更新 [S3]"

    svc = AiModeService(config=cfg, store=store, search_fn=search, collect_fn=collect,
                        llm_json_fn=plan, llm_stream_fn=answer)
    first = await svc.start_ask("初次提问", ["zhihu", "xhs"])
    await _collect_events(svc.subscribe(first["run_id"]))
    second = await svc.start_ask("更新一下", ["xhs"], conversation_id=first["conversation_id"])
    events = await _collect_events(svc.subscribe(second["run_id"]))
    assert events[-1]["type"] == "done"
    assert [s["ref"] for s in events[-1]["run"]["sources"]] == ["S3"]
    assert "context_text" not in events[-1]["run"]["sources"][0]
    for messages in prompts[2:]:
        assert "知乎独有标题" not in str(messages) and "首答只讨论知乎" not in str(messages)
    assert "第2版笔记标题" in prompts[-1][-1]["content"]
    conv = store.get_conversation(first["conversation_id"])
    assert [t["source_refs"] for t in conv["turns"]] == [["S1", "S2"], ["S3"]]
    assert "第1版笔记标题" in conv["sources"][1]["context_text"]


def test_turn_budget_omits_duplicates_unread_and_unselected_platforms():
    rows = [{"platform": "xhs", "content_id": i, "ref": f"S{i}", "context_text": "文" * 4600,
             "title": "标题" * 1000} for i in range(20)]
    selected = _turn_sources([
        {**rows[0], "context_text": "【读取说明】受限"},
        {**rows[1], "platform": "zhihu"}, rows[2], rows[2], *rows,
    ], ["xhs"])
    assert [s["ref"] for s in selected] == ["S2", "S0", "S1", "S3", "S4", "S5", "S6", "S7", "S8", "S9"]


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
    # Second concurrent request on the SAME conversation is rejected with AiConflictError
    with pytest.raises(AiConflictError):
        await svc.start_ask("同对话并发请求", ["xhs"], conversation_id=run["conversation_id"])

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


@pytest.mark.asyncio
async def test_retry_keeps_history_when_rejected_and_appends_when_accepted(tmp_path):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    store = AiStore(tmp_path / "convs")
    svc = AiModeService(config=cfg, store=store)
    conv = store.new_conversation("保留记录", ["xhs"])
    conv["turns"] = [
        {"id": "earlier", "question": "第一轮", "status": "failed", "platforms": ["xhs"]},
        {"id": "later", "question": "第二轮", "status": "completed", "answer": "保留回答"},
    ]
    store.save_conversation(conv)
    with pytest.raises(AiValidationError, match="请先在设置中配置"):
        await svc.retry_turn(conv["id"], "earlier")
    assert store.get_conversation(conv["id"])["turns"] == conv["turns"]

    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    run = await svc.retry_turn(conv["id"], "earlier")
    with pytest.raises(AiConflictError):
        await svc.retry_turn(conv["id"], "earlier")
    assert await svc.cancel_run(run["run_id"])
    turns = store.get_conversation(conv["id"])["turns"]
    assert turns[:2] == conv["turns"]
    assert turns[2]["question"] == "第一轮"
    assert turns[2]["status"] == "cancelled"
    assert svc.get_run(run["run_id"])["status"] == "cancelled"
    assert svc.list_active_runs() == []


@pytest.mark.asyncio
async def test_cancel_queued_platform_run_leaves_lock_available(tmp_path):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    planned = asyncio.Event()
    searches = []

    async def plan(*_):
        planned.set()
        return {"queries": ["测试"]}

    async def search(keyword, *_):
        searches.append(keyword)
        return {"results": []}

    svc = AiModeService(config=cfg, store=AiStore(tmp_path / "convs"), search_fn=search, llm_json_fn=plan)
    async with svc._platform_io_lock:
        queued = await svc.start_ask("排队后取消", ["xhs"])
        await asyncio.wait_for(planned.wait(), 2)
        # Keep the search queued until cancellation completes, regardless of task scheduling.
        assert await asyncio.wait_for(svc.cancel_run(queued["run_id"]), 2)
        assert searches == []

    assert svc.get_run(queued["run_id"])["status"] == "cancelled"
    assert not svc._platform_io_lock.locked()
    next_run = await svc.start_ask("后续检索", ["xhs"])
    await asyncio.wait_for(_collect_events(svc.subscribe(next_run["run_id"])), 2)
    assert searches == ["测试"]


@pytest.mark.asyncio
async def test_delete_running_conversation_requires_cancellation(tmp_path, monkeypatch):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    svc = AiModeService(config=cfg, store=AiStore(tmp_path / "convs"), llm_json_fn=lambda *_: asyncio.Event().wait())
    monkeypatch.setattr(ai_router_module, "ai_mode_service", svc)

    run = await svc.start_ask("删除测试", ["xhs"])
    path = f"/api/ai/conversations/{run['conversation_id']}"
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://testserver") as client:
        assert (await client.delete(path)).status_code == 409
        assert (await client.get(path)).status_code == 200
        assert (await client.post(f"/api/ai/runs/{run['run_id']}/cancel")).json() == {"cancelled": True}
        assert (await client.delete(path)).status_code == 200
        assert (await client.get(path)).status_code == 404


@pytest.mark.asyncio
async def test_ai_deep_read_waits_for_search_and_holds_platform_lease(tmp_path, monkeypatch):
    from api.services import operation_coordinator as coordinator_module
    from api.services import search_job_manager as search_module

    manager = search_module.SearchJobManager()
    coordinator = coordinator_module.OperationCoordinator()
    monkeypatch.setattr(search_module, "search_job_manager", manager)
    monkeypatch.setattr(coordinator_module, "operation_coordinator", coordinator)
    svc = AiModeService(store=AiStore(tmp_path / "convs"))
    searching = asyncio.Event()
    collecting = asyncio.Event()
    finish_search = asyncio.Event()

    async def collect(*_):
        collecting.set()
        await asyncio.Event().wait()

    monkeypatch.setattr(svc, "_collect_platform_materials", collect)

    async def run_search():
        searching.set()
        await finish_search.wait()

    search_task = asyncio.create_task(run_search())
    manager._active_job = SimpleNamespace(task=search_task, is_terminal=search_task.done)
    await searching.wait()
    cancelled_wait = asyncio.create_task(svc._default_collect([], None, asyncio.Event()))
    await asyncio.sleep(0)
    cancelled_wait.cancel()
    with pytest.raises(asyncio.CancelledError):
        await cancelled_wait
    assert not search_task.done()

    deep_read = asyncio.create_task(svc._default_collect([], None, asyncio.Event()))
    try:
        await asyncio.sleep(0)
        assert not collecting.is_set()
        finish_search.set()
        await asyncio.wait_for(collecting.wait(), 2)
        assert not await coordinator.acquire_exclusive("search")
    finally:
        finish_search.set()
        deep_read.cancel()
        await asyncio.gather(search_task, deep_read, return_exceptions=True)
    assert await coordinator.acquire_exclusive("search")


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


def test_ai_config_multi_profile_routes(tmp_path, monkeypatch):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    store = AiStore(tmp_path / "convs")
    svc = AiModeService(config=cfg, store=store)
    monkeypatch.setattr(ai_router_module, "ai_config", cfg)
    monkeypatch.setattr(ai_router_module, "ai_mode_service", svc)

    tested_models = []

    async def fake_test_connection(creds):
        tested_models.append((creds["model"], creds["api_key"]))
        return {"ok": True, "model": creds["model"], "latency_ms": 42}

    monkeypatch.setattr(ai_router_module, "test_connection", fake_test_connection)

    with TestClient(app) as client:
        # 1. Create two profiles
        r1 = client.post(
            "/api/ai/config/profiles",
            json={
                "name": "DeepSeek 主力",
                "base_url": "https://api.deepseek.com/v1",
                "model": "deepseek-chat",
                "api_key": "sk-deepseek-12345678",
            },
        )
        assert r1.status_code == 200
        p1 = r1.json()["profiles"][0]
        assert p1["key_mask"] == "sk-d••••5678"
        assert p1["vision_enabled"] is False
        assert "12345678" not in r1.text

        r2 = client.post(
            "/api/ai/config/profiles",
            json={
                "name": "Gemini 备用",
                "base_url": "https://generativelanguage.googleapis.com/v1beta/openai",
                "model": "gemini-2.5-flash",
                "api_key": "AIzaSySecretKey9999",
                "vision_enabled": True,
            },
        )
        assert r2.status_code == 200
        pub2 = r2.json()
        assert len(pub2["profiles"]) == 2
        assert pub2["active_name"] == "Gemini 备用"
        assert pub2["profiles"][1]["vision_enabled"] is True
        p2_id = pub2["active_id"]

        # 2. Update p1 without re-entering api_key (preserves encrypted key & does not switch active away from p2)
        r_upd = client.put(
            f"/api/ai/config/profiles/{p1['id']}",
            json={
                "name": "DeepSeek R1",
                "base_url": "https://api.deepseek.com/v1",
                "model": "deepseek-reasoner",
                "reasoning_effort": "medium",
            },
        )
        assert r_upd.status_code == 200
        assert r_upd.json()["active_id"] == p2_id
        assert cfg.credentials(p1["id"])["api_key"] == "sk-deepseek-12345678"

        wrong_origin = client.post("/api/ai/config/test", json={
            "profile_id": p1["id"], "base_url": "https://other.example/v1", "model": "m",
        })
        assert wrong_origin.status_code == 400
        assert not tested_models
        assert cfg.public()["active_id"] == p2_id

        # 3. Test saved profile directly without sending api_key
        r_test = client.post(f"/api/ai/config/profiles/{p1['id']}/test")
        assert r_test.status_code == 200
        assert r_test.json()["model"] == "deepseek-reasoner"
        assert tested_models[-1] == ("deepseek-reasoner", "sk-deepseek-12345678")

        # 4. Activate p1 and delete p2
        r_act = client.post(f"/api/ai/config/profiles/{p1['id']}/activate")
        assert r_act.status_code == 200
        assert r_act.json()["active_id"] == p1["id"]

        r_del = client.delete(f"/api/ai/config/profiles/{p2_id}")
        assert r_del.status_code == 200
        assert len(r_del.json()["profiles"]) == 1
        assert r_del.json()["active_id"] == p1["id"]


@pytest.mark.asyncio
@pytest.mark.parametrize("mode", ["off", "on", "unsupported"])
async def test_opt_in_images_bound_batch_and_never_save_thumbnails(tmp_path, monkeypatch, mode):
    from api.services import accounts, platform_materials, search_job_manager as sjm
    cfg = AiConfig(path=tmp_path / "config.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "model", "sk-test", vision_enabled=mode != "off")
    rows = [_sample_result("xhs", str(i), f"滤网结构{i}") for i in range(5)]
    batches, answers = [], []

    async def collect(self, item, previous=None):
        if self.ocr.thumbnails is not None:
            self.ocr.thumbnails.update({1: "PRIVATE_JPEG", 2: "SECOND_JPEG"})
        return {"ocr": {"entries": [{"image": 1, "state": "ok", "text": "规格文字"}]}}

    async def chat(creds, messages):
        payload = messages[-1]["content"]
        if isinstance(payload, str):
            return {"queries": ["滤网结构"]}
        batches.append(payload)
        if mode == "unsupported":
            raise ValueError("unsupported")
        return {"I1": "可见两层支架", "I2": "卡扣在右侧", "I3": "单层", "I99": "错配", "I4": []}

    async def answer(creds, messages, on_delta, cancel):
        answers.append(messages[-1]["content"])
        return "回答 [S1]"

    monkeypatch.setattr(sjm.search_job_manager, "stop_platform_worker", lambda _: asyncio.sleep(0))
    monkeypatch.setattr(accounts, "ensure_session_snapshot", lambda *a, **kw: asyncio.sleep(0))
    monkeypatch.setattr(platform_materials.MaterialCollector, "collect", collect)
    svc = AiModeService(config=cfg, store=AiStore(tmp_path / "store"), llm_json_fn=chat, llm_stream_fn=answer,
                        search_fn=lambda *_: asyncio.sleep(0, result={"results": rows}))
    run = await svc.start_ask("滤网结构是什么样？", ["xhs"])
    events = await _collect_events(svc.subscribe(run["run_id"]))
    assert events[-1]["type"] == "done"
    assert len(batches) == (0 if mode == "off" else 1)
    if batches:
        assert sum(part["type"] == "image_url" for part in batches[0]) == 6
        assert "data:image/jpeg;base64,PRIVATE_JPEG" in str(batches)
        assert "xsec_token" not in str(batches) and "sk-test" not in str(batches)
    assert "规格文字" in answers[0] and "错配" not in answers[0]
    assert ("模型推断" in answers[0]) == (mode == "on")
    if mode == "on":
        assert "图1: 可见两层支架" in answers[0] and "图2: 卡扣在右侧" in answers[0]
        sources = {s["content_id"]: s for s in events[-1]["run"]["sources"]}
        assert "vision" in sources["0"]["read_sections"] and "vision" not in sources["2"]["read_sections"]
        followup = await svc.start_ask("只根据已有资料总结", ["xhs"], conversation_id=run["conversation_id"])
        await _collect_events(svc.subscribe(followup["run_id"]))
        assert len(batches) == 1 and "两层支架" in answers[-1]
    if mode == "unsupported":
        assert "未获得画面解读" in answers[0]
    saved = svc.store.get_conversation(run["conversation_id"])
    assert "PRIVATE_JPEG" not in str((events, answers, saved))


@pytest.mark.asyncio
async def test_ai_search_enlarges_candidate_pool_without_background_hydration(tmp_path, monkeypatch):
    from api.services import search_job_manager as sjm

    manager = sjm.SearchJobManager()
    monkeypatch.setattr(sjm, "search_job_manager", manager)
    calls = []

    async def run_platform(job, platform):
        calls.append((job.limit_for(platform), job.bypass_cache, job.hydration_cancel_event.is_set()))
        job.set_platform_status(platform, "empty")

    monkeypatch.setattr(manager, "_run_platform", run_platform)
    svc = AiModeService(store=AiStore(tmp_path / "store"))
    await svc._default_search("咖啡机", ["xhs"], asyncio.Event(), refresh=True)
    assert calls == [(20, True, True)]


@pytest.mark.asyncio
async def test_zhihu_recheck_reuses_only_bodies_received_during_this_search(tmp_path, monkeypatch):
    from api.services import accounts, platform_materials, reading, search_job_manager as sjm

    cfg = AiConfig(path=tmp_path / "config.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "model", "sk-test")
    reader = reading.ReadingService()
    monkeypatch.setattr(reading, "reading_service", reader)
    monkeypatch.setattr(reading, "get_account_generation", lambda _: 1)
    monkeypatch.setattr(sjm.search_job_manager, "stop_platform_worker", lambda _: asyncio.sleep(0))
    monkeypatch.setattr(accounts, "ensure_session_snapshot", lambda *a, **kw: asyncio.sleep(0))
    key = ("zhihu", 1, "answer", "42")
    reader.search_bodies[key] = (0, {"blocks": [{"type": "paragraph", "text": "旧版价格"}]})
    post = {**_sample_result("zhihu", "42", "咖啡机"), "url": "https://www.zhihu.com/answer/42"}
    seen = []

    async def search(*args):
        if len(seen) == 2:
            reader._remember_search_body(key, {"blocks": [{"type": "paragraph", "text": "本轮价格"}]})
        return {"results": [post]}

    async def collect(self, item, previous=None):
        seen.append(previous["body"]["text"] if previous else None)
        return previous or {"body": {"text": "原帖重读"}}

    monkeypatch.setattr(platform_materials.MaterialCollector, "collect", collect)
    svc = AiModeService(config=cfg, store=AiStore(tmp_path / "store"), search_fn=search,
                        llm_json_fn=lambda *_: asyncio.sleep(0, result={"queries": ["咖啡机"]}),
                        llm_stream_fn=lambda *_: asyncio.sleep(0, result="回答"))
    conv_id = None
    for question in ("咖啡机", "请核实 S1 最新价格", "请核实 S2 最新价格"):
        run = await svc.start_ask(question, ["zhihu"], conversation_id=conv_id)
        conv_id = run["conversation_id"]
        events = await _collect_events(svc.subscribe(run["run_id"]))
        assert events[-1]["type"] == "done"
    assert seen == ["旧版价格", None, "本轮价格"]


@pytest.mark.asyncio
async def test_platform_read_is_parallel_and_timeout_keeps_partial_evidence(tmp_path, monkeypatch):
    from api.services import accounts, ai_mode, platform_materials, search_job_manager as sjm

    ready = asyncio.Event()
    closed, results = [], {}

    async def snapshot(platform, **kwargs):
        if platform == "xhs":
            await ready.wait()
        return {"platform": platform}

    class Collector:
        def __init__(self, sessions, **kwargs):
            self.platform = next(iter(sessions))

        async def collect(self, item, previous):
            if self.platform == "bilibili":
                ready.set()
                return {"body": {"text": "先完成"}}
            self.emit({"type": "material", "material": {"body": {"text": "已取得"}}})
            await asyncio.Event().wait()

        async def close(self):
            closed.append(self.platform)

    async def record(item, result):
        results[item["content_id"]] = result

    monkeypatch.setattr(sjm.search_job_manager, "stop_platform_worker", lambda p: asyncio.sleep(0))
    monkeypatch.setattr(accounts, "ensure_session_snapshot", snapshot)
    monkeypatch.setattr(platform_materials, "MaterialCollector", Collector)
    monkeypatch.setattr(ai_mode, "PLATFORM_READ_SECONDS", 0.05)
    svc = AiModeService(store=AiStore(tmp_path / "store"))
    rows = [_sample_result("xhs", "1", "一"), _sample_result("xhs", "2", "二"), _sample_result("bilibili", "3", "三")]
    await asyncio.wait_for(svc._collect_platform_materials(rows, record, asyncio.Event()), 2)
    assert results["1"] == {"read_timeout": True, "body": {"text": "已取得"}}
    assert results["2"] == {"read_timeout": True}
    assert results["3"] == {"body": {"text": "先完成"}}
    assert sorted(closed) == ["bilibili", "xhs"]


@pytest.mark.asyncio
async def test_second_query_skips_restricted_platforms_and_slow_selector_falls_back(tmp_path, monkeypatch):
    from api.services import ai_mode
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "model", "sk-test")
    searches = []

    async def search(keyword, platforms, cancel):
        searches.append(platforms)
        return {"platforms": {"xhs": {"status": "rate_limited"}, "douyin": {"status": "login_required"}},
                "results": [_sample_result("zhihu", str(i), f"咖啡机 {i}") for i in range(20)]}

    async def plan(creds, messages):
        if "候选列表" in messages[-1]["content"]:
            await asyncio.Event().wait()
        return {"queries": ["咖啡机", "咖啡机 清洗"]}

    async def collect(items, publish, cancel):
        for item in items:
            await publish(item, {})

    monkeypatch.setattr(ai_mode, "SELECT_TIMEOUT", 0.02)
    svc = AiModeService(config=cfg, store=AiStore(tmp_path / "store"), search_fn=search,
                        collect_fn=collect, llm_json_fn=plan, llm_stream_fn=lambda *_: asyncio.sleep(0, result="回答"))
    platforms = ["zhihu", "douyin", "xhs"]
    run = await svc.start_ask("咖啡机", platforms)
    events = await asyncio.wait_for(_collect_events(svc.subscribe(run["run_id"])), 2)
    assert searches == [platforms, ["zhihu"]]
    assert events[-1]["type"] == "done" and len(events[-1]["run"]["sources"]) == 10


@pytest.mark.asyncio
async def test_ai_mode_search_handoff_wait_and_conflict_message(tmp_path, monkeypatch):
    from api.services import search_job_manager as sjm_module

    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    store = AiStore(tmp_path / "convs")

    # Verify wait_until_idle waits for finalizing task.done() so sequential searches never collide
    mgr = sjm_module.SearchJobManager()
    done_flag = asyncio.Event()

    class _FakeJob:
        job_id = "j1"
        hydration_task = None
        hydration_cancel_event = asyncio.Event()
        hydration_stop_lock = asyncio.Lock()
        hydration_status = "not_started"

        def is_terminal(self):
            return True

        def notify_changed(self):
            pass

    async def finalizing_work():
        await asyncio.sleep(0.05)
        done_flag.set()

    fake_job = _FakeJob()
    fake_job.task = asyncio.create_task(finalizing_work())
    mgr._active_job = fake_job
    assert mgr.is_search_active() is True
    assert await mgr.wait_until_idle(timeout=2.0, stop_hydration=True) is True
    assert done_flag.is_set()
    assert mgr.is_search_active() is False

    # Verify AiConflictError message is surfaced (not masked as generic error)
    async def busy_search(keyword, platforms, cancel_ev):
        raise AiConflictError("当前有其他搜索任务正在运行，请等待完成或稍后再试")

    svc_busy = AiModeService(
        config=cfg,
        store=store,
        search_fn=busy_search,
        llm_json_fn=lambda *_: asyncio.sleep(0, result={"queries": ["美赛 AI"]}),
    )
    run_busy = await svc_busy.start_ask("美赛有什么 AI 工具", ["xhs"])
    evs = [ev async for ev in svc_busy.subscribe(run_busy["run_id"])]
    assert evs[-1]["type"] == "error"
    assert "其他搜索任务" in evs[-1]["message"]
    assert evs[-1]["run"]["steps"][-1]["status"] == "failed"

    # Verify second sub-query transient failure preserves first sub-query candidates
    calls = []

    async def partial_multi_query(keyword, platforms, cancel_ev):
        calls.append(keyword)
        if len(calls) == 1:
            return {
                "platforms": {"xhs": {"status": "succeeded"}},
                "results": [_sample_result("xhs", "m1", "美赛常用工具汇总", likes=320)],
            }
        raise RuntimeError("transient second query failure")

    async def fake_collect(selected, on_item, cancel_ev):
        for item in selected:
            await on_item(
                item,
                {
                    "body": {"state": "ok", "text": "详细工具清单"},
                    "comments": {"state": "ok", "entries": []},
                    "subtitles": {"state": "not_applicable", "entries": []},
                    "ocr": {"state": "not_applicable", "entries": []},
                },
            )

    svc_partial = AiModeService(
        config=cfg,
        store=store,
        search_fn=partial_multi_query,
        collect_fn=fake_collect,
        llm_json_fn=lambda *_: asyncio.sleep(0, result={"queries": ["美赛 AI", "建模工具"]}),
        llm_stream_fn=lambda creds, msgs, on_delta, ev: asyncio.sleep(0, result="推荐工具如下 [S1]。"),
    )
    run_ok = await svc_partial.start_ask("美赛有什么工具推荐", ["xhs"])
    evs_ok = [ev async for ev in svc_partial.subscribe(run_ok["run_id"])]
    assert evs_ok[-1]["type"] == "done"
    assert len(evs_ok[-1]["run"]["sources"]) == 1


@pytest.mark.asyncio
async def test_ai_mode_multi_session_concurrency(tmp_path, monkeypatch):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    store = AiStore(tmp_path / "convs")

    conv1_searching = asyncio.Event()
    release_conv1 = asyncio.Event()

    async def multi_search(keyword, platforms, cancel_ev):
        if "第一个话题" in keyword:
            conv1_searching.set()
            await release_conv1.wait()
            return {"platforms": {"xhs": {"status": "succeeded"}}, "results": [_sample_result("xhs", "a1", "第一个话题攻略", 100)]}
        return {"platforms": {"zhihu": {"status": "succeeded"}}, "results": [_sample_result("zhihu", "b1", "第二个话题攻略", 120)]}

    async def multi_collect(selected, on_item, cancel_ev):
        for item in selected:
            await on_item(
                item,
                {
                    "body": {"state": "ok", "text": f"{item['title']} 正文"},
                    "comments": {"state": "ok", "entries": []},
                    "subtitles": {"state": "not_applicable", "entries": []},
                    "ocr": {"state": "not_applicable", "entries": []},
                },
            )

    async def multi_plan(creds, msgs):
        user_txt = msgs[-1]["content"]
        q = "第一个话题" if "第一个话题" in user_txt else "第二个话题"
        return {"queries": [q], "reason": "拆词"}

    svc = AiModeService(
        config=cfg,
        store=store,
        search_fn=multi_search,
        collect_fn=multi_collect,
        llm_json_fn=multi_plan,
        llm_stream_fn=lambda creds, msgs, on_delta, ev: asyncio.sleep(0, result="直接结论 [S1]。"),
    )
    monkeypatch.setattr(ai_router_module, "ai_mode_service", svc)

    run_a = await svc.start_ask("第一个话题怎么做？", ["xhs"])
    await conv1_searching.wait()

    # Different conversation can start concurrently without AiConflictError
    run_b = await svc.start_ask("第二个话题怎么选？", ["zhihu"])
    assert run_a["conversation_id"] != run_b["conversation_id"]
    assert len(svc.list_active_runs()) == 2

    with TestClient(app) as client:
        active_list = client.get("/api/ai/runs").json()["items"]
        assert {r["run_id"] for r in active_list} == {run_a["run_id"], run_b["run_id"]}

    release_conv1.set()
    evs_a, evs_b = await asyncio.gather(
        _collect_events(svc.subscribe(run_a["run_id"])),
        _collect_events(svc.subscribe(run_b["run_id"])),
    )
    assert evs_a[-1]["type"] == "done"
    assert evs_b[-1]["type"] == "done"
    assert svc.list_active_runs() == []


async def _collect_events(agen):
    return [ev async for ev in agen]


def test_ai_mode_relevance_beats_viral_noise():
    assert MAX_SELECTED_SOURCES == 10
    question = "美赛有什么 AI skill 推荐"
    queries = ["美赛 AI skill"]
    relevant_low = _sample_result("zhihu", "rel1", "美赛 AI Skill 工作流实战配置（附 5 个常用 skill）", likes=28)
    relevant_low["snippet"] = "审题、建模、论文各环节对应的 AI skill 与实操踩坑总结。"
    viral_noise = _sample_result("xhs", "vir1", "美赛三天两夜通宵 vlog 零食采购", likes=50000)
    viral_noise["snippet"] = "终于比完了好累，记录一下买奶茶和熬夜的日常。"

    assert _relevance_score(question, queries, relevant_low) > _relevance_score(question, queries, viral_noise)
    picked = _heuristic_select([viral_noise, relevant_low], limit=1, question=question, queries=queries)
    assert picked == [1]


def test_selector_distinguishes_authors_dates_and_missing_comment_counts():
    first = _sample_result("zhihu", "z1", "骑行通勤八公里，怎么选合适的车？")
    first.update(author="小林", published_at="2026-12-01T13:00:00Z", metrics={"like_count": 0})
    same = {**first, "content_id": "z2", "title": first["title"].replace("，", " ")}
    other = {**first, "content_id": "z3", "author": "小刘"}
    selected = _distinct_candidates([first, same, other])
    assert selected == [first, other]
    payload = _build_select_messages("买哪种车", selected, 10)[1]["content"]
    assert "小林" in payload and "小刘" in payload and "2026-12-01" in payload
    assert "赞0/评未知" in payload


def test_fallback_does_not_add_unrelated_platforms_to_fill_slots():
    noise = _sample_result("xhs", "n", "假期出游", likes=900000)
    matched = _sample_result("bilibili", "v", "日常记录", likes=1)
    matched["snippet"] = "刚试了平把，骑起来不错"
    assert _heuristic_select([noise, matched], 10, "想买平把公路车") == [1]


@pytest.mark.asyncio
async def test_first_query_failure_keeps_next_result_and_only_reads_representative(tmp_path):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    item = _sample_result("xhs", "a", "骑行通勤")
    item["grouped_sources"] = [dict(item), _sample_result("zhihu", "z", "骑行通勤")]

    async def search(keyword, platforms, cancel):
        if keyword == "单车":
            raise RuntimeError("first query failed")
        return {"results": [item]}

    async def collect(selected, on_item, cancel):
        for row in selected:
            await on_item(row, {})

    svc = AiModeService(
        config=cfg, store=AiStore(tmp_path / "convs"), search_fn=search, collect_fn=collect,
        llm_json_fn=lambda *_: asyncio.sleep(0, result={"queries": ["单车", "骑行"]}),
        llm_stream_fn=lambda *_: asyncio.sleep(0, result="摘要 [S1]"),
    )
    run = await svc.start_ask("通勤选择", ["xhs", "zhihu"])
    events = await _collect_events(svc.subscribe(run["run_id"]))
    assert events[-1]["type"] == "done"
    final = events[-1]["run"]
    assert final["sources"][0]["result"]["grouped_sources"] is None
    assert "单车" in next(step["detail"] for step in final["steps"] if step["key"] == "search")


@pytest.mark.asyncio
async def test_explicit_no_relevant_selection_does_not_trigger_fallback_reads(tmp_path):
    cfg = AiConfig(path=tmp_path / "cfg.json", cipher=_identity_cipher)
    cfg.save("https://llm.example/v1", "test-model", "sk-test")
    rows = [_sample_result("xhs", str(i), f"日常记录 {i}") for i in range(12)]
    svc = AiModeService(
        config=cfg, store=AiStore(tmp_path / "convs"),
        search_fn=lambda *_: asyncio.sleep(0, result={"results": rows}),
        collect_fn=lambda *_: pytest.fail("unrelated posts should not be read"),
        llm_json_fn=lambda *_: asyncio.sleep(0, result={"queries": ["单车"], "selected": []}),
    )
    run = await svc.start_ask("单车", ["xhs"])
    events = await _collect_events(svc.subscribe(run["run_id"]))
    assert events[-1]["type"] == "error"
    assert "关联较弱" in events[-1]["message"]
