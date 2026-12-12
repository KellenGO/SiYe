"""Read-only unified local search across bookmarks, synced favorites, watch history, notes, and AI conversations."""

from __future__ import annotations

import unicodedata
from typing import Any, Dict, List, Optional, Sequence, Tuple

from .ai_store import AiStore
from .library_store import LibraryStore
from .remote_favorites_store import DEFAULT_ACCOUNT_KEY, RemoteFavoritesStore
from .watch_history_store import ViewHistoryStore

VALID_PLATFORMS = ("xhs", "douyin", "bilibili", "zhihu")
VALID_SCOPES = ("all", "favorites", "synced", "history", "notes", "ai")


def _normalize(value: Optional[str]) -> str:
    if not value:
        return ""
    return " ".join(unicodedata.normalize("NFKC", str(value)).split()).casefold()


def _tokens(value: Optional[str]) -> List[str]:
    text = _normalize(value)
    if not text:
        return []
    return list(dict.fromkeys(text.split()))


def _matches(
    parts: Sequence[Optional[str]],
    query_tokens: Sequence[str],
    exclude_tokens: Sequence[str],
) -> bool:
    haystack = " ".join(_normalize(part) for part in parts if part)
    if exclude_tokens and any(token in haystack for token in exclude_tokens):
        return False
    return all(token in haystack for token in query_tokens)


def _preview_for(text: str, tokens: Sequence[str]) -> str:
    clean = " ".join(unicodedata.normalize("NFKC", str(text or "")).split())
    if not clean:
        return ""
    lowered = clean.casefold()
    hit_index = -1
    hit_len = 0
    for token in tokens:
        idx = lowered.find(token)
        if idx >= 0 and (hit_index < 0 or idx < hit_index):
            hit_index = idx
            hit_len = len(token)
    if hit_index < 0:
        return clean[:48] + ("…" if len(clean) > 48 else "")
    start = max(0, hit_index - 16)
    end = hit_index + hit_len + 28
    return ("…" if start else "") + clean[start:end] + ("…" if end < len(clean) else "")


def _search_library(
    store: LibraryStore,
    *,
    query_tokens: Sequence[str],
    exclude_tokens: Sequence[str],
    platform: Optional[str],
    include_favorites: bool,
    include_notes: bool,
    limit: int,
) -> Tuple[Dict[str, int], Dict[str, int], List[Dict[str, Any]], List[Dict[str, Any]]]:
    with store._conn() as conn:
        fav_total = int(conn.execute("SELECT COUNT(*) AS n FROM items").fetchone()["n"])
        note_total = int(conn.execute("SELECT COUNT(*) AS n FROM items WHERE TRIM(note) <> ''").fetchone()["n"])
        if not query_tokens:
            return (
                {"favorites": fav_total, "notes": note_total},
                {"favorites": 0, "notes": 0},
                [],
                [],
            )

        sql = "SELECT * FROM items"
        params: List[Any] = []
        if platform:
            sql += " WHERE platform = ?"
            params.append(platform)
        sql += " ORDER BY saved_at DESC, id DESC"
        rows = conn.execute(sql, params).fetchall()

        collections_by_item: Dict[int, List[Dict[str, Any]]] = {}
        if rows:
            tag_rows = conn.execute(
                """
                SELECT ic.item_id, c.id, c.name, ic.added_at
                FROM item_collections ic
                JOIN collections c ON c.id = ic.collection_id
                ORDER BY c.position ASC, c.id ASC
                """
            ).fetchall()
            for tag in tag_rows:
                collections_by_item.setdefault(int(tag["item_id"]), []).append(
                    {"id": int(tag["id"]), "name": tag["name"], "added_at": tag["added_at"]}
                )

    fav_count = 0
    note_count = 0
    fav_items: List[Dict[str, Any]] = []
    note_items: List[Dict[str, Any]] = []

    for row in rows:
        tags = collections_by_item.get(int(row["id"]), [])
        tag_names = [tag["name"] for tag in tags]
        note_text = row["note"] or ""
        parts = [row["title"], row["author"], row["snippet"], note_text, *tag_names]
        if not _matches(parts, query_tokens, exclude_tokens):
            continue
        item = store._row_to_item(row, tags)
        fav_count += 1
        if include_favorites and len(fav_items) < limit:
            fav_items.append(item)
        if note_text.strip():
            norm_note = _normalize(note_text)
            if any(token in norm_note for token in query_tokens):
                note_count += 1
                if include_notes and len(note_items) < limit:
                    note_items.append(item)

    return (
        {"favorites": fav_total, "notes": note_total},
        {"favorites": fav_count, "notes": note_count},
        fav_items,
        note_items,
    )


