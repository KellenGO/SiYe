import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import {
  AlertTriangle,
  ArrowLeft,
  ArrowUp,
  Check,
  ChevronDown,
  ChevronRight,
  Copy,
  Cpu,
  Loader2,
  MessageSquarePlus,
  PanelLeftClose,
  PanelLeftOpen,
  RotateCcw,
  Search,
  Settings,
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
import { AI_CONFIG_QUERY_KEY, useAiConfig, useAiMode } from "@/hooks/useAiMode";
import { activateAiProfile, extractAiError, type AiSource, type AiStep, type AiTurn } from "@/lib/aiApi";
import { PLATFORM_SLUGS } from "@/lib/platformMeta";
import { readPlatformPref, writePlatformPref } from "@/lib/searchExperience";
import { PLATFORM_COLORS, PLATFORM_LABELS, type PlatformSlug, type UnifiedSearchResult } from "@/types/search";
import { AiAnswerView } from "./AiAnswerView";

export interface PendingAiPrompt {
  id: number;
  question: string;
  platforms: PlatformSlug[];
}

interface AiModePageProps {
  conversationId: string | null;
  pendingPrompt: PendingAiPrompt | null;
  onConsumePendingPrompt: () => void;
  onSelectConversation: (convId: string | null) => void;
  onBackHome: () => void;
  onOpenAiSettings: () => void;
}

const STARTER_PROMPTS = [
  "预算 3000 买哪款家用咖啡机适合新手、好清洗不踩坑？",
  "去成都玩三天两夜，有哪些不累又地道的小众路线和美食避坑？",
  "最近想买人体工学椅，千元档哪几款真实口碑最好、有哪些槽点？",
  "新手学剪辑选剪映还是达芬奇？大家实际用下来差别大吗？",
];

const SECTION_LABELS: Record<string, string> = {
  body: "正文",
  comments: "热评",
  subtitles: "字幕",
  chapters: "章节",
  ocr: "图文字",
};

function formatCompactCount(value?: number): string | null {
  if (typeof value !== "number" || !Number.isFinite(value) || value <= 0) return null;
  if (value >= 10000) return `${(value / 10000).toFixed(1).replace(/\.0$/, "")}w`;
  return String(value);
}

function StepTimeline({
  steps,
  queries,
  turnStatus,
  sourceCount,
}: {
  steps: AiStep[];
  queries: string[];
  turnStatus: AiTurn["status"];
  sourceCount: number;
}) {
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
    summaryText = `处理中断：${failedStep?.label || "遇到问题"}`;
  } else if (isCancelled) {
    summaryText = "已停止本轮生成";
  } else {
    const base = sourceCount > 0 ? `已查阅 ${sourceCount} 篇四平台资料` : "已基于当前上下文整理";
    summaryText = `${base}${queries.length > 0 ? `（${queries.join(" / ")}）` : ""}`;
  }

  return (
    <div className={`ai-process-card ${isFailed ? "is-failed" : ""}`}>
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
  pendingPrompt,
  onConsumePendingPrompt,
  onSelectConversation,
  onBackHome,
  onOpenAiSettings,
}: AiModePageProps) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const library = useBookmarks();
  const { data: config } = useAiConfig();
  const {
    conversations,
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
  const [draft, setDraft] = useState("");
  const [selectedPlatforms, setSelectedPlatforms] = useState<Set<PlatformSlug>>(() => {
    const saved = typeof window !== "undefined" ? readPlatformPref(window.localStorage) : [];
    return new Set(saved.length ? saved : PLATFORM_SLUGS);
  });
  const [deleteTarget, setDeleteTarget] = useState<string | null>(null);
  const [deleting, setDeleting] = useState(false);
  const [drawerResult, setDrawerResult] = useState<UnifiedSearchResult | null>(null);
  const [switchingProfile, setSwitchingProfile] = useState(false);
  const drawerFallbackFocus = useRef<HTMLDivElement>(null);
  const chatEndRef = useRef<HTMLDivElement>(null);
  const composerInputRef = useRef<HTMLTextAreaElement>(null);
  const lastConsumedPromptId = useRef<number | null>(null);

  useEffect(() => {
    const el = composerInputRef.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${Math.min(el.scrollHeight, 136)}px`;
  }, [draft]);

  const handlePickConversation = useCallback(
    (convId: string | null) => {
      onSelectConversation(convId);
      if (typeof window !== "undefined" && window.innerWidth <= 900) {
        setHistoryOpen(false);
      }
    },
    [onSelectConversation],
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
      if (typeof window !== "undefined") {
        writePlatformPref(window.localStorage, Array.from(next));
      }
      return next;
    });
  }, []);

  // Sync platform pills when loading an existing conversation
  useEffect(() => {
    if (activeConv?.platforms?.length) {
      setSelectedPlatforms(new Set(activeConv.platforms));
    }
  }, [activeConv?.id, activeConv?.platforms]);

  // Execute pending question handed over from the Home search bar
  useEffect(() => {
    if (!pendingPrompt || lastConsumedPromptId.current === pendingPrompt.id) return;
    lastConsumedPromptId.current = pendingPrompt.id;
    const platforms = pendingPrompt.platforms.length ? pendingPrompt.platforms : Array.from(selectedPlatforms);
    setSelectedPlatforms(new Set(platforms));
    onConsumePendingPrompt();
    void ask(pendingPrompt.question, platforms, null).then((run) => {
      if (run) {
        onSelectConversation(run.conversation_id);
      }
    });
  }, [pendingPrompt, selectedPlatforms, onConsumePendingPrompt, ask, onSelectConversation]);

  // Keep view scrolled near latest streaming output
  useEffect(() => {
    if (activeRun?.status === "running") {
      chatEndRef.current?.scrollIntoView({ behavior: "smooth", block: "end" });
    }
  }, [activeRun?.answer, activeRun?.steps.length, activeRun?.status]);

  const sendQuestion = useCallback(
    async (text: string, convIdOverride?: string | null) => {
      const trimmed = text.trim();
      if (!trimmed || isRunning) return;
      const platforms = Array.from(selectedPlatforms);
      if (!platforms.length) {
        toast.info(t("onboarding.emptyPlatformPrompt"));
        return;
      }
      setDraft("");
      const run = await ask(trimmed, platforms, convIdOverride === undefined ? activeConv?.id ?? null : convIdOverride);
      if (run && run.conversation_id !== conversationId) {
        onSelectConversation(run.conversation_id);
      }
    },
    [isRunning, selectedPlatforms, ask, activeConv?.id, conversationId, onSelectConversation, t],
  );

  const handleCopyAnswer = useCallback(async (turn: AiTurn, sources: AiSource[]) => {
    const usedRefs = new Set(turn.source_refs || []);
    const refs = sources.filter((s) => !usedRefs.size || usedRefs.has(s.ref));
    const refsText = refs.length
      ? "\n\n参考来源：\n" + refs.map((s) => `[${s.ref}] ${s.title} (${PLATFORM_LABELS[s.platform] || s.platform}) ${s.url}`).join("\n")
      : "";
    try {
      await navigator.clipboard.writeText(`${turn.answer}${refsText}`);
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
      question: activeRun.question,
      platforms: activeRun.platforms,
      status: activeRun.status,
      queries: activeRun.queries,
      steps: activeRun.steps,
      source_refs: activeRun.sources.map((s) => s.ref),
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
      return activeRun.sources;
    }
    return activeConv?.sources || [];
  }, [activeConv, activeRun]);

  const isConfigured = config ? config.configured : true;
  const savedProfiles = config?.profiles ?? [];
  const lastTurnError = renderedTurns.length ? renderedTurns[renderedTurns.length - 1]?.error : null;
  const showTopErrorBanner = Boolean(error && error !== lastTurnError);

  const handleSwitchProfile = async (profileId: string) => {
    if (!profileId || profileId === config?.active_id) return;
    setSwitchingProfile(true);
    try {
      const next = await activateAiProfile(profileId);
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      toast.success(t("ai.activated"));
    } catch (err) {
      toast.error(extractAiError(err));
    } finally {
      setSwitchingProfile(false);
    }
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

      {drawerResult && (
        <LocalContentDrawer
          result={drawerResult}
          library={library}
          fallbackFocus={drawerFallbackFocus}
          onClose={() => setDrawerResult(null)}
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
              className="btn primary small ai-new-chat-btn"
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

          <div className="ai-history-section-label">
            <span>{t("ai.historyTitle")}</span>
            {conversations.length > 0 && <span>{conversations.length}</span>}
          </div>

          <div className="ai-history-list">
            {conversations.length === 0 ? (
              <p className="ai-history-empty">{t("ai.noHistory")}</p>
            ) : (
              conversations.map((item) => {
                const isActive = (activeConv?.id || conversationId) === item.id;
                const isConvRunning = runningConvIds.has(item.id);
                return (
                  <div key={item.id} className={`ai-history-item ${isActive ? "active" : ""}`}>
                    <button
                      type="button"
                      className="ai-history-open"
                      onClick={() => handlePickConversation(item.id)}
                    >
                      <span className="ai-history-title" title={item.title}>{item.title}</span>
                      <span className="ai-history-meta">
                        <span className="ai-history-dots">
                          {(item.platforms || []).map((p) => (
                            <i key={p} style={{ backgroundColor: PLATFORM_COLORS[p] || "#4ca4dc" }} />
                          ))}
                        </span>
                        {isConvRunning ? (
                          <span className="ai-history-running">
                            <Loader2 className="w-2.5 h-2.5 animate-spin" />
                            {t("ai.runningBadge")}
                          </span>
                        ) : (
                          <span>{item.turn_count} 轮</span>
                        )}
                      </span>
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
              })
            )}
          </div>
        </div>
      </aside>

      {/* Main conversation workspace */}
      <section className="ai-chat-main">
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
          <h1 className="ai-chat-title">
            {activeConv?.title || t("ai.modeTitle")}
          </h1>
        </header>

        {!isConfigured && (
          <div className="ai-config-banner" role="alert">
            <AlertTriangle className="w-4 h-4 flex-shrink-0" />
            <span>{t("ai.setupRequired")}</span>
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

        <div className="ai-chat-scroll">
          {loadingConv && renderedTurns.length === 0 ? (
            <div className="ai-empty-state">
              <Loader2 className="w-6 h-6 animate-spin text-brand" />
              <p>{t("action.loading")}</p>
            </div>
          ) : renderedTurns.length === 0 ? (
            <div className="ai-welcome-box">
              <div className="ai-welcome-badge">
                <Sparkles className="w-4 h-4" />
                <span>{t("ai.modeBadge")}</span>
              </div>
              <h2>{t("ai.welcomeHeading")}</h2>
              <p>{t("ai.welcomeDesc")}</p>

              <div className="ai-starter-grid">
                {STARTER_PROMPTS.map((prompt) => (
                  <button
                    key={prompt}
                    type="button"
                    className="ai-starter-card"
                    disabled={isRunning || !isConfigured}
                    onClick={() => void sendQuestion(prompt, null)}
                  >
                    <span>{prompt}</span>
                    <ArrowUp className="w-4 h-4 ai-starter-arrow" />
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
                const turnSources = turnRefSet.size
                  ? allSources.filter((s) => turnRefSet.has(s.ref))
                  : isLast
                    ? allSources
                    : [];

                return (
                  <article key={turn.id} className="ai-turn">
                    <div className="ai-user-bubble-row">
                      <div className="ai-user-bubble">
                        <p>{turn.question}</p>
                        <div className="ai-turn-platforms">
                          {(turn.platforms || []).map((p) => (
                            <span key={p} className="ai-turn-platform-tag">
                              <i style={{ backgroundColor: PLATFORM_COLORS[p] || "#4ca4dc" }} />
                              {PLATFORM_LABELS[p] || p}
                            </span>
                          ))}
                        </div>
                      </div>
                    </div>

                    <div className="ai-assistant-block">
                      <StepTimeline
                        steps={turn.steps || []}
                        queries={turn.queries || []}
                        turnStatus={turn.status}
                        sourceCount={turnSources.length}
                      />

                      {turnSources.length > 0 && (
                        <div className="ai-sources-strip" aria-label={t("ai.sourcesLabel")}>
                          {turnSources.map((src) => {
                            const likes = formatCompactCount(src.metrics?.like_count);
                            const comments = formatCompactCount(src.metrics?.comment_count);
                            const sections = (src.read_sections || [])
                              .map((sec) => SECTION_LABELS[sec])
                              .filter(Boolean)
                              .slice(0, 3);
                            return (
                              <button
                                key={src.ref}
                                type="button"
                                className="ai-source-card"
                                onClick={() => setDrawerResult(src.result)}
                              >
                                <div className="ai-source-card-top">
                                  <span className="ai-source-ref">{src.ref}</span>
                                  <span className="ai-source-platform">
                                    <i style={{ backgroundColor: PLATFORM_COLORS[src.platform] || "#4ca4dc" }} />
                                    {PLATFORM_LABELS[src.platform] || src.platform}
                                  </span>
                                </div>
                                <div className="ai-source-card-body">
                                  {src.cover_url && (
                                    <img
                                      src={src.cover_url}
                                      alt=""
                                      loading="lazy"
                                      className="ai-source-thumb"
                                      onError={(e) => {
                                        e.currentTarget.style.display = "none";
                                      }}
                                    />
                                  )}
                                  <div className="ai-source-card-title">{src.title || "查看原帖"}</div>
                                </div>
                                {sections.length > 0 && (
                                  <div className="ai-source-tags">
                                    {sections.map((label) => (
                                      <span key={label} className="ai-source-tag">{label}</span>
                                    ))}
                                  </div>
                                )}
                                <div className="ai-source-card-meta">
                                  <span className="truncate">{src.author || "作者"}</span>
                                  {(likes || comments) && (
                                    <span>
                                      {likes ? `赞 ${likes}` : ""}
                                      {likes && comments ? " · " : ""}
                                      {comments ? `评 ${comments}` : ""}
                                    </span>
                                  )}
                                </div>
                              </button>
                            );
                          })}
                        </div>
                      )}

                      {turn.answer ? (
                        <AiAnswerView
                          content={turn.answer}
                          sources={allSources}
                          streaming={turnStreaming}
                          onSelectSource={(src) => setDrawerResult(src.result)}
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
                              onClick={() => void handleCopyAnswer(turn, allSources)}
                            >
                              <Copy className="w-3.5 h-3.5" />
                              {t("ai.copyAnswer")}
                            </button>
                          )}
                          {activeConv && (
                            <button
                              type="button"
                              className="btn small"
                              disabled={isRunning}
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
                              disabled={isRunning}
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
              <div ref={chatEndRef} />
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
          <div className="ai-composer-card">
            <textarea
              ref={composerInputRef}
              rows={1}
              value={draft}
              maxLength={500}
              disabled={isRunning}
              placeholder={renderedTurns.length > 0 ? t("ai.followupPlaceholder") : t("ai.composerPlaceholder")}
              onChange={(e) => setDraft(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === "Enter" && !e.shiftKey && !e.nativeEvent.isComposing) {
                  e.preventDefault();
                  void sendQuestion(draft);
                }
              }}
            />
            <div className="ai-composer-toolbar">
              <div className="ai-composer-platforms" aria-label={t("search.scope")}>
                {PLATFORM_SLUGS.map((p) => {
                  const active = selectedPlatforms.has(p);
                  return (
                    <button
                      key={p}
                      type="button"
                      className="platform-choice"
                      aria-pressed={active}
                      disabled={isRunning}
                      onClick={() => togglePlatform(p)}
                    >
                      <i className="pd" style={{ backgroundColor: PLATFORM_COLORS[p] }} />
                      {PLATFORM_LABELS[p]}
                      <span className="check">{active ? "✓" : ""}</span>
                    </button>
                  );
                })}
              </div>

              <div className="ai-composer-controls">
                <div className="ai-composer-model-group">
                  {savedProfiles.length > 1 ? (
                    <>
                      <select
                        className="ai-composer-model-select"
                        aria-label={t("ai.activeModelLabel")}
                        value={config?.active_id || ""}
                        disabled={isRunning || switchingProfile}
                        onChange={(e) => void handleSwitchProfile(e.target.value)}
                      >
                        {savedProfiles.map((p) => (
                          <option key={p.id} value={p.id}>
                            {p.name} · {p.model}
                          </option>
                        ))}
                      </select>
                      <button
                        type="button"
                        className="ai-composer-settings-btn"
                        onClick={onOpenAiSettings}
                        aria-label={t("ai.modelSettings")}
                        title={t("ai.modelSettings")}
                      >
                        <Settings className="w-3.5 h-3.5" />
                      </button>
                    </>
                  ) : savedProfiles.length === 1 ? (
                    <button
                      type="button"
                      className="ai-composer-model-btn"
                      onClick={onOpenAiSettings}
                      title={t("ai.modelSettings")}
                      aria-label={t("ai.modelSettings")}
                    >
                      <Cpu className="w-3.5 h-3.5 flex-shrink-0" />
                      <span className="truncate">{savedProfiles[0].name} · {savedProfiles[0].model}</span>
                      <Settings className="w-3 h-3 opacity-70 flex-shrink-0" />
                    </button>
                  ) : (
                    <button
                      type="button"
                      className="ai-composer-model-btn is-unconfigured"
                      onClick={onOpenAiSettings}
                    >
                      <Settings className="w-3.5 h-3.5 flex-shrink-0" />
                      <span>{t("ai.goConfigure")}</span>
                    </button>
                  )}
                </div>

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
                    disabled={!draft.trim() || !isConfigured}
                    aria-label={t("ai.send")}
                    title={t("ai.send")}
                  >
                    <ArrowUp className="w-4 h-4" />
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
