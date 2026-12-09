import { Fragment, useState } from "react";
import { Check, Copy } from "lucide-react";
import { useTranslation } from "react-i18next";
import { parseMarkdownBlocks, type InlineToken } from "@/lib/aiMarkdown";
import type { AiSource } from "@/lib/aiApi";
import { PLATFORM_LABELS } from "@/types/search";

interface AiAnswerViewProps {
  content: string;
  sources: AiSource[];
  streaming?: boolean;
  onSelectSource: (source: AiSource) => void;
}

function CodeBlock({ lang, code }: { lang: string; code: string }) {
  const { t } = useTranslation();
  const [copied, setCopied] = useState(false);

  const handleCopy = async () => {
    try {
      await navigator.clipboard.writeText(code);
      setCopied(true);
      setTimeout(() => setCopied(false), 1600);
    } catch {
      // ignore clipboard errors
    }
  };

  return (
    <div className="ai-code-block">
      <div className="ai-code-head">
        <span>{lang || "code"}</span>
        <button type="button" className="ai-code-copy" onClick={() => void handleCopy()}>
          {copied ? <Check className="w-3 h-3" /> : <Copy className="w-3 h-3" />}
          <span>{copied ? t("ai.codeCopied") : t("ai.copyCode")}</span>
        </button>
      </div>
      <pre>
        <code>{code}</code>
      </pre>
    </div>
  );
}

function renderInlines(
  tokens: InlineToken[],
  sourceByRef: Map<string, AiSource>,
  onSelectSource: (source: AiSource) => void,
) {
  return tokens.map((tok, idx) => {
    if (tok.type === "text") {
      return <Fragment key={idx}>{tok.value}</Fragment>;
    }
    if (tok.type === "strong") {
      return <strong key={idx}>{tok.value}</strong>;
    }
    if (tok.type === "em") {
      return <em key={idx}>{tok.value}</em>;
    }
    if (tok.type === "del") {
      return <del key={idx}>{tok.value}</del>;
    }
    if (tok.type === "code") {
      return <code key={idx}>{tok.value}</code>;
    }
    if (tok.type === "link") {
      return (
        <a key={idx} href={tok.href} target="_blank" rel="noopener noreferrer" className="ai-md-link">
          {tok.label}
        </a>
      );
    }
    const source = sourceByRef.get(tok.ref);
    if (!source) {
      return <span key={idx} className="ai-cite-muted">[{tok.ref}]</span>;
    }
    const label = `${PLATFORM_LABELS[source.platform] || source.platform} · ${source.title || source.ref}`;
    return (
      <button
        key={idx}
        type="button"
        className="ai-cite-badge"
        title={label}
        aria-label={`打开引用 ${tok.ref}：${label}`}
        onClick={() => onSelectSource(source)}
      >
        {tok.ref}
      </button>
    );
  });
}

export function AiAnswerView({ content, sources, streaming = false, onSelectSource }: AiAnswerViewProps) {
  const blocks = parseMarkdownBlocks(content);
  const sourceByRef = new Map<string, AiSource>();
  for (const s of sources) {
    sourceByRef.set(s.ref, s);
  }

  return (
    <div className={`ai-answer-prose ${streaming ? "is-streaming" : ""}`}>
      {blocks.map((block, idx) => {
        if (block.type === "heading") {
          if (block.level === 1) return <h2 key={idx}>{renderInlines(block.inlines, sourceByRef, onSelectSource)}</h2>;
          if (block.level === 2) return <h3 key={idx}>{renderInlines(block.inlines, sourceByRef, onSelectSource)}</h3>;
          return <h4 key={idx}>{renderInlines(block.inlines, sourceByRef, onSelectSource)}</h4>;
        }
        if (block.type === "codeblock") {
          return <CodeBlock key={idx} lang={block.lang} code={block.code} />;
        }
        if (block.type === "table") {
          return (
            <div key={idx} className="ai-table-wrap">
              <table className="ai-md-table">
                <thead>
                  <tr>
                    {block.headers.map((cellTokens, cIdx) => (
                      <th key={cIdx} style={{ textAlign: block.alignments[cIdx] || "left" }}>
                        {renderInlines(cellTokens, sourceByRef, onSelectSource)}
                      </th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {block.rows.map((row, rIdx) => (
                    <tr key={rIdx}>
                      {row.map((cellTokens, cIdx) => (
                        <td key={cIdx} style={{ textAlign: block.alignments[cIdx] || "left" }}>
                          {renderInlines(cellTokens, sourceByRef, onSelectSource)}
                        </td>
                      ))}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          );
        }
        if (block.type === "quote") {
          return <blockquote key={idx}>{renderInlines(block.inlines, sourceByRef, onSelectSource)}</blockquote>;
        }
        if (block.type === "hr") {
          return <hr key={idx} />;
        }
        if (block.type === "list") {
          const Tag = block.ordered ? "ol" : "ul";
          return (
            <Tag key={idx}>
              {block.items.map((itemTokens, iIdx) => (
                <li key={iIdx}>{renderInlines(itemTokens, sourceByRef, onSelectSource)}</li>
              ))}
            </Tag>
          );
        }
        return <p key={idx}>{renderInlines(block.inlines, sourceByRef, onSelectSource)}</p>;
      })}
      {streaming && <span className="ai-stream-caret" aria-hidden="true" />}
    </div>
  );
}
