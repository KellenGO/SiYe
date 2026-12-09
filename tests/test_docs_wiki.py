# -*- coding: utf-8 -*-
# Copyright (c) 2025 relakkes@gmail.com
#
# This file is part of MediaCrawler project.
# Licensed under NON-COMMERCIAL LEARNING LICENSE 1.1

"""Check that the feature index and documented paths resolve."""

import re
from pathlib import Path

_ROOT = Path(__file__).resolve().parent.parent
_INDEX = _ROOT / "docs" / "index.md"
_FEATURES_DIR = _ROOT / "docs" / "features"

_LINK_RE = re.compile(r"\[[^\]]*\]\(([^)#]+)\)")
_CODE_PATH_RE = re.compile(r"`([A-Za-z0-9_./-]+\.(?:py|ts|tsx|js|json|ps1|bat|spec|toml|md))`")


def _feature_files():
    return sorted(path for path in _FEATURES_DIR.glob("*.md") if not path.name.startswith("_"))


def test_index_relative_links_resolve():
    index = _INDEX.read_text(encoding="utf-8")
    missing = []
    for match in _LINK_RE.finditer(index):
        link = match.group(1).strip()
        if link.startswith(("http://", "https://", "mailto:")):
            continue
        if not (_INDEX.parent / link).exists():
            missing.append(link)
    assert not missing, f"docs/index.md 里有打不开的链接: {missing}"


def test_every_feature_is_listed_in_the_index():
    links = {match.group(1) for match in _LINK_RE.finditer(_INDEX.read_text(encoding="utf-8"))}
    missing = [path.name for path in _feature_files() if f"features/{path.name}" not in links]
    assert not missing, f"docs/index.md 缺少功能文档的链接: {missing}"


def test_feature_code_entry_paths_exist():
    missing = []
    for path in _feature_files():
        for match in _CODE_PATH_RE.finditer(path.read_text(encoding="utf-8")):
            candidate = match.group(1)
            if "/" in candidate and not candidate.startswith(("/", "../")):
                if not (_ROOT / candidate).exists():
                    missing.append(f"{path.name} → {candidate}")
    assert not missing, f"功能文档引用了不存在的文件: {missing}"

