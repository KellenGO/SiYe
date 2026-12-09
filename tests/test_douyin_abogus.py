# -*- coding: utf-8 -*-
"""Tests for pure-Python SM3, Douyin a_bogus signing, and Douyin fast path fallback."""

from __future__ import annotations

import asyncio
import io
import sys
import urllib.parse

import pytest

import aggregate_search.worker as worker_mod
from aggregate_search.protocol import parse_event_line
from media_platform.douyin.abogus import ALPHABET_S4, ABogusSigner, sm3
from media_platform.douyin.client import DouYinClient
from media_platform.douyin.core import DouYinCrawler
from media_platform.douyin.help import get_a_bogus


def test_sm3_standard_vectors():
    assert sm3(b"abc").hex() == "66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0"
    assert (
        sm3(b"abcd" * 16).hex()
        == "debe9ff92275b8a138604889c18e5a4d6fdb70e5387e5765293dcba39c0c5732"
    )


def test_abogus_deterministic_and_valid_alphabet():
    s1 = ABogusSigner(seed=12345)
    s2 = ABogusSigner(seed=12345)
    t1 = s1.sign("keyword=coffee&offset=0&count=15", "", now_ms=1730000000000)
    t2 = s2.sign("keyword=coffee&offset=0&count=15", "", now_ms=1730000000000)
    assert t1 == t2
    assert len(t1) >= 160
    allowed = set(ALPHABET_S4 + "=")
    assert set(t1) <= allowed


@pytest.mark.asyncio
async def test_get_a_bogus_browserless_search_client():
    tok = await get_a_bogus("/aweme/v1/web/general/search/single/", "keyword=test&aid=6383", {}, "Mozilla/5.0", None)
    assert isinstance(tok, str) and len(tok) >= 160

    captured = {}

    async def fake_request(method, url, **kwargs):
        captured["params"] = dict(kwargs.get("params") or {})
        return {"status_code": 0, "data": [], "extra": {"logid": "log1"}}

    crawler = DouYinCrawler()
    client = await crawler.create_douyin_client_from_snapshot(
        {"LOGIN_STATUS": "1", "sessionid": "s1", "__xmst__": "xmst-token-123"}
    )
    client.request = fake_request  # type: ignore[method-assign]
    await client.search_info_by_keyword("咖啡", offset=0)
    assert captured["params"]["msToken"] == "xmst-token-123"
    assert captured["params"].get("a_bogus")
    assert urllib.parse.quote("咖啡") in client.headers or captured["params"]["keyword"] == "咖啡"


def test_douyin_fast_path_with_snapshot_and_fallback_on_empty(monkeypatch):
    from base.crawler_runtime import CrawlerRuntimeOptions

    sample_aweme = {
        "aweme_id": "dy100",
        "desc": "咖啡机避坑指南",
        "create_time": 1730000000,
        "author": {"nickname": "博主", "uid": "u1"},
        "statistics": {"digg_count": 100, "comment_count": 20, "collect_count": 10, "share_count": 5},
        "video": {"cover": {"url_list": ["https://p1.douyinpic.com/cover.jpg"]}},
    }

    class _FakeFastCrawler:
        def __init__(self, fast_items, browser_items):
            self.runtime_options = None
            self.fast_items = fast_items
            self.browser_items = browser_items
            self.used_fast = False
            self.used_browser = False

        async def create_douyin_client_from_snapshot(self, snapshot):
            return {"snapshot": snapshot}

        async def search(self):
            self.used_fast = True
            if self.fast_items:
                self.runtime_options.result_sink(self.fast_items)

        async def start(self):
            self.used_browser = True
            if self.browser_items:
                self.runtime_options.result_sink(self.browser_items)

        async def close(self):
            pass

    def _run(crawler):
        class _Factory:
            @staticmethod
            def create_crawler(platform):
                return crawler

        monkeypatch.setitem(sys.modules, "main", type("M", (), {"CrawlerFactory": _Factory}))
        fake = io.BytesIO()

        class _Out:
            buffer = fake

            def write(self, s):
                fake.write(str(s).encode("utf-8"))

            def flush(self):
                pass

        old = sys.stdout
        sys.stdout = _Out()
        try:
            asyncio.run(
                worker_mod._run_standard_search(
                    "j1",
                    "douyin",
                    "咖啡",
                    5,
                    {"LOGIN_STATUS": "1", "__xmst__": "xmst-abc"},
                )
            )
        finally:
            sys.stdout = old
        return [
            evt
            for line in fake.getvalue().decode("utf-8").splitlines()
            if (evt := parse_event_line(line)) is not None
        ]

    # 1) Fast path succeeds directly without browser
    c1 = _FakeFastCrawler(fast_items=[sample_aweme], browser_items=[])
    ev1 = _run(c1)
    assert c1.used_fast is True and c1.used_browser is False
    assert any(e.event == "result" and e.data.get("content_id") == "dy100" for e in ev1)

    # 2) Fast path returns 0 items -> automatically falls back to browser public_search
    c2 = _FakeFastCrawler(fast_items=[], browser_items=[sample_aweme])
    ev2 = _run(c2)
    assert c2.used_fast is True and c2.used_browser is True
    assert any(e.event == "metrics" and e.data.get("fallback_active") is True for e in ev2)
    assert any(e.event == "result" and e.data.get("content_id") == "dy100" for e in ev2)
