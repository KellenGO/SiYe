import type { PlatformSlug, UnifiedSearchResult } from "../types/search.js";
import { DEFAULT_FILTERS, filterResultGroups, type FilterMetadata, type ResultFilters } from "./resultTools.js";
import { groupZhihuQuestions } from "./zhihuQuestions.js";

export function activeFilterKeys(filters: ResultFilters): (keyof ResultFilters)[] {
  const keys: (keyof ResultFilters)[] = [];
  if (filters.exclude?.trim()) keys.push("exclude");
  if (filters.days) keys.push("days");
  if (filters.contentType !== "all") keys.push("contentType");
  if (filters.discussion) keys.push("discussion");
  if (filters.annotated) keys.push("annotated");
  if (filters.revisited) keys.push("revisited");
  if (filters.query.trim()) keys.push("query");
  return keys;
}

export function withoutFilter(filters: ResultFilters, key: keyof ResultFilters): ResultFilters {
  return { ...filters, [key]: DEFAULT_FILTERS[key] };
}

type Tab = "all" | PlatformSlug;
interface Suggestion {
  key: keyof ResultFilters | "platform" | "reset" | "resetAll";
  count: number;
  filters: ResultFilters;
  tab: Tab;
}

/** 仅在列表为空时试算。优先保留检索词和当前平台，最多提供两个有结果的选择。 */
export function suggestFilterChanges(
  results: UnifiedSearchResult[], filters: ResultFilters, tab: Tab, now: number,
  metadata: ReadonlyMap<string, FilterMetadata> | undefined, groupQuestions: boolean,
  allPlatformsCount: number,
): Suggestion[] {
  if (tab !== "all" && allPlatformsCount) {
    return [{ key: "platform", count: allPlatformsCount, filters, tab: "all" }];
  }
  const countMatches = (candidate: ResultFilters, platform: Tab) => {
    const matches = filterResultGroups(results, candidate, now, platform, metadata);
    return groupQuestions ? groupZhihuQuestions(matches).length : matches.length;
  };
  const suggestions: Suggestion[] = [];
  for (const key of activeFilterKeys(filters)) {
    const next = withoutFilter(filters, key);
    const count = countMatches(next, tab);
    if (count) suggestions.push({ key, count, filters: next, tab });
    if (suggestions.length === 2) break;
  }
  if (suggestions.length) return suggestions;
  const count = countMatches(DEFAULT_FILTERS, tab);
  if (count) return [{ key: "reset", count, filters: DEFAULT_FILTERS, tab }];
  if (tab === "all") return [];
  const total = countMatches(DEFAULT_FILTERS, "all");
  return total ? [{ key: "resetAll", count: total, filters: DEFAULT_FILTERS, tab: "all" }] : [];
}
