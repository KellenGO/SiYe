import { useCallback, useEffect, useId, useLayoutEffect, useRef, useState, type RefObject, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { useTranslation } from "react-i18next";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { ArrowUpRight, Bookmark, ChevronLeft, ChevronRight, Coins, Heart, Maximize2, MessageCircle, Minimize2, Play, Share2, Trash2, X, type LucideIcon } from "lucide-react";
import type { PlatformSlug, UnifiedSearchResult } from "@/types/search";
import { PLATFORM_LABELS } from "@/types/search";
import type { BookmarkLibrary } from "@/hooks/useBookmarks";
import { BookmarkControl, BookmarkNote, MembershipEditor, WatchLaterControl } from "@/components/search/ResultTools";
import { groupKey, orderedMetrics, resultKey, resultSources, safeContentUrl } from "@/lib/resultTools";
import { recordView } from "@/lib/historyApi";
import { LocalContentCover, localContentType } from "./LocalContentCard";
import { ReadingBody } from "@/components/reading/ReadingBody";
import { supportsReading } from "@/lib/reading";
import { answerMetrics } from "@/lib/zhihuQuestions";
import { useZhihuAnswers } from "@/hooks/useZhihuAnswers";

const METRIC_ICONS: Record<string, LucideIcon> = { view_count: Play, like_count: Heart, coin_count: Coins,
  comment_count: MessageCircle, collect_count: Bookmark, share_count: Share2 };

interface DrawerProps {
  result: UnifiedSearchResult;
  navigation?: { index: number; total: number; move: (step: -1 | 1) => void; row: RefObject<HTMLDivElement> };
  preview?: ReactNode;
  library?: BookmarkLibrary;
  savedView?: boolean;
  fetchedAt?: Partial<Record<PlatformSlug, string | null>>;
  onDelete?: () => void;
  onClose: () => void;
  renderExtraActions?: (result: UnifiedSearchResult, showLabel?: boolean) => ReactNode;
  fallbackFocus: RefObject<HTMLDivElement>;
}

export function LocalContentDrawer(props: DrawerProps) {
  const { fallbackFocus, navigation } = props;
  const [fullscreen, setFullscreen] = useState(false);
  const [fontSize, setFontSize] = useState(18);
  const [direction, setDirection] = useState<-1 | 1 | null>(null);
  const lastRow = useRef<HTMLElement | null>(null);
  useLayoutEffect(() => {
    if (direction && navigation) lastRow.current = navigation.row.current;
  }, [direction, navigation]);

  // 整次阅读只锁定一次背景。翻篇后返回当前条目，没翻篇则回到打开详情的控件。
  useLayoutEffect(() => {
    const trigger = document.activeElement as HTMLElement | null;
    const root = document.getElementById("root");
    const wasInert = root?.inert ?? false;
    const overflow = document.body.style.overflow;
    const padding = document.body.style.paddingRight;
    const scrollbar = window.innerWidth - document.documentElement.clientWidth;
    const fallback = fallbackFocus.current;
    if (root) root.inert = true;
    document.body.style.overflow = "hidden";
    if (scrollbar > 0) document.body.style.paddingRight = `${scrollbar}px`;
    return () => {
      if (root) root.inert = wasInert;
      document.body.style.overflow = overflow;
      document.body.style.paddingRight = padding;
      const row = lastRow.current;
      const current = row?.querySelector<HTMLElement>(".selection-inspect, .result-reader-title")
        ?? row?.querySelector<HTMLElement>(".local-content-open, .details-toggle:not([aria-expanded])");
      if (current?.isConnected && !current.closest("[hidden]")) {
        row?.scrollIntoView({ block: "nearest" });
        current.focus({ preventScroll: true });
      } else {
        (trigger?.isConnected ? trigger : fallback)?.focus({ preventScroll: true });
      }
    };
  }, [fallbackFocus]);

  // 按条目重建正文、评论、播放器和备注状态，保留阅读偏好。
  return <DrawerPanel {...props} key={groupKey(props.result)} fullscreen={fullscreen}
    onToggleFullscreen={() => setFullscreen(value => !value)} fontSize={fontSize} onFontSize={setFontSize}
    direction={direction} onMove={step => { setDirection(step); navigation?.move(step); }} />;
}

function DrawerPanel({ result, library, onClose, savedView = false, fetchedAt = {}, onDelete, renderExtraActions,
  preview, navigation, fullscreen, onToggleFullscreen, fontSize, onFontSize, direction, onMove }: DrawerProps & {
  fullscreen: boolean; onToggleFullscreen: () => void; fontSize: number; onFontSize: (size: number) => void;
  direction: -1 | 1 | null; onMove: (step: -1 | 1) => void;
}) {
  const { t } = useTranslation();
  const id = useId();
  const panel = useRef<HTMLDivElement>(null);
  const closeButton = useRef<HTMLButtonElement>(null);
  const fullscreenButton = useRef<HTMLButtonElement>(null);
  const dirtyNotes = useRef(new Map<string, boolean>());
  const pointerStartedOutside = useRef(false);
  const escapeRequest = useRef<() => void>(() => {});
  const [saving, setSaving] = useState(false);
  const [noteError, setNoteError] = useState("");
  const [membershipKeys, setMembershipKeys] = useState<string[] | null>(null);
  const closeMembership = useCallback(() => setMembershipKeys(null), []);
  const questionReading = useZhihuAnswers(result);
  const isQuestion = !!result.question_answers;
  const sources = isQuestion ? questionReading.answers : resultSources(result);
  const [expandedAnswers, setExpandedAnswers] = useState<Set<string>>(new Set());
  const keys = sources.map(resultKey);
  const hasReader = isQuestion || sources.some(supportsReading);
  const items = keys.map((key) => library?.items.find((item) => item.key === key)).filter((item) => item !== undefined);
  const [discardAction, setDiscardAction] = useState<"close" | -1 | 1 | null>(null);
  useLayoutEffect(() => {
    if (panel.current) panel.current.inert = discardAction !== null;
  }, [discardAction]);
  const canMove = (step: -1 | 1) => !!navigation && navigation.index + step >= 0 && navigation.index + step < navigation.total;
  const requestLeave = (action: "close" | -1 | 1) => {
    if (saving) return;
    if (action !== "close" && !canMove(action)) return;
    if ([...dirtyNotes.current.values()].some(Boolean)) {
      setDiscardAction(action);
      return;
    }
    if (action === "close") onClose();
    else onMove(action);
  };
  const requestClose = () => requestLeave("close");
  escapeRequest.current = () => {
    if (fullscreen) {
      onToggleFullscreen();
      fullscreenButton.current?.focus({ preventScroll: true });
    } else requestClose();
  };

  // 笔记通过独立 portal 保留编辑器；键盘事件需按真实 DOM 归属处理。
  useEffect(() => {
    const noteKeys = (event: KeyboardEvent) => {
      const target = event.target as HTMLElement;
      if (event.defaultPrevented || !panel.current?.contains(target) || !target.closest(".space-note-slot")) return;
      if (event.key === "Escape") {
        event.preventDefault();
        escapeRequest.current();
      }
      if (event.key === "Tab") {
        const controls = [...panel.current.querySelectorAll<HTMLElement>('button:not(:disabled), a[href], input:not(:disabled), textarea:not(:disabled), select:not(:disabled), [contenteditable="true"]')].filter((element) => element.tabIndex >= 0 && element.getClientRects().length > 0);
        const first = controls[0], last = controls[controls.length - 1];
        if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first?.focus(); }
        if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last?.focus(); }
      }
    };
    document.addEventListener("keydown", noteKeys);
    return () => document.removeEventListener("keydown", noteKeys);
  }, []);

  useEffect(() => {
    const moved = direction && panel.current?.querySelector<HTMLButtonElement>(`[data-step="${direction}"]`);
    (moved || closeButton.current)?.focus({ preventScroll: true });
    const escapeOutsidePanel = (event: KeyboardEvent) => {
      if (event.key === "Escape" && !event.defaultPrevented && !panel.current?.contains(event.target as Node)
        && !(event.target as Element).closest?.(".confirm-card")
        && !panel.current?.querySelector('.confirm-card, .membership-card, [aria-expanded="true"]:not(.reader-comment-toggle):not(.zhihu-answer-toggle)')) escapeRequest.current();
    };
    document.addEventListener("keydown", escapeOutsidePanel);
    return () => document.removeEventListener("keydown", escapeOutsidePanel);
  }, [direction]);

  // 取消收藏后记录已不存在；仅移出当前夹时仍允许看完详情、保存备注。
  useEffect(() => { if (savedView && !items.length) onClose(); }, [savedView, items.length, onClose]);

  return createPortal(<>
    <ConfirmDialog
      open={discardAction !== null}
      title={t(discardAction === "close" ? "reader.closeTitle" : "reader.moveTitle")}
      description={t("reader.discardHint")}
      confirmLabel={t(discardAction === "close" ? "reader.discardClose" : "reader.discardMove")}
      danger
      onConfirm={() => {
        if (discardAction === "close") onClose();
        else if (discardAction && canMove(discardAction)) onMove(discardAction);
        setDiscardAction(null);
      }}
      onCancel={() => {
        setDiscardAction(null);
        requestAnimationFrame(() => panel.current?.querySelector("textarea")?.focus());
      }}
    />
  <div className="local-content-overlay"
    onPointerDown={(event) => { pointerStartedOutside.current = event.target === event.currentTarget; }}
    onClick={(event) => {
      if (event.target === event.currentTarget && pointerStartedOutside.current) requestClose();
      pointerStartedOutside.current = false;
    }}>
    <div className={`local-content-drawer ${hasReader ? "with-reader" : ""} ${fullscreen ? "is-fullscreen" : ""}`} ref={panel} role="dialog" aria-modal="true" aria-labelledby={id}
      onKeyDown={(event) => {
        const confirmation = panel.current?.querySelector<HTMLElement>('.confirm-card, .membership-card[role="dialog"]');
        if (navigation && !event.defaultPrevented && !event.nativeEvent.isComposing && !event.repeat
          && !event.altKey && !event.ctrlKey && !event.metaKey && !event.shiftKey
          && (event.key === "ArrowLeft" || event.key === "ArrowRight")
          && !(event.target as Element).closest("input, textarea, select, video, audio, [contenteditable], [role=slider], .membership-card")
          && !panel.current?.querySelector('.membership-card, [aria-expanded="true"]:not(.reader-comment-toggle):not(.zhihu-answer-toggle)')) {
          event.preventDefault();
          requestLeave(event.key === "ArrowLeft" ? -1 : 1);
        }
        if (event.key === "Escape") {
          // 嵌套确认和归属选择先处理 Escape，不能连抽屉一起退出。
          if (confirmation || panel.current?.querySelector('.membership-card, [aria-expanded="true"]:not(.reader-comment-toggle):not(.zhihu-answer-toggle)')) return;
          event.preventDefault();
          event.stopPropagation();
          escapeRequest.current();
        }
        if (event.key !== "Tab") return;
        const scope = confirmation ?? panel.current;
        const controls = [...(scope?.querySelectorAll<HTMLElement>('button:not(:disabled), summary, a[href], input:not(:disabled), textarea:not(:disabled), select:not(:disabled), [contenteditable="true"]') ?? [])]
          .filter((element) => element.tabIndex >= 0 && element.getClientRects().length > 0);
        const first = controls[0];
        const last = controls[controls.length - 1];
        if (!first || !last) { event.preventDefault(); return; }
        if (event.shiftKey && (document.activeElement === first || !scope?.contains(document.activeElement))) { event.preventDefault(); last.focus(); }
        else if (!event.shiftKey && (document.activeElement === last || !scope?.contains(document.activeElement))) { event.preventDefault(); first.focus(); }
      }}>
      <div className="local-content-drawer-head"><h2 id={id}>{hasReader ? "内容阅读" : "内容信息"}</h2>
      {navigation && <div className="reader-pager" role="group" aria-label={t("reader.browse")}>
        <button type="button" data-step="-1" aria-label={t("reader.previous")} title={t("reader.previousHint")}
          aria-keyshortcuts="ArrowLeft" aria-disabled={saving || !canMove(-1)} onClick={() => requestLeave(-1)}>
          <ChevronLeft aria-hidden="true" /><span>{t("reader.previous")}</span>
        </button>
        <span aria-live="polite" aria-atomic="true">{navigation.index + 1} / {navigation.total}</span>
        <button type="button" data-step="1" aria-label={t("reader.next")} title={t("reader.nextHint")}
          aria-keyshortcuts="ArrowRight" aria-disabled={saving || !canMove(1)} onClick={() => requestLeave(1)}>
          <span>{t("reader.next")}</span><ChevronRight aria-hidden="true" />
        </button>
      </div>}
      <div className="local-content-view-actions">
        <button ref={fullscreenButton} type="button" className="btn small" aria-pressed={fullscreen} onClick={onToggleFullscreen}
          aria-label={fullscreen ? "退出全屏" : "全屏查看"}>
          {fullscreen ? <Minimize2 aria-hidden="true" /> : <Maximize2 aria-hidden="true" />}<span>{fullscreen ? "退出全屏" : "全屏查看"}</span>
        </button>
        <button ref={closeButton} type="button" className="btn small" aria-label="关闭内容详情" disabled={saving} onClick={requestClose}><X aria-hidden="true" /><span>关闭</span></button>
      </div></div>
      <div className="local-content-drawer-body">
        {preview}
        {isQuestion && <section className="zhihu-question-heading">
          <p className="local-content-detail-source">知乎 · 问题</p><h3>{result.question!.title}</h3>
          <p className="local-content-detail-meta">已加载 {sources.length} 条回答 · 按已获取回答的赞数排序</p>
          {result.question!.metrics.view_count !== undefined && <p className="local-content-detail-meta">问题浏览量：{result.question!.metrics.view_count.toLocaleString("zh-CN")}</p>}
          {result.question!.metrics.answer_count !== undefined && <p className="local-content-detail-meta">问题回答总数：{result.question!.metrics.answer_count.toLocaleString("zh-CN")}</p>}
          <a className="btn small" href={result.question!.url} target="_blank" rel="noreferrer">在知乎打开问题<ArrowUpRight aria-hidden="true" /></a>
          <p className="local-content-detail-meta">选择具体回答阅读或收藏。</p>
        </section>}
        {sources.map((snapshot) => {
          const item = items.find((item) => item.key === resultKey(snapshot));
          const source = savedView && item ? item.result : snapshot;
          const url = safeContentUrl(source.url);
          const published = source.published_at ? new Date(source.published_at) : null;
          const metrics = orderedMetrics(answerMetrics(source));
          const metricMax = Math.max(1, ...metrics.map(({ key }) => source.metrics[key]));
          const header = <>
            {!supportsReading(source) && <LocalContentCover result={source} />}
            <p className="local-content-detail-source">{PLATFORM_LABELS[source.platform]} · {localContentType(source.content_type)}</p>
            {!isQuestion && <h3>{source.title || "无标题内容"}</h3>}
            <p className="local-content-detail-meta">{source.author || "作者未提供"}{published && Number.isFinite(published.getTime()) ? ` · 发布于 ${published.toLocaleDateString("zh-CN")}` : ""}</p>
            {url && <a className="btn small local-content-original" href={url} target="_blank" rel="noreferrer" onClick={() => { void recordView(source); }}>在原平台打开<ArrowUpRight aria-hidden="true" /></a>}
          </>;
          const actions = <>
            {metrics.length ? <section className="local-content-metric-chart" aria-label="互动数据">
              <div className="local-content-metric-heading"><h4>互动数据</h4><span>数量对比</span></div>
              <dl className="local-content-metrics">{metrics.map(({ key, label }) => {
                const Icon = METRIC_ICONS[key];
                return <div key={key}><dt><Icon aria-hidden="true" />{label}</dt><dd>
                  <span className="local-content-metric-track" aria-hidden="true"><span style={{ width: `${source.metrics[key] / metricMax * 100}%` }} /></span>
                  <span className="local-content-metric-value">{source.metrics_approximate?.includes(key) ? "约 " : ""}{source.metrics[key].toLocaleString("zh-CN")}</span>
                </dd></div>;
              })}</dl>
              <p className="local-content-metric-caption">条形长度以当前最大值为基准，不代表占比。</p>
            </section>
              : <p className="local-content-detail-meta">暂无互动数据</p>}
            {(library || renderExtraActions) && <div className="local-content-actions">
              {library && <><BookmarkControl result={source} library={library} fetchedAt={fetchedAt} compact={false}
                onToggled={(added, savedKeys) => setMembershipKeys(added ? savedKeys : null)} />
                <WatchLaterControl result={source} library={library} fetchedAt={fetchedAt} compact={false} /></>}
              {renderExtraActions?.(source, true)}
            </div>}
            {item && library && <>
            <div className="local-content-folders">
              <h4>所在收藏夹</h4>
              {item.saved || item.inDefault || item.collections.length ? <ul aria-label="所在收藏夹">
                {item.saved && <li>全部收藏</li>}
                {item.inDefault && <li>默认收藏夹</li>}
                {item.collections.map((collection) => <li key={collection.id}>{["全部", "全部收藏", "默认收藏夹", "稍后再看"].includes(collection.name) ? `${collection.name}（自建）` : collection.name}</li>)}
              </ul> : <p className="local-content-detail-meta">尚未加入收藏夹</p>}
            </div>
            <BookmarkNote bookmark={item} library={library} membershipModal onDraftChange={(dirty) => { dirtyNotes.current.set(item.key, dirty); }} onSave={async (key, note) => {
              setSaving(true);
              setNoteError("");
              try {
                const saved = await library.saveNote(key, note);
                if (!saved) setNoteError("相关数据已暂存，稍后会自动重试。");
                return saved;
              } finally { setSaving(false); }
            }} />
            </>}
          </>;
          return <section className="local-content-detail" key={resultKey(source)} aria-label={`${PLATFORM_LABELS[source.platform]}内容详情`}>
            {isQuestion && <button type="button" className="btn small zhihu-answer-toggle" aria-expanded={expandedAnswers.has(source.content_id)} onClick={() => setExpandedAnswers(previous => {
              const next = new Set(previous); if (next.has(source.content_id)) next.delete(source.content_id); else next.add(source.content_id); return next;
            })}>{expandedAnswers.has(source.content_id) ? "收起回答" : `阅读 ${source.author || "此作者"} 的回答`}</button>}
            {isQuestion && !expandedAnswers.has(source.content_id) ? <>{header}<p className="local-content-snippet">{source.snippet || "暂无摘要"}</p>{actions}</>
              : supportsReading(source) ? <ReadingBody key={`${source.platform}:${source.content_type}:${source.content_id}:${source.url}`} source={source} header={header} actions={actions} fontSize={fontSize} onFontSize={onFontSize} />
              : <>{header}<h4>简介</h4><p className="local-content-snippet">{source.snippet || "暂无简介"}</p>{actions}</>}
          </section>;
        })}
        {isQuestion && <div className="library-batch-bar zhihu-question-more">
          <span>{questionReading.loading ? "正在加载回答…" : questionReading.page?.limit_reached ? "本次已达到 100 条回答或 20 页的加载上限。" : questionReading.page?.exhausted ? "当前搜索路径没有更多回答，完整讨论可在知乎查看。" : "可以继续加载同一问题的回答。"}</span>
          {questionReading.error && <p className="reader-notice" role="alert">{questionReading.error}</p>}
          {(!questionReading.page || questionReading.page.next_cursor) && <button type="button" className="btn small" disabled={questionReading.loading} onClick={() => void questionReading.loadMore()}>{questionReading.error ? "重试加载回答" : "加载更多回答"}</button>}
        </div>}
        {membershipKeys && library && membershipKeys.some((key) => library.items.some((item) => item.key === key)) && <MembershipEditor
          keys={membershipKeys} library={library} modal defaultOpen onClose={closeMembership} />}
        {onDelete && <button type="button" className="btn danger" onClick={onDelete}><Trash2 aria-hidden="true" />从历史中移除</button>}
        {library?.error && <p className="local-content-error" role="alert">{library.error}</p>}
        {noteError && <p className="local-content-error" role="alert">{noteError}</p>}
      </div>
    </div>
  </div>
  </>, document.body);
}
