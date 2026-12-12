import type { UnifiedSearchResult } from "../types/search.js";
import { supportsReading } from "./reading.js";
import { resultKey, resultSources } from "./resultTools.js";

export const MAX_AI_SELECTION = 10;
export type AiSelectedPost = Pick<UnifiedSearchResult,
  "platform" | "content_id" | "content_type" | "url" | "title" | "snippet" | "author" |
  "published_at" | "cover_url" | "metrics" | "duration_seconds"> & {
    discovery_group?: "previous" | "fresh";
  };
export type AiSelectionLabel = Pick<AiSelectedPost, "platform" | "content_id" | "title" | "discovery_group">;
export type AiSelectionDraft = { posts: AiSelectedPost[]; question: string; comparisonPrompt?: string };

export function canReadSelection(post: AiSelectedPost): boolean {
  if (post.platform === "zhihu" && post.content_type === "zvideo") {
    return /^\d{1,30}$/.test(post.content_id)
      && post.url.split("?")[0].replace(/\/$/, "") === "https://www.zhihu.com/zvideo/" + post.content_id;
  }
  return supportsReading(post);
}

/** Only explicitly checked versions. Never fall back to all filtered rows as export does. */
export function selectionPosts(selected: readonly UnifiedSearchResult[]): AiSelectedPost[] {
  const seen = new Set<string>();
  return selected.flatMap(resultSources).flatMap(item => {
    const key = resultKey(item);
    if (seen.has(key)) return [];
    seen.add(key);
    return [{
      platform: item.platform, content_id: item.content_id, content_type: item.content_type,
      title: (item.title || item.question?.title || "").slice(0, 512),
      author: item.author?.slice(0, 200) ?? null, published_at: item.published_at,
      url: item.url, cover_url: item.cover_url, snippet: item.snippet?.slice(0, 4000),
      duration_seconds: item.duration_seconds, metrics: item.metrics,
    }];
  });
}
