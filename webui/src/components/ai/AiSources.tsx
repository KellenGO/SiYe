import { useLayoutEffect, useMemo, useRef, useState } from "react";
import { ChevronDown, CornerDownRight, Grid2X2, List, MessageSquareQuote } from "lucide-react";
import { useTranslation } from "react-i18next";
import { LocalContentCover } from "@/components/favorites/LocalContentCard";
import { ResultCard } from "@/components/search/ResultCard";
import type { AiSource } from "@/lib/aiApi";
import type { ContentView } from "@/lib/contentView";
import { extractCitedRefs } from "@/lib/aiMarkdown";
import { PLATFORM_COLORS, PLATFORM_LABELS } from "@/types/search";
import { PlatformGlyph } from "./PlatformGlyph";

function SourceExcerpt({ source, showText = true }: { source: AiSource; showText?: boolean }) {
  const { t } = useTranslation();
  const sections = source.read_sections || [];
  const primary = source.excerpt_section;
  const media = Object.entries(source.media_excerpts ?? {}).filter(([key, text]) => sections.includes(key) && text);
  const labels = sections.filter((key) => key !== primary && !source.media_excerpts?.[key]).map((key) => t(`ai.section.${key}`));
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
      {showText && source.excerpt && <p>{source.excerpt}</p>}
      {media.map(([key, text]) => (
        <p key={key} className="ai-media-excerpt">
          <span className="text-[var(--siye-brand-ink)]">{t("ai.excerptLabel", { kind: t(`ai.section.${key}`) })}</span>
          {" "}{text}
        </p>
      ))}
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

function sourceResult(source: AiSource) {
  return {
    ...source.result,
    cover_url: source.result.cover_url || source.cover_url || null,
    snippet: source.excerpt || source.result.snippet,
  };
}

function SourceRow({ source, onSelect }: { source: AiSource; onSelect: (source: AiSource) => void }) {
  const [expanded, setExpanded] = useState(false);
  return (
    <div className="ai-source-row">
      <ResultCard
        result={sourceResult(source)}
        index={source.ref}
        openInDrawer
        onOpenDetails={() => onSelect(source)}
        detailsExpanded={expanded}
        onExpandedChange={setExpanded}
        expandedContent={source.comment_previews?.length || Object.keys(source.media_excerpts ?? {}).length
          ? <SourceExcerpt source={source} showText={false} /> : null}
      />
    </div>
  );
}

function SourcePoster({ source, onSelect }: { source: AiSource; onSelect: (source: AiSource) => void }) {
  const { t } = useTranslation();
  const result = sourceResult(source);
  const comments = source.comment_count ?? 0;
  const discussionLabel = t("ai.commentsRead", { count: comments });
  return (
    <button type="button" className="ai-source-poster local-content-open" onClick={() => onSelect(source)}
      aria-label={[source.ref, source.title, PLATFORM_LABELS[source.platform], source.author, comments > 0 && discussionLabel].filter(Boolean).join(" · ")}>
      <LocalContentCover result={result} showMetric />
      <span className="ai-source-ref">{source.ref}</span>
      <span className="local-content-title" title={source.title}>{source.title || source.ref}</span>
      <span className="ai-poster-meta">
        <i style={{ background: PLATFORM_COLORS[source.platform] }} />
        {PLATFORM_LABELS[source.platform]}
        {source.author && <span className="ai-poster-author" title={source.author}>{source.author}</span>}
        {comments > 0 && (
          <span className="ai-poster-comments" title={discussionLabel} aria-label={discussionLabel}>
            <MessageSquareQuote size={13} aria-hidden="true" />{comments}
          </span>
        )}
      </span>
    </button>
  );
}

const SOURCE_FILTERS = ["all", "cited", "discussion", "snippet", "overlap"] as const;

export function AiSources({ sources, answer, completed, view, onViewChange, onSelect, overlapGroups = [] }: {
  sources: AiSource[];
  overlapGroups?: string[][];
  answer: string;
  completed: boolean;
  view: ContentView;
  onViewChange: (view: ContentView) => void;
  onSelect: (source: AiSource) => void;
}) {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const evidence = useRef<HTMLDivElement>(null);
  const [filter, setFilter] = useState<typeof SOURCE_FILTERS[number]>("all");
  const refs = useMemo(() => completed ? extractCitedRefs(answer) : [], [answer, completed]);
  const byRef = new Map(sources.map((s) => [s.ref, s]));
  const cited = refs.flatMap((ref) => byRef.get(ref) ?? []);
  const missing = refs.filter((ref) => !byRef.has(ref));
  const platforms = [...new Set(sources.map((s) => s.platform))];
  const discussion = sources.filter((s) => s.read_sections?.includes("comments"));
  const commentCount = discussion.reduce((sum, s) => sum + (s.comment_count ?? 0), 0);
  const snippet = sources.filter(s => !s.read_sections?.length);
  const related = overlapGroups.map(group => group.filter(ref => byRef.has(ref))).filter(group => group.length > 1);
  const overlap = related.flatMap(group => group.map(ref => byRef.get(ref)!));
  const groups = { all: sources, cited, discussion, snippet, overlap };
  const active = groups[filter].length ? filter : "all";
  const summaryOnly = sources.length > 0 && snippet.length === sources.length;
  useLayoutEffect(() => {
    if (open) evidence.current?.scrollIntoView({ block: "nearest" });
  }, [open, active, view]);

  return (
    <div className={`ai-evidence ${open ? "is-open" : ""}`}>
      {sources.length > 0 && (
        <button type="button" className="ai-evidence-toggle" aria-expanded={open} onClick={() => setOpen(!open)}>
          <span className="ai-evidence-glyphs" aria-hidden="true">
            {platforms.map((p) => (
              <span key={p} className="ai-evidence-glyph-chip" data-platform={p}>
                <PlatformGlyph platform={p} size={12} />
              </span>
            ))}
          </span>
          <span className="ai-evidence-summary">
            <strong>{t("ai.sourceTotal", { count: sources.length })}</strong>
            {commentCount > 0 && (
              <>
                <span className="ai-evidence-sep" aria-hidden="true">·</span>
                <span>{t("ai.commentsRead", { count: commentCount })}</span>
              </>
            )}
            <span className="ai-evidence-platforms">
              {platforms.map((p) => (
                <span key={p}>{PLATFORM_LABELS[p]}</span>
              ))}
            </span>
          </span>
          <ChevronDown size={15} className="ai-evidence-chevron" aria-hidden="true" />
        </button>
      )}
      {summaryOnly && <p className="ai-evidence-note">{t("ai.onlySnippets")}</p>}
      {related.length > 0 && (
        <p className="ai-evidence-note">
          {t("ai.overlapHint", { refs: related.map(group => group.join(" / ")).join(" · ") })}{" "}
          <button className="text-link" type="button" onClick={() => { setFilter("overlap"); setOpen(true); }}>
            {t("ai.checkOverlap")}
          </button>
        </p>
      )}
      {completed && answer && (missing.length > 0 || !refs.length) && (
        <p className="ai-evidence-note">
          {missing.length ? t("ai.unknownRefs", { refs: missing.join(", ") }) : t("ai.noCitations")}
        </p>
      )}
      {open && (
        <div className="ai-evidence-panel" aria-label={t("ai.sourcesLabel")} role="region" ref={evidence}>
          <div className="ai-evidence-toolbar">
            <div className="ai-evidence-filters">
              {SOURCE_FILTERS.map((key) => groups[key].length > 0 && !(key === "snippet" && summaryOnly) && (
                <button key={key} type="button" aria-pressed={active === key} onClick={() => setFilter(key)}>
                  {t(`ai.sourceFilter.${key}`)} {groups[key].length}
                </button>
              ))}
            </div>
            <div className="content-view-switch" data-view={view}>
              {(["list", "grid"] as const).map((mode) => (
                <button key={mode} type="button" aria-pressed={mode === view} onClick={() => onViewChange(mode)}
                  aria-label={t(`ai.sourceView.${mode}`)} title={t(`ai.sourceView.${mode}`)}>
                  {mode === "list" ? <List aria-hidden="true" /> : <Grid2X2 aria-hidden="true" />}
                  <span>{t(`ai.sourceView.${mode}`)}</span>
                </button>
              ))}
            </div>
          </div>
          <div className="ai-evidence-list" data-view={view} key={`${active}-${view}`}>
            {groups[active].map((source) => view === "grid" ? (
              <SourcePoster key={source.ref} source={source} onSelect={onSelect} />
            ) : (
              <SourceRow key={source.ref} source={source} onSelect={onSelect} />
            ))}
          </div>
        </div>
      )}
    </div>
  );
}
