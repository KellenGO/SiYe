import { useContext, useState } from "react";
import { Check, ChevronRight, ListFilter, RefreshCw, ScanSearch, Sparkles, Trash2 } from "lucide-react";
import { useTranslation } from "react-i18next";
import { PLATFORM_LABELS, type PlatformSlug, type SearchJobResponse } from "@/types/search";
import { PLATFORM_SLUGS } from "@/lib/platformMeta";
import { resultKey, safeContentUrl, type ResultFilters } from "@/lib/resultTools";
import { comparisonPosts, trackKey, type SearchTrack, type TrackScope } from "@/lib/trackedSearch";
import { SelectionContext } from "@/components/ai/SelectionContext";
import type { useSearchTracks } from "@/hooks/useSearchTracks";

type Tracking = ReturnType<typeof useSearchTracks>;

function CompareChecks({ track }: { track: SearchTrack }) {
  const { t } = useTranslation();
  const askSelection = useContext(SelectionContext);
  const posts = comparisonPosts(track);
  if (!askSelection || !posts.length) return null;
  const question = t("tracking.prompt", { keyword: track.keyword });
  return <button className="btn small track-compare" type="button" title={t("tracking.compareHint")}
    onClick={() => askSelection({ question, posts, comparisonPrompt: question })}>
    <Sparkles aria-hidden="true" />{t("tracking.compare")}
  </button>;
}

export function TrackAction({ tracking, job, sort, filters, platform, disabled }: {
  tracking: Tracking;
  job: SearchJobResponse;
  sort: TrackScope["sort"];
  filters: ResultFilters;
  platform: PlatformSlug | "all";
  disabled: boolean;
}) {
  const { t } = useTranslation();
  const platforms = PLATFORM_SLUGS.filter(p => job.platforms[p] && (platform === "all" || p === platform));
  if (!platforms.length) return null;
  const scope = { keyword: job.keyword, platforms, filters, sort };
  const key = trackKey(scope);
  const match = tracking.tracks.find(item => trackKey(item) === key);
  const canSave = platforms.some(p => ["succeeded", "empty"].includes(job.platforms[p].status));
  return (
    <button className="btn small track-action" type="button" aria-pressed={!!match}
      title={t(disabled ? "search.trackWait" : match ? "tracking.remove" : "tracking.hint")} disabled={disabled || !canSave}
      onClick={() => tracking.toggle(scope, match)}>
      {match ? <Check aria-hidden="true" /> : <ScanSearch aria-hidden="true" />}
      {t(match ? "tracking.tracked" : "tracking.track")}
    </button>
  );
}

export function TrackedSearchShelf({ tracking, busy, onRefresh }: {
  tracking: Tracking; busy: boolean; onRefresh: (item: SearchTrack) => void;
}) {
  const { t, i18n } = useTranslation();
  const [expanded, setExpanded] = useState(false);
  if (!tracking.tracks.length) return null;
  const tracks = expanded ? tracking.tracks : tracking.tracks.slice(0, 3);
  return (
    <section className="track-shelf" aria-labelledby="track-heading">
      <header>
        <h2 id="track-heading"><ScanSearch size={17} aria-hidden="true" />{t("tracking.title")} <span>{tracking.tracks.length}</span></h2>
        <span>{t("tracking.manual")}</span>
      </header>
      {tracks.map(track => {
        const { filters } = track;
        const date = new Date(track.checkedAt).toLocaleString(i18n.language, {
          year: "numeric", month: "short", day: "numeric", hour: "2-digit", minute: "2-digit",
        });
        const platforms = track.platforms.map(p => PLATFORM_LABELS[p]).join(" / ");
        const scope = [
          filters.query.trim() && t("tracking.include", { words: filters.query }),
          filters.exclude?.trim() && t("tracking.exclude", { words: filters.exclude }),
          filters.contentType !== "all" && t(`search.filter.${filters.contentType}`),
          filters.days > 0 && t("search.filter.days", { count: filters.days }),
          filters.discussion && t("search.filter.comments"),
          t(`tracking.${track.sort}`),
        ].filter(Boolean).join(" · ");
        return (
          <div key={track.id} className="track-row">
            <details>
              <summary>
                <ChevronRight size={14} aria-hidden="true" />
                <span>
                  <strong>{track.keyword}</strong>
                  {track.fresh.length > 0 && <b>{t("tracking.new", { count: track.fresh.length })}</b>}
                  <small>{platforms} · {t("tracking.checked", { date })}{track.incomplete && ` · ${t("tracking.partial")}`}</small>
                </span>
              </summary>
              <p>{scope}</p>
              {track.fresh.length > 0 && <ul>
                {track.fresh.map(item => {
                  const url = safeContentUrl(item.url);
                  const title = item.title || item.snippet || item.content_id;
                  return <li key={resultKey(item)}><span>{PLATFORM_LABELS[item.platform]}</span>
                    {url ? <a href={url} target="_blank" rel="noopener noreferrer">{title}</a> : title}
                  </li>;
                })}
              </ul>}
              <button type="button" className="text-link danger-link" onClick={() => tracking.setRemoving(track)}>
                <Trash2 aria-hidden="true" />{t("tracking.remove")}
              </button>
            </details>
            <div className="track-controls">
              <CompareChecks track={track} />
              <button className="btn small" type="button" disabled={busy} onClick={() => onRefresh(track)}>
                <RefreshCw aria-hidden="true" />{t("tracking.refresh")}
              </button>
            </div>
          </div>
        );
      })}
      {tracking.tracks.length > 3 && <button className="text-link" type="button" aria-expanded={expanded}
        onClick={() => setExpanded(!expanded)}>
        {expanded ? t("tracking.collapse") : t("tracking.showAll", { count: tracking.tracks.length })}
      </button>}
    </section>
  );
}

export function TrackDelta({ tracking }: { tracking: Tracking }) {
  const { t } = useTranslation();
  const track = tracking.delta;
  if (!track) return null;
  return (
    <div className="track-delta">
      <span role="status">{t("tracking.new", { count: track.fresh.length })}
        {track.incomplete && ` · ${t("tracking.partial")}`}</span>
      {track.fresh.length > 0 && (
        <button type="button" className="btn small" aria-pressed={tracking.newOnly}
          onClick={() => tracking.setNewOnly(!tracking.newOnly)}>
          <ListFilter aria-hidden="true" />
          {t(tracking.newOnly ? "tracking.full" : "tracking.onlyNew")}
        </button>
      )}
      <CompareChecks track={track} />
    </div>
  );
}
