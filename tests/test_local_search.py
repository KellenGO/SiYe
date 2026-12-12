"""Tests for the read-only unified local search service and API."""

from __future__ import annotations

from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from api.main import app
from api.services.ai_mode import get_ai_store
from api.services.ai_store import AiStore
from api.services.library_store import LibraryStore, get_library_store
from api.services.remote_favorites_store import RemoteFavoritesStore, get_remote_favorites_store
from api.services.watch_history_store import ViewHistoryStore, get_history_store


def _post(platform: str, content_id: str, title: str, **overrides: object) -> dict:
    base = {
        "platform": platform,
        "content_id": content_id,
        "content_type": "note",
        "title": title,
        "snippet": "",
        "author": "测试作者",
        "url": f"https://example.com/{platform}/{content_id}",
        "published_at": "2026-10-01T00:00:00Z",
        "cover_url": None,
        "metrics": {"like_count": 10},
    }
    base.update(overrides)
    return base


@pytest.fixture()
def local_env(tmp_path: Path):
    db_path = tmp_path / "local.db"
    library = LibraryStore(db_path)
    remote = RemoteFavoritesStore(db_path)
    history = ViewHistoryStore(db_path)
    ai_store = AiStore(tmp_path / "ai-conversations")

    # Seed local bookmarks + collections + notes
    col = library.create_collection("咖啡机选购")
    library.add_item(
        _post("xhs", "x1", "半自动咖啡机实测", snippet="萃取稳定，水泵安静"),
        note="适合预算三千的咖啡机",
        collection_ids=[col["id"]],
    )
    library.add_item(
        _post("bilibili", "b1", "X10 机型长期拆解", content_type="video", snippet="三年使用体验"),
        note="配件和咖啡机水箱一样需要注意水垢",
    )
    library.add_item(
        _post("douyin", "d1", "咖啡机开箱广告", snippet="限时抢购"),
        note="纯粹开箱广告",
    )

    # Seed synced remote favorites across default and named accounts
    remote.save_platform(
        "zhihu",
        [
            _post("zhihu", "z1", "意式咖啡机怎么选", content_type="answer", collection_names=["家电清单"]),
            _post("zhihu", "z2", "手冲壶推荐", content_type="article", collection_names=["厨具"]),
        ],
        status="succeeded",
        account_key="default",
    )
    remote.save_platform(
        "zhihu",
        [_post("zhihu", "z1", "意式咖啡机怎么选", content_type="answer", collection_names=["已购参考"])],
        status="succeeded",
        account_key="zhihu-user-1",
    )

    # Seed watch history
    history.record_view(_post("douyin", "h1", "咖啡机清洁保养指南", content_type="video"))
    history.record_view(_post("xhs", "h2", "机械键盘轴体对比"))

    # Seed AI conversations (including private context_text that must never match)
    conv = ai_store.new_conversation("家用咖啡机对比", ["xhs", "zhihu"])
    conv["sources"] = [
        {"ref": "S1", "context_text": "SECRET_PRIVATE_CONTEXT_TOKEN_123"},
    ]
    conv["turns"] = [
        {
            "id": "turn-1",
            "question": "家用半自动咖啡机选哪款？",
            "answer": "多数资料认为锅炉温控比外观更重要 [S1]。",
        },
        {
            "id": "turn-2",
            "question": "维修和除垢麻烦吗？",
            "answer": "需要定期清理冲煮头和更换密封圈。",
        },
    ]
    ai_store.save_conversation(conv)

    app.dependency_overrides[get_library_store] = lambda: library
    app.dependency_overrides[get_remote_favorites_store] = lambda: remote
    app.dependency_overrides[get_history_store] = lambda: history
    app.dependency_overrides[get_ai_store] = lambda: ai_store
    try:
        with TestClient(app) as client:
            yield client, library, remote, history, ai_store
    finally:
        app.dependency_overrides.clear()


