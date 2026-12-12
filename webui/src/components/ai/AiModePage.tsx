import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type Dispatch, type SetStateAction } from "react";
import {
  AlertTriangle,
  ArrowDown,
  ArrowLeft,
  ArrowUp,
  Check,
  ChevronDown,
  ChevronRight,
  Copy,
  Loader2,
  MessageSquarePlus,
  PanelLeftClose,
  PanelLeftOpen,
  RotateCcw,
  Search,
  Sparkles,
  Square,
  Trash2,
  X,
} from "lucide-react";
import { toast } from "sonner";
import { useTranslation } from "react-i18next";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { LocalContentDrawer } from "@/components/favorites/LocalContentDrawer";
import { useBookmarks } from "@/hooks/useBookmarks";
import { useAiConfig, useAiMode } from "@/hooks/useAiMode";
import type { AiSource, AiStep, AiTurn } from "@/lib/aiApi";
import { canReadSelection, type AiSelectionDraft } from "@/lib/aiSelection";
import { PLATFORM_SLUGS } from "@/lib/platformMeta";
import { readContentView, writeContentView, type ContentView } from "@/lib/contentView";
import { readPlatformPref, writePlatformPref } from "@/lib/searchExperience";
import { PLATFORM_COLORS, PLATFORM_LABELS, type PlatformSlug } from "@/types/search";
import { AiSources, AiSourcePreview } from "./AiSources";
import { extractCitedRefs } from "@/lib/aiMarkdown";
import { groupConversationsByTime } from "@/lib/aiHistoryGroups";
import { AiAnswerView } from "./AiAnswerView";
import { AiComposerModelMenu } from "./AiComposerModelMenu";
import { PlatformGlyph } from "./PlatformGlyph";

export interface PendingAiPrompt {
  id: number;
  question: string;
  platforms: PlatformSlug[];
}

interface AiModePageProps {
  selectionDraft: AiSelectionDraft | null;
  onSelectionDraft: Dispatch<SetStateAction<AiSelectionDraft | null>>;
  drafts: Map<string | null, string>;
  conversationId: string | null;
  initialTurnTarget?: { conversation: string; turn: string } | null;
  onConsumeTurnTarget?: () => void;
  pendingPrompt: PendingAiPrompt | null;
  onConsumePendingPrompt: () => void;
  onSelectConversation: (convId: string | null) => void;
  onBackHome: () => void;
  onOpenAiSettings: () => void;
}

const EXAMPLES = ["compare", "longTerm", "travel", "learn"] as const;

