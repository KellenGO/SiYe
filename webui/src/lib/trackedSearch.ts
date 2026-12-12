import type { PlatformSlug, SearchJobResponse, UnifiedSearchResult } from "../types/search.js";
import { PLATFORM_SLUGS, isPlatformSlug } from "./platformMeta.js";
import { filterQueryTokens, filterResultGroups, resultKey, resultSources, safeContentUrl, type ResultFilters } from "./resultTools.js";
import { sortResults, type SearchSortMode } from "./search/ranking.js";
import { canReadSelection, type AiSelectedPost } from "./aiSelection.js";

export const TRACKS_KEY = "siye_search_tracks_v1";
export const MAX_SEEN = 5000;
const SAMPLE_SIZE = 5;

export interface TrackScope {
  keyword: string;
  platforms: PlatformSlug[];
  filters: ResultFilters;
  sort: SearchSortMode;
}

export interface SearchTrack extends TrackScope {
  id: string;
  checkedAt: number;
  lastJob: string;
  incomplete: boolean;
  seen: string[];
  fresh: AiSelectedPost[];
  sample: AiSelectedPost[];
  previous: AiSelectedPost[];
}

export function trackKey(scope: TrackScope): string {
  const f = scope.filters;
  const words = (value?: string) => [...new Set(filterQueryTokens(value ?? ""))].sort();
  return JSON.stringify([
    scope.keyword.normalize("NFKC").trim().toLowerCase(), PLATFORM_SLUGS.filter(p => scope.platforms.includes(p)),
    f.days, f.contentType, !!f.discussion, words(f.query), words(f.exclude),
  ]);
}

// Keep a small text snapshot for reopening discoveries. Never persist signed media or query parameters.
function snapshot(item: AiSelectedPost): AiSelectedPost {
  const safe = safeContentUrl(String(item.url ?? ""));
  const url = safe ? new URL(safe) : null;
  return {
    platform: item.platform, content_id: String(item.content_id), content_type: item.content_type,
    title: String(item.title || "").slice(0, 240), author: item.author ? String(item.author).slice(0, 100) : null,
    snippet: item.snippet ? String(item.snippet).slice(0, 260) : null, published_at: item.published_at || null,
    url: url ? url.origin + url.pathname : "", metrics: {}, cover_url: null,
  };
}

function matchingPosts(scope: TrackScope, rows: UnifiedSearchResult[], now: number): UnifiedSearchResult[] {
  const matches = filterResultGroups(rows, scope.filters, now).flatMap(resultSources);
  const unique = new Map<string, UnifiedSearchResult>();
  for (const post of matches) {
    if (scope.platforms.includes(post.platform) && !unique.has(resultKey(post))) unique.set(resultKey(post), post);
  }
  return [...unique.values()];
}

export function createTrack(scope: TrackScope, job: SearchJobResponse, id: string, now: number): SearchTrack {
  const rows = job.exploration?.previous_batches?.flatMap(batch => batch.results) ?? [];
  const posts = matchingPosts(scope, [...job.results, ...rows], now);
  return {
    ...scope, id, checkedAt: now, lastJob: job.job_id,
    incomplete: scope.platforms.some(p => !["succeeded", "empty"].includes(job.platforms[p]?.status)),
    seen: posts.map(resultKey).slice(0, MAX_SEEN), fresh: [], previous: [],
    sample: sortResults(posts.slice(0, 160), scope.sort, scope.keyword, { nowMs: now }).slice(0, SAMPLE_SIZE).map(snapshot),
  };
}

/** Compare exactly one explicitly refreshed job. A cancelled, failed or stale view never advances the baseline. */
export function refreshTrack(track: SearchTrack, job: SearchJobResponse, expectedId: string, now: number): SearchTrack {
  if (job.job_id !== expectedId || job.job_id === track.lastJob || job.keyword !== track.keyword
      || !["completed", "partial"].includes(job.overall) || job.hydration_status === "running") return track;
  const successful = track.platforms.filter(p => ["succeeded", "empty"].includes(job.platforms[p]?.status));
  if (!successful.length) return track;
  const posts = matchingPosts({ ...track, platforms: successful }, job.results, now);
  const sorted = sortResults(posts, track.sort, track.keyword, { nowMs: now });
  const known = new Set(track.seen);
  const fresh = sorted.filter(post => !known.has(resultKey(post))).map(snapshot);
  const seen = [...new Set([...posts.map(resultKey), ...track.seen])].slice(0, MAX_SEEN);
  return {
    ...track, seen, fresh, checkedAt: now, lastJob: expectedId,
    incomplete: successful.length !== track.platforms.length,
    previous: track.sample, sample: sorted.slice(0, SAMPLE_SIZE).map(snapshot),
  };
}

