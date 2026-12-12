import { test } from "node:test";
import assert from "node:assert/strict";
import { classifyHistoryGroup, groupConversationsByTime } from "../src/lib/aiHistoryGroups.js";

test("classifyHistoryGroup splits conversations by local calendar days", () => {
  const now = new Date(2026, 11, 12, 21, 0, 0);
  assert.equal(classifyHistoryGroup(new Date(2026, 11, 12, 8, 30, 0).toISOString(), now), "today");
  assert.equal(classifyHistoryGroup(new Date(2026, 11, 11, 23, 55, 0).toISOString(), now), "week");
  assert.equal(classifyHistoryGroup(new Date(2026, 11, 5, 10, 0, 0).toISOString(), now), "week");
  assert.equal(classifyHistoryGroup(new Date(2026, 11, 4, 10, 0, 0).toISOString(), now), "month");
  assert.equal(classifyHistoryGroup(new Date(2026, 10, 12, 10, 0, 0).toISOString(), now), "month");
  assert.equal(classifyHistoryGroup(new Date(2026, 10, 10, 10, 0, 0).toISOString(), now), "earlier");
  assert.equal(classifyHistoryGroup(undefined, now), "earlier");
  assert.equal(classifyHistoryGroup("not-a-date", now), "earlier");
});

test("groupConversationsByTime omits empty buckets and preserves order", () => {
  const now = new Date(2026, 11, 12, 21, 0, 0);
  const items = [
    { id: "a", updated_at: new Date(2026, 11, 12, 19, 0, 0).toISOString() },
    { id: "b", updated_at: new Date(2026, 11, 12, 12, 0, 0).toISOString() },
    { id: "c", updated_at: new Date(2026, 11, 1, 9, 0, 0).toISOString() },
  ];
  const groups = groupConversationsByTime(items, now);
  assert.deepEqual(
    groups.map((g) => [g.key, g.items.map((x) => x.id)]),
    [
      ["today", ["a", "b"]],
      ["month", ["c"]],
    ],
  );
});
