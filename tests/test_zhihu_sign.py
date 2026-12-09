# -*- coding: utf-8 -*-
"""Tests for pure-Python Zhihu x-zse-96 signing (no Node/execjs subprocess)."""

from __future__ import annotations

import json
import shutil
import subprocess

import pytest

from media_platform.zhihu.help import sign
from media_platform.zhihu.sign import get_sign


def test_zhihu_sign_matches_deterministic_vector():
    url = "/api/v4/search_v3?gk_version=gz-gaokao&t=general&q=coffee"
    cookies = "d_c0=ABCD1234efgh5678|1700000000; z_c0=xyz"
    res = get_sign(url, cookies, rand_byte=42)
    assert res["x-zst-81"].startswith("3_2.0")
    assert res["x-zse-96"] == "2.0_fbCQvP0f2jmhD6OzkV4HM2oVYmFydUrU1sIuVed3o675wk52nFtO=l/vMwZu=L9c"

    # Public help.sign wrapper works without execjs
    live = sign(url, cookies)
    assert live["x-zst-81"] == res["x-zst-81"]
    assert live["x-zse-96"].startswith("2.0_")
    assert len(live["x-zse-96"]) == len(res["x-zse-96"])


@pytest.mark.skipif(shutil.which("node") is None, reason="node not installed")
def test_zhihu_sign_matches_reference_js_across_inputs():
    cases = [
        ("/api/v4/answers/12345?include=content", "d_c0=TEST_DC0_VAL|1720000000"),
        ("/api/v4/comment_v5/answers/999/root_comment?order=score&offset=&limit=20", "foo=1; d_c0=XYZ_001|1730000000; bar=2"),
    ]
    js = (
        "const fs = require('fs');"
        "const src = fs.readFileSync('libs/zhihu.js', 'utf8');"
        "Math.random = () => 17.1 / 127;"
        "const get_sign = new Function('require', 'module', 'exports', src + '; return get_sign;')(require, {}, {});"
        "console.log(JSON.stringify(get_sign(process.argv[1], process.argv[2])));"
    )
    for url, cookies in cases:
        py_res = get_sign(url, cookies, rand_byte=17)
        js_res = json.loads(subprocess.check_output(["node", "-e", js, url, cookies], text=True))
        assert py_res == js_res
