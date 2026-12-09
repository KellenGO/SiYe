import { test } from "node:test";
import assert from "node:assert/strict";
import { extractCitedRefs, parseInlineTokens, parseMarkdownBlocks } from "../src/lib/aiMarkdown.js";

test("parseInlineTokens parses bold, inline code, and single/grouped citations", () => {
  const tokens = parseInlineTokens("推荐 **入门款[S1]**，注意 `研磨度` 问题 [S2, S3、S4]。");
  assert.deepEqual(tokens, [
    { type: "text", value: "推荐 " },
    { type: "strong", value: "入门款" },
    { type: "cite", ref: "S1" },
    { type: "text", value: "，注意 " },
    { type: "code", value: "研磨度" },
    { type: "text", value: " 问题 " },
    { type: "cite", ref: "S2" },
    { type: "cite", ref: "S3" },
    { type: "cite", ref: "S4" },
    { type: "text", value: "。" },
  ]);
});

test("parseMarkdownBlocks parses headings, lists, quotes, hrs, and keeps HTML literal", () => {
  const md = [
    "## 核心结论",
    "",
    "> 评论区普遍反馈散热一般 [S1]",
    "",
    "- 第一点 **加粗**",
    "- 第二点 <script>alert(1)</script>",
    "",
    "1. 步骤一",
    "2. 步骤二",
    "",
    "---",
    "",
    "总结正文 [S2]",
  ].join("\n");

  const blocks = parseMarkdownBlocks(md);
  assert.equal(blocks.length, 6);
  assert.equal(blocks[0].type, "heading");
  assert.equal(blocks[1].type, "quote");
  assert.equal(blocks[2].type, "list");
  if (blocks[2].type === "list") {
    assert.equal(blocks[2].ordered, false);
    assert.deepEqual(blocks[2].items[1], [{ type: "text", value: "第二点 <script>alert(1)</script>" }]);
  }
  assert.equal(blocks[3].type, "list");
  if (blocks[3].type === "list") {
    assert.equal(blocks[3].ordered, true);
    assert.equal(blocks[3].items.length, 2);
  }
  assert.equal(blocks[4].type, "hr");
  assert.equal(blocks[5].type, "paragraph");
});

test("extractCitedRefs returns deduplicated citation refs in order of appearance", () => {
  assert.deepEqual(extractCitedRefs("结论[S2]，补充[S1, S2]，结尾[S3、S1]"), ["S2", "S1", "S3"]);
});
