import { useMemo, useState } from "react";
import { BookOpen, ChevronDown, ChevronRight, CornerDownRight, MessageSquareQuote } from "lucide-react";
import { useTranslation } from "react-i18next";
import type { AiSource } from "@/lib/aiApi";
import { extractCitedRefs } from "@/lib/aiMarkdown";
import { PLATFORM_COLORS, PLATFORM_LABELS } from "@/types/search";

function SourceExcerpt({ source }: { source: AiSource }) {
  const { t } = useTranslation();
  const sections = source.read_sections || [];
  const primary = source.excerpt_section;
  const labels = sections.filter((key) => key !== primary).map((key) => t(`ai.section.${key}`));
  if (primary && (primary !== "snippet" || sections.length)) {
    labels.unshift(t("ai.excerptLabel", { kind: t(`ai.section.${primary}`) }));
  }
  const replies = new Set(source.comment_reply_indexes);
  const comments = (source.comment_previews ?? []).map((text, index) => {
    const reply = replies.has(index);
    const Icon = reply ? CornerDownRight : MessageSquareQuote;
    return (
      <blockquote key={index} className={reply ? "ai-comment-reply" : undefined} aria-label={reply ? t("ai.reply") : undefined}>
        <Icon size={14} aria-hidden="true" />
        <span>{text}</span>
      </blockquote>
    );
  });
  return (
    <div className="ai-excerpt">
      <div className="ai-excerpt-type">{labels.join(" · ") || t("ai.snippetOnly")}</div>
      {source.excerpt && <p>{source.excerpt}</p>}
      {comments.slice(0, 2)}
      {comments.length > 2 && (
        <details className="ai-more-comments">
          <summary>
            <span>{t("ai.showDiscussion", { count: comments.length - 2 })}</span>
            <span>{t("ai.hideDiscussion")}</span>
          </summary>
          {comments.slice(2)}
        </details>
      )}
    </div>
  );
}

export function AiSourcePreview({ source }: { source: AiSource }) {
  const { t } = useTranslation();
  if (!source.excerpt && !source.comment_previews?.length) return null;
  return (
    <section className="ai-source-preview">
      <strong>{t("ai.snapshot", { ref: source.ref })}</strong>
      <SourceExcerpt source={source} />
    </section>
  );
}

export function AiSources({ sources, answer, completed, onSelect }: {
  sources: AiSource[];
  answer: string;
  completed: boolean;
  onSelect: (source: AiSource) => void;
}) {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const [filter, setFilter] = useState<"all" | "cited" | "discussion">("all");
  const refs = useMemo(() => completed ? extractCitedRefs(answer) : [], [answer, completed]);
  const byRef = new Map(sources.map((s) => [s.ref, s]));
  const cited = refs.flatMap((ref) => byRef.get(ref) ?? []);
  const missing = refs.filter((ref) => !byRef.has(ref));
  const platforms = [...new Set(sources.map((s) => s.platform))];
  const discussion = sources.filter((s) => s.read_sections?.includes("comments"));
  const commentCount = discussion.reduce((sum, s) => sum + (s.comment_count ?? 0), 0);
  const groups = { all: sources, cited, discussion };
  const active = groups[filter].length ? filter : "all";
  const summaryOnly = sources.length > 0 && sources.every((s) => !s.read_sections?.length);

  return (
    <div className="ai-evidence">
      {sources.length > 0 && (
        <button type="button" className="ai-evidence-toggle" aria-expanded={open} onClick={() => setOpen(!open)}>
          <BookOpen size={16} aria-hidden="true" />
          <span className="ai-evidence-summary">
            <strong>{t("ai.sourceTotal", { count: sources.length })}</strong>
            {commentCount > 0 && <span>{t("ai.commentsRead", { count: commentCount })}</span>}
            <span className="ai-evidence-platforms">
              {platforms.map((p) => (
                <span key={p}><i style={{ background: PLATFORM_COLORS[p] }} />{PLATFORM_LABELS[p]}</span>
              ))}
            </span>
          </span>
          <ChevronDown size={16} aria-hidden="true" />
        </button>
      )}
      {summaryOnly && <p className="ai-evidence-note">{t("ai.onlySnippets")}</p>}
      {completed && answer && (missing.length > 0 || !refs.length) && (
        <p className="ai-evidence-note">
          {missing.length ? t("ai.unknownRefs", { refs: missing.join(", ") }) : t("ai.noCitations")}
        </p>
      )}
      {open && (
        <div className="ai-evidence-list" aria-label={t("ai.sourcesLabel")} role="region">
          <div className="ai-evidence-filters">
            {(["all", "cited", "discussion"] as const).map((key) => groups[key].length > 0 && (
              <button key={key} type="button" aria-pressed={active === key} onClick={() => setFilter(key)}>
                {t(`ai.sourceFilter.${key}`)} {groups[key].length}
              </button>
            ))}
          </div>
          {groups[active].map((source) => (
            <article key={source.ref} className="ai-source-row">
              <button type="button" className="ai-source-card" onClick={() => onSelect(source)}>
                <span className="ai-source-ref">{source.ref}</span>
                <span className="ai-source-title">
                  <strong>{source.title || source.ref}</strong>
                  <span>{[PLATFORM_LABELS[source.platform], source.author, source.result.published_at?.slice(0, 10)]
                    .filter(Boolean).join(" · ")}</span>
                </span>
                <ChevronRight size={16} aria-hidden="true" />
              </button>
              <SourceExcerpt source={source} />
            </article>
          ))}
        </div>
      )}
    </div>
  );
}
