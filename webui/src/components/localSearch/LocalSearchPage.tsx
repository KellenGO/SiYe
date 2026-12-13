import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent } from "react";
import axios from "axios";
import {
  Bookmark,
  ChevronRight,
  Clock3,
  FolderSync,
  Loader2,
  MessageSquare,
  Search,
  ShieldCheck,
  StickyNote,
  X,
} from "lucide-react";
import { useTranslation } from "react-i18next";
import { PlatformGlyph } from "@/components/ai/PlatformGlyph";
import { LocalContentDrawer } from "@/components/favorites/LocalContentDrawer";
import { ResultCard } from "@/components/search/ResultCard";
import { BookmarkControl, WatchLaterControl } from "@/components/search/ResultTools";
import { useBookmarks } from "@/hooks/useBookmarks";
import { PLATFORM_SLUGS } from "@/lib/platformMeta";
import { highlightSegments } from "@/lib/resultTools";
import {
  EMPTY_COUNTS,
  fetchLocalSearch,
  totalLocalHits,
  type LocalSearchResponse,
  type LocalSearchScope,
} from "@/lib/localSearchApi";
import { PLATFORM_COLORS, PLATFORM_LABELS, type PlatformSlug, type UnifiedSearchResult } from "@/types/search";

export interface LocalSearchFilters {
  query: string;
  exclude: string;
  scope: LocalSearchScope;
  platform: PlatformSlug | null;
}

interface LocalSearchPageProps {
  initialFilters?: LocalSearchFilters;
  onRememberFilters?: (filters: LocalSearchFilters) => void;
  onOpenAiConversation: (convId: string, turnId?: string) => void;
  onNavigateFavorites?: (tab?: "local" | "remote") => void;
  onNavigateHistory?: () => void;
}

const OVERVIEW_LIMIT = 6;
const FOCUSED_LIMIT = 150;

const BUCKETS = [
  { key: "favorites", icon: Bookmark },
  { key: "notes", icon: StickyNote },
  { key: "history", icon: Clock3 },
  { key: "synced", icon: FolderSync },
  { key: "ai", icon: MessageSquare },
] as const;

type BucketKey = (typeof BUCKETS)[number]["key"];

function Highlight({ text, query }: { text: string; query: string }) {
  return (
    <>
      {highlightSegments(text, query).map((segment, index) =>
        segment.matched ? <mark key={index} className="result-highlight">{segment.text}</mark> : segment.text,
      )}
    </>
  );
}

