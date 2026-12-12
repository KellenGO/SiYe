import { test } from "node:test";
import assert from "node:assert/strict";
import {
  EMPTY_COUNTS,
  toAiSummaryItem,
  toLocalSearchResponse,
  toSyncedFavoriteItem,
  totalLocalHits,
} from "../src/lib/localSearchApi.js";

function sampleResult(platform: string, id: string, title: string) {
  return {
    platform,
    content_id: id,
    content_type: "note",
    title,
    author: "作者",
    url: `https://www.xiaohongshu.com/explore/${id}`,
    published_at: "2026-10-01T00:00:00Z",
    snippet: "摘要",
    metrics: { like_count: 5 },
    cover_url: null,
    rank: 0,
  };
}

test("toLocalSearchResponse: 完整解析五类结果并过滤坏条目", () => {
  const parsed = toLocalSearchResponse({
    query: "咖啡机",
    counts: { favorites: 2, synced: 1, history: 1, notes: 1, ai: 1 },
    totals: { favorites: 10, synced: 20, history: 30, notes: 4, ai: 5 },
    favorites: [
      { id: 1, key: "xhs|f1", result: sampleResult("xhs", "f1", "意式咖啡机"), note: "笔记", saved_at: "2026-10-01T00:00:00Z", collections: [] },
      { id: 2, result: { platform: "invalid", content_id: "bad" } },
    ],
    synced: [
      {
        id: 3,
        key: "zhihu|s1",
        account: "u1",
        state: "present",
        first_seen_at: "2026-10-01T00:00:00Z",
        last_seen_at: "2026-10-02T00:00:00Z",
        result: { ...sampleResult("zhihu", "s1", "咖啡机清单"), url: "https://www.zhihu.com/question/1", collection_names: ["家电"] },
      },
      { id: 4, result: { ...sampleResult("zhihu", "s2", "危险链接"), url: "javascript:alert(1)" } },
    ],
    history: [
      { id: 5, key: "douyin|h1", result: { ...sampleResult("douyin", "h1", "咖啡机保养"), url: "https://www.douyin.com/video/1" }, first_viewed_at: "2026-10-01T00:00:00Z", last_viewed_at: "2026-10-03T00:00:00Z", view_count: 2 },
    ],
    notes: [
      { id: 1, key: "xhs|f1", result: sampleResult("xhs", "f1", "意式咖啡机"), note: "适合三千预算的咖啡机", saved_at: "2026-10-01T00:00:00Z", collections: [] },
    ],
    ai: [
      {
        id: "conv1234",
        title: "咖啡机对比",
        platforms: ["xhs", "unknown", "zhihu"],
        turn_count: 2,
        source_count: 4,
        created_at: "2026-10-01T00:00:00Z",
        updated_at: "2026-10-02T00:00:00Z",
        match: { turn_id: "t2", field: "answer", preview: "…锅炉温控更稳…" },
      },
      { id: "", title: "无效对话" },
    ],
  });

  assert.equal(parsed.query, "咖啡机");
  assert.equal(totalLocalHits(parsed.counts), 6);
  assert.equal(parsed.totals.synced, 20);
  assert.equal(parsed.favorites.length, 1);
  assert.equal(parsed.synced.length, 1);
  assert.deepEqual(parsed.synced[0].result.collection_names, ["家电"]);
  assert.equal(parsed.history.length, 1);
  assert.equal(parsed.notes.length, 1);
  assert.equal(parsed.ai.length, 1);
  assert.deepEqual(parsed.ai[0].platforms, ["xhs", "zhihu"]);
  assert.equal(parsed.ai[0].match?.turn_id, "t2");
});

test("toLocalSearchResponse / toSyncedFavoriteItem / toAiSummaryItem: 空或非对象输入安全回退", () => {
  const empty = toLocalSearchResponse(null);
  assert.deepEqual(empty.counts, EMPTY_COUNTS);
  assert.deepEqual(empty.totals, EMPTY_COUNTS);
  assert.equal(empty.favorites.length, 0);
  assert.equal(toSyncedFavoriteItem(null), null);
  assert.equal(toAiSummaryItem({}), null);
});
