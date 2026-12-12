import axios from "axios";
import type { PlatformSlug, UnifiedSearchResult } from "@/types/search";
import type { AiSelectedPost, AiSelectionLabel } from "./aiSelection.js";

export interface AiProfilePublic {
  id: string;
  vision_enabled?: boolean;
  name: string;
  base_url: string;
  model: string;
  reasoning_effort: "" | "low" | "medium" | "high";
  has_key: boolean;
  key_mask: string;
  is_active: boolean;
  updated_at?: string;
}

export interface AiConfigPublic {
  base_url: string;
  model: string;
  reasoning_effort: "" | "low" | "medium" | "high";
  has_key: boolean;
  key_mask: string;
  configured: boolean;
  active_id?: string | null;
  active_name?: string;
  profiles?: AiProfilePublic[];
}

export interface AiConfigPayload {
  base_url: string;
  vision_enabled?: boolean;
  model: string;
  api_key?: string;
  reasoning_effort?: string;
  name?: string;
  profile_id?: string;
}

export interface AiTestResult {
  ok: boolean;
  model: string;
  latency_ms: number;
}

export interface AiStep {
  key: string;
  label: string;
  status: "running" | "completed" | "failed" | "cancelled";
  detail?: string;
}

export interface AiSource {
  ref: string;
  platform: PlatformSlug;
  content_id: string;
  content_type: string;
  title: string;
  author: string;
  url: string;
  snippet: string;
  cover_url?: string | null;
  metrics?: Record<string, number>;
  read_sections?: string[];
  excerpt?: string;
  excerpt_section?: string | null;
  media_excerpts?: Record<string, string>;
  comment_count?: number;
  comment_previews?: string[];
  comment_reply_indexes?: number[];
  result: UnifiedSearchResult;
}

export interface AiTurn {
  scope?: "search" | "selection" | "expanded";
  id: string;
  question: string;
  platforms: PlatformSlug[];
  status: "running" | "completed" | "failed" | "cancelled";
  queries: string[];
  steps: AiStep[];
  source_refs: string[];
  overlap_groups?: string[][];
  answer: string;
  followups: string[];
  error?: string | null;
  created_at: string;
  completed_at?: string | null;
}

export interface AiConversationSummary {
  id: string;
  match?: { turn_id: string; field: "question" | "answer"; preview: string };
  title: string;
  platforms: PlatformSlug[];
  turn_count: number;
  source_count: number;
  created_at: string;
  updated_at: string;
}

export interface AiConversation {
  selection?: AiSelectionLabel[];
  id: string;
  title: string;
  platforms: PlatformSlug[];
  created_at: string;
  updated_at: string;
  sources: AiSource[];
  turns: AiTurn[];
}

export interface AiRunSnapshot {
  scope?: AiTurn["scope"];
  overlap_groups?: string[][];
  run_id: string;
  conversation_id: string;
  turn_id: string;
  question: string;
  platforms: PlatformSlug[];
  status: "running" | "completed" | "failed" | "cancelled";
  queries: string[];
  steps: AiStep[];
  sources: AiSource[];
  answer: string;
  followups: string[];
  error?: string | null;
  created_at: string;
  completed_at?: string | null;
}

export type AiStreamEvent =
  | { type: "snapshot"; run: AiRunSnapshot }
  | { type: "step"; step: AiStep; steps: AiStep[] }
  | { type: "sources"; sources: AiSource[]; progress?: string }
  | { type: "delta"; delta: string }
  | { type: "done"; run: AiRunSnapshot }
  | { type: "cancelled"; run: AiRunSnapshot }
  | { type: "error"; message: string; run: AiRunSnapshot };

export function extractAiError(error: unknown, fallback = "操作失败，请稍后重试"): string {
  const err = error as { response?: { data?: { detail?: unknown } }; message?: string };
  const detail = err?.response?.data?.detail;
  if (typeof detail === "string" && detail.trim()) return detail;
  if (Array.isArray(detail)) {
    const joined = detail.map((row: { msg?: string }) => row?.msg || "").filter(Boolean).join("；");
    if (joined) return joined;
  }
  return err?.message || fallback;
}

export async function fetchAiConfig(): Promise<AiConfigPublic> {
  const { data } = await axios.get<AiConfigPublic>("/api/ai/config");
  return data;
}

export async function saveAiConfig(payload: AiConfigPayload): Promise<AiConfigPublic> {
  const { data } = await axios.put<AiConfigPublic>("/api/ai/config", payload);
  return data;
}

export async function clearAiConfig(): Promise<AiConfigPublic> {
  const { data } = await axios.delete<AiConfigPublic>("/api/ai/config");
  return data;
}