export function LocalSearchPage({
  initialFilters,
  onRememberFilters,
  onOpenAiConversation,
  onNavigateFavorites,
  onNavigateHistory,
}: LocalSearchPageProps) {
  const { t } = useTranslation();
  const library = useBookmarks();
  const pageRef = useRef<HTMLDivElement>(null);
  const inputRef = useRef<HTMLInputElement>(null);
  const abortRef = useRef<AbortController | null>(null);

  const timerRef = useRef<number | undefined>(undefined);
  const [queryInput, setQueryInput] = useState(initialFilters?.query ?? "");
  const [excludeInput, setExcludeInput] = useState(initialFilters?.exclude ?? "");
  const [scope, setScope] = useState<LocalSearchScope>(initialFilters?.scope ?? "all");
  const [platform, setPlatform] = useState<PlatformSlug | null>(initialFilters?.platform ?? null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [data, setData] = useState<LocalSearchResponse>({
    query: "",
    counts: { ...EMPTY_COUNTS },
    totals: { ...EMPTY_COUNTS },
    favorites: [],
    synced: [],
    history: [],
    notes: [],
    ai: [],
  });

  const [drawerState, setDrawerState] = useState<{ result: UnifiedSearchResult; savedView: boolean } | null>(null);
  const [expandedCards, setExpandedCards] = useState<Set<string>>(new Set());

  const runSearch = useCallback(
    async (
      nextQuery: string,
      nextExclude: string,
      nextScope: LocalSearchScope,
      nextPlatform: PlatformSlug | null,
    ) => {
      abortRef.current?.abort();
      const controller = new AbortController();
      abortRef.current = controller;
      setLoading(true);
      setError(null);
      try {
        const res = await fetchLocalSearch(
          {
            q: nextQuery.trim(),
            exclude: nextExclude.trim(),
            scope: nextScope,
            platform: nextPlatform,
            limit: nextScope === "all" ? 50 : FOCUSED_LIMIT,
          },
          controller.signal,
        );
        if (!controller.signal.aborted) {
          setData(res);
        }
      } catch (err) {
        if (axios.isCancel(err)) return;
        if (!controller.signal.aborted) {
          setError(t("localSearch.loadFailed"));
        }
      } finally {
        if (!controller.signal.aborted) {
          setLoading(false);
        }
      }
    },
    [t],
  );

  useEffect(() => { inputRef.current?.focus({ preventScroll: true }); }, []);

  useEffect(() => {
    onRememberFilters?.({ query: queryInput, exclude: excludeInput, scope, platform });
  }, [queryInput, excludeInput, scope, platform, onRememberFilters]);

  useEffect(() => {
    const delay = queryInput.trim() ? 180 : 0;
    timerRef.current = window.setTimeout(() => {
      void runSearch(queryInput, excludeInput, scope, platform);
    }, delay);
    return () => {
      window.clearTimeout(timerRef.current);
      abortRef.current?.abort();
    };
  }, [queryInput, excludeInput, scope, platform, runSearch]);

  const handleSubmit = (event: FormEvent) => {
    event.preventDefault();
    window.clearTimeout(timerRef.current);
    void runSearch(queryInput, excludeInput, scope, platform);
  };

  const toggleExpanded = (cardKey: string, open: boolean) => {
    setExpandedCards((prev) => {
      const next = new Set(prev);
      if (open) next.add(cardKey);
      else next.delete(cardKey);
      return next;
    });
  };

  const activeQuery = queryInput.trim();
  const totalHits = useMemo(() => totalLocalHits(data.counts), [data.counts]);
  const visibleHits = scope === "all" ? totalHits : data.counts[scope];
  const totalStored = useMemo(() => totalLocalHits(data.totals), [data.totals]);
  const showOverview = !activeQuery;

  const renderBookmarkActions = useCallback(
    (source: UnifiedSearchResult) => (
      <>
        <BookmarkControl result={source} library={library} fetchedAt={{}} />
        <WatchLaterControl result={source} library={library} fetchedAt={{}} />
      </>
    ),
    [library],
  );

  const visibleLimit = scope === "all" ? OVERVIEW_LIMIT : FOCUSED_LIMIT;

  const sectionHasMore = (key: BucketKey, loadedCount: number) =>
    scope === "all" && data.counts[key] > loadedCount;

  const renderSectionHeader = (key: BucketKey, count: number, loadedCount: number) => {
    const bucket = BUCKETS.find((b) => b.key === key)!;
    const Icon = bucket.icon;
    return (
      <div className="local-search-section-head">
        <h2>
          <Icon className="w-4 h-4" aria-hidden="true" />
          <span>{t(`localSearch.bucket.${key}`)}</span>
          <span className="local-search-section-count">{t("localSearch.hitCount", { count })}</span>
        </h2>
        {sectionHasMore(key, loadedCount) && (
          <button
            type="button"
            className="text-link"
            onClick={() => setScope(key)}
          >
            {t("localSearch.viewAllInBucket", { count })}
            <ChevronRight className="w-3.5 h-3.5" aria-hidden="true" />
          </button>
        )}
      </div>
    );
  };

  return (
    <div className="preview-container local-search-page" ref={pageRef} tabIndex={-1}>
      {drawerState && (
        <LocalContentDrawer
          result={drawerState.result}
          library={library}
          savedView={drawerState.savedView}
          fallbackFocus={pageRef}
          onClose={() => setDrawerState(null)}
        />
      )}

      <div className="local-search-heading">
        <h1>{t("localSearch.title")}</h1>
        <span className="local-search-privacy">
          <ShieldCheck className="w-3.5 h-3.5" aria-hidden="true" />
          {t("localSearch.privacyBadge")}
        </span>
      </div>

      <form className="local-search-form" onSubmit={handleSubmit}>
        <div className="local-search-input-row">
          <div className="local-search-field-wrap">
            <Search className="local-search-field-icon" aria-hidden="true" />
            <input
              ref={inputRef}
              type="search"
              className="local-search-input"
              aria-label={t("localSearch.inputLabel")}
              placeholder={scope === "all" ? t("localSearch.placeholder")
                : t("localSearch.searchIn", { bucket: t(`localSearch.bucket.${scope}`) })}
              maxLength={200}
              value={queryInput}
              onChange={(event) => setQueryInput(event.target.value)}
            />
            {queryInput && (
              <button
                type="button"
                className="local-search-clear"
                aria-label={t("localSearch.clearQuery")}
                onClick={() => {
                  setQueryInput("");
                  inputRef.current?.focus();
                }}
              >
                <X className="w-4 h-4" />
              </button>
            )}
          </div>
          <label className="local-search-exclude">
            {t("search.filter.exclude")}
            <input
              type="search"
              className="local-search-input"
              placeholder={t("localSearch.excludeHint")}
              maxLength={200}
              value={excludeInput}
              onChange={(event) => setExcludeInput(event.target.value)}
            />
          </label>
          <button type="submit" className="btn primary" disabled={loading}>
            {loading ? <Loader2 className="w-3.5 h-3.5 animate-spin" /> : <Search className="w-3.5 h-3.5" />}
            {t("localSearch.submit")}
          </button>
        </div>

        <div className="local-search-filter-row" role="group" aria-label={t("localSearch.platformFilter")}>
          <button
            type="button"
            className="local-search-chip"
            aria-pressed={platform === null}
            onClick={() => setPlatform(null)}
          >
            {t("localSearch.allPlatforms")}
          </button>
          {PLATFORM_SLUGS.map((slug) => (
            <button
              key={slug}
              type="button"
              className="local-search-chip"
              aria-pressed={platform === slug}
              onClick={() => setPlatform((cur) => (cur === slug ? null : slug))}
            >
              <i className="pd" style={{ backgroundColor: PLATFORM_COLORS[slug] }} aria-hidden="true" />
              {PLATFORM_LABELS[slug]}
            </button>
          ))}
          {(excludeInput || platform || scope !== "all") && (
            <button type="button" className="text-link" onClick={() => {
              setScope("all");
              setExcludeInput("");
              setPlatform(null);
              inputRef.current?.focus();
            }}>
              {t("localSearch.resetFilters")}
            </button>
          )}
        </div>
      </form>

      {error && (
        <div className="status-line" role="alert">
          <span>{error}</span>
          <button
            type="button"
            className="text-link"
            onClick={() => void runSearch(queryInput, excludeInput, scope, platform)}
          >
            {t("localSearch.retry")}
          </button>
        </div>
      )}

      {!error && (showOverview ? (
        <section className="local-search-overview" aria-label={t("localSearch.overviewLabel")}>
          <div className="local-search-overview-grid">
            {BUCKETS.map(({ key, icon: Icon }) => {
              const count = data.totals[key];
              const canJump = (key === "favorites" || key === "synced") && onNavigateFavorites
                || key === "history" && onNavigateHistory;
              return (
                <div key={key} className="local-search-stat-card">
                  <button
                    type="button"
                    className="local-search-pick"
                    aria-pressed={scope === key}
                    aria-label={t("localSearch.searchIn", { bucket: t(`localSearch.bucket.${key}`) })}
                    onClick={() => {
                      setScope(scope === key ? "all" : key);
                      inputRef.current?.focus();
                    }}
                  >
                    <span className="local-search-stat-head">
                      <Icon className="w-4 h-4" aria-hidden="true" />
                      {t(`localSearch.bucket.${key}`)}
                    </span>
                    <strong>{t("localSearch.hitCount", { count })}</strong>
                    <span>{t(`localSearch.bucketDesc.${key}`)}</span>
                  </button>
                  {canJump && (
                    <button
                      type="button"
                      className="text-link"
                      onClick={() => {
                        if (key === "history") onNavigateHistory?.();
                        else if (key === "synced") onNavigateFavorites?.("remote");
                        else onNavigateFavorites?.("local");
                      }}
                    >
                      {t("localSearch.browseSection")}
                      <ChevronRight className="w-3.5 h-3.5" aria-hidden="true" />
                    </button>
                  )}
                </div>
              );
            })}
          </div>
          {totalStored === 0 && !loading && (
            <div className="empty">
              <div className="empty-symbol"><Search /></div>
              <h2>{t("localSearch.emptyVaultTitle")}</h2>
              <p>{t("localSearch.emptyVaultDesc")}</p>
            </div>
          )}
        </section>
      ) : (
        <>
          <div className="local-search-summary" role="tablist" aria-label={t("localSearch.scopeLabel")}>
            <button
              type="button"
              role="tab"
              aria-selected={scope === "all"}
              className={`local-search-summary-tab ${scope === "all" ? "is-active" : ""}`}
              onClick={() => setScope("all")}
            >
              <span>{t("localSearch.scopeAll")}</span>
              <strong>{totalHits}</strong>
            </button>
            {BUCKETS.map(({ key, icon: Icon }) => (
              <button
                key={key}
                type="button"
                role="tab"
                aria-selected={scope === key}
                className={`local-search-summary-tab ${scope === key ? "is-active" : ""}`}
                onClick={() => setScope(key)}
              >
                <Icon className="w-3.5 h-3.5" aria-hidden="true" />
                <span>{t(`localSearch.bucket.${key}`)}</span>
                <strong>{data.counts[key]}</strong>
              </button>
            ))}
          </div>

          {loading && visibleHits === 0 ? (
            <div className="empty" role="status">
              <div className="empty-symbol"><Loader2 className="spinner" /></div>
              <h2>{t("localSearch.searching")}</h2>
            </div>
          ) : totalHits === 0 ? (
            <div className="empty" role="status">
              <div className="empty-symbol"><Search /></div>
              <h2>{t("localSearch.noMatchTitle", { query: activeQuery })}</h2>
              <p>{t("localSearch.noMatchDesc")}</p>
            </div>
          ) : (
            <div className="local-search-sections">
              {(scope === "all" || scope === "favorites") && data.favorites.length > 0 && (
                <section className="local-search-section" aria-label={t("localSearch.bucket.favorites")}>
                  {(() => {
                    const visible = data.favorites.slice(0, visibleLimit);
                    return (
                      <>
                        {renderSectionHeader("favorites", data.counts.favorites, visible.length)}
                        <div className="result-list flex flex-col">
                          {visible.map((item, idx) => {
                            const cardKey = `fav:${item.key}`;
                            return (
                              <div key={cardKey} className="result-list-item">
                                <ResultCard
                                  result={item.result}
                                  index={idx}
                                  openInDrawer
                                  highlightQuery={activeQuery}
                                  detailsExpanded={expandedCards.has(cardKey)}
                                  onExpandedChange={(open) => toggleExpanded(cardKey, open)}
                                  onOpenDetails={() => setDrawerState({ result: item.result, savedView: false })}
                                  renderBookmark={renderBookmarkActions}
                                />
                                {(item.collections.length > 0 || item.watchLater || item.note) && (
                                  <div className="local-search-item-tags">
                                    {item.collections.map((tag) => (
                                      <span key={tag.id} className="local-search-tag">
                                        <Highlight text={tag.name} query={activeQuery} />
                                      </span>
                                    ))}
                                    {item.watchLater && (
                                      <span className="local-search-tag">{t("localSearch.watchLaterTag")}</span>
                                    )}
                                    {item.note && (
                                      <span className="local-search-note-inline">
                                        {t("localSearch.notePrefix")}：<Highlight text={item.note} query={activeQuery} />
                                      </span>
                                    )}
                                  </div>
                                )}
                              </div>
                            );
                          })}
                        </div>
                      </>
                    );
                  })()}
                </section>
              )}

              {(scope === "all" || scope === "notes") && data.notes.length > 0 && (
                <section className="local-search-section" aria-label={t("localSearch.bucket.notes")}>
                  {(() => {
                    const visible = data.notes.slice(0, visibleLimit);
                    return (
                      <>
                        {renderSectionHeader("notes", data.counts.notes, visible.length)}
                        <div className="local-search-card-list">
                          {visible.map((item) => (
                            <button
                              key={`note:${item.key}`}
                              type="button"
                              className="local-search-note-card"
                              onClick={() => setDrawerState({ result: item.result, savedView: false })}
                            >
                              <div className="local-search-note-quote">
                                <StickyNote className="w-3.5 h-3.5 flex-shrink-0" aria-hidden="true" />
                                <span><Highlight text={item.note} query={activeQuery} /></span>
                              </div>
                              <div className="local-search-note-target">
                                <span className="local-search-platform-pill">
                                  <i className="pd" style={{ backgroundColor: PLATFORM_COLORS[item.result.platform] }} aria-hidden="true" />
                                  {PLATFORM_LABELS[item.result.platform]}
                                </span>
                                <span className="local-search-note-title">
                                  <Highlight text={item.result.title} query={activeQuery} />
                                </span>
                                {item.result.author && (
                                  <span className="local-search-note-author">{item.result.author}</span>
                                )}
                              </div>
                            </button>
                          ))}
                        </div>
                      </>
                    );
                  })()}
                </section>
              )}

              {(scope === "all" || scope === "history") && data.history.length > 0 && (
                <section className="local-search-section" aria-label={t("localSearch.bucket.history")}>
                  {(() => {
                    const visible = data.history.slice(0, visibleLimit);
                    return (
                      <>
                        {renderSectionHeader("history", data.counts.history, visible.length)}
                        <div className="result-list flex flex-col">
                          {visible.map((view, idx) => {
                            const cardKey = `hist:${view.key}`;
                            const seenDate = new Date(view.lastViewedAt);
                            return (
                              <div key={cardKey} className="result-list-item">
                                <ResultCard
                                  result={view.result}
                                  index={idx}
                                  openInDrawer
                                  highlightQuery={activeQuery}
                                  detailsExpanded={expandedCards.has(cardKey)}
                                  onExpandedChange={(open) => toggleExpanded(cardKey, open)}
                                  onOpenDetails={() => setDrawerState({ result: view.result, savedView: false })}
                                  renderBookmark={renderBookmarkActions}
                                />
                                {Number.isFinite(seenDate.getTime()) && (
                                  <div className="result-viewed-at">
                                    <time dateTime={view.lastViewedAt} title={seenDate.toLocaleString()}>
                                      {t("search.filter.viewStamp", { date: seenDate.toLocaleDateString() })}
                                    </time>
                                    {view.viewCount > 1 && <span>{t("search.filter.views", { count: view.viewCount })}</span>}
                                  </div>
                                )}
                              </div>
                            );
                          })}
                        </div>
                      </>
                    );
                  })()}
                </section>
              )}

              {(scope === "all" || scope === "synced") && data.synced.length > 0 && (
                <section className="local-search-section" aria-label={t("localSearch.bucket.synced")}>
                  {(() => {
                    const visible = data.synced.slice(0, visibleLimit);
                    return (
                      <>
                        {renderSectionHeader("synced", data.counts.synced, visible.length)}
                        <div className="result-list flex flex-col">
                          {visible.map((entry, idx) => {
                            const cardKey = `sync:${entry.key}`;
                            const folders = entry.result.collection_names ?? [];
                            return (
                              <div key={cardKey} className="result-list-item">
                                <ResultCard
                                  result={entry.result}
                                  index={idx}
                                  openInDrawer
                                  highlightQuery={activeQuery}
                                  detailsExpanded={expandedCards.has(cardKey)}
                                  onExpandedChange={(open) => toggleExpanded(cardKey, open)}
                                  onOpenDetails={() => setDrawerState({ result: entry.result, savedView: false })}
                                  renderBookmark={renderBookmarkActions}
                                />
                                {folders.length > 0 && (
                                  <div className="local-search-item-tags">
                                    {folders.map((folder) => (
                                      <span key={folder} className="local-search-tag">
                                        <Highlight text={folder} query={activeQuery} />
                                      </span>
                                    ))}
                                  </div>
                                )}
                              </div>
                            );
                          })}
                        </div>
                      </>
                    );
                  })()}
                </section>
              )}

              {(scope === "all" || scope === "ai") && data.ai.length > 0 && (
                <section className="local-search-section" aria-label={t("localSearch.bucket.ai")}>
                  {(() => {
                    const visible = data.ai.slice(0, visibleLimit);
                    return (
                      <>
                        {renderSectionHeader("ai", data.counts.ai, visible.length)}
                        <div className="local-search-card-list">
                          {visible.map((conv) => (
                            <button
                              key={conv.id}
                              type="button"
                              className="local-search-ai-card"
                              onClick={() => onOpenAiConversation(conv.id, conv.match?.turn_id)}
                            >
                              <div className="local-search-ai-head">
                                <span className="local-search-ai-title">
                                  <Highlight text={conv.title} query={activeQuery} />
                                </span>
                                <span className="local-search-ai-meta">
                                  <span className="local-search-ai-platforms">
                                    {conv.platforms.map((p) => (
                                      <PlatformGlyph key={p} platform={p} size={13} />
                                    ))}
                                  </span>
                                  <span>{t("ai.turnCount", { count: conv.turn_count })}</span>
                                  {conv.updated_at && (
                                    <time dateTime={conv.updated_at}>
                                      {new Date(conv.updated_at).toLocaleDateString()}
                                    </time>
                                  )}
                                </span>
                              </div>
                              {conv.match && (
                                <p className="local-search-ai-preview">
                                  <strong>{t(conv.match.field === "question" ? "ai.matchQuestion" : "ai.matchAnswer")}</strong>
                                  <span><Highlight text={conv.match.preview} query={activeQuery} /></span>
                                </p>
                              )}
                            </button>
                          ))}
                        </div>
                      </>
                    );
                  })()}
                </section>
              )}

              {scope !== "all" && data.counts[scope] === 0 && (
                <div className="empty" role="status">
                  <div className="empty-symbol"><Search /></div>
                  <h2>{t("localSearch.emptyBucketTitle", { bucket: t(`localSearch.bucket.${scope}`) })}</h2>
                  <p>{t("localSearch.emptyBucketDesc")}</p>
                </div>
              )}
            </div>
          )}
        </>
      ))}
    </div>
  );
}
