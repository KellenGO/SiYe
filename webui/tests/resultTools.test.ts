import { test } from "node:test";
import assert from "node:assert/strict";

import { DEFAULT_FILTERS, filterResultGroups } from "../src/lib/resultTools.js";
import type { UnifiedSearchResult } from "../src/types/search.js";

function result(platform: UnifiedSearchResult["platform"], contentId: string): UnifiedSearchResult {
  return {
    platform,
    content_id: contentId,
    content_type: "video",
    title: contentId,
    author: "作者",
    snippet: null,
    url: `https://example.test/${contentId}`,
    published_at: null,
    cover_url: null,
    metrics: {},
    rank: 1,
  };
}

test("result tabs keep duplicate remote identities out of every platform view", () => {
  const rows = [result("bilibili", "BV1"), result("bilibili", "BV1"), result("xhs", "note-1")];
  const filters = { days: 0 as const, contentType: "all" as const, query: "" };

  assert.deepEqual(
    filterResultGroups(rows, filters, Date.now()).map((item) => `${item.platform}|${item.content_id}`),
    ["bilibili|BV1", "xhs|note-1"]
  );
  assert.deepEqual(
    filterResultGroups(rows, filters, Date.now(), "xhs").map((item) => `${item.platform}|${item.content_id}`),
    ["xhs|note-1"]
  );
});

test("exclude any word on the same version, alone or with all positive words", () => {
  const a = { ...result("xhs", "户外"), snippet: "开箱 教程" };
  const b = { ...result("douyin", "户外"), snippet: "实测 教程" };
  const c = { ...result("zhihu", "户外"), author: "ＡＤ 工作室" };
  const rows = [{ ...a, grouped_sources: [a, b] }, c];
  const filters = { ...DEFAULT_FILTERS, exclude: "  开箱　ad  " };
  assert.deepEqual(filterResultGroups(rows, filters, 0).map(item => item.platform), ["douyin"]);
  assert.equal(filterResultGroups(rows, { ...filters, query: "户外 教程" }, 0)[0].grouped_sources, null);
  assert.equal(filterResultGroups(rows, { ...filters, query: "开箱" }, 0).length, 0);
  assert.equal(filterResultGroups(rows, { ...filters, exclude: "   " }, 0).length, 2);
  const meta = new Map([["douyin|户外", { note: "广告" }]]);
  assert.equal(filterResultGroups(rows, { ...filters, exclude: "广告" }, 0, "douyin", meta).length, 0);
});

test("discussion requires a known positive count on the same source as the type and keyword", () => {
  const video = result("bilibili", "demo");
  const note = { ...result("xhs", "post"), content_type: "note", metrics: { comment_count: 1 } };
  const rows = [{ ...video, grouped_sources: [video, note] }, { ...result("zhihu", "other"), metrics: { comment_count: 0 } }];
  const filters = { ...DEFAULT_FILTERS, discussion: true };
  assert.deepEqual(filterResultGroups(rows, filters, 0).map((item) => item.content_id), ["post"]);
  assert.equal(filterResultGroups(rows, { ...filters, contentType: "video" }, 0).length, 0);
  assert.equal(filterResultGroups(rows, { ...filters, query: "demo" }, 0).length, 0);
});

test("saved notes and folder names support combined search without changing public data", () => {
  const rows = [result("xhs", "折叠车"), result("bilibili", "折叠车")];
  const meta = new Map([["xhs|折叠车", { note: "地铁口 A2", collections: [{ name: "通勤" }] }]]);
  const filters = { ...DEFAULT_FILTERS, query: "通勤 Ａ２ 车", annotated: true };
  const match = filterResultGroups(rows, filters, 0, "all", meta);
  assert.equal(match.length, 1);
  assert.equal(match[0].platform, "xhs");
  assert.ok(!JSON.stringify(match).includes("地铁口"));
  assert.equal(filterResultGroups(rows, filters, 0).length, 0);
});

test("history uses last view date and actual revisits, independent of publication", () => {
  const rows = [result("xhs", "a"), result("xhs", "b")];
  const meta = new Map([
    ["xhs|a", { lastViewedAt: "2026-12-11T12:00:00Z", viewCount: 2 }],
    ["xhs|b", { lastViewedAt: "2026-12-10T12:00:00Z", viewCount: 1 }],
  ]);
  const filters = { ...DEFAULT_FILTERS, days: 7 as const, revisited: true };
  const now = Date.parse("2026-12-12T12:00:00Z");
  assert.deepEqual(filterResultGroups(rows, filters, now, "all", meta).map((r) => r.content_id), ["a"]);
  assert.equal(filterResultGroups(rows, filters, now).length, 0);
});
