"""Export retired research conversations and space notes to a local ZIP."""

import argparse
from contextlib import closing
import json
from pathlib import Path
import re
import sqlite3
import sys
from zipfile import ZIP_DEFLATED, ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from base.runtime_paths import library_data_root


def _decode(value):
    try:
        return json.loads(value)
    except (UnicodeError, ValueError):
        return value


def _document_text(node):
    if not isinstance(node, dict):
        return ""
    kind = node.get("type")
    if kind == "text":
        return str(node.get("text") or "")
    if kind == "hardBreak":
        return "\n"
    children = node.get("content")
    separator = "" if kind in {"heading", "paragraph"} else "\n"
    return separator.join(map(_document_text, children)) if isinstance(children, list) else ""


def _read_spaces(path):
    if not path.is_file():
        return []
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as conn:
        conn.row_factory = sqlite3.Row
        conn.execute("BEGIN")
        tables = {row[0] for row in conn.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
        if "spaces" not in tables:
            return []
        spaces = [dict(row) for row in conn.execute("SELECT * FROM spaces ORDER BY id")]
        items_by_space = {}
        if "space_items" in tables:
            for row in conn.execute("SELECT * FROM space_items ORDER BY id"):
                item = dict(row)
                item["result"] = _decode(item["result"])
                items_by_space.setdefault(item["space_id"], []).append(item)
        for space in spaces:
            space["note_document"] = _decode(space["note_document"])
            space["items"] = items_by_space.get(space["id"], [])
        return spaces


def export_legacy_research(data_dir: Path, output: Path) -> tuple[int, int, int]:
    data_dir = data_dir.resolve(strict=True)
    if not data_dir.is_dir():
        raise NotADirectoryError(data_dir)
    spaces = _read_spaces(data_dir / "library.db")
    sections = ["# 旧版研究记录"]
    job_count = skipped = 0
    target = output.open("xb")
    try:
        with target, ZipFile(target, "w", ZIP_DEFLATED) as archive:
            for path in sorted((data_dir / "research-history").glob("*.json")):
                if not path.is_file() or path.is_symlink() or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", path.stem):
                    continue
                raw = path.read_bytes()
                record = _decode(raw)
                if not isinstance(record, dict):
                    skipped += 1
                    continue
                if record.get("job_id") == path.stem:
                    question = record.get("question") or record.get("research_focus") or path.stem
                    answer = _document_text(record.get("document")) or record.get("error") or "（无已保存回答）"
                    sections.append(f"## {question}\n\n记录 {path.stem}\n\n{answer}")
                    job_count += 1
                elif path.name != "conversations.json":
                    skipped += 1
                    continue
                archive.writestr(f"research-history/{path.name}", raw)

            notes = ["# 旧版空间笔记"]
            for space in spaces:
                title = space["name"]
                body = _document_text(space["note_document"]) or "（无已保存笔记正文）"
                notes.append(f"## {title}\n\n{body}")
            if not job_count:
                sections.append("没有找到可读取的旧版问答。")
            if not spaces:
                notes.append("没有找到旧版空间。")
            archive.writestr("旧版研究记录.md", "\n\n".join(sections) + "\n")
            archive.writestr("旧版空间笔记.md", "\n\n".join(notes) + "\n")
            archive.writestr("spaces.json", json.dumps(spaces, ensure_ascii=False, indent=2))
    except BaseException:
        output.unlink(missing_ok=True)
        raise
    return job_count, len(spaces), skipped


def main():
    parser = argparse.ArgumentParser(description="将旧版研究问答和空间笔记导出到本机 ZIP。")
    parser.add_argument("--data-dir", type=Path, default=library_data_root(), help="旧版四野的用户数据目录")
    parser.add_argument("--output", type=Path, required=True, help="尚不存在的输出 ZIP 路径")
    args = parser.parse_args()
    try:
        jobs, spaces, skipped = export_legacy_research(args.data_dir, args.output)
    except (OSError, sqlite3.Error) as error:
        parser.exit(1, f"导出失败：{error}\n")
    print(f"已导出 {jobs} 条旧问答和 {spaces} 个空间，跳过 {skipped} 个无法识别的记录文件。")


if __name__ == "__main__":
    main()
