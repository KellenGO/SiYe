import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import type { PlatformSlug } from "@/types/search";
import type { AiSelectedPost } from "@/lib/aiSelection";
import {
  cancelAiRun,
  deleteAiConversation,
  extractAiError,
  fetchAiConfig,
  getAiConversation,
  getAiRun,
  listActiveAiRuns,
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
  const [historyQuery, setHistoryQuery] = useState("");
  useEffect(() => {
    const timer = window.setTimeout(() => setHistoryQuery(searchQuery.trim()), searchQuery.trim() ? 220 : 0);
    return () => window.clearTimeout(timer);
  }, [searchQuery]);
  const [activeConv, setActiveConv] = useState<AiConversation | null>(null);
  const [loadingConv, setLoadingConv] = useState(false);
  const [runsByConv, setRunsByConv] = useState<Record<string, AiRunSnapshot>>({});
  const [error, setError] = useState("");

  const currentConvIdRef = useRef<string | null>(initialConvId);
  currentConvIdRef.current = initialConvId;
  const runsByConvRef = useRef<Record<string, AiRunSnapshot>>(runsByConv);
  runsByConvRef.current = runsByConv;
  const streamsRef = useRef<Map<string, AbortController>>(new Map());

  const conversationsQuery = useQuery({
    queryKey: [...AI_CONVERSATIONS_QUERY_KEY, historyQuery],
    queryFn: () => listAiConversations(historyQuery),
    staleTime: 10_000,
  });

  const refreshConversations = useCallback(() => {
    void queryClient.invalidateQueries({ queryKey: AI_CONVERSATIONS_QUERY_KEY });
  }, [queryClient]);

  useEffect(() => {
    let cancelled = false;
    if (!initialConvId) {
      setActiveConv(null);
      setLoadingConv(false);
      setError("");
      return;
    }
    setLoadingConv(true);
    setError("");
    void getAiConversation(initialConvId)
      .then((conv) => {
        if (!cancelled && currentConvIdRef.current === initialConvId) {
          // A terminal stream snapshot can finish reloading before the initial GET returns.
          setActiveConv((current) => {
            if (current?.id !== conv.id) return conv;
            if (current.turns.length > conv.turns.length) return current;
            const latest = current.turns[current.turns.length - 1];
            const incoming = conv.turns[conv.turns.length - 1];
            return latest && latest.id === incoming?.id && latest.status !== "running"
              && incoming.status === "running" ? current : conv;
          });
        }
      })
      .catch((err) => {
        if (!cancelled && currentConvIdRef.current === initialConvId) {
          setError(extractAiError(err, "无法加载对话记录"));
        }
      })
      .finally(() => {
        if (!cancelled && currentConvIdRef.current === initialConvId) {
          setLoadingConv(false);
        }
      });
    return () => {
      cancelled = true;
    };
  }, [initialConvId]);

  const attachToRun = useCallback(
    async (run: AiRunSnapshot) => {
      const existingAbort = streamsRef.current.get(run.run_id);
      if (existingAbort && !existingAbort.signal.aborted) {
        setRunsByConv((prev) => (prev[run.conversation_id] ? prev : { ...prev, [run.conversation_id]: run }));
        return;
      }

      const abort = new AbortController();
      streamsRef.current.set(run.run_id, abort);
      setRunsByConv((prev) => ({ ...prev, [run.conversation_id]: run }));

      const updateTargetRun = (updater: (cur: AiRunSnapshot) => AiRunSnapshot) => {
        setRunsByConv((prev) => {
          const cur = prev[run.conversation_id];
          if (!cur || cur.run_id !== run.run_id) return prev;
          return { ...prev, [run.conversation_id]: updater(cur) };
        });
      };

      let reachedEnd = false;
      const finishRun = async (finalRun: AiRunSnapshot) => {
        if (reachedEnd || abort.signal.aborted) return;
        reachedEnd = true;
        updateTargetRun(() => finalRun);
        try {
          refreshConversations();
          if (currentConvIdRef.current === finalRun.conversation_id) {
            if (finalRun.error) setError(finalRun.error);
            const conv = await getAiConversation(finalRun.conversation_id);
            const currentRun = runsByConvRef.current[finalRun.conversation_id];
            if (!abort.signal.aborted && currentConvIdRef.current === finalRun.conversation_id
                && (!currentRun || currentRun.run_id === finalRun.run_id)) {
              setActiveConv(conv);
            }
          }
          if (abort.signal.aborted) return;
          setRunsByConv((prev) => {
            const cur = prev[finalRun.conversation_id];
            if (!cur || cur.run_id !== finalRun.run_id) return prev;
            const rest = { ...prev };
            delete rest[finalRun.conversation_id];
            return rest;
          });
        } catch {
          // The final snapshot stays visible until the conversation can be reloaded.
        } finally {
          streamsRef.current.delete(finalRun.run_id);
        }
      };

      try {
        await streamAiRun(
          run.run_id,
          (event) => {
            if (abort.signal.aborted || reachedEnd) return;
            if (event.type === "snapshot") {
              if (event.run.status === "running") updateTargetRun(() => event.run);
              else void finishRun(event.run);
            } else if (event.type === "step") {
              updateTargetRun((prev) => ({ ...prev, steps: event.steps }));
            } else if (event.type === "sources") {
              updateTargetRun((prev) => ({ ...prev, sources: event.sources }));
            } else if (event.type === "delta") {
              updateTargetRun((prev) => ({ ...prev, answer: prev.answer + event.delta }));
            } else if (event.type === "done" || event.type === "cancelled" || event.type === "error") {
              void finishRun(event.run);
            }
          },
          abort.signal,
        );
        if (!reachedEnd && !abort.signal.aborted) throw new Error("回答连接提前结束，请重试");
      } catch (err) {
        if (reachedEnd || abort.signal.aborted) return;
        // Fallback polling if SSE disconnects prematurely
        try {
          let latest = await getAiRun(run.run_id);
          while (latest.status === "running" && !abort.signal.aborted) {
            updateTargetRun(() => latest);
            await new Promise((r) => setTimeout(r, 800));
            if (abort.signal.aborted) return;
            latest = await getAiRun(run.run_id);
          }
          await finishRun(latest);
        } catch (pollErr) {
          if (abort.signal.aborted) return;
          if (currentConvIdRef.current === run.conversation_id) {
            setError(extractAiError(pollErr, extractAiError(err, "连接中断，请重试")));
          }
          streamsRef.current.delete(run.run_id);
          setRunsByConv((prev) => {
            const cur = prev[run.conversation_id];
            if (!cur || cur.run_id !== run.run_id) return prev;
            const rest = { ...prev };
            delete rest[run.conversation_id];
            return rest;
          });
        }
      }
    },
    [refreshConversations],
  );

  // Recover any still-running background sessions when entering AI Mode
  useEffect(() => {
    const activeStreams = streamsRef.current;
    void listActiveAiRuns()
      .then((items) => {
        for (const r of items) {
          void attachToRun(r);
        }
      })
      .catch(() => {});
    return () => {
      for (const ctrl of activeStreams.values()) {
        ctrl.abort();
      }
      activeStreams.clear();
    };
  }, [attachToRun]);

  const ask = useCallback(
    async (question: string, platforms: PlatformSlug[], convId?: string | null,
      selection?: AiSelectedPost[], expandSearch?: boolean): Promise<AiRunSnapshot | null> => {
      setError("");
      try {
        const snapshot = await startAiAsk({
          question,
          platforms,
          conversation_id: convId === undefined ? activeConv?.id ?? null : convId,
          selection,
          expand_search: expandSearch,
        });
        refreshConversations();
        void attachToRun(snapshot);
        return snapshot;
      } catch (err) {
        if (currentConvIdRef.current === convId) setError(extractAiError(err, "无法发起 AI 回答"));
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
        if (conv && currentConvIdRef.current === snapshot.conversation_id) {
          setActiveConv(conv);
        }
        void attachToRun(snapshot);
      } catch (err) {
        setError(extractAiError(err, "重试失败"));
      }
    },
    [attachToRun],
  );

  const stop = useCallback(async () => {
    const convId = currentConvIdRef.current;
    const run = convId ? runsByConvRef.current[convId] : null;
    if (!run) return;
    try {
      await cancelAiRun(run.run_id);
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

  const activeRun = useMemo(
    () => (initialConvId ? runsByConv[initialConvId] ?? null : null),
    [initialConvId, runsByConv],
  );

  const runningConvIds = useMemo(
    () =>
      new Set(
        Object.entries(runsByConv)
          .filter(([, r]) => r.status === "running")
          .map(([id]) => id),
      ),
    [runsByConv],
  );

  return {
    conversations: conversationsQuery.data || [],
    conversationsLoading: conversationsQuery.isLoading || historyQuery !== searchQuery.trim(),
    conversationsFailed: conversationsQuery.isError,
    searchQuery,
    setSearchQuery,
    activeConv: activeConv?.id === initialConvId ? activeConv : null,
    loadingConv,
    activeRun,
    runningConvIds,
    activeRunCount: runningConvIds.size,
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