def test_empty_query_returns_totals_only(local_env) -> None:
    client, *_ = local_env
    res = client.get("/api/local-search")
    assert res.status_code == 200
    data = res.json()
    assert data["query"] == ""
    assert data["totals"] == {
        "favorites": 3,
        "synced": 2,
        "history": 2,
        "notes": 3,
        "ai": 1,
    }
    assert data["counts"] == {"favorites": 0, "synced": 0, "history": 0, "notes": 0, "ai": 0}
    assert data["favorites"] == data["synced"] == data["history"] == data["notes"] == data["ai"] == []


def test_unified_search_matches_all_stores_and_excludes(local_env) -> None:
    client, *_ = local_env
    res = client.get("/api/local-search", params={"q": "咖啡机", "exclude": "开箱"})
    assert res.status_code == 200
    data = res.json()

    assert data["counts"] == {
        "favorites": 2,  # x1 and b1 (via collection/note), d1 excluded by "开箱"
        "synced": 1,     # z1 deduplicated across default + zhihu-user-1
        "history": 1,    # h1
        "notes": 2,      # x1 and b1 notes both contain "咖啡机"
        "ai": 1,         # conv matched
    }
    assert {item["key"] for item in data["favorites"]} == {"xhs|x1", "bilibili|b1"}
    assert {item["key"] for item in data["notes"]} == {"xhs|x1", "bilibili|b1"}
    assert data["synced"][0]["key"] == "zhihu|z1"
    assert set(data["synced"][0]["result"]["collection_names"]) == {"家电清单", "已购参考"}
    assert data["history"][0]["key"] == "douyin|h1"
    assert data["ai"][0]["match"]["field"] in {"question", "answer"}
    assert "sources" not in data["ai"][0]


def test_multi_token_and_nfkc_matching(local_env) -> None:
    client, *_ = local_env
    # Full-width "Ｘ１０" + "水垢" (title + note)
    res = client.get("/api/local-search", params={"q": "Ｘ１０ 水垢"})
    assert res.status_code == 200
    data = res.json()
    assert data["counts"]["favorites"] == 1
    assert data["favorites"][0]["key"] == "bilibili|b1"
    assert data["counts"]["notes"] == 1

    # Multi-token across AI turns ("咖啡机" in title/turn1, "除垢" in turn2)
    ai_res = client.get("/api/local-search", params={"q": "咖啡机 除垢"})
    assert ai_res.status_code == 200
    assert ai_res.json()["counts"]["ai"] == 1
    assert ai_res.json()["ai"][0]["match"]["turn_id"] == "turn-2"


def test_note_only_matches_items_whose_note_hits_query(local_env) -> None:
    client, library, *_ = local_env
    library.add_item(_post("xhs", "x2", "咖啡机研磨度"), note="买前多对比")
    res = client.get("/api/local-search", params={"q": "咖啡机"})
    assert res.status_code == 200
    data = res.json()
    fav_keys = {item["key"] for item in data["favorites"]}
    note_keys = {item["key"] for item in data["notes"]}
    assert "xhs|x2" in fav_keys
    assert "xhs|x2" not in note_keys


def test_platform_scope_and_limit_filters(local_env) -> None:
    client, *_ = local_env
    res = client.get("/api/local-search", params={"q": "咖啡机", "platform": "xhs", "scope": "favorites", "limit": 1})
    assert res.status_code == 200
    data = res.json()
    assert data["counts"]["favorites"] == 1
    assert len(data["favorites"]) == 1
    assert data["counts"]["ai"] == 1  # conv has xhs in platforms
    # scope=favorites leaves other result lists empty while preserving counts
    assert data["synced"] == []
    assert data["history"] == []
    assert data["notes"] == []
    assert data["ai"] == []


def test_private_ai_context_never_matched_and_invalid_params_rejected(local_env) -> None:
    client, *_ = local_env
    secret_res = client.get("/api/local-search", params={"q": "SECRET_PRIVATE_CONTEXT_TOKEN_123"})
    assert secret_res.status_code == 200
    assert secret_res.json()["counts"]["ai"] == 0

    bad_platform = client.get("/api/local-search", params={"q": "咖啡机", "platform": "weibo"})
    assert bad_platform.status_code == 400

    cross_origin = client.get(
        "/api/local-search",
        params={"q": "咖啡机"},
        headers={"Host": "127.0.0.1:8080", "Origin": "https://evil.example"},
    )
    assert cross_origin.status_code == 403
