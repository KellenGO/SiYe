import { useCallback, useEffect, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import type { PlatformSlug } from "@/types/search";
import {
  cancelAiRun,
  deleteAiConversation,
  extractAiError,
  fetchAiConfig,
  getAiConversation,
  getAiRun,
  listAiConversations,
  retryAiTurn,
  startAiAsk,
  streamAiRun,
  type AiConversation,
  type AiRunSnapshot,
} from "@/lib/aiApi";

export const AI_CONFIG_QUERY_KEY = ["ai-config"] as const;
export const AI_CONVERSATIONS_QUERY_KEY = ["ai-conversations"] as const;

export function useAiConfig() {
  return useQuery({
    queryKey: AI_CONFIG_QUERY_KEY,
    queryFn: fetchAiConfig,
    staleTime: 30_000,
    retry: 1,
  });
}

export function useAiMode(initialConvId: string | null) {
  const queryClient = useQueryClient();
  const [searchQuery, setSearchQuery] = useState("");
  const [activeConv, setActiveConv] = useState<AiConversation | null>(null);
  const [loadingConv, setLoadingConv] = useState(false);
  const [activeRun, setActiveRun] = useState<AiRunSnapshot | null>(null);
  const [error, setError] = useState("");
  const streamAbortRef = useRef<AbortController | null>(null);
  const activeRunIdRef = useRef<string | null>(null);

  const conversationsQuery = useQuery({
    queryKey: [...AI_CONVERSATIONS_QUERY_KEY, searchQuery],
    queryFn: () => listAiConversations(searchQuery),
    staleTime: 10_000,
  });

  const refreshConversations = useCallback(() => {
    void queryClient.invalidateQueries({ queryKey: AI_CONVERSATIONS_QUERY_KEY });
  }, [queryClient]);

  const loadConversation = useCallback(async (convId: string | null) => {
    if (!convId) {
      setActiveConv(null);
      setError("");
      return;
    }
    setLoadingConv(true);
    setError("");
    try {
      const conv = await getAiConversation(convId);
      setActiveConv(conv);
    } catch (err) {
      setError(extractAiError(err, "无法加载对话记录"));
    } finally {
      setLoadingConv(false);
    }
  }, []);

  useEffect(() => {
    // Skip re-fetching if we are actively streaming this exact conversation
    if (activeRun?.status === "running" && activeRun.conversation_id === initialConvId) {
      return;
    }
    void loadConversation(initialConvId);
  }, [initialConvId, loadConversation, activeRun?.status, activeRun?.conversation_id]);

  useEffect(() => {
    return () => {
      streamAbortRef.current?.abort();
    };
  }, []);

  const attachToRun = useCallback(
    async (run: AiRunSnapshot) => {
      streamAbortRef.current?.abort();
      const abort = new AbortController();
      streamAbortRef.current = abort;
      activeRunIdRef.current = run.run_id;
      setActiveRun(run);
      setError("");

      const finishRun = async (finalRun: AiRunSnapshot) => {
        if (activeRunIdRef.current !== finalRun.run_id) return;
        setActiveRun(null);
        activeRunIdRef.current = null;
        refreshConversations();
        try {
          const conv = await getAiConversation(finalRun.conversation_id);
          setActiveConv(conv);
        } catch {
          // Keep visible state if fetch fails momentarily
        }
      };

      try {
        await streamAiRun(
          run.run_id,
          (event) => {
            if (activeRunIdRef.current !== run.run_id) return;
            if (event.type === "snapshot") {
              setActiveRun(event.run);
            } else if (event.type === "step") {
              setActiveRun((prev) => (prev ? { ...prev, steps: event.steps } : prev));
            } else if (event.type === "sources") {
              setActiveRun((prev) => (prev ? { ...prev, sources: event.sources } : prev));
            } else if (event.type === "delta") {
              setActiveRun((prev) => (prev ? { ...prev, answer: prev.answer + event.delta } : prev));
            } else if (event.type === "done" || event.type === "cancelled" || event.type === "error") {
              if (event.type === "error") setError(event.message);
              void finishRun(event.run);
            }
          },
          abort.signal,
        );
      } catch (err) {
        if (abort.signal.aborted) return;
        // Fallback polling if SSE disconnects prematurely
        try {
          let latest = await getAiRun(run.run_id);
          while (latest.status === "running" && !abort.signal.aborted) {
            setActiveRun(latest);
            await new Promise((r) => setTimeout(r, 800));
            latest = await getAiRun(run.run_id);
          }
          if (latest.status === "failed" && latest.error) setError(latest.error);
          await finishRun(latest);
        } catch (pollErr) {
          setError(extractAiError(pollErr, extractAiError(err, "连接中断，请重试")));
          setActiveRun(null);
          activeRunIdRef.current = null;
        }
      }
    },
    [refreshConversations],
  );

  const ask = useCallback(
    async (question: string, platforms: PlatformSlug[], convId?: string | null): Promise<AiRunSnapshot | null> => {
      setError("");
      try {
        const snapshot = await startAiAsk({
          question,
          platforms,
          conversation_id: convId ?? activeConv?.id ?? null,
        });
        const conv = await getAiConversation(snapshot.conversation_id).catch(() => null);
        if (conv) setActiveConv(conv);
        refreshConversations();
        void attachToRun(snapshot);
        return snapshot;
      } catch (err) {
        setError(extractAiError(err, "无法发起 AI 回答"));
        return null;
      }
    },
    [activeConv?.id, attachToRun, refreshConversations],
  );

  const retry = useCallback(
    async (convId: string, turnId: string) => {
      setError("");
      try {
        const snapshot = await retryAiTurn(convId, turnId);
        const conv = await getAiConversation(snapshot.conversation_id).catch(() => null);
        if (conv) setActiveConv(conv);
        void attachToRun(snapshot);
      } catch (err) {
        setError(extractAiError(err, "重试失败"));
      }
    },
    [attachToRun],
  );

  const stop = useCallback(async () => {
    const id = activeRunIdRef.current;
    if (!id) return;
    try {
      await cancelAiRun(id);
    } catch {
      // ignore
    }
  }, []);

  const removeConversation = useCallback(
    async (convId: string) => {
      await deleteAiConversation(convId);
      if (activeConv?.id === convId) {
        setActiveConv(null);
      }
      refreshConversations();
    },
    [activeConv?.id, refreshConversations],
  );

  return {
    conversations: conversationsQuery.data || [],
    conversationsLoading: conversationsQuery.isLoading,
    searchQuery,
    setSearchQuery,
    activeConv,
    loadingConv,
    activeRun,
    isRunning: activeRun?.status === "running",
    error,
    setError,
    ask,
    retry,
    stop,
    removeConversation,
    refreshConversations,
  };
}
