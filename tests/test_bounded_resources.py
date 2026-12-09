# -*- coding: utf-8 -*-
# Copyright (c) 2025 relakkes@gmail.com
#
# This file is part of MediaCrawler project.
# Licensed under NON-COMMERCIAL LEARNING LICENSE 1.1

"""有界性与"失败可见"的回归测试。

这里锁的是 2026-11-05 审查里找到的几类"没有上限"与"失败被吞掉"的问题：
研究 payload 体积、正文缓存、历史列表、外部 URL 校验、转写 stdout 容错。
"""

from __future__ import annotations

import pytest

from api.services import watch_history_store
from aggregate_search.adapters.bilibili import BilibiliAdapter


# ── 正文缓存必须有界 ───────────────────────────────────────────────────

def test_search_body_cache_is_bounded():
    from api.services.reading import ReadingService, MAX_SEARCH_BODIES

    service = ReadingService()
    for index in range(MAX_SEARCH_BODIES * 3):
        service._remember_search_body(("zhihu", 0, "answer", str(index)), {"blocks": []})
    assert len(service.search_bodies) == MAX_SEARCH_BODIES
    # 最新写入的必须还在（LRU 淘汰最旧的）。
    assert ("zhihu", 0, "answer", str(MAX_SEARCH_BODIES * 3 - 1)) in service.search_bodies


def test_question_groups_are_bounded():
    from api.services.reading import ReadingService, MAX_QUESTION_GROUPS

    service = ReadingService()
    for index in range(MAX_QUESTION_GROUPS * 3):
        service._question_state(0, str(index), "标题")
    assert len(service.questions) == MAX_QUESTION_GROUPS
    assert (0, str(MAX_QUESTION_GROUPS * 3 - 1)) in service.questions


# ── 观看历史列表必须有 LIMIT ───────────────────────────────────────────

def test_list_views_applies_a_hard_limit_when_caller_omits_one(tmp_path):
    store = watch_history_store.ViewHistoryStore(tmp_path / "history.db")

    for index in range(30):
        store.record_view({
            "platform": "xhs", "content_id": str(index), "content_type": "note",
            "title": f"标题{index}", "author": "作者",
            "url": f"https://example.com/{index}", "cover_url": None,
            "metrics": {}, "rank": index,
        })
    everything = store.list_views()
    assert len(everything["items"]) <= watch_history_store.MAX_LIST_LIMIT
    assert everything["total"] == 30  # total 仍是真实总数，分页不受影响

    capped = store.list_views(limit=watch_history_store.MAX_LIST_LIMIT * 10)
    assert len(capped["items"]) <= watch_history_store.MAX_LIST_LIMIT


# ── 外部 URL 只认主机，不认前缀 ────────────────────────────────────────

@pytest.mark.parametrize("url", [
    "https://www.bilibili.com.evil.net/video/BV1xx",
    "https://evil.net/?u=https://www.bilibili.com/video/BV1xx",
    "http://www.bilibili.com/video/BV1xx",
    "javascript:alert(1)",
    "",
    None,
])
def test_bilibili_rejects_hosts_that_only_look_like_bilibili(url):
    assert BilibiliAdapter._allowed_bilibili_url(url) is False


@pytest.mark.parametrize("url", [
    "https://www.bilibili.com/video/BV1xx",
    "https://bilibili.com/video/BV1xx",
    "https://m.bilibili.com/video/BV1xx",
])
def test_bilibili_accepts_real_hosts(url):
    assert BilibiliAdapter._allowed_bilibili_url(url) is True