function StepTimeline({
  steps,
  queries,
  turnStatus,
  scope,
}: {
  scope?: AiTurn["scope"];
  steps: AiStep[];
  queries: string[];
  turnStatus: AiTurn["status"];
}) {
  const { t } = useTranslation();
  const hasRunning = turnStatus === "running" || steps.some((s) => s.status === "running");
  const isFailed = turnStatus === "failed" || steps.some((s) => s.status === "failed");
  const isCancelled = turnStatus === "cancelled";
  const [open, setOpen] = useState(() => hasRunning || isFailed);

  useEffect(() => {
    if (hasRunning || isFailed) {
      setOpen(true);
    } else if (turnStatus === "completed") {
      setOpen(false);
    }
  }, [hasRunning, isFailed, turnStatus]);

  if (!steps.length) return null;
  const activeStep = [...steps].reverse().find((s) => s.status === "running") || steps[steps.length - 1];
  const failedStep = steps.find((s) => s.status === "failed");

  let summaryText: string;
  if (hasRunning) {
    summaryText = `${activeStep.label}${activeStep.detail ? ` · ${activeStep.detail}` : ""}`;
  } else if (isFailed) {
    summaryText = t("ai.interrupted", { step: failedStep?.label || activeStep.label });
  } else if (isCancelled) {
    summaryText = t("ai.cancelledNotice");
  } else if (scope === "selection" && steps.some(step => step.key === "read")) {
    summaryText = steps.find(step => step.key === "read")?.detail || t("ai.onlySelection");
  } else {
    summaryText = queries.length ? t("ai.searchTerms", { terms: queries.join(" / ") }) : t("ai.reused");
  }

  return (
    <div className={`ai-process-card ${isFailed ? "is-failed" : ""} ${turnStatus === "completed" ? "is-completed" : ""}`}>
      <button
        type="button"
        className="ai-process-toggle"
        aria-expanded={open}
        onClick={() => setOpen((v) => !v)}
      >
        {hasRunning ? (
          <Loader2 className="w-3.5 h-3.5 animate-spin text-brand flex-shrink-0" />
        ) : isFailed ? (
          <AlertTriangle className="w-3.5 h-3.5 ai-process-warn-icon flex-shrink-0" />
        ) : (
          <Sparkles className="w-3.5 h-3.5 text-brand flex-shrink-0" />
        )}
        <span className="ai-process-summary">{summaryText}</span>
        {open ? <ChevronDown className="w-3.5 h-3.5 ml-auto flex-shrink-0" /> : <ChevronRight className="w-3.5 h-3.5 ml-auto flex-shrink-0" />}
      </button>
      {open && (
        <ul className="ai-process-steps">
          {steps.map((step) => (
            <li key={step.key} className={`ai-process-step is-${step.status}`}>
              <span className="ai-step-dot" aria-hidden="true">
                {step.status === "running" ? (
                  <Loader2 className="w-3 h-3 animate-spin" />
                ) : step.status === "completed" ? (
                  <Check className="w-3 h-3" />
                ) : (
                  "!"
                )}
              </span>
              <span className="ai-step-label">{step.label}</span>
              {step.detail && <span className="ai-step-detail">{step.detail}</span>}
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}

export function AiModePage({
  conversationId,
  initialTurnTarget = null,
  onConsumeTurnTarget,
  selectionDraft,
  onSelectionDraft,
  drafts,
  pendingPrompt,
  onConsumePendingPrompt,
  onSelectConversation,
  onBackHome,
  onOpenAiSettings,
}: AiModePageProps) {
  const { t } = useTranslation();
  const library = useBookmarks();
  const { data: config, isError: configError } = useAiConfig();
  const {
    conversations,
    conversationsLoading,
    conversationsFailed,
    searchQuery,
    setSearchQuery,
    activeConv,
    loadingConv,
    activeRun,
    runningConvIds,
    isRunning,
    error,
    setError,
    ask,
    retry,
    stop,
    removeConversation,
  } = useAiMode(conversationId);

  const [historyOpen, setHistoryOpen] = useState(() => (typeof window === "undefined" ? true : window.innerWidth > 900));
  const [textDraft, setDraftText] = useState(() => drafts.get(conversationId) ?? "");
  const staged = conversationId ? null : selectionDraft;
  const draft = staged?.question ?? textDraft;
  const selection = staged?.posts ?? activeConv?.selection;
  const unsupported = staged?.posts.some(post => !canReadSelection(post));
  const [expandFor, setExpandFor] = useState<string | null>(null);
  const expandSearch = !!activeConv?.selection && expandFor === conversationId;
  const [submitting, setSubmitting] = useState(false);
  const submittingRef = useRef(false);
  const setDraft = useCallback((text: string) => {
    if (staged) {
      onSelectionDraft({ ...staged, question: text });
      return;
    }
    if (text) drafts.set(conversationId, text);
    else drafts.delete(conversationId);
    setDraftText(text);
  }, [conversationId, drafts, staged, onSelectionDraft]);
  const [configPending, setConfigPending] = useState(false);
  const [selectedPlatforms, setSelectedPlatforms] = useState<Set<PlatformSlug>>(() => {
    const saved = typeof window !== "undefined" ? readPlatformPref(window.localStorage) : [];
    return new Set(saved.length ? saved : PLATFORM_SLUGS);
  });
  const [deleteTarget, setDeleteTarget] = useState<string | null>(null);
  const [deleting, setDeleting] = useState(false);
  const [drawerSource, setDrawerSource] = useState<AiSource | null>(null);
  const [sourceView, setSourceView] = useState(() => readContentView("ai-sources"));
  const changeSourceView = (view: ContentView) => {
    setSourceView(view);
    writeContentView("ai-sources", view);
  };
  const drawerFallbackFocus = useRef<HTMLDivElement>(null);
  const scrollRef = useRef<HTMLDivElement>(null);
  const followStream = useRef(true);
  const [showLatest, setShowLatest] = useState(false);
  const [historyTarget, setHistoryTarget] = useState<{ conversation: string; turn: string } | null>(null);
  const composerInputRef = useRef<HTMLTextAreaElement>(null);
  const lastConsumedPromptId = useRef<number | null>(null);

  useLayoutEffect(() => {
    setExpandFor(null);
    setDraftText(drafts.get(conversationId) ?? "");
    followStream.current = true;
    setShowLatest(false);
    if (scrollRef.current) scrollRef.current.scrollTop = 0;
  }, [conversationId, drafts]);

  useEffect(() => {
    const el = composerInputRef.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${Math.min(el.scrollHeight, 136)}px`;
  }, [draft]);

  const handlePickConversation = useCallback(
    (convId: string | null) => {
      if (!convId) onSelectionDraft(null);
      onSelectConversation(convId);
      if (typeof window !== "undefined" && window.innerWidth <= 900) {
        setHistoryOpen(false);
      }
    },
    [onSelectConversation, onSelectionDraft],
  );

  const togglePlatform = useCallback((p: PlatformSlug) => {
    setSelectedPlatforms((prev) => {
      const next = new Set(prev);
      if (next.has(p)) {
        if (next.size <= 1) return prev;
        next.delete(p);
      } else {
        next.add(p);
      }
      if (!expandSearch && typeof window !== "undefined") {
        writePlatformPref(window.localStorage, Array.from(next));
      }
      return next;
    });
  }, [expandSearch]);

  // Sync platform pills when loading an existing conversation
  useEffect(() => {
    if (activeConv?.platforms?.length) {
      setSelectedPlatforms(new Set(activeConv.platforms));
    }
  }, [activeConv?.id, activeConv?.platforms]);

  const sendQuestion = useCallback(
    async (text: string, platforms = Array.from(selectedPlatforms)) => {
      const trimmed = text.trim();
      if (!trimmed || isRunning || configPending || submittingRef.current || !config?.configured) return;
      if ((conversationId && !activeConv) || unsupported) return;
      if (selection && !expandSearch) platforms = [...new Set(selection.map(item => item.platform))];
      if (!platforms.length) {
        toast.info(t("onboarding.emptyPlatformPrompt"));
        return;
      }
      const route = window.location.hash;
      submittingRef.current = true;
      setSubmitting(true);
      followStream.current = true;
      setShowLatest(false);
      try {
        const run = await ask(trimmed, platforms, conversationId, staged?.posts, expandSearch);
        if (run) setExpandFor(null);
        if (run && staged) onSelectionDraft(current => current === staged ? null : current);
        if (run && !staged && drafts.get(conversationId) === text) {
          drafts.delete(conversationId);
          if (route === window.location.hash) setDraftText("");
        }
        if (run && route === window.location.hash && run.conversation_id !== conversationId) {
          onSelectConversation(run.conversation_id);
        }
      } finally {
        submittingRef.current = false;
        setSubmitting(false);
      }
    },
    [isRunning, configPending, selectedPlatforms, config?.configured, activeConv, ask, conversationId, drafts,
      onSelectConversation, t, selection, staged, onSelectionDraft, expandSearch, unsupported],
  );

  // Keep the question editable if configuration or submission fails.
  useEffect(() => {
    if (!pendingPrompt || lastConsumedPromptId.current === pendingPrompt.id) return;
    if (conversationId) {
      onConsumePendingPrompt();
      return;
    }
    if (!config && !configError) return;
    lastConsumedPromptId.current = pendingPrompt.id;
    const platforms = pendingPrompt.platforms.length ? pendingPrompt.platforms : Array.from(selectedPlatforms);
    setSelectedPlatforms(new Set(platforms));
    setDraft(pendingPrompt.question);
    onConsumePendingPrompt();
    void sendQuestion(pendingPrompt.question, platforms);
  }, [config, configError, conversationId, pendingPrompt, selectedPlatforms, onConsumePendingPrompt, setDraft, sendQuestion]);

  const jumpToLatest = useCallback(() => {
    followStream.current = true;
    setShowLatest(false);
    const panel = scrollRef.current;
    if (panel) panel.scrollTop = panel.scrollHeight;
  }, []);

  useLayoutEffect(() => {
    if (activeRun && followStream.current) jumpToLatest();
  }, [activeRun, jumpToLatest]);

  useEffect(() => {
    if (!initialTurnTarget) return;
    setHistoryTarget(initialTurnTarget);
    onConsumeTurnTarget?.();
  }, [initialTurnTarget, onConsumeTurnTarget]);

  useLayoutEffect(() => {
    if (!historyTarget || historyTarget.conversation !== activeConv?.id) return;
    const target = Array.from(scrollRef.current?.querySelectorAll<HTMLElement>("[data-turn-id]") ?? [])
      .find((item) => item.dataset.turnId === historyTarget.turn);
    if (target) {
      followStream.current = false;
      target.scrollIntoView({ block: "start" });
      target.focus({ preventScroll: true });
    }
    setHistoryTarget(null);
  }, [historyTarget, activeConv]);

  const handleCopyAnswer = useCallback(async (turn: AiTurn, sources: AiSource[]) => {
    const byRef = new Map(sources.map((s) => [s.ref, s]));
    const cited = extractCitedRefs(turn.answer);
    const refs = cited.flatMap((ref) => byRef.get(ref) ?? []);
    const missing = cited.filter((ref) => !byRef.has(ref));
    const note = missing.length ? t("ai.unknownRefs", { refs: missing.join(", ") }) : !refs.length ? t("ai.noCitations") : "";
    const refsText = refs.length
      ? `\n\n${t("ai.citedLinks")}\n` + refs.map((s) => `[${s.ref}] ${s.title} (${PLATFORM_LABELS[s.platform] || s.platform}) ${s.url}`).join("\n")
      : "";
    try {
      await navigator.clipboard.writeText(`${turn.answer}${note ? `\n\n${note}` : ""}${refsText}`);
      toast.success(t("ai.copied"));
    } catch {
      toast.error(t("ai.copyFailed"));
    }
  }, [t]);

  const confirmDeleteConv = async () => {
    if (!deleteTarget) return;
    setDeleting(true);
    try {
      await removeConversation(deleteTarget);
      drafts.delete(deleteTarget);
      if (conversationId === deleteTarget) {
        onSelectConversation(null);
      }
      setDeleteTarget(null);
    } catch (err) {
      toast.error(String(err));
    } finally {
      setDeleting(false);
    }
  };

  // Merge active streaming run over persisted turns so the UI updates seamlessly
  const renderedTurns: AiTurn[] = useMemo(() => {
    const base = activeConv?.turns ? [...activeConv.turns] : [];
    if (!activeRun || (activeConv && activeConv.id !== activeRun.conversation_id)) {
      return base;
    }
    const idx = base.findIndex((t) => t.id === activeRun.turn_id);
    const liveTurn: AiTurn = {
      id: activeRun.turn_id,
      scope: activeRun.scope,
      question: activeRun.question,
      platforms: activeRun.platforms,
      status: activeRun.status,
      queries: activeRun.queries,
      steps: activeRun.steps,
      source_refs: activeRun.sources.map((s) => s.ref),
      overlap_groups: activeRun.overlap_groups,
      answer: activeRun.answer,
      followups: activeRun.followups,
      error: activeRun.error,
      created_at: activeRun.created_at,
      completed_at: activeRun.completed_at,
    };
    if (idx >= 0) {
      base[idx] = liveTurn;
    } else {
      base.push(liveTurn);
    }
    return base;
  }, [activeConv, activeRun]);

  const allSources: AiSource[] = useMemo(() => {
    if (activeRun && (!activeConv || activeConv.id === activeRun.conversation_id)) {
      const byRef = new Map((activeConv?.sources || []).map((s) => [s.ref, s]));
      for (const source of activeRun.sources) byRef.set(source.ref, source);
      return Array.from(byRef.values());
    }
    return activeConv?.sources || [];
  }, [activeConv, activeRun]);

  const isConfigured = !!config?.configured;
  const cannotSubmit = isRunning || submitting || !isConfigured || configPending || !!unsupported || (!!conversationId && !activeConv);
  const lastTurnError = renderedTurns.length ? renderedTurns[renderedTurns.length - 1]?.error : null;
  const showTopErrorBanner = Boolean(error && error !== lastTurnError);
  const isWelcome = !loadingConv && renderedTurns.length === 0;
  const historyGroups = useMemo(() => groupConversationsByTime(conversations), [conversations]);
  const isSearchingHistory = Boolean(searchQuery.trim());

  const renderHistoryItem = (item: (typeof conversations)[number]) => {
    const isActive = (activeConv?.id || conversationId) === item.id;
    const isConvRunning = runningConvIds.has(item.id);
    return (
      <div key={item.id} className={`ai-history-item ${isActive ? "active" : ""}`}>
        <button
          type="button"
          className="ai-history-open"
          onClick={() => {
            setHistoryTarget(item.match ? { conversation: item.id, turn: item.match.turn_id } : null);
            handlePickConversation(item.id);
          }}
        >
          <span className="ai-history-row-head">
            <span className="ai-history-title" title={item.title}>{item.title}</span>
            {isConvRunning && (
              <span className="ai-history-running" title={t("ai.runningBadge")}>
                <Loader2 className="w-2.5 h-2.5 animate-spin" />
              </span>
            )}
          </span>
          {item.match && (
            <span className="ai-history-match">
              <strong>{t(item.match.field === "question" ? "ai.matchQuestion" : "ai.matchAnswer")}</strong>
              {item.match.preview}
            </span>
          )}
        </button>
        <button
          type="button"
          className="ai-history-delete"
          aria-label={`删除对话 ${item.title}`}
          disabled={isConvRunning}
          onClick={() => setDeleteTarget(item.id)}
        >
          <Trash2 className="w-3.5 h-3.5" />
        </button>
      </div>
    );
  };

  return (
    <div className="ai-mode-shell" ref={drawerFallbackFocus} tabIndex={-1}>
      <ConfirmDialog
        open={deleteTarget !== null}
        title={t("ai.deleteConvTitle")}
        description={t("ai.deleteConvDesc")}
        confirmLabel={t("ai.deleteConvConfirm")}
        danger
        busy={deleting}
        onConfirm={() => void confirmDeleteConv()}
        onCancel={() => setDeleteTarget(null)}
      />

      {drawerSource && (
        <LocalContentDrawer
          result={drawerSource.result}
          preview={<AiSourcePreview source={drawerSource} />}
          library={library}
          fallbackFocus={drawerFallbackFocus}
          onClose={() => setDrawerSource(null)}
        />
      )}

      {historyOpen && (
        <div
          className="ai-sidebar-backdrop"
          onClick={() => setHistoryOpen(false)}
          aria-hidden="true"
        />
      )}

      {/* Left collapsible history sidebar */}
      <aside className={`ai-history-sidebar ${historyOpen ? "is-open" : "is-collapsed"}`} aria-label={t("ai.historyTitle")}>
        <div className="ai-history-sidebar-inner">
          <div className="ai-history-head">
            <button
              type="button"
              className="ai-new-chat-btn"
              onClick={() => {
                setError("");
                handlePickConversation(null);
              }}
            >
              <MessageSquarePlus className="w-4 h-4" />
              <span>{t("ai.newChat")}</span>
            </button>
            <button
              type="button"
              className="ai-sidebar-icon-btn"
              onClick={() => setHistoryOpen(false)}
              aria-label={t("ai.hideHistory")}
              title={t("ai.hideHistory")}
            >
              <PanelLeftClose className="w-4 h-4" />
            </button>
          </div>

          <div className="ai-history-search">
            <Search className="w-3.5 h-3.5 flex-shrink-0" aria-hidden="true" />
            <input
              type="text"
              value={searchQuery}
              maxLength={100}
              onChange={(e) => setSearchQuery(e.target.value)}
              placeholder={t("ai.searchHistory")}
              aria-label={t("ai.searchHistory")}
            />
            {searchQuery && (
              <button
                type="button"
                className="ai-history-search-clear"
                onClick={() => setSearchQuery("")}
                aria-label={t("search.clearKeyword")}
              >
                <X className="w-3 h-3" />
              </button>
            )}
          </div>

          <div className="ai-history-list">
            {conversationsLoading || conversationsFailed || conversations.length === 0 ? (
              <p className="ai-history-empty" role="status">
                {t(conversationsLoading ? "action.loading" : conversationsFailed ? "ai.historyFailed"
                  : isSearchingHistory ? "ai.noHistoryMatch" : "ai.noHistory")}
              </p>
            ) : isSearchingHistory ? (
              conversations.map(renderHistoryItem)
            ) : (
              historyGroups.map((group) => (
                <div key={group.key} className="ai-history-group">
                  <div className="ai-history-group-label">{t(`ai.historyGroup.${group.key}`)}</div>
                  {group.items.map(renderHistoryItem)}
                </div>
              ))
            )}
          </div>
        </div>
      </aside>

      {/* Main conversation workspace */}
      <section className={`ai-chat-main ${isWelcome ? "is-welcome" : ""}`}>
        <header className="ai-chat-topbar">
          <div className="ai-topbar-left">
            {!historyOpen && (
              <>
                <button
                  type="button"
                  className="ai-sidebar-icon-btn"
                  onClick={() => setHistoryOpen(true)}
                  aria-label={t("ai.showHistory")}
                  title={t("ai.showHistory")}
                >
                  <PanelLeftOpen className="w-4 h-4" />
                </button>
                <button
                  type="button"
                  className="ai-sidebar-icon-btn"
                  onClick={() => {
                    setError("");
                    handlePickConversation(null);
                  }}
                  aria-label={t("ai.newChat")}
                  title={t("ai.newChat")}
                >
                  <MessageSquarePlus className="w-4 h-4" />
                </button>
              </>
            )}
            <button type="button" className="ai-back-btn" onClick={onBackHome}>
              <ArrowLeft className="w-3.5 h-3.5" />
              <span>{t("search.backToHome")}</span>
            </button>
          </div>
          {!isWelcome && (
            <h1 className="ai-chat-title">
              {activeConv?.title || t("ai.modeTitle")}
            </h1>
          )}
        </header>

        {(config || configError) && !isConfigured && (
          <div className="ai-config-banner" role="alert">
            <AlertTriangle className="w-4 h-4 flex-shrink-0" />
            <span>{t(configError ? "ai.configUnavailable" : "ai.setupRequired")}</span>
            <button type="button" className="btn small primary" onClick={onOpenAiSettings}>
              {t("ai.goConfigure")}
            </button>
          </div>
        )}

        {showTopErrorBanner && (
          <div className="ai-error-banner" role="alert">
            <AlertTriangle className="w-4 h-4 flex-shrink-0" />
            <span className="flex-1">{error}</span>
            <button
              type="button"
              className="ai-banner-close"
              aria-label={t("ai.dismissError")}
              onClick={() => setError("")}
            >
              <X className="w-3.5 h-3.5" />
            </button>
          </div>
        )}

        <div className="ai-chat-scroll" ref={scrollRef} onScroll={(event) => {
          const panel = event.currentTarget;
          const nearEnd = panel.scrollHeight - panel.scrollTop - panel.clientHeight <= 48;
          followStream.current = nearEnd;
          setShowLatest(!nearEnd && !!activeRun);
        }}>
          {loadingConv && renderedTurns.length === 0 ? (
            <div className="ai-empty-state">
              <Loader2 className="w-6 h-6 animate-spin text-brand" />
              <p>{t("action.loading")}</p>
            </div>
          ) : staged ? (
            <section className="ai-welcome-box ai-selection-preview">
              <h2>{t("ai.selectionTitle", { count: staged.posts.length })}</h2>
              <p>{t(config?.profiles?.some(p => p.is_active && p.vision_enabled)
                ? "ai.selectionVisionHint" : "ai.selectionHint")}</p>
              {staged.posts.some(post => post.discovery_group) && <p>{t("tracking.compareHint")}</p>}
              <ul>
                {staged.posts.map((post, index) => (
                  <li key={post.platform + post.content_id}>
                    <PlatformGlyph platform={post.platform} size={18} variant="brand" />
                    <div>
                      <strong>{post.title || t("ai.untitledPost")}</strong>
                      <small>{[post.discovery_group && t(`tracking.${post.discovery_group}`), PLATFORM_LABELS[post.platform],
                        post.author, post.published_at?.slice(0, 10)].filter(Boolean).join(" · ")}</small>
                      {!canReadSelection(post) && <span className="ai-turn-error">{t("ai.unsupportedPost")}</span>}
                    </div>
                    <button type="button" className="btn small" aria-label={t("ai.removePost", { title: post.title })}
                      disabled={submitting} onClick={() => {
                        const posts = staged.posts.filter((_, i) => i !== index);
                        const lostGroup = staged.comparisonPrompt === draft && new Set(posts.map(p => p.discovery_group)).size < 2;
                        const question = lostGroup || (posts.length === 1 && draft === t("ai.comparePrompt")) ? "" : draft;
                        onSelectionDraft(posts.length ? { ...staged, posts, question } : null);
                      }}>
                      <X size={15} aria-hidden="true" />
                    </button>
                  </li>
                ))}
              </ul>
              <button className="text-link" type="button" disabled={submitting} onClick={() => onSelectionDraft(null)}>
                {t("ai.cancelSelection")}
              </button>
            </section>
          ) : renderedTurns.length === 0 ? (
            <div className="ai-welcome-box">
              <div className="ai-welcome-hero">
                <img className="ai-welcome-mark" src="/siye-icon.png" alt="" width={34} height={34} />
                <h2>{t("ai.welcomeHeading")}</h2>
              </div>
              <p>{t("ai.welcomeDesc")}</p>

              <div className="ai-starter-grid">
                {EXAMPLES.map((key) => (
                  <button
                    key={key}
                    type="button"
                    className="ai-starter-card"
                    disabled={isRunning || submitting || !!draft.trim()}
                    onClick={() => { setDraft(t(`ai.example.${key}.question`)); composerInputRef.current?.focus(); }}
                  >
                    <strong>{t(`ai.example.${key}.title`)}</strong>
                    <span>{t(`ai.example.${key}.question`)}</span>
                  </button>
                ))}
              </div>
            </div>
          ) : (
            <div className="ai-turn-list">
              {renderedTurns.map((turn, tIndex) => {
                const isLast = tIndex === renderedTurns.length - 1;
                const turnStreaming = turn.status === "running";
                const turnRefSet = new Set(turn.source_refs || []);
                const turnSources = allSources.filter((s) => turnRefSet.has(s.ref));

                return (
                  <article key={turn.id} className="ai-turn" tabIndex={-1} data-turn-id={turn.id}>
                    <div className="ai-user-bubble-row">
                      <div className="ai-user-bubble">
                        <p>{turn.question}</p>
                        <div className="ai-turn-platforms">
                          {turn.scope === "selection" && <span>{t("ai.onlySelection")}</span>}
                          {turn.scope === "expanded" && <span>{t("ai.expanded")}</span>}
                          {(turn.platforms || []).map((p) => (
                            <span key={p} className="ai-turn-platform-tag">
                              <PlatformGlyph platform={p} size={11} />
                              {PLATFORM_LABELS[p] || p}
                            </span>
                          ))}
                        </div>
                      </div>
                    </div>

                    <div className="ai-assistant-block">
                      <StepTimeline
                        scope={turn.scope}
                        steps={turn.steps || []}
                        queries={turn.queries || []}
                        turnStatus={turn.status}
                      />

                      {(turnSources.length > 0 || turn.answer) && (
                        <AiSources
                          sources={turnSources} answer={turn.answer} completed={turn.status === "completed"}
                          overlapGroups={turn.overlap_groups}
                          view={sourceView} onViewChange={changeSourceView} onSelect={setDrawerSource}
                        />
                      )}

                      {turn.answer ? (
                        <AiAnswerView
                          content={turn.answer}
                          sources={turnSources}
                          streaming={turnStreaming}
                          onSelectSource={setDrawerSource}
                        />
                      ) : turnStreaming ? (
                        <div className="ai-thinking-line">
                          <Loader2 className="w-4 h-4 animate-spin" />
                          <span>{t("ai.generating")}</span>
                        </div>
                      ) : turn.status === "cancelled" ? (
                        <p className="ai-turn-notice">{t("ai.cancelledNotice")}</p>
                      ) : turn.error ? (
                        <p className="ai-turn-error">{turn.error}</p>
                      ) : null}

                      {!turnStreaming && (
                        <div className="ai-turn-actions">
                          {turn.answer && (
                            <button
                              type="button"
                              className="btn small"
                              onClick={() => void handleCopyAnswer(turn, turnSources)}
                            >
                              <Copy className="w-3.5 h-3.5" />
                              {t("ai.copyAnswer")}
                            </button>
                          )}
                          {activeConv && (
                            <button
                              type="button"
                              className="btn small"
                              disabled={cannotSubmit}
                              onClick={() => void retry(activeConv.id, turn.id)}
                            >
                              <RotateCcw className="w-3.5 h-3.5" />
                              {t("ai.retryTurn")}
                            </button>
                          )}
                        </div>
                      )}

                      {isLast && !turnStreaming && (turn.followups || []).length > 0 && (
                        <div className="ai-followups" aria-label={t("ai.followupsLabel")}>
                          {turn.followups.map((q) => (
                            <button
                              key={q}
                              type="button"
                              className="ai-followup-chip"
                              disabled={cannotSubmit}
                              onClick={() => void sendQuestion(q)}
                            >
                              <span>{q}</span>
                              <ChevronRight className="w-3.5 h-3.5" />
                            </button>
                          ))}
                        </div>
                      )}
                    </div>
                  </article>
                );
              })}
            </div>
          )}
        </div>

        {/* Fixed bottom composer */}
        <form
          className="ai-composer"
          onSubmit={(e) => {
            e.preventDefault();
            void sendQuestion(draft);
          }}
        >
          {showLatest && (
            <button type="button" className="btn small ai-jump-latest" onClick={jumpToLatest}>
              <ArrowDown aria-hidden="true" />{t("ai.latest")}
            </button>
          )}
          <div className="ai-composer-card">
            {activeConv?.selection && (
              <div className="ai-selection-scope">
                <details>
                  <summary>{t("ai.selectionCount", { count: activeConv.selection.length })}</summary>
                  <ul>{activeConv.selection.map(post => <li key={post.platform + post.content_id}>
                    {post.discovery_group && `${t(`tracking.${post.discovery_group}`)} · `}
                    {PLATFORM_LABELS[post.platform]} · {post.title || t("ai.untitledPost")}
                  </li>)}</ul>
                </details>
                <label><input type="checkbox" checked={expandSearch} disabled={isRunning || submitting}
                  onChange={event => setExpandFor(event.target.checked ? conversationId : null)} />
                  {t("ai.expandSearch")}
                </label>
              </div>
            )}
            <textarea
              ref={composerInputRef}
              rows={1}
              value={draft}
              maxLength={500}
              readOnly={submitting || !!pendingPrompt}
              aria-label={t("ai.question")}
              placeholder={selection && !expandSearch ? t("ai.selectionPlaceholder")
                : renderedTurns.length > 0 ? t("ai.followupPlaceholder") : t("ai.composerPlaceholder")}
              onChange={(e) => setDraft(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter" && !e.shiftKey && !e.nativeEvent.isComposing) {
                  e.preventDefault();
                  void sendQuestion(draft);
                }
              }}
            />
            <div className="ai-composer-toolbar">
              {selection && !expandSearch ? (
                <span className="ai-selection-lock">{t("ai.onlySelection")}</span>
              ) : <div className="ai-composer-platforms" aria-label={t("search.scope")}>
                {PLATFORM_SLUGS.map((p) => {
                  const active = selectedPlatforms.has(p);
                  return (
                    <button
                      key={p}
                      type="button"
                      className="platform-choice ai-platform-pill"
                      data-platform={p}
                      aria-pressed={active}
                      disabled={isRunning || submitting}
                      onClick={() => togglePlatform(p)}
                    >
                      <span
                        className="ai-platform-dot"
                        style={{ backgroundColor: PLATFORM_COLORS[p] }}
                        aria-hidden="true"
                      />
                      <PlatformGlyph platform={p} size={16} variant="brand" className="ai-platform-glyph" />
                      <span>{PLATFORM_LABELS[p]}</span>
                    </button>
                  );
                })}
              </div>}

              <div className="ai-composer-controls">
                <AiComposerModelMenu
                  config={config}
                  disabled={isRunning || submitting}
                  onConfigPendingChange={setConfigPending}
                  onOpenSettings={onOpenAiSettings}
                />

                {isRunning ? (
                  <button
                    type="button"
                    className="ai-composer-stop"
                    onClick={() => void stop()}
                    aria-label={t("ai.stop")}
                  >
                    <Square className="w-3.5 h-3.5" />
                    <span>{t("ai.stop")}</span>
                  </button>
                ) : (
                  <button
                    type="submit"
                    className="ai-composer-send"
                    disabled={!draft.trim() || cannotSubmit}
                    aria-label={t("ai.send")}
                    title={t("ai.send")}
                  >
                    {submitting ? <Loader2 className="w-4 h-4 animate-spin" /> : <ArrowUp className="w-4 h-4" />}
                  </button>
                )}
              </div>
            </div>
          </div>
          <div className="ai-composer-footnote">{t("ai.composerHint")}</div>
        </form>
      </section>
    </div>
  );
}
