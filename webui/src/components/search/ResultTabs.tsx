import { useState, useMemo, useEffect, useRef, useCallback, useContext, type ReactNode } from "react";
import type { PlatformSlug, UnifiedSearchResult } from "@/types/search";
import { PLATFORM_COLORS, PLATFORM_LABELS } from "@/types/search";
import type { SearchSortMode } from "@/lib/searchExperience";
import {
  resolveActiveTab,
  sortResults,
} from "@/lib/searchExperience";
import { ArrowUpRight, Grid2X2, Info, List, ListChecks, SearchX, SlidersHorizontal, Sparkles, Trash2, X } from "lucide-react";
import { activeFilterKeys, suggestFilterChanges, withoutFilter } from "@/lib/filterRecovery";
import { SelectionContext } from "@/components/ai/SelectionContext";
import { MAX_AI_SELECTION, selectionPosts } from "@/lib/aiSelection";
import { useTranslation } from "react-i18next";
import { ResultCard } from "./ResultCard";
import { readContentView, writeContentView, type ContentView, type ContentViewScope } from "@/lib/contentView";
import { recordView, type HistoryView } from "@/lib/historyApi";
import { BookmarkControl, ExportActions, MembershipEditor, SaveSelection, SelectionMenu, WatchLaterControl } from "./ResultTools";
import type { BookmarkLibrary } from "@/hooks/useBookmarks";
import { DEFAULT_FILTERS, exportRows, filterResultGroups, groupKey, resultKey, resultSources, safeContentUrl, type ResultFilters } from "@/lib/resultTools";
import { LocalContentCard } from "@/components/favorites/LocalContentCard";
import { LocalContentDrawer } from "@/components/favorites/LocalContentDrawer";
import { useSlidingIndicator } from "@/hooks/useSlidingIndicator";
import { groupZhihuQuestions } from "@/lib/zhihuQuestions";
import { ZhihuQuestionCard } from "./ZhihuQuestionCard";

interface ResultTabsProps {
  active?: boolean;
  viewScope: ContentViewScope;
  results: UnifiedSearchResult[];
  keyword?: string;
  overall: string;
  jobId?: string;
  hydrationStatus?: "not_started" | "running" | "completed";
  platforms: PlatformSlug[];
  sortMode?: SearchSortMode;
  onSortModeChange?: (mode: SearchSortMode) => void;
  library?: BookmarkLibrary;
  selectionLibrary?: BookmarkLibrary;
  selectionActions?: ReactNode;
  savedView?: boolean;
  historyViews?: HistoryView[];
  fetchedAt?: Partial<Record<PlatformSlug, string | null>>;
  /** 关闭内置排序、严格按传入顺序渲染（历史页按最近浏览倒序时需要）。 */
  disableSort?: boolean;
  /** 一次渲染多少条；其余在列表底部点「显示更多」逐步展开（收藏页传 100）。 */
  pageSize?: number;
  /** 每条结果的可删除回调（历史页用来删除单条记录）。 */
  onDeleteItem?: (result: UnifiedSearchResult) => void;
  /** 勾选状态变化时回调（收藏夹页用同一套勾选做批量加入 / 移出）。 */
  onSelectionChange?: (keys: string[]) => void;
  selectionResetKey?: number;
  emptyMessage?: string;
  showExportTools?: boolean;
  renderExtraActions?: (result: UnifiedSearchResult, showLabel?: boolean) => ReactNode;
  filterPreset?: ResultFilters;
  renderTrackAction?: (filters: ResultFilters, platform: TabKey) => ReactNode;
}

type TabKey = "all" | PlatformSlug;

/** 平台结果标签固定为五个（全部 / 小红书 / 抖音 / B站 / 知乎）。 */
const ALL_TABS: { key: TabKey; label: string }[] = [
  { key: "all", label: "全部" },
  { key: "xhs", label: "小红书" },
  { key: "douyin", label: "抖音" },
  { key: "bilibili", label: "B站" },
  { key: "zhihu", label: "知乎" },
];

const SORT_MODES: { key: SearchSortMode; label: string }[] = [
  { key: "default", label: "综合" },
  { key: "latest", label: "最新" },
  { key: "engagement", label: "互动" },
];