def _search_synced(
    store: RemoteFavoritesStore,
    *,
    query_tokens: Sequence[str],
    exclude_tokens: Sequence[str],
    platform: Optional[str],
    include_items: bool,
    limit: int,
) -> Tuple[int, int, List[Dict[str, Any]]]:
    with store._conn() as conn:
        sql = (
            "SELECT r.*, COALESCE(p.state, 'legacy') AS presence "
            "FROM remote_favorites r "
            "LEFT JOIN remote_presence p ON p.account = r.account_key AND p.content_id = r.content_key "
        )
        params: List[Any] = []
        if platform:
            sql += "WHERE r.platform = ? "
            params.append(platform)
        sql += "ORDER BY r.last_seen_at DESC, r.id DESC"
        rows = conn.execute(sql, params).fetchall()

        memberships: Dict[Tuple[str, str], List[str]] = {}
        if rows:
            for mrow in conn.execute(
                "SELECT DISTINCT account, content_id, name FROM remote_memberships ORDER BY name ASC"
            ).fetchall():
                memberships.setdefault((mrow["account"], mrow["content_id"]), []).append(mrow["name"])

        deduped_total_sql = "SELECT COUNT(DISTINCT platform || '|' || content_key) AS n FROM remote_favorites"
        total = int(conn.execute(deduped_total_sql).fetchone()["n"])

    # Deduplicate across accounts (preferring non-default / newest last_seen_at, merging folder names).
    seen: Dict[Tuple[str, str], Dict[str, Any]] = {}
    for row in rows:
        identity = (row["platform"], row["content_key"])
        result = store._row_to_result(row)
        folder_names = memberships.get((row["account_key"], row["content_key"]), [])
        merged_names = list(
            dict.fromkeys([*(result.get("collection_names") or []), *folder_names])
        )
        result["collection_names"] = merged_names
        existing = seen.get(identity)
        if existing is None:
            seen[identity] = {
                "id": int(row["id"]),
                "key": f'{row["platform"]}|{row["content_id"]}',
                "account": row["account_key"],
                "state": row["presence"],
                "first_seen_at": row["first_seen_at"],
                "last_seen_at": row["last_seen_at"],
                "result": result,
            }
        else:
            existing["result"]["collection_names"] = list(
                dict.fromkeys([*(existing["result"].get("collection_names") or []), *merged_names])
            )
            if existing["account"] == DEFAULT_ACCOUNT_KEY and row["account_key"] != DEFAULT_ACCOUNT_KEY:
                existing["account"] = row["account_key"]
                existing["state"] = row["presence"]

    if not query_tokens:
        return total, 0, []

    match_count = 0
    items: List[Dict[str, Any]] = []
    for entry in seen.values():
        res = entry["result"]
        parts = [res.get("title"), res.get("author"), res.get("snippet"), *(res.get("collection_names") or [])]
        if not _matches(parts, query_tokens, exclude_tokens):
            continue
        match_count += 1
        if include_items and len(items) < limit:
            items.append(entry)
    return total, match_count, items


def _search_history(
    store: ViewHistoryStore,
    *,
    query_tokens: Sequence[str],
    exclude_tokens: Sequence[str],
    platform: Optional[str],
    include_items: bool,
    limit: int,
) -> Tuple[int, int, List[Dict[str, Any]]]:
    with store._conn() as conn:
        total = int(conn.execute("SELECT COUNT(*) AS n FROM views").fetchone()["n"])
        if not query_tokens:
            return total, 0, []
        sql = "SELECT * FROM views"
        params: List[Any] = []
        if platform:
            sql += " WHERE platform = ?"
            params.append(platform)
        sql += " ORDER BY last_viewed_at DESC, id DESC"
        rows = conn.execute(sql, params).fetchall()

    match_count = 0
    items: List[Dict[str, Any]] = []
    for row in rows:
        parts = [row["title"], row["author"], row["snippet"]]
        if not _matches(parts, query_tokens, exclude_tokens):
            continue
        match_count += 1
        if include_items and len(items) < limit:
            items.append(store._row_to_view(row))
    return total, match_count, items


