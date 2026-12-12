/** Lightweight, XSS-safe Markdown (GFM tables, code blocks, links) + [S1] citation parser. */

export type InlineToken =
  | { type: "text"; value: string }
  | { type: "strong"; value: string }
  | { type: "em"; value: string }
  | { type: "del"; value: string }
  | { type: "code"; value: string }
  | { type: "link"; label: string; href: string }
  | { type: "cite"; ref: string };

export type TableAlignment = "left" | "center" | "right";

export type MarkdownBlock =
  | { type: "heading"; level: 1 | 2 | 3 | 4; inlines: InlineToken[] }
  | { type: "paragraph"; inlines: InlineToken[] }
  | { type: "list"; ordered: boolean; items: InlineToken[][] }
  | { type: "quote"; inlines: InlineToken[] }
  | { type: "codeblock"; lang: string; code: string }
  | { type: "table"; headers: InlineToken[][]; alignments: TableAlignment[]; rows: InlineToken[][][] }
  | { type: "hr" };

const CITE_GROUP_RE = /\[((?:S\d+)(?:\s*[,，、]\s*S\d+)*)\]/g;
const INLINE_TOKEN_RE =
  /(\*\*[^*\n]+\*\*|~~[^~\n]+~~|\*[^*\s][^*\n]*?\*|`[^`\n]+`|\[[^\]\n]+\]\([^)\n]+\)|\[(?:S\d+)(?:\s*[,，、]\s*S\d+)*\])/g;

function isSafeHttpUrl(url: string): boolean {
  const trimmed = (url || "").trim();
  return /^https?:\/\/\S+$/i.test(trimmed);
}

export function parseInlineTokens(text: string): InlineToken[] {
  const input = text || "";
  if (!input) return [];
  const tokens: InlineToken[] = [];
  let lastIndex = 0;

  for (const match of input.matchAll(INLINE_TOKEN_RE)) {
    const idx = match.index ?? 0;
    if (idx > lastIndex) {
      tokens.push({ type: "text", value: input.slice(lastIndex, idx) });
    }
    const raw = match[0];
    if (raw.startsWith("**") && raw.endsWith("**") && raw.length > 4) {
      const inner = raw.slice(2, -2);
      // Allow citations nested inside bold segments
      if (CITE_GROUP_RE.test(inner)) {
        CITE_GROUP_RE.lastIndex = 0;
        let innerPos = 0;
        for (const cMatch of inner.matchAll(CITE_GROUP_RE)) {
          const cIdx = cMatch.index ?? 0;
          if (cIdx > innerPos) {
            tokens.push({ type: "strong", value: inner.slice(innerPos, cIdx) });
          }
          const refs = cMatch[1].split(/\s*[,，、]\s*/).filter(Boolean);
          for (const ref of refs) {
            tokens.push({ type: "cite", ref });
          }
          innerPos = cIdx + cMatch[0].length;
        }
        if (innerPos < inner.length) {
          tokens.push({ type: "strong", value: inner.slice(innerPos) });
        }
      } else {
        tokens.push({ type: "strong", value: inner });
      }
    } else if (raw.startsWith("~~") && raw.endsWith("~~") && raw.length > 4) {
      tokens.push({ type: "del", value: raw.slice(2, -2) });
    } else if (raw.startsWith("*") && raw.endsWith("*") && raw.length > 2 && !raw.endsWith(" *")) {
      tokens.push({ type: "em", value: raw.slice(1, -1) });
    } else if (raw.startsWith("`") && raw.endsWith("`") && raw.length > 2) {
      tokens.push({ type: "code", value: raw.slice(1, -1) });
    } else if (raw.startsWith("[") && raw.endsWith(")") && raw.includes("](")) {
      const sepIdx = raw.indexOf("](");
      const label = raw.slice(1, sepIdx);
      const href = raw.slice(sepIdx + 2, -1).trim();
      if (label && isSafeHttpUrl(href)) {
        tokens.push({ type: "link", label, href });
      } else {
        tokens.push({ type: "text", value: raw });
      }
    } else if (raw.startsWith("[") && raw.endsWith("]")) {
      const refs = raw.slice(1, -1).split(/\s*[,，、]\s*/).filter(Boolean);
      for (const ref of refs) {
        tokens.push({ type: "cite", ref });
      }
    } else {
      tokens.push({ type: "text", value: raw });
    }
    lastIndex = idx + raw.length;
  }

  if (lastIndex < input.length) {
    tokens.push({ type: "text", value: input.slice(lastIndex) });
  }
  return tokens;
}

function splitTableRow(line: string): string[] {
  let trimmed = line.trim();
  if (trimmed.startsWith("|")) trimmed = trimmed.slice(1);
  if (trimmed.endsWith("|") && !trimmed.endsWith("\\|")) trimmed = trimmed.slice(0, -1);

  const cells: string[] = [];
  let cur = "";
  for (let idx = 0; idx < trimmed.length; idx++) {
    const ch = trimmed[idx];
    if (ch === "\\" && trimmed[idx + 1] === "|") {
      cur += "|";
      idx++;
    } else if (ch === "|") {
      cells.push(cur.trim());
      cur = "";
    } else {
      cur += ch;
    }
  }
  cells.push(cur.trim());
  return cells;
}

function parseTableSeparator(line: string): TableAlignment[] | null {
  const trimmed = line.trim();
  if (!trimmed.includes("|") || !trimmed.includes("-")) return null;
  const cells = splitTableRow(trimmed);
  if (!cells.length) return null;
  const alignments: TableAlignment[] = [];
  for (const cell of cells) {
    if (!/^:?-{3,}:?$/.test(cell)) return null;
    if (cell.startsWith(":") && cell.endsWith(":")) {
      alignments.push("center");
    } else if (cell.endsWith(":")) {
      alignments.push("right");
    } else {
      alignments.push("left");
    }
  }
  return alignments;
}

export function parseMarkdownBlocks(markdown: string): MarkdownBlock[] {
  const lines = (markdown || "").replace(/\r\n?/g, "\n").split("\n");
  const blocks: MarkdownBlock[] = [];
  let i = 0;

  while (i < lines.length) {
    const raw = lines[i];
    const trimmed = raw.trim();
    if (!trimmed) {
      i++;
      continue;
    }

    if (trimmed.startsWith("```")) {
      const lang = trimmed.slice(3).trim().split(/\s+/)[0] || "";
      i++;
      const codeLines: string[] = [];
      while (i < lines.length && !/^```\s*$/.test(lines[i].trim())) {
        codeLines.push(lines[i]);
        i++;
      }
      if (i < lines.length && /^```\s*$/.test(lines[i].trim())) {
        i++;
      }
      blocks.push({ type: "codeblock", lang, code: codeLines.join("\n") });
      continue;
    }

    if (/^---+$/.test(trimmed) || /^\*\*\*+$/.test(trimmed)) {
      blocks.push({ type: "hr" });
      i++;
      continue;
    }

    const headingMatch = /^(#{1,4})\s+(.+)$/.exec(trimmed);
    if (headingMatch) {
      const level = headingMatch[1].length as 1 | 2 | 3 | 4;
      blocks.push({ type: "heading", level, inlines: parseInlineTokens(headingMatch[2].trim()) });
      i++;
      continue;
    }

    if (trimmed.startsWith(">")) {
      const quoteLines: string[] = [];
      while (i < lines.length && lines[i].trim().startsWith(">")) {
        quoteLines.push(lines[i].trim().replace(/^>\s?/, ""));
        i++;
      }
      blocks.push({ type: "quote", inlines: parseInlineTokens(quoteLines.join(" ")) });
      continue;
    }

    if (trimmed.includes("|") && i + 1 < lines.length) {
      const alignments = parseTableSeparator(lines[i + 1]);
      if (alignments) {
        const headerCells = splitTableRow(raw);
        if (headerCells.length > 0) {
          const colCount = headerCells.length;
          const headers = headerCells.map((c) => parseInlineTokens(c));
          const normalizedAlignments: TableAlignment[] = Array.from(
            { length: colCount },
            (_, idx) => alignments[idx] || "left",
          );
          i += 2;
          const rows: InlineToken[][][] = [];
          while (i < lines.length) {
            const rowTrim = lines[i].trim();
            if (
              !rowTrim ||
              !rowTrim.includes("|") ||
              rowTrim.startsWith("```") ||
              /^(#{1,4})\s+/.test(rowTrim) ||
              rowTrim.startsWith(">")
            ) {
              break;
            }
            const rawCells = splitTableRow(lines[i]);
            const rowCells = Array.from({ length: colCount }, (_, idx) => parseInlineTokens(rawCells[idx] || ""));
            rows.push(rowCells);
            i++;
          }
          blocks.push({ type: "table", headers, alignments: normalizedAlignments, rows });
          continue;
        }
      }
    }

    const ulMatch = /^[-*•]\s+(.+)$/.exec(trimmed);
    const olMatch = /^\d+[.、]\s+(.+)$/.exec(trimmed);
    if (ulMatch || olMatch) {
      const ordered = Boolean(olMatch);
      const items: InlineToken[][] = [];
      while (i < lines.length) {
        const line = lines[i].trim();
        const itemMatch = ordered ? /^\d+[.、]\s+(.+)$/.exec(line) : /^[-*•]\s+(.+)$/.exec(line);
        if (!itemMatch) break;
        items.push(parseInlineTokens(itemMatch[1]));
        i++;
      }
      blocks.push({ type: "list", ordered, items });
      continue;
    }

    const paraLines: string[] = [];
    while (i < lines.length) {
      const line = lines[i].trim();
      if (
        !line ||
        line.startsWith("```") ||
        /^(#{1,4})\s+/.test(line) ||
        line.startsWith(">") ||
        /^[-*•]\s+/.test(line) ||
        /^\d+[.、]\s+/.test(line) ||
        /^---+$/.test(line) ||
        /^\*\*\*+$/.test(line) ||
        (line.includes("|") && i + 1 < lines.length && parseTableSeparator(lines[i + 1]) !== null)
      ) {
        break;
      }
      paraLines.push(line);
      i++;
    }
    if (paraLines.length) {
      blocks.push({ type: "paragraph", inlines: parseInlineTokens(paraLines.join("\n")) });
    }
  }

  return blocks;
}

export function extractCitedRefs(markdown: string): string[] {
  const seen = new Set<string>();
  const collect = (tokens: InlineToken[]) => {
    for (const token of tokens) {
      if (token.type === "cite") seen.add(token.ref);
    }
  };
  for (const block of parseMarkdownBlocks(markdown)) {
    if ("inlines" in block) collect(block.inlines);
    if (block.type === "list") block.items.forEach(collect);
    if (block.type === "table") {
      block.headers.forEach(collect);
      for (const row of block.rows) row.forEach(collect);
    }
  }
  return [...seen];
}