/** 悬停提示：用户不必记「综合」是怎么算的，但想了解时能一眼看到。 */
const SORT_HINTS = {
  latest: "最新：按发布时间从新到旧，没有时间的排在最后",
  engagement: "互动：点赞、评论、收藏、播放等互动量从高到低",
};

export function ResultTabs({
  active = true,
  viewScope,
  results,
  keyword = "",
  overall,
  jobId,
  // `hydrationStatus` 仍保留在 props 里（调用方还在传），但顺序冻结现在同时
  // 覆盖搜索与补全两个阶段，这里不再需要它来分支。
  sortMode = "default",
  onSortModeChange,
  library,
  selectionLibrary = library,
  selectionActions,
  savedView = false,
  historyViews,
  fetchedAt = {},
  onSelectionChange,
  selectionResetKey,
  disableSort = false,
  pageSize,
  onDeleteItem,
  emptyMessage,
  showExportTools = true,
  renderExtraActions,
  filterPreset,
  renderTrackAction,
}: ResultTabsProps) {
  const { t } = useTranslation();
  const askSelection = useContext(SelectionContext);
  const [views, setViews] = useState<Partial<Record<ContentViewScope, ContentView>>>(() => ({ [viewScope]: readContentView(viewScope) }));
  const contentView = views[viewScope] ?? readContentView(viewScope);
  const gridView = contentView === "grid";
  const setContentView = (view: ContentView) => {
    setViews((previous) => ({ ...previous, [viewScope]: view }));
    writeContentView(viewScope, view);
  };
  const resultBlock = useRef<HTMLDivElement>(null);
  const [detailResult, setDetailResult] = useState<UnifiedSearchResult | null>(null);
  const currentDetail = useMemo(() => {
    if (!detailResult) return null;
    if (detailResult.question_answers) return groupZhihuQuestions(results).find(result =>
      result.question_answers && result.question?.id === detailResult.question?.id) ?? detailResult;
    const currentSources = new Map(results.flatMap(resultSources).map((source) => [resultKey(source), source]));
    const sources = resultSources(detailResult).map((source) => currentSources.get(resultKey(source)) ?? source);
    return sources.length > 1 ? { ...sources[0], grouped_sources: sources } : sources[0];
  }, [detailResult, results]);
  const [activeTab, setActiveTab] = useState<TabKey>("all");
  const [filters, setFilters] = useState<ResultFilters>({ ...DEFAULT_FILTERS });
  const [filtersOpen, setFiltersOpen] = useState(false);
  const filterInput = useRef<HTMLInputElement>(null);
  const filterToggle = useRef<HTMLButtonElement>(null);
  const chips = activeFilterKeys(filters).filter(key => key !== "query");
  const showChips = !filtersOpen && chips.length > 0;
  const clearFilters = <button type="button" className="text-link"
    onClick={() => { setFilters({ ...DEFAULT_FILTERS }); filterInput.current?.focus(); }}>{t("search.filter.clear")}</button>;
  const chipLabels = {
    exclude: t("tracking.exclude", { words: filters.exclude }),
    days: t("search.filter.days", { count: filters.days }),
    contentType: t(`search.filter.${filters.contentType}`),
    discussion: t("search.filter.comments"),
    annotated: t("search.filter.notes"),
    revisited: t("search.filter.again"),
  };
  const previousKeyword = useRef(keyword);
  useEffect(() => {
    if (viewScope === "search" && previousKeyword.current !== keyword) {
      setActiveTab("all");
      setFilters({ ...DEFAULT_FILTERS });
    }
    previousKeyword.current = keyword;
  }, [keyword, viewScope]);
  const appliedPreset = useRef<string | undefined>(undefined);
  useEffect(() => {
    if (!filterPreset || appliedPreset.current === jobId) return;
    appliedPreset.current = jobId;
    setActiveTab("all");
    setFilters(filterPreset);
  }, [filterPreset, jobId]);
  const [selected, setSelected] = useState<Set<string>>(new Set());
  const [expanded, setExpanded] = useState<Set<string>>(new Set());
  useEffect(() => setExpanded(new Set()), [jobId, viewScope]);
  const [selecting, setSelecting] = useState(false);
  const selectionEntry = useRef<HTMLButtonElement>(null);
  const exitSelection = () => {
    setSelecting(false);
    selectionEntry.current?.focus({ preventScroll: true });
    setSelected(new Set());
  };
  const togglePost = (key: string) => setSelected(previous => {
    const next = new Set(previous);
    if (next.has(key)) next.delete(key);
    else next.add(key);
    return next;
  });
  // 收藏成功后的一次性提示：让用户当场改归属，不用跑到收藏页去找。
  const [membershipPrompt, setMembershipPrompt] = useState<{ group: string; keys: string[] } | null>(null);
  const closeMembershipPrompt = useCallback(() => setMembershipPrompt(null), []);
  useEffect(() => {
    if (!active) { setDetailResult(null); setMembershipPrompt(null); }
  }, [active]);
  // 这里的依赖是"触发器"而不是参数：结果或筛选变了就重新取一次当前时间，
  // 供"多久以前"这类判断用。Date.now 本身不读这两个值，规则看不出来。
  // eslint-disable-next-line react-hooks/exhaustive-deps
  const nowMs = useMemo(() => Date.now(), [results, filters]);

  // 五个固定标签始终可见；合法性判断仍走生产纯函数 resolveActiveTab，
  // 当激活标签不在可见集合时回退到"全部"（lib 内已直接测试）。
  const visibleTabs = ALL_TABS;
  const effectiveTab = resolveActiveTab<TabKey>(
    activeTab,
    visibleTabs.map(t => t.key),
    "all"
  );
  const { containerRef: tabsRef, position: tabIndicator } = useSlidingIndicator<HTMLDivElement>(effectiveTab);

  // 【组件 state 接线，人工验证】真正重置 activeTab state（而非仅钳制显示）：
  // - 失效时通过 effect 在渲染后 setActiveTab("all")，避免 render 阶段 setState；
  // - state 已变为 "all" 后，平台重新出现时不会自动恢复失效的旧标签。
  useEffect(() => {
    if (effectiveTab !== activeTab) {
      setActiveTab("all");
    }
  }, [activeTab, effectiveTab]);

  const hydrationOrderRef = useRef<{ signature: string; keys: string[] } | null>(null);
  // 只在换任务/换平台/外部要求重置时清空勾选。筛选条件不参与：
  // filters 是每次按键都新建的对象，放进来会让"勾选后打字筛选"把选择清空。
  // 被筛掉但已勾选的项本来就不计入 selectedResults，不会误伤批量操作。
  useEffect(() => setSelected(new Set()), [jobId, effectiveTab, selectionResetKey]);
  useEffect(() => setSelecting(false), [jobId]);

  // 过滤一次、同时算平台计数：以前 `rankedResults` 与 `counts` 各调一次
  // `filterResultGroups`（每按键两遍全量过滤 + 两遍 groupZhihuQuestions），
  // 结果多了打字就明显停顿。
  const bookmarks = useMemo(() => new Map((library?.items || []).map((item) => [resultKey(item.result), item])),
    [library?.items]);
  const history = useMemo(() => historyViews && new Map(historyViews.map((view) => [resultKey(view.result), view])),
    [historyViews]);
  const filterMetadata = savedView ? bookmarks : history;
  const filtered = useMemo(() => {
    const all = filterResultGroups(results, filters, nowMs, "all", filterMetadata);
    const matching = viewScope === "search" ? groupZhihuQuestions(all) : all;
    const c: Record<string, number> = { all: matching.length };
    for (const item of matching) {
      const sources = item.grouped_sources && item.grouped_sources.length >= 2
        ? item.grouped_sources
        : [item];
      for (const source of sources) c[source.platform] = (c[source.platform] || 0) + 1;
    }
    return { all, counts: c };
  }, [results, filters, nowMs, viewScope, filterMetadata]);

  // 先按当前标签筛选，再按所选模式排序（纯前端计算，不发任何请求）。
  const rankedResults = useMemo(() => {
    const scoped = effectiveTab === "all"
      ? filtered.all
      : filterResultGroups(filtered.all, DEFAULT_FILTERS, nowMs, effectiveTab);
    const sorted = disableSort ? scoped : sortResults(scoped, sortMode, keyword);
    const resultKey = (r: UnifiedSearchResult) => `${r.platform}|${r.content_id}`;
    const signature = [
      jobId ?? "",
      effectiveTab,
      sortMode,
      keyword,
      JSON.stringify(filters),
      scoped.map(resultKey).sort().join(","),
    ].join("\u0001");
    // 顺序冻结：新结果只追加在末尾，已展示的卡片不下移。
    //
    // 以前只有 `hydrationStatus !== "not_started"`（详情补全阶段）才冻结，
    // 搜索进行中没有 —— 首条到终态之间每来一条新结果就整表重排，用户正要点的
    // 卡片会跑掉。现在两个阶段都冻结；换任务/换标签/换排序/改筛选会换 signature，
    // 那时才按新顺序重排。
    const previous = hydrationOrderRef.current;
    if (previous?.signature !== signature) {
      hydrationOrderRef.current = { signature, keys: sorted.map(resultKey) };
      return sorted;
    }
    const byKey = new Map(sorted.map((result) => [resultKey(result), result]));
    const ordered = previous.keys
      .map((key) => byKey.get(key))
      .filter((result): result is UnifiedSearchResult => Boolean(result));
    // 这一轮新出现的结果接在后面，不去插队。
    const known = new Set(previous.keys);
    const appended = sorted.filter((result) => !known.has(resultKey(result)));
    if (appended.length) {
      const keys = [...previous.keys, ...appended.map(resultKey)];
      hydrationOrderRef.current = { signature, keys };
      return [...ordered, ...appended];
    }
    return ordered;
  }, [filtered, effectiveTab, sortMode, keyword, jobId, filters, nowMs, disableSort]);
  const filteredResults = useMemo(() => viewScope === "search" ? groupZhihuQuestions(rankedResults) : rankedResults,
    [viewScope, rankedResults]);

  const counts = filtered.counts;
  const suggestions = useMemo(() => {
    if (!active || filteredResults.length || !results.length || overall === "running") return [];
    return suggestFilterChanges(results, filters, effectiveTab, nowMs, filterMetadata, viewScope === "search", counts.all);
  }, [active, filteredResults.length, results, overall, filters, effectiveTab, nowMs, filterMetadata, viewScope, counts.all]);

  // 一次只渲染前 N 条：收藏攒到几百上千条时，一次性铺完会卡。其余点「显示更多」逐步展开，
  // 勾选/导出仍然作用于筛选后的全部结果（不只是已渲染的那些）。
  const [shown, setShown] = useState(pageSize ?? 0);
  useEffect(() => {
    setShown(pageSize ?? 0);
  }, [pageSize, jobId, effectiveTab, filters, keyword, selectionResetKey]);
  const renderedResults = pageSize ? filteredResults.slice(0, Math.max(shown, pageSize)) : filteredResults;
  const hiddenCount = pageSize ? filteredResults.length - renderedResults.length : 0;
  const detailIndex = useMemo(() => {
    if (!detailResult) return -1;
    const key = groupKey(detailResult);
    return filteredResults.findIndex(item => groupKey(item) === key);
  }, [detailResult, filteredResults]);
  const detailRow = useRef<HTMLDivElement>(null);
  const moveDetail = (step: -1 | 1) => {
    const next = detailIndex + step;
    if (detailIndex < 0 || !filteredResults[next]) return;
    if (pageSize && next >= renderedResults.length) setShown(renderedResults.length + pageSize);
    setDetailResult(filteredResults[next]);
  };

  const selectedResults = useMemo(() => selected.size
    ? filteredResults.flatMap(result => result.question_answers ?? [result]).filter(result => selected.has(groupKey(result)))
    : [], [filteredResults, selected]);
  const selectedPosts = useMemo(() => selectionPosts(selectedResults), [selectedResults]);
  const tooMany = selectedPosts.length > MAX_AI_SELECTION;
  // 保留被筛掉的勾选，但只把当前筛选范围交给收藏夹批量操作，与导出一致。
  const lastReported = useRef<string[] | null>(null);
  useEffect(() => {
    if (!onSelectionChange) return;
    const keys = selectedResults.map(groupKey);
    const previous = lastReported.current;
    if (previous?.length === keys.length && keys.every((key, i) => key === previous[i])) return;
    lastReported.current = keys;
    onSelectionChange(keys);
  }, [selectedResults, onSelectionChange]);
  const rows = exportRows(selectedResults, (source) => {
    const saved = bookmarks.get(resultKey(source));
    return { fetchedAt: savedView ? saved?.fetchedAt ?? null : fetchedAt[source.platform] ?? null,
      savedAt: saved?.savedAt ?? null, note: saved?.note ?? "" };
  });
  const selectableResults = filteredResults.filter(result => !result.question_answers);
  const hasQuestions = filteredResults.some(result => result.question_answers);
  const allSelected = selectableResults.length > 0 && selectableResults.every(result => selected.has(groupKey(result)));

  return (
    <div className="results-block" ref={resultBlock} tabIndex={-1} onKeyDown={event => {
      if (selecting && event.key === "Escape" && !event.defaultPrevented && !detailResult && !membershipPrompt
          && !(event.target as Element).closest("input:not([type=checkbox]), textarea, [role=dialog], [role=group]")) {
        exitSelection();
      }
    }}>
      <div className="result-platform-row">
        <div className="tabs" role="tablist" aria-label="结果平台" ref={tabsRef}>
            {tabIndicator && <span className="tabs-indicator" aria-hidden="true" style={{ width: tabIndicator.width + 8, transform: `translateX(${tabIndicator.left - 4}px)` }} />}
            {visibleTabs.map((tab) => {
              const count = counts[tab.key] || 0;
              const active = effectiveTab === tab.key;
              return (
                <button
                  key={tab.key}
                  role="tab"
                  aria-selected={active}
                  onClick={() => setActiveTab(tab.key)}
                  className={`tab ${active ? "active" : ""}`}
                >
                  <span className="tab-label" data-indicator-active={active}>{tab.label}</span>
                  <span className="tab-count">{count}</span>
                </button>
              );
            })}
        </div>
        {renderTrackAction?.(filters, effectiveTab)}
      </div>

      <div className="toolbar">
        <div className="toolbar-left">
          {onSortModeChange && (
            <div
              className="sort-switch"
              role="group"
              aria-label="结果排序"
              style={{ ["--sort-index" as string]: Math.max(0, SORT_MODES.findIndex((mode) => mode.key === sortMode)) }}
            >
              {SORT_MODES.map((mode) => (
                <button
                  key={mode.key}
                  type="button"
                  aria-pressed={sortMode === mode.key}
                  title={mode.key === "default" ? t("search.rankHint") : SORT_HINTS[mode.key]}
                  onClick={() => onSortModeChange(mode.key)}
                >
                  {mode.label}
                </button>
              ))}
            </div>
          )}
          <input ref={filterInput} aria-label={t("search.filter.keyword")} className="field filter-input" maxLength={200}
            placeholder={t(savedView ? "search.filter.saved" : history ? "search.filter.history" : "search.filter.results")}
            value={filters.query} onChange={(event) => setFilters({ ...filters, query: event.target.value })} />
          <button ref={filterToggle} type="button" className="btn small result-filter-toggle" aria-expanded={filtersOpen}
            data-active={chips.length > 0} onClick={() => setFiltersOpen(!filtersOpen)}>
            <SlidersHorizontal aria-hidden="true" />{t("search.filter.toggle")}{chips.length > 0 && ` · ${chips.length}`}
          </button>
          {!showChips && (filters.query || chips.length > 0) && clearFilters}
        </div>
        <div className="content-toolbar-actions">
          <div className="content-view-switch" data-view={contentView} role="group" aria-label="内容浏览方式">
            <button type="button" aria-pressed={!gridView} onClick={() => setContentView("list")}><List aria-hidden="true" />列表</button>
            <button type="button" aria-pressed={gridView} onClick={() => setContentView("grid")}><Grid2X2 aria-hidden="true" />网格</button>
          </div>
          {showExportTools && <button ref={selectionEntry} type="button" className="btn small result-batch-entry"
            aria-expanded={selecting} onClick={() => selecting ? exitSelection() : setSelecting(true)}>
            <ListChecks aria-hidden="true" />
            {t(selecting ? "search.cancelPick" : "search.pick")}
          </button>}
        </div>
      </div>

      {showChips && (
        <div className="applied-filters" role="group" aria-label={t("search.filter.applied")}>
          {chips.map(key => (
            <button type="button" key={key} className="filter-chip" title={key === "exclude" ? t("search.removeExcluded") : chipLabels[key]}
              aria-label={t("search.filter.remove", { label: chipLabels[key] })}
              onClick={() => { setFilters(withoutFilter(filters, key)); filterToggle.current?.focus({ preventScroll: true }); }}>
              <span>{chipLabels[key]}</span><X size={13} aria-hidden="true" />
            </button>
          ))}
          {clearFilters}
        </div>
      )}
      {filtersOpen && (
        <div className="result-filters">
          <div role="group" aria-label={t("search.filter.kind")}>
            <span>{t("search.filter.kind")}</span>
            {(["all", "note", "video", "article"] as const).map((contentType) => (
              <button type="button" key={contentType} aria-pressed={filters.contentType === contentType}
                onClick={() => setFilters({ ...filters, contentType })}>{t(`search.filter.${contentType}`)}</button>
            ))}
          </div>
          <div role="group" aria-label={t(history ? "search.filter.viewed" : "search.filter.published")}>
            <span>{t(history ? "search.filter.viewed" : "search.filter.published")}</span>
            {([0, 7, 30] as const).map((days) => (
              <button type="button" key={days} aria-pressed={filters.days === days}
                onClick={() => setFilters({ ...filters, days })}>
                {days ? t("search.filter.days", { count: days }) : t("search.filter.anytime")}
              </button>
            ))}
          </div>
          <div role="group" aria-label={t("search.filter.extra")}>
            <span>{t("search.filter.extra")}</span>
            <button type="button" aria-pressed={!!filters.discussion} title={t("search.filter.commentHint")}
              onClick={() => setFilters({ ...filters, discussion: !filters.discussion })}>{t("search.filter.comments")}</button>
            {savedView && <button type="button" aria-pressed={!!filters.annotated}
              onClick={() => setFilters({ ...filters, annotated: !filters.annotated })}>{t("search.filter.notes")}</button>}
            {history && <button type="button" aria-pressed={!!filters.revisited}
              onClick={() => setFilters({ ...filters, revisited: !filters.revisited })}>{t("search.filter.again")}</button>}
          </div>
          <label className="result-exclude">
            <span>{t("search.filter.exclude")}</span>
            <input className="field" type="search" maxLength={200} placeholder={t("search.filter.excludeHint")}
              value={filters.exclude ?? ""} onChange={event => setFilters({ ...filters, exclude: event.target.value })} />
          </label>
        </div>
      )}

      {selecting && <div className="result-batch-panel">
        <div className="result-selection-bar">
          <div className="result-selection-info">
            <label className="flex items-center gap-1.5"><input type="checkbox" aria-label="选择当前全部结果" checked={allSelected}
              disabled={!selectableResults.length} onChange={() => setSelected(previous => {
                const next = new Set(previous); for (const result of selectableResults) {
                  if (allSelected) next.delete(groupKey(result)); else next.add(groupKey(result));
                } return next;
              })} />{hasQuestions ? "全选普通结果（问题回答请单独选择）" : "全选当前结果"}</label>
            <span role="status">{t("search.pickedCount", { count: selectedResults.length })}</span>
            {selected.size > 0 && <button className="text-link" type="button" onClick={() => setSelected(new Set())}>{t("search.clearSelected")}</button>}
          </div>
          <div className="selection-actions">
            {askSelection && <>
              {tooMany && <span role="status">{t("ai.selectionLimit", { count: MAX_AI_SELECTION })}</span>}
              <button type="button" className="btn small" disabled={tooMany || !selectedPosts.length}
                onClick={() => askSelection({ posts: selectedPosts, question: "" })}>{t("ai.askSelected")}</button>
              <button type="button" className="btn small compare-action" disabled={tooMany || selectedPosts.length < 2}
                onClick={() => askSelection({ posts: selectedPosts, question: t("ai.comparePrompt") })}>
                <Sparkles aria-hidden="true" />{t("ai.compareSelected")}
              </button>
            </>}
            {selectionLibrary && !savedView && <SaveSelection results={selectedResults} library={selectionLibrary} fetchedAt={fetchedAt} />}
            {selectionActions && <SelectionMenu label={t("search.organize")} disabled={!selectedResults.length}>
              {selectionActions}
            </SelectionMenu>}
            <ExportActions rows={rows} keyword={savedView ? "本地收藏" : keyword} />
          </div>
          <button type="button" className="selection-exit" aria-label={t("ai.exitSelection")} title={t("ai.exitSelection")} onClick={exitSelection}><X aria-hidden="true" /></button>
        </div>
      </div>}
      <div className={gridView ? "local-content-grid" : "result-list flex flex-col"} data-selecting={selecting}>
        {renderedResults.map((result, index) => {
          const key = groupKey(result);
          const url = safeContentUrl(result.url);
          const view = history?.get(resultKey(result));
          const lastSeen = view ? new Date(view.lastViewedAt) : null;
          // 刚收藏完的一次性小框：和收藏页用同一套，省得跑到收藏页去改归属
          const promptItem = membershipPrompt?.group === key
            ? library?.items.find((item) => membershipPrompt.keys.includes(item.key))
            : undefined;
          return (
            <div key={key} ref={index === detailIndex ? detailRow : undefined} className={`${gridView ? "local-content-card" : "result-list-item"} ${(result.question_answers?.some(answer => selected.has(groupKey(answer))) ?? selected.has(key)) ? "is-selected" : ""}`}>
              {selecting && (gridView || result.question_answers) && <div className="result-picker">
                {result.question_answers ? <details className="zhihu-answer-selection"><summary>选择回答（不默认全选）</summary>
                  {result.question_answers.map(answer => <label key={resultKey(answer)}><input type="checkbox" aria-label={`选择 ${answer.author || "作者未提供"} 的回答`} checked={selected.has(groupKey(answer))} onChange={() => togglePost(groupKey(answer))} />{answer.author || "作者未提供"} · {answer.metrics.like_count ?? "未知"} 赞</label>)}
                </details> : <label className="flex min-w-0 items-center gap-1.5 text-xs text-cyber-text-muted">
                  <input type="checkbox" aria-label={`选择 ${result.title}`} checked={selected.has(key)} onChange={() => togglePost(key)} />
                  {t(selected.has(key) ? "search.picked" : "search.pick")}
                </label>}
              </div>}
              {result.question_answers ? <ZhihuQuestionCard result={result} grid={gridView} query={filters.query || keyword}
                onOpen={() => setDetailResult(result)} canSave={!!library} canAdd={!!renderExtraActions} /> : gridView ? <>
                <LocalContentCard result={result} highlightQuery={filters.query || keyword}
                  picking={selecting ? selected.has(key) : undefined}
                  onOpen={() => selecting ? togglePost(key) : setDetailResult(result)} />
                <div className="content-card-actions">
                  <span className="content-card-platform" title={resultSources(result).map((source) => PLATFORM_LABELS[source.platform]).join(" / ")}>
                    {Array.from(new Set(resultSources(result).map((source) => source.platform))).map((platform) => <i key={platform} className="pd" style={{ backgroundColor: PLATFORM_COLORS[platform] }} aria-hidden="true" />)}
                    {resultSources(result).length > 1 ? `${resultSources(result).length} 个平台版本` : PLATFORM_LABELS[result.platform]}
                  </span>
                  {selecting ? <button type="button" className="selection-inspect" aria-label={t("search.inspect", { title: result.title })}
                    onClick={() => setDetailResult(result)}><Info aria-hidden="true" />{t("search.details")}</button> : <>
                    {url && <a href={url} target="_blank" rel="noreferrer" aria-label={`在原平台打开：${result.title || "无标题内容"}`} onClick={() => { void recordView(result); }}><ArrowUpRight aria-hidden="true" />原文</a>}
                    {library && <>
                      <BookmarkControl result={result} library={library} fetchedAt={fetchedAt}
                        onToggled={(added, keys) => setMembershipPrompt(added ? { group: key, keys } : null)} />
                      <WatchLaterControl result={result} library={library} fetchedAt={fetchedAt} />
                    </>}
                    {onDeleteItem && <button type="button" aria-label="从历史中移除" title="从历史中移除" onClick={() => onDeleteItem(result)}><Trash2 aria-hidden="true" /></button>}
                    {renderExtraActions?.(result)}
                  </>}
                </div>
              </> : <ResultCard result={result} index={index} highlightQuery={filters.query || keyword}
                selection={selecting ? { checked: selected.has(key), toggle: () => togglePost(key) } : undefined}
                detailsExpanded={expanded.has(key)}
                onExpandedChange={(open) => setExpanded((previous) => {
                  const next = new Set(previous); if (open) next.add(key); else next.delete(key); return next;
                })}
                onOpenDetails={() => setDetailResult(result)}
                renderBookmark={!selecting && (library || renderExtraActions) ? (source) => <>
                  {library && <><BookmarkControl result={source} library={library} fetchedAt={fetchedAt}
                    onToggled={(added, keys) => setMembershipPrompt(added ? { group: key, keys } : null)} />
                  <WatchLaterControl result={source} library={library} fetchedAt={fetchedAt} /></>}
                  {renderExtraActions?.(source)}
                </> : undefined}
                onDelete={!selecting && onDeleteItem ? () => onDeleteItem(result) : undefined} />}
              {view && lastSeen && Number.isFinite(lastSeen.getTime()) && (
                <div className="result-viewed-at">
                  <time dateTime={view.lastViewedAt} title={lastSeen.toLocaleString()}>
                    {t("search.filter.viewStamp", { date: lastSeen.toLocaleDateString() })}
                  </time>
                  {view.viewCount > 1 && <span>{t("search.filter.views", { count: view.viewCount })}</span>}
                </div>
              )}
              {active && promptItem && library && membershipPrompt && <MembershipEditor
                keys={membershipPrompt.keys} library={library} subject={result.title}
                modal defaultOpen onClose={closeMembershipPrompt} />}
            </div>
          );
        })}
      </div>

      {active && currentDetail && <LocalContentDrawer
        result={currentDetail}
        navigation={detailIndex >= 0 && filteredResults.length > 1
          ? { index: detailIndex, total: filteredResults.length, move: moveDetail, row: detailRow } : undefined}
        library={library} savedView={savedView} fetchedAt={fetchedAt}
        renderExtraActions={renderExtraActions}
        onDelete={onDeleteItem ? () => { onDeleteItem(currentDetail); setDetailResult(null); } : undefined}
        fallbackFocus={resultBlock} onClose={() => setDetailResult(null)} />}

      {hiddenCount > 0 && (
        <div className="library-batch-bar">
          <span>已显示 {renderedResults.length} / {filteredResults.length} 条</span>
          <button type="button" className="btn small" onClick={() => setShown((current) => current + (pageSize ?? 0))}>显示更多</button>
        </div>
      )}

      {suggestions.length > 0 ? (
        <div className="result-recovery">
          <SearchX aria-hidden="true" />
          <h3 role="status">{t(effectiveTab === "all" ? "search.filter.noMatch" : "search.filter.noMatchHere",
            { platform: effectiveTab === "all" ? "" : PLATFORM_LABELS[effectiveTab] })}</h3>
          <div className="button-row">
            {suggestions.map(option => <button className="btn" key={option.key} type="button"
              onClick={() => {
                setActiveTab(option.tab);
                setFilters(option.filters);
                filterInput.current?.focus();
              }}>
              {t(`search.filter.relax.${option.key}`)}
              <span>{t("search.filter.hits", { count: option.count })}</span>
            </button>)}
          </div>
        </div>
      ) : filteredResults.length === 0 && (
        <p className="text-center py-10 text-sm text-cyber-text-muted">
          {overall === "running" && !savedView ? t("search.searching") : savedView && !results.length ? emptyMessage ?? t("search.filter.emptySaved") : t("search.filter.empty")}
        </p>
      )}
    </div>
  );
}
