import { useCallback, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "sonner";
import type { SearchJobResponse } from "@/types/search";
import {
  createTrack, readTracks, refreshTrack, trackKey, TRACKS_KEY, writeTracks,
  type SearchTrack, type TrackScope,
} from "@/lib/trackedSearch";

type Replay = { id: string; jobId: string; baseline: string };
const REPLAY_KEY = TRACKS_KEY + "_replay";

function readReplay(): Replay | null {
  try {
    const saved = JSON.parse(sessionStorage.getItem(REPLAY_KEY) ?? "null");
    return typeof saved?.id === "string" && typeof saved.jobId === "string" && typeof saved.baseline === "string"
      ? saved : null;
  } catch { return null; }
}

export function useSearchTracks(job: SearchJobResponse | null, blocked: boolean) {
  const { t } = useTranslation();
  const [tracks, setTracks] = useState<SearchTrack[]>([]);
  const [replay, setReplay] = useState(readReplay);
  const [newOnly, setNewOnly] = useState(false);
  const [removing, setRemoving] = useState<SearchTrack | null>(null);
  const processed = useRef<string | null>(null);

  // Re-read before each mutation so a different window's additions aren't discarded.
  const update = useCallback((change?: (current: SearchTrack[]) => SearchTrack[]) => {
    try {
      const current = readTracks(localStorage);
      const next = change ? change(current) : current;
      if (next !== current) writeTracks(localStorage, next);
      setTracks(next);
      return next !== current;
    } catch {
      toast.error(t("tracking.storageError"), { id: "tracking-storage" });
      return false;
    }
  }, [t]);

  useEffect(() => {
    update();
    const sync = (event: StorageEvent) => {
      if (!event.key || event.key === TRACKS_KEY) update();
    };
    window.addEventListener("storage", sync);
    return () => window.removeEventListener("storage", sync);
  }, [update]);

  function startReplay(track: SearchTrack, jobId: string) {
    const next = { id: track.id, jobId, baseline: track.lastJob };
    try { sessionStorage.setItem(REPLAY_KEY, JSON.stringify(next)); } catch { /* Keep it for this page. */ }
    setReplay(next);
    setNewOnly(false);
  }

  useEffect(() => {
    if (blocked || !job || !replay || job.job_id !== replay.jobId || job.hydration_status === "running"
        || !["completed", "partial"].includes(job.overall) || processed.current === replay.jobId) return;
    processed.current = replay.jobId;
    update(current => {
      const track = current.find(item => item.id === replay.id);
      if (!track || track.lastJob !== replay.baseline) return current;
      const next = refreshTrack(track, job, replay.jobId, Date.now());
      return next === track ? current : [next, ...current.filter(item => item.id !== track.id)];
    });
  }, [job, blocked, replay, update]);

  function toggle(scope: TrackScope, existing?: SearchTrack) {
    if (existing) { setRemoving(existing); return; }
    if (blocked || !job) return;
    const saved = update(current => {
      if (current.some(item => trackKey(item) === trackKey(scope))) return current;
      return [createTrack(scope, job, crypto.randomUUID(), Date.now()), ...current];
    });
    if (saved) toast.success(t("tracking.saved"));
  }

  function remove() {
    update(current => current.filter(track => track.id !== removing?.id));
    setRemoving(null);
  }

  const active = replay && replay.jobId === job?.job_id ? tracks.find(item => item.id === replay.id) : undefined;
  const delta = active?.lastJob === replay?.jobId ? active : undefined;
  return { tracks, toggle, startReplay, active, delta, newOnly, setNewOnly, removing, setRemoving, remove };
}
