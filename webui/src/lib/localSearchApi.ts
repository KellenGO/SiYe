/**
 * 统一本地搜索 API 客户端（后端 /api/local-search）。
 *
 * 只检索本机已保存的收藏、同步收藏、观看历史、收藏备注与 AI 对话；
 * 不向外部平台或大模型发送任何个人记录。
 */

import axios from "axios";

import type { PlatformSlug, UnifiedSearchResult } from "@/types/search";
import type { AiConversationSummary } from "./aiApi.js";
import { publicResult } from "./bookmarks.js";
import { toHistoryView, type HistoryView } from "./historyApi.js";
import { toLibraryItem, type LibraryItem } from "./libraryApi.js";
import { isPlatformSlug } from "./platformMeta.js";

export type LocalSearchScope = "all" | "favorites" | "synced" | "history" | "notes" | "ai";

export interface LocalSearchCounts {
  favorites: number;
  synced: number;
  history: number;
  notes: number;
  ai: number;
}

export interface SyncedFavoriteItem {
  id: number;
  key: string;
  account: string;
  state: string;
  firstSeenAt: string;
  lastSeenAt: string;
  result: UnifiedSearchResult;
}

export interface LocalSearchResponse {
  query: string;
  counts: LocalSearchCounts;
  totals: LocalSearchCounts;
  favorites: LibraryItem[];
  synced: SyncedFavoriteItem[];
  history: HistoryView[];
  notes: LibraryItem[];
  ai: AiConversationSummary[];
}

export const EMPTY_COUNTS: LocalSearchCounts = {
  favorites: 0,
  synced: 0,
  history: 0,
  notes: 0,
  ai: 0,
};

const isRecord = (value: unknown): value is Record<string, unknown> =>
  value !== null && typeof value === "object" && !Array.isArray(value);

function toCounts(raw: unknown): LocalSearchCounts {
  if (!isRecord(raw)) return { ...EMPTY_COUNTS };
  const num = (key: keyof LocalSearchCounts) => {
    const v = Number(raw[key]);
    return Number.isFinite(v) && v >= 0 ? Math.trunc(v) : 0;
  };
  return {
    favorites: num("favorites"),
    synced: num("synced"),
    history: num("history"),
    notes: num("notes"),
    ai: num("ai"),
  };
}

export function toSyncedFavoriteItem(raw: unknown): SyncedFavoriteItem | null {
  if (!isRecord(raw)) return null;
  let result: UnifiedSearchResult;
  try {
    result = publicResult(raw.result);
  } catch {
    return null;
  }
  const rawNames = isRecord(raw.result) && Array.isArray(raw.result.collection_names)
    ? raw.result.collection_names.filter((name): name is string => typeof name === "string" && name.trim().length > 0)
    : [];
  if (rawNames.length) {
    result.collection_names = rawNames;
  }
  return {
    id: Number(raw.id) || 0,
    key: typeof raw.key === "string" && raw.key ? raw.key : `${result.platform}|${result.content_id}`,
    account: typeof raw.account === "string" ? raw.account : "default",
    state: typeof raw.state === "string" ? raw.state : "legacy",
    firstSeenAt: typeof raw.first_seen_at === "string" ? raw.first_seen_at : "",
    lastSeenAt: typeof raw.last_seen_at === "string" ? raw.last_seen_at : "",
    result,
  };
}

export function toAiSummaryItem(raw: unknown): AiConversationSummary | null {
  if (!isRecord(raw) || typeof raw.id !== "string" || !raw.id) return null;
  const platforms = Array.isArray(raw.platforms)
    ? raw.platforms.filter((p): p is PlatformSlug => isPlatformSlug(p))
    : [];
  let match: AiConversationSummary["match"];
  if (isRecord(raw.match) && typeof raw.match.preview === "string") {
    const field = raw.match.field === "question" ? "question" : "answer";
    match = {
      turn_id: typeof raw.match.turn_id === "string" ? raw.match.turn_id : "",
      field,
      preview: raw.match.preview,
    };
  }
  return {
    id: raw.id,
    title: typeof raw.title === "string" && raw.title ? raw.title : "新对话",
    platforms,
    turn_count: Number(raw.turn_count) || 0,
    source_count: Number(raw.source_count) || 0,
    created_at: typeof raw.created_at === "string" ? raw.created_at : "",
    updated_at: typeof raw.updated_at === "string" ? raw.updated_at : "",
    ...(match ? { match } : {}),
  };
}

export function totalLocalHits(counts: LocalSearchCounts): number {
  return counts.favorites + counts.synced + counts.history + counts.notes + counts.ai;
}

export function toLocalSearchResponse(raw: unknown): LocalSearchResponse {
  if (!isRecord(raw)) {
    return {
      query: "",
      counts: { ...EMPTY_COUNTS },
      totals: { ...EMPTY_COUNTS },
      favorites: [],
      synced: [],
      history: [],
      notes: [],
      ai: [],
    };
  }
  const mapList = <T>(list: unknown, parser: (entry: unknown) => T | null): T[] =>
    Array.isArray(list) ? list.map(parser).filter((entry): entry is T => entry !== null) : [];

  return {
    query: typeof raw.query === "string" ? raw.query : "",
    counts: toCounts(raw.counts),
    totals: toCounts(raw.totals),
    favorites: mapList(raw.favorites, toLibraryItem),
    synced: mapList(raw.synced, toSyncedFavoriteItem),
    history: mapList(raw.history, toHistoryView),
    notes: mapList(raw.notes, toLibraryItem),
    ai: mapList(raw.ai, toAiSummaryItem),
  };
}

export interface LocalSearchQueryParams {
  q: string;
  exclude?: string;
  scope?: LocalSearchScope;
  platform?: PlatformSlug | null;
  limit?: number;
}

export async function fetchLocalSearch(
  params: LocalSearchQueryParams,
  signal?: AbortSignal,
): Promise<LocalSearchResponse> {
  const { data } = await axios.get("/api/local-search", {
    params: {
      q: params.q,
      ...(params.exclude?.trim() ? { exclude: params.exclude.trim() } : {}),
      ...(params.scope && params.scope !== "all" ? { scope: params.scope } : {}),
      ...(params.platform ? { platform: params.platform } : {}),
      ...(params.limit ? { limit: params.limit } : {}),
    },
    signal,
  });
  return toLocalSearchResponse(data);
}