export async function testAiConfig(payload: AiConfigPayload): Promise<AiTestResult> {
  const { data } = await axios.post<AiTestResult>("/api/ai/config/test", payload);
  return data;
}

export async function createAiProfile(payload: AiConfigPayload): Promise<AiConfigPublic> {
  const { data } = await axios.post<AiConfigPublic>("/api/ai/config/profiles", payload);
  return data;
}

export async function updateAiProfile(profileId: string, payload: AiConfigPayload): Promise<AiConfigPublic> {
  const { data } = await axios.put<AiConfigPublic>(`/api/ai/config/profiles/${encodeURIComponent(profileId)}`, payload);
  return data;
}

export async function activateAiProfile(profileId: string): Promise<AiConfigPublic> {
  const { data } = await axios.post<AiConfigPublic>(`/api/ai/config/profiles/${encodeURIComponent(profileId)}/activate`);
  return data;
}

export async function testSavedAiProfile(profileId: string): Promise<AiTestResult> {
  const { data } = await axios.post<AiTestResult>(`/api/ai/config/profiles/${encodeURIComponent(profileId)}/test`);
  return data;
}

export async function deleteAiProfile(profileId: string): Promise<AiConfigPublic> {
  const { data } = await axios.delete<AiConfigPublic>(`/api/ai/config/profiles/${encodeURIComponent(profileId)}`);
  return data;
}

export async function listAiConversations(query = ""): Promise<AiConversationSummary[]> {
  const { data } = await axios.get<{ items: AiConversationSummary[] }>("/api/ai/conversations", {
    params: query ? { q: query } : undefined,
  });
  return data.items || [];
}

export async function getAiConversation(convId: string): Promise<AiConversation> {
  const { data } = await axios.get<AiConversation>(`/api/ai/conversations/${encodeURIComponent(convId)}`);
  return data;
}

export async function deleteAiConversation(convId: string): Promise<void> {
  await axios.delete(`/api/ai/conversations/${encodeURIComponent(convId)}`);
}

export async function startAiAsk(params: {
  question: string;
  platforms: PlatformSlug[];
  conversation_id?: string | null;
  selection?: AiSelectedPost[];
  expand_search?: boolean;
}): Promise<AiRunSnapshot> {
  const { data } = await axios.post<AiRunSnapshot>("/api/ai/ask", {
    question: params.question,
    platforms: params.platforms,
    conversation_id: params.conversation_id || undefined,
    selection: params.selection,
    expand_search: params.expand_search || undefined,
  });
  return data;
}

export async function listActiveAiRuns(): Promise<AiRunSnapshot[]> {
  const { data } = await axios.get<{ items: AiRunSnapshot[] }>("/api/ai/runs");
  return data.items || [];
}

export async function getAiRun(runId: string): Promise<AiRunSnapshot> {
  const { data } = await axios.get<AiRunSnapshot>(`/api/ai/runs/${encodeURIComponent(runId)}`);
  return data;
}

export async function cancelAiRun(runId: string): Promise<void> {
  await axios.post(`/api/ai/runs/${encodeURIComponent(runId)}/cancel`);
}

export async function retryAiTurn(convId: string, turnId: string): Promise<AiRunSnapshot> {
  const { data } = await axios.post<AiRunSnapshot>(
    `/api/ai/conversations/${encodeURIComponent(convId)}/turns/${encodeURIComponent(turnId)}/retry`,
  );
  return data;
}

export async function streamAiRun(
  runId: string,
  onEvent: (event: AiStreamEvent) => void,
  signal?: AbortSignal,
): Promise<void> {
  const url = `/api/ai/runs/${encodeURIComponent(runId)}/stream`;
  const response = await fetch(url, {
    headers: { Accept: "text/event-stream" },
    signal,
  });
  if (!response.ok || !response.body) {
    throw new Error(`Stream unavailable (${response.status})`);
  }
  const reader = response.body.getReader();
  const decoder = new TextDecoder("utf-8");
  let buffer = "";

  const processLine = (line: string) => {
    const trimmed = line.trim();
    if (!trimmed.startsWith("data:")) return;
    const raw = trimmed.slice(5).trim();
    if (!raw) return;
    try {
      const parsed = JSON.parse(raw) as AiStreamEvent;
      onEvent(parsed);
    } catch {
      // Ignore malformed heartbeat chunks
    }
  };

  while (true) {
    const { value, done } = await reader.read();
    if (done) break;
    buffer += decoder.decode(value, { stream: true });
    let newlineIdx = buffer.indexOf("\n");
    while (newlineIdx !== -1) {
      const line = buffer.slice(0, newlineIdx);
      buffer = buffer.slice(newlineIdx + 1);
      processLine(line);
      newlineIdx = buffer.indexOf("\n");
    }
  }
  if (buffer.trim()) {
    processLine(buffer);
  }
}
