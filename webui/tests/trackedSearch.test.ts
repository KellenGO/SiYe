import { test } from "node:test";
import assert from "node:assert/strict";
import {
  comparisonPosts, createTrack, freshResults, MAX_SEEN, readTracks, refreshTrack, TRACKS_KEY, trackKey, writeTracks, type TrackScope,
} from "../src/lib/trackedSearch.js";
import type { SearchJobResponse, UnifiedSearchResult } from "../src/types/search.js";

const now = Date.parse("2026-12-01T10:00:00Z");
const scope: TrackScope = {
  keyword: "通勤", platforms: ["douyin", "zhihu"], sort: "default",
  filters: { contentType: "all", days: 7, query: "骑车", exclude: "团购" },
};
function post(id: string, title = "骑车通勤"): UnifiedSearchResult {
  return {
    platform: "douyin", content_id: id, title, rank: 1, author: "阿兰",
    content_type: "video", published_at: "2026-11-30T01:00:00Z", cover_url: "https://example.org/private",
    url: "https://www.douyin.com/video/" + id + "?token=private#private", metrics: {}, collection_names: ["private"],
  };
}
function job(job_id: string, ...results: UnifiedSearchResult[]): SearchJobResponse {
  const info = { status: "succeeded", result_count: 1, error_summary: null };
  return {
    job_id, keyword: scope.keyword, overall: "completed", results, hydration_status: "completed",
    platforms: { douyin: info, zhihu: info } as SearchJobResponse["platforms"],
    created_at: "", completed_at: "", total_ms: 5,
  };
}
const original = createTrack(scope, job("initial", post("1")), "local", now);

test("comparison requires both groups, excludes unreadable links and limits each sample to five", () => {
  const pool = Array.from({ length: 18 }, (_, i) => post(String(i)));
  assert.deepEqual(comparisonPosts(original), []);
  const invalid = { ...post("5"), url: "https://example.org/" };
  assert.deepEqual(comparisonPosts({ ...original, previous: [post("1")], fresh: [invalid, post("1")] }), []);
  const selected = comparisonPosts({ ...original, previous: pool.slice(0, 7), fresh: [invalid, ...pool.slice(8)] });
  assert.deepEqual(selected.map(row => row.content_id), ["0", "1", "2", "3", "4", "8", "9", "10", "11", "12"]);
  assert.equal(selected.filter(row => row.discovery_group === "previous").length, 5);
  assert.equal(selected.filter(row => row.discovery_group === "fresh").length, 5);
});

test("tracking normalizes equivalent filter scopes and includes previous batches in the baseline", () => {
  assert.equal(trackKey(scope), trackKey({ ...scope, sort: "latest", platforms: ["zhihu", "douyin"],
    filters: { ...scope.filters, query: " 骑车  骑车 " } }));
  assert.notEqual(trackKey(scope), trackKey({ ...scope, filters: { ...scope.filters, exclude: "" } }));
  const start = job("initial", post("1"), post("2", "骑车团购"), post("3", "地铁通勤"),
    { ...post("4"), published_at: "2024-11-10" }, { ...post("5"), platform: "xhs" });
  start.exploration = { previous_batches: [{ results: [post("6"), post("1")] }] } as SearchJobResponse["exploration"];
  const saved = createTrack(scope, start, "local", now);
  assert.deepEqual(saved.seen, ["douyin|1", "douyin|6"]);
  assert.equal(saved.fresh.length, 0);
  assert.equal(saved.sample.length, 2);
});

test("new sources are counted per identity and separated from older versions in a group", () => {
  const zh = { ...post("1"), platform: "zhihu" as const };
  const rows = [{ ...post("1"), grouped_sources: [post("1"), zh] }, post("2", "骑车团购")];
  const next = refreshTrack(original, job("j2", ...rows, zh), "j2", now + 1);
  assert.deepEqual(next.seen, ["douyin|1", "zhihu|1"]);
  assert.deepEqual(next.fresh.map(item => item.platform), ["zhihu"]);
  assert.deepEqual(next.previous, original.sample);
  const visible = freshResults(rows, next.fresh);
  assert.equal(visible.length, 1);
  assert.equal(visible[0].platform, "zhihu");
  assert.equal(visible[0].grouped_sources, null);
  const later = refreshTrack(next, job("j3", ...rows), "j3", now + 2);
  assert.deepEqual(later.fresh, []);
  assert.equal(later.checkedAt, now + 2);
});

test("only an accepted, hydrated refresh advances a baseline", () => {
  const current = job("j2", post("2"));
  for (const variant of [
    { ...current, keyword: "别的" }, { ...current, job_id: "wrong" }, { ...current, hydration_status: "running" as const },
    ...(["failed", "cancelled", "cancelling", "running"] as const).map(overall => ({ ...current, overall })),
  ]) assert.equal(refreshTrack(original, variant, "j2", now + 1), original);
  assert.equal(refreshTrack(original, job("initial"), "initial", now + 1), original);
  current.overall = "partial";
  current.platforms.douyin = { ...current.platforms.douyin, status: "timed_out" };
  const partial = refreshTrack(original, current, "j2", now + 1);
  assert.ok(partial.incomplete);
  assert.deepEqual(partial.seen, original.seen);
  current.platforms.zhihu = { ...current.platforms.zhihu, status: "failed" };
  assert.equal(refreshTrack(original, current, "j2", now + 1), original);
});

test("tracking bounds storage, strips signed urls and tolerates invalid entries", () => {
  const long = { ...original, seen: Array.from({ length: MAX_SEEN }, (_, i) => "douyin|" + i) };
  const next = refreshTrack(long, job("j2", post("8000"), post("12")), "j2", now + 1);
  assert.equal(next.seen.length, MAX_SEEN);
  assert.ok(!next.seen.includes("douyin|4999"));
  let saved = "";
  writeTracks({ setItem(key, value) { assert.equal(key, TRACKS_KEY); saved = value; } }, [next]);
  assert.ok(!saved.includes("private"));
  const rows = readTracks({ getItem: () => JSON.stringify([{}, null, ...JSON.parse(saved), { ...next, platforms: ["other"] }]) });
  assert.equal(rows.length, 1);
  assert.equal(rows[0].fresh[0].url, "https://www.douyin.com/video/8000");
  assert.throws(() => readTracks({ getItem: () => "invalid" }));
  assert.throws(() => writeTracks({ setItem() { throw new Error("quota"); } }, [next]));
});
