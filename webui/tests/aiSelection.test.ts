import { test } from "node:test";
import assert from "node:assert/strict";
import { canReadSelection, selectionPosts } from "../src/lib/aiSelection.js";
import type { UnifiedSearchResult } from "../src/types/search.js";

const example: UnifiedSearchResult = {
  platform: "douyin", content_type: "video", content_id: "123", url: "https://www.douyin.com/video/123",
  author: null, published_at: null, metrics: {}, cover_url: null, rank: 1, title: "维修费用", snippet: "过保换泵",
  collection_names: ["私人收藏夹"],
};

test("selection only sends explicit post fields and distinct versions", () => {
  const other = { ...example, platform: "zhihu" as const, content_type: "article", url: "https://zhuanlan.zhihu.com/p/123" };
  const local = { ...example, note: "地址", lastViewedAt: "yesterday", grouped_sources: [example, other] };
  assert.deepEqual(selectionPosts([]), []);
  const posts = selectionPosts([local, other]);
  assert.deepEqual(posts.map(post => post.platform), ["douyin", "zhihu"]);
  assert.ok(posts.every(canReadSelection));
  for (const key of ["note", "lastViewedAt", "collection_names", "grouped_sources"]) {
    assert.ok(!posts.some(post => key in post));
  }
});

test("selection rejects mismatched links without silently dropping the post", () => {
  const bad = selectionPosts([{ ...example, content_id: "90" }]);
  assert.equal(bad.length, 1);
  assert.equal(canReadSelection(bad[0]), false);
  const video = { ...example, platform: "zhihu" as const, content_type: "zvideo", url: "https://www.zhihu.com/zvideo/123" };
  assert.ok(canReadSelection(video));
  assert.ok(!canReadSelection({ ...video, url: "https://example.org/zvideo/123" }));
});
