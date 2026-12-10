import json
import sqlite3
from zipfile import ZipFile

import pytest

from scripts.export_legacy_research import export_legacy_research


def _note(heading, body):
    return {"type": "doc", "content": [
        {"type": "heading", "attrs": {"level": 2}, "content": [{"type": "text", "text": heading}]},
        {"type": "paragraph", "content": [{"type": "text", "text": body, "marks": [{"type": "bold"}]}]},
    ]}


def test_export_legacy_research_preserves_records_and_notes(tmp_path):
    data_dir = tmp_path / "数据 #1"
    history = data_dir / "research-history"
    history.mkdir(parents=True)
    record = {"job_id": "job-1", "conversation_id": "conv-1", "question": "以前问过什么？",
              "document": _note("旧回答", "答案正文"), "materials": [{"title": "旧来源"}]}
    original_record = json.dumps(record, ensure_ascii=False).encode("utf-8")
    (history / "job-1.json").write_bytes(original_record)
    (history / "conversations.json").write_text('{"conv-1":true}', encoding="utf-8")
    (history / "corrupt.json").write_text("{", encoding="utf-8")
    (data_dir / "research-ai.json").write_text('{"key":"exclude-from-export"}', encoding="utf-8")

    note = _note("旧笔记", "保留内容")
    db_path = data_dir / "library.db"
    conn = sqlite3.connect(db_path)
    try:
        conn.executescript("""
            CREATE TABLE spaces (id INTEGER PRIMARY KEY, name TEXT, note_document TEXT, archived INTEGER);
            CREATE TABLE space_items (id INTEGER PRIMARY KEY, space_id INTEGER, result TEXT);
        """)
        conn.execute("INSERT INTO spaces VALUES (1, ?, ?, 1)", ("归档空间", json.dumps(note)))
        conn.execute("INSERT INTO space_items VALUES (1, 1, ?)", ('{"title":"空间来源"}',))
        conn.commit()
    finally:
        conn.close()
    original_db = db_path.read_bytes()

    archive_path = tmp_path / "旧资料.zip"
    assert export_legacy_research(data_dir, archive_path) == (1, 1, 1)
    with ZipFile(archive_path) as archive:
        assert archive.read("research-history/job-1.json") == original_record
        assert json.loads(archive.read("research-history/conversations.json")) == {"conv-1": True}
        assert {"以前问过什么？", "答案正文"} <= set(archive.read("旧版研究记录.md").decode().replace("## ", "").splitlines())
        assert "保留内容" in archive.read("旧版空间笔记.md").decode()
        spaces = json.loads(archive.read("spaces.json"))
        assert spaces[0]["note_document"] == note
        assert spaces[0]["archived"] == 1
        assert spaces[0]["items"][0]["result"]["title"] == "空间来源"
        assert "research-ai.json" not in archive.namelist()
        assert "library.db" not in archive.namelist()
    assert db_path.read_bytes() == original_db
    assert (history / "job-1.json").read_bytes() == original_record
    original_zip = archive_path.read_bytes()
    with pytest.raises(FileExistsError):
        export_legacy_research(data_dir, archive_path)
    assert archive_path.read_bytes() == original_zip


def test_export_empty_directory_does_not_create_source_database(tmp_path):
    assert export_legacy_research(tmp_path, tmp_path / "empty.zip") == (0, 0, 0)
    assert not (tmp_path / "library.db").exists()