export function freshResults(rows: UnifiedSearchResult[], fresh: AiSelectedPost[]): UnifiedSearchResult[] {
  const keys = new Set(fresh.map(resultKey));
  return rows.flatMap(row => {
    const matches = resultSources(row).filter(item => keys.has(resultKey(item)));
    if (!matches.length) return [];
    return [{ ...matches[0], grouped_sources: matches.length > 1 ? matches : null }];
  });
}

/** A small, editable sample. Keep the observation group attached even if read order changes. */
export function comparisonPosts(track: SearchTrack): AiSelectedPost[] {
  const previous = track.previous.filter(canReadSelection).slice(0, SAMPLE_SIZE);
  const known = new Set(previous.map(resultKey));
  const fresh = track.fresh.filter(post => !known.has(resultKey(post)) && canReadSelection(post)).slice(0, SAMPLE_SIZE);
  if (!previous.length || !fresh.length) return [];
  return [
    ...previous.map(post => ({ ...post, discovery_group: "previous" as const })),
    ...fresh.map(post => ({ ...post, discovery_group: "fresh" as const })),
  ];
}

function parseTrack(raw: unknown): SearchTrack | null {
  if (!raw || typeof raw !== "object") return null;
  const item = raw as SearchTrack;
  const { filters, platforms, id, checkedAt, lastJob, sort, keyword, seen } = item;
  if (typeof id !== "string" || !id || typeof lastJob !== "string" || !Number.isFinite(checkedAt)
      || typeof keyword !== "string" || !keyword.trim() || keyword.length > 200
      || !Array.isArray(platforms) || !platforms.length || !platforms.every(isPlatformSlug)
      || !["default", "latest", "engagement"].includes(sort) || !Array.isArray(seen)
      || !filters || ![0, 7, 30].includes(filters.days) || !["all", "video", "article", "note"].includes(filters.contentType)
      || typeof filters.query !== "string") return null;
  const cleanPosts = (value: AiSelectedPost[]) => Array.isArray(value) ? value
    .filter(p => p && platforms.includes(p.platform) && typeof p.content_id === "string" && typeof p.content_type === "string"
      && (!p.author || typeof p.author === "string") && (!p.snippet || typeof p.snippet === "string")
      && (!p.published_at || typeof p.published_at === "string")).map(snapshot) : [];
  return {
    id, checkedAt, lastJob, sort, keyword, platforms: [...new Set(platforms)], incomplete: item.incomplete === true,
    filters: { query: filters.query.slice(0, 200), days: filters.days, contentType: filters.contentType,
      discussion: filters.discussion === true, exclude: typeof filters.exclude === "string" ? filters.exclude.slice(0, 200) : "" },
    seen: seen.filter(value => typeof value === "string").slice(0, MAX_SEEN),
    fresh: cleanPosts(item.fresh).slice(0, 160), sample: cleanPosts(item.sample).slice(0, SAMPLE_SIZE),
    previous: cleanPosts(item.previous).slice(0, SAMPLE_SIZE),
  };
}

export function readTracks(storage: Pick<Storage, "getItem">): SearchTrack[] {
  const rows: unknown = JSON.parse(storage.getItem(TRACKS_KEY) ?? "[]");
  if (!Array.isArray(rows)) throw new Error("Invalid track list");
  return rows.flatMap(row => parseTrack(row) ?? []);
}

export function writeTracks(storage: Pick<Storage, "setItem">, tracks: SearchTrack[]): void {
  storage.setItem(TRACKS_KEY, JSON.stringify(tracks));
}
