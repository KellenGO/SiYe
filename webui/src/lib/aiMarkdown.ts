/** Lightweight, XSS-safe Markdown + [S1] source-citation parser for AI Mode answers. */

export type InlineToken =
  | { type: "text"; value: string }
  | { type: "strong"; value: string }
  | { type: "code"; value: string }
  | { type: "cite"; ref: string };

export type MarkdownBlock =
  | { type: "heading"; level: 1 | 2 | 3; inlines: InlineToken[] }
  | { type: "paragraph"; inlines: InlineToken[] }
  | { type: "list"; ordered: boolean; items: InlineToken[][] }
  | { type: "quote"; inlines: InlineToken[] }
  | { type: "hr" };

const CITE_GROUP_RE = /\[((?:S\d+)(?:\s*[,，、]\s*S\d+)*)\]/g;
const INLINE_TOKEN_RE = /(\*\*[^*]+\*\*|`[^`]+`|\[(?:S\d+)(?:\s*[,，、]\s*S\d+)*\])/g;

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
    } else if (raw.startsWith("`") && raw.endsWith("`") && raw.length > 2) {
      tokens.push({ type: "code", value: raw.slice(1, -1) });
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

    if (/^---+$/.test(trimmed) || /^\*\*\*+$/.test(trimmed)) {
      blocks.push({ type: "hr" });
      i++;
      continue;
    }

    const headingMatch = /^(#{1,3})\s+(.+)$/.exec(trimmed);
    if (headingMatch) {
      const level = headingMatch[1].length as 1 | 2 | 3;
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
        /^#{1,3}\s+/.test(line) ||
        line.startsWith(">") ||
        /^[-*•]\s+/.test(line) ||
        /^\d+[.、]\s+/.test(line) ||
        /^---+$/.test(line)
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
  const ordered: string[] = [];
  for (const match of (markdown || "").matchAll(CITE_GROUP_RE)) {
    const refs = match[1].split(/\s*[,，、]\s*/).filter(Boolean);
    for (const ref of refs) {
      if (!seen.has(ref)) {
        seen.add(ref);
        ordered.push(ref);
      }
    }
  }
  return ordered;
}
