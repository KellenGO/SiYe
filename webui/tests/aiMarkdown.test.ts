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

test("only visible citation badges count as sources, including table cells and lists", () => {
  const answer = [
    "示例 `[S9]` 和 [S8](https://example.org)",
    "- **实测[S2]**",
    "| 方案 | 依据 |", "| --- | --- |", "| A | [S1,S2] |",
    "```", "[S3]", "```",
  ].join("\n");
  assert.deepEqual(extractCitedRefs(answer), ["S2", "S1"]);
});

test("parseMarkdownBlocks parses GFM tables without blank separator, alignments, and inline formatting", () => {
  const md = [
    "推荐清单如下：",
    "| 环节 | Skill | 适用场景 |",
    "|---|:---:|---:|",
    "| 审题 | **brainstorming** | 拆问题 [S4] |",
    "| 调试 | `systematic-debugging` | 找报错根因 |",
  ].join("\n");

  const blocks = parseMarkdownBlocks(md);
  assert.equal(blocks.length, 2);
  assert.equal(blocks[0].type, "paragraph");
  assert.equal(blocks[1].type, "table");
  if (blocks[1].type === "table") {
    assert.deepEqual(blocks[1].alignments, ["left", "center", "right"]);
    assert.equal(blocks[1].headers.length, 3);
    assert.equal(blocks[1].rows.length, 2);
    assert.deepEqual(blocks[1].rows[0][1], [{ type: "strong", value: "brainstorming" }]);
    assert.deepEqual(blocks[1].rows[0][2], [
      { type: "text", value: "拆问题 " },
      { type: "cite", ref: "S4" },
    ]);
    assert.deepEqual(blocks[1].rows[1][1], [{ type: "code", value: "systematic-debugging" }]);
  }
});

test("parseMarkdownBlocks parses fenced code blocks, italic, strikethrough, and safe links", () => {
  const md = [
    "#### 四级标题",
    "",
    "参考 *斜体*、~~删除线~~ 与 [官方文档](https://example.com/docs) 及 [危险脚本](javascript:alert(1))。",
    "",
    "```python",
    "print('hello')",
    "```",
    "",
    "```bash",
    "npm run build",
  ].join("\n");

  const blocks = parseMarkdownBlocks(md);
  assert.equal(blocks[0].type, "heading");
  assert.equal(blocks[1].type, "paragraph");
  if (blocks[1].type === "paragraph") {
    assert.ok(blocks[1].inlines.some((t) => t.type === "em" && t.value === "斜体"));
    assert.ok(blocks[1].inlines.some((t) => t.type === "del" && t.value === "删除线"));
    assert.ok(blocks[1].inlines.some((t) => t.type === "link" && t.href === "https://example.com/docs"));
    assert.ok(!blocks[1].inlines.some((t) => t.type === "link" && t.href.startsWith("javascript:")));
  }
  assert.equal(blocks[2].type, "codeblock");
  if (blocks[2].type === "codeblock") {
    assert.equal(blocks[2].lang, "python");
    assert.equal(blocks[2].code, "print('hello')");
  }
  assert.equal(blocks[3].type, "codeblock");
  if (blocks[3].type === "codeblock") {
    assert.equal(blocks[3].lang, "bash");
    assert.equal(blocks[3].code, "npm run build");
  }
});
