import { useEffect, useState } from "react";
import { Loader2, RotateCcw } from "lucide-react";
import { useTranslation } from "react-i18next";
import type { PlatformSlug, PlatformStatus as PStatus, SearchJobResponse } from "@/types/search";
import { PLATFORM_LABELS, PLATFORM_COLORS } from "@/types/search";
import { cooldownSeconds, freshnessLine, statusLine } from "@/lib/statusDisplay";
import { failureCodeFor } from "@/lib/failureCodes";
import { PLATFORM_SLUGS } from "@/lib/platformMeta";

const PLATFORM_ORDER = PLATFORM_SLUGS;

interface PlatformStatusProps {
  response: SearchJobResponse | undefined;
  onRetry?: (platform: PlatformSlug) => void;
  onNavigateAccounts?: () => void;
  retryingPlatform?: PlatformSlug | null;
  retryDisabled?: boolean;
}

const RETRYABLE_STATUSES: PStatus[] = ["failed", "timed_out", "rate_limited", "login_required"];

export function PlatformStatus({ response, onRetry, onNavigateAccounts, retryingPlatform, retryDisabled }: PlatformStatusProps) {
  const { t } = useTranslation();
  const [nowMs, setNowMs] = useState(Date.now);
  const deadline = Math.max(0, ...Object.values(response?.platforms || {})
    .map((info) => Date.parse(info.cooldown_until || "") || 0));

  useEffect(() => {
    setNowMs(Date.now());
    if (deadline <= Date.now()) return;
    const timer = window.setInterval(() => {
      setNowMs(Date.now());
      if (deadline <= Date.now()) window.clearInterval(timer);
    }, 1000);
    return () => window.clearInterval(timer);
  }, [deadline]);

  if (!response) return null;

  const reasons: Partial<Record<PStatus, string>> = {
    failed: t("search.reasonFailed"),
    timed_out: t("search.reasonTimedOut"),
    rate_limited: t("search.reasonRateLimited"),
    login_required: t("search.reasonLoginRequired"),
    empty: t("search.reasonEmpty"),
  };
  const rows = PLATFORM_ORDER.map((platform) => {
    const info = response.platforms[platform];
    if (!info) return null;
    const status = info.status;
    const remaining = cooldownSeconds(info.cooldown_until, nowMs);
    const isRetrying = retryingPlatform === platform;
    if (status === "succeeded" && response.overall !== "running" && remaining <= 0 && !isRetrying) return null;

    // 状态条只给短原因和稳定错误码。平台提供的安全摘要留在悬停提示中。
    const code = reasons[status] && failureCodeFor(status);
    const statusText = reasons[status] || statusLine(status, info);
    const detail = info.error_summary || statusText;
    const freshness = freshnessLine(info);
    const retryable = Boolean(onRetry && RETRYABLE_STATUSES.includes(status));

    return (
      <span key={platform} className="progress-item" title={[detail, freshness].filter(Boolean).join(" · ")}>
        <i className="pd" style={{ backgroundColor: PLATFORM_COLORS[platform] }} aria-hidden="true" />
        {PLATFORM_LABELS[platform]}
        <small>{remaining > 0 ? t("search.cooldown", { count: remaining }) : statusText}{code && ` · ${code}`}</small>
        {status === "login_required" && onNavigateAccounts && (
          <button type="button" className="text-link" onClick={onNavigateAccounts}>{t("search.goAccounts")}</button>
        )}
        {isRetrying ? (
          <span className="text-link"><Loader2 className="spinner" />{t("search.retrying")}</span>
        ) : retryable ? (
          <button
            type="button"
            disabled={retryDisabled || remaining > 0}
            aria-label={t("search.retryPlatform", { platform: PLATFORM_LABELS[platform] })}
            onClick={() => onRetry?.(platform)}
            className="text-link"
          >
            <RotateCcw />{t("search.retry")}
          </button>
        ) : null}
      </span>
    );
  });
  return rows.some(Boolean) ? <div className="progress-strip" role="group" aria-label={t("search.progress")}>{rows}</div> : null;
}
