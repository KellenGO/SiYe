"""Local JSON conversation persistence for core AI Mode."""

from __future__ import annotations

import json
import re
import threading
import unicodedata
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional

from base.runtime_paths import library_data_root

_VALID_ID_RE = re.compile(r"^[A-Za-z0-9_-]{4,64}$")


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def _valid_conv_id(conv_id: str) -> str:
    value = (conv_id or "").strip()
    if not _VALID_ID_RE.fullmatch(value):
        raise ValueError("无效的对话编号")
    return value


def _search_text(value: str) -> str:
    return " ".join(unicodedata.normalize("NFKC", value).split())


def _turn_match(conv: Dict[str, Any], needle: str) -> Optional[Dict[str, str]]:
    """Return a short, visible match without exposing the private material context."""
    for turn in reversed(conv.get("turns") or []):
        if not isinstance(turn, dict):
            continue
        for field in ("question", "answer"):
            text = _search_text(str(turn.get(field) or ""))
            index = text.lower().find(needle)
            if index < 0:
                continue
            start = max(0, index - 16)
            end = index + len(needle) + 28
            preview = ("…" if start else "") + text[start:end] + ("…" if end < len(text) else "")
            return {"turn_id": turn.get("id"), "field": field, "preview": preview}
    return None


class AiStore:
    """Thread-safe local storage for AI Mode conversations and source snapshots."""

    def __init__(self, root: Optional[Path | str] = None):
        self.root = Path(root) if root is not None else library_data_root() / "ai-conversations"
        self.lock = threading.RLock()

    def _conv_path(self, conv_id: str) -> Path:
        return self.root / f"{_valid_conv_id(conv_id)}.json"

    def _index_path(self) -> Path:
        return self.root / "index.json"

    @staticmethod
    def _atomic_write(path: Path, data: Any) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        tmp.replace(path)

    @staticmethod
    def _summary(conv: Dict[str, Any]) -> Dict[str, Any]:
        turns = conv.get("turns") or []
        return {
            "id": conv["id"],
            "title": conv.get("title") or "新对话",
            "platforms": list(conv.get("platforms") or []),
            "turn_count": len(turns),
            "source_count": len(conv.get("sources") or []),
            "created_at": conv.get("created_at") or "",
            "updated_at": conv.get("updated_at") or "",
        }

    def _read_index(self) -> List[Dict[str, Any]]:
        path = self._index_path()
        if not path.exists():
            return self._rebuild_index()
        try:
            rows = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(rows, list):
                return [row for row in rows if isinstance(row, dict) and _VALID_ID_RE.fullmatch(str(row.get("id") or ""))]
        except (OSError, ValueError):
            pass
        return self._rebuild_index()

    def _rebuild_index(self) -> List[Dict[str, Any]]:
        if not self.root.exists():
            return []
        items: List[Dict[str, Any]] = []
        for file in self.root.glob("*.json"):
            if file.name == "index.json" or file.name.endswith(".tmp"):
                continue
            try:
                conv = json.loads(file.read_text(encoding="utf-8"))
                if isinstance(conv, dict) and _VALID_ID_RE.fullmatch(str(conv.get("id") or "")):
                    items.append(self._summary(conv))
            except (OSError, ValueError):
                continue
        items.sort(key=lambda row: str(row.get("updated_at") or ""), reverse=True)
        return items

    def new_conversation(self, title: str, platforms: List[str]) -> Dict[str, Any]:
        now = _now_iso()
        clean_title = (title or "").strip()[:60] or "新对话"
        return {
            "id": uuid.uuid4().hex[:16],
            "title": clean_title,
            "platforms": list(platforms),
            "created_at": now,
            "updated_at": now,
            "sources": [],
            "turns": [],
        }

    def list_conversations(self, query: str = "", limit: int = 80) -> List[Dict[str, Any]]:
        with self.lock:
            rows = self._read_index()
        rows.sort(key=lambda row: str(row.get("updated_at") or ""), reverse=True)
        count = max(1, min(limit, 200))
        needle = _search_text(query or "").lower()
        if not needle:
            return rows[:count]
        matches = []
        for row in rows:
            conv = self.get_conversation(row["id"])
            if not conv:
                continue
            match = _turn_match(conv, needle)
            if match:
                matches.append({**row, "match": match})
            elif needle in _search_text(str(row.get("title") or "")).lower():
                matches.append(row)
            if len(matches) >= count:
                break
        return matches

    def get_conversation(self, conv_id: str) -> Optional[Dict[str, Any]]:
        path = self._conv_path(conv_id)
        with self.lock:
            if not path.exists():
                return None
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
                if isinstance(data, dict) and data.get("id") == conv_id:
                    return data
            except (OSError, ValueError):
                return None
        return None

    def save_conversation(self, conv: Dict[str, Any]) -> Dict[str, Any]:
        conv_id = _valid_conv_id(str(conv.get("id") or ""))
        with self.lock:
            conv["updated_at"] = _now_iso()
            self._atomic_write(self._conv_path(conv_id), conv)
            rows = [r for r in self._read_index() if r.get("id") != conv_id]
            rows.insert(0, self._summary(conv))
            rows.sort(key=lambda row: str(row.get("updated_at") or ""), reverse=True)
            self._atomic_write(self._index_path(), rows[:200])
            return conv

    def delete_conversation(self, conv_id: str) -> bool:
        path = self._conv_path(conv_id)
        with self.lock:
            existed = path.exists()
            path.unlink(missing_ok=True)
            if self.root.exists():
                rows = [r for r in self._read_index() if r.get("id") != conv_id]
                self._atomic_write(self._index_path(), rows)
            return existed