def _search_ai(
    store: AiStore,
    *,
    query_tokens: Sequence[str],
    exclude_tokens: Sequence[str],
    platform: Optional[str],
    include_items: bool,
    limit: int,
) -> Tuple[int, int, List[Dict[str, Any]]]:
    with store.lock:
        index_rows = store._read_index()
    index_rows.sort(key=lambda row: str(row.get("updated_at") or ""), reverse=True)
    total = len(index_rows)
    if not query_tokens:
        return total, 0, []

    match_count = 0
    items: List[Dict[str, Any]] = []
    for row in index_rows:
        if platform and platform not in (row.get("platforms") or []):
            continue
        conv = store.get_conversation(row["id"])
        if not conv:
            continue
        title = str(conv.get("title") or "")
        turns = [turn for turn in (conv.get("turns") or []) if isinstance(turn, dict)]
        # Privacy boundary: only title, question, and answer are searchable;
        # never inspect sources, context_text, or URLs.
        visible_parts: List[str] = [title]
        for turn in turns:
            visible_parts.append(str(turn.get("question") or ""))
            visible_parts.append(str(turn.get("answer") or ""))
        if not _matches(visible_parts, query_tokens, exclude_tokens):
            continue

        match_count += 1
        if not include_items or len(items) >= limit:
            continue

        summary = store._summary(conv)
        match_info: Optional[Dict[str, Any]] = None
        for turn in reversed(turns):
            for field in ("question", "answer"):
                text = str(turn.get(field) or "")
                norm = _normalize(text)
                if norm and all(token in norm for token in query_tokens):
                    match_info = {
                        "turn_id": turn.get("id"),
                        "field": field,
                        "preview": _preview_for(text, query_tokens),
                    }
                    break
            if match_info:
                break
        if match_info is None:
            for turn in reversed(turns):
                for field in ("question", "answer"):
                    text = str(turn.get(field) or "")
                    norm = _normalize(text)
                    if norm and any(token in norm for token in query_tokens):
                        match_info = {
                            "turn_id": turn.get("id"),
                            "field": field,
                            "preview": _preview_for(text, query_tokens),
                        }
                        break
                if match_info:
                    break
        items.append({**summary, "match": match_info} if match_info else summary)

    return total, match_count, items


def search_local_data(
    *,
    query: str = "",
    exclude: str = "",
    scope: str = "all",
    platform: Optional[str] = None,
    limit: int = 50,
    library_store: LibraryStore,
    remote_store: RemoteFavoritesStore,
    history_store: ViewHistoryStore,
    ai_store: AiStore,
) -> Dict[str, Any]:
    """Search all local user stores without touching external platforms or LLMs."""
    if scope not in VALID_SCOPES:
        raise ValueError("无效的本地搜索范围")
    if platform is not None and platform != "":
        if platform not in VALID_PLATFORMS:
            raise ValueError("无效的平台筛选")
    else:
        platform = None

    bounded_limit = max(1, min(int(limit), 200))
    query_tokens = _tokens(query)
    exclude_tokens = _tokens(exclude)

    lib_totals, lib_counts, fav_items, note_items = _search_library(
        library_store,
        query_tokens=query_tokens,
        exclude_tokens=exclude_tokens,
        platform=platform,
        include_favorites=scope in ("all", "favorites"),
        include_notes=scope in ("all", "notes"),
        limit=bounded_limit,
    )
    synced_total, synced_count, synced_items = _search_synced(
        remote_store,
        query_tokens=query_tokens,
        exclude_tokens=exclude_tokens,
        platform=platform,
        include_items=scope in ("all", "synced"),
        limit=bounded_limit,
    )
    history_total, history_count, history_items = _search_history(
        history_store,
        query_tokens=query_tokens,
        exclude_tokens=exclude_tokens,
        platform=platform,
        include_items=scope in ("all", "history"),
        limit=bounded_limit,
    )
    ai_total, ai_count, ai_items = _search_ai(
        ai_store,
        query_tokens=query_tokens,
        exclude_tokens=exclude_tokens,
        platform=platform,
        include_items=scope in ("all", "ai"),
        limit=bounded_limit,
    )

    return {
        "query": (query or "").strip(),
        "counts": {
            "favorites": lib_counts["favorites"],
            "synced": synced_count,
            "history": history_count,
            "notes": lib_counts["notes"],
            "ai": ai_count,
        },
        "totals": {
            "favorites": lib_totals["favorites"],
            "synced": synced_total,
            "history": history_total,
            "notes": lib_totals["notes"],
            "ai": ai_total,
        },
        "favorites": fav_items,
        "synced": synced_items,
        "history": history_items,
        "notes": note_items,
        "ai": ai_items,
    }
