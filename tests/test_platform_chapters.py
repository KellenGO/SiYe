# -*- coding: utf-8 -*-
"""Tests for Bilibili view_points and Douyin chapter_list extraction."""

from __future__ import annotations

import pytest

from api.services import platform_materials as materials
from api.services.ai_mode import _format_material_context


@pytest.mark.asyncio
async def test_bilibili_view_points_extracted_even_without_subtitles(monkeypatch):
    collector = materials.MaterialCollector()

    async def fake_player(client, uri, params):
        assert uri == "/x/player/wbi/v2"
        return {
            "subtitle": {"subtitles": []},
            "view_points": [
                {"type": 2, "from": 0, "to": 45, "content": "开箱与配件"},
                {"type": 2, "from": 45, "to": 180, "content": "实测温度稳定性"},
            ],
        }

    monkeypatch.setattr(collector, "bilibili_player", fake_player)
    res = await collector.subtitles(
        None,
        {"platform": "bilibili", "content_id": "BV1xx", "content_type": "video", "url": "https://www.bilibili.com/video/BV1xx"},
        {"aid": 1, "cid": 2, "pages": [{"cid": 2, "page": 1}]},
    )
    assert res["state"] == "missing"
    chapters = (res.get("metadata") or {}).get("chapters") or []
    assert [c["title"] for c in chapters] == ["开箱与配件", "实测温度稳定性"]

    evidence = _format_material_context(
        {"platform": "bilibili", "snippet": "简介"},
        {"body": {"state": "ok", "text": "视频简介"}, "subtitles": res, "comments": {}, "ocr": {}},
    )
    assert "chapters" in evidence["read_sections"]
    assert "00:45 实测温度稳定性" in evidence["context_text"]
    await collector.close()


@pytest.mark.asyncio
async def test_douyin_chapter_list_extracted():
    collector = materials.MaterialCollector()
    detail = {
        "aweme_id": "42",
        "chapter_list": [
            {"timestamp": 0, "desc": "机身做工"},
            {"timestamp": 92000, "desc": "缺点总结"},
        ],
        "video": {},
    }
    res = await collector.subtitles(
        None,
        {"platform": "douyin", "content_id": "42", "content_type": "video", "url": "https://www.douyin.com/video/42"},
        detail,
    )
    chapters = (res.get("metadata") or {}).get("chapters") or []
    assert len(chapters) == 2
    assert chapters[1] == {"start": 92.0, "title": "缺点总结"}
    await collector.close()
