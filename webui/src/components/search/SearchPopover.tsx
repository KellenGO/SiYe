import { Clock, X, Trash2 } from "lucide-react";
import { CornerDownLeft } from "lucide-react";
import type { SearchHistoryItem } from "@/lib/searchExperience";
import { useTranslation } from "react-i18next";

interface SearchPopoverProps {
  history: SearchHistoryItem[];
  hintId: string;
  disabled: boolean; // 搜索/取消/重试进行中（浮层内交互禁用）
  onItemClick: (item: SearchHistoryItem) => void;
  onRemove: (index: number) => void;
  onClear: () => void;
}

function formatTime(iso: string, relative: Intl.RelativeTimeFormat, justNow: string): string {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return "";
  const minutes = Math.floor((Date.now() - date.getTime()) / 60000);
  if (minutes < 1) return justNow;
  if (minutes < 60) return relative.format(-minutes, "minute");
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return relative.format(-hours, "hour");
  const days = Math.floor(hours / 24);
  if (days < 30) return relative.format(-days, "day");
  return date.toLocaleDateString(relative.resolvedOptions().locale);
}

/**
 * 最近搜索与输入框连成浮层，展开不改变页面排版。
 * - 点击历史项只填入关键词；
 * - 关闭规则由 lib/searchPopover 的 reducer 驱动（focus_left / search_started / picked）。
 */
export function SearchPopover({
  history,
  hintId,
  disabled,
  onItemClick,
  onRemove,
  onClear,
}: SearchPopoverProps) {
  const { t, i18n } = useTranslation();
  if (history.length === 0) return null;
  const relative = new Intl.RelativeTimeFormat(i18n.resolvedLanguage);
  return (
    <div className="search-popover-card">
      <div className="search-popover-head">
        <span>{t("search.recent")}<span id={hintId} className="search-recent-keys">{t("search.recentKeys")}</span></span>
        <button
          type="button"
          onClick={onClear}
          disabled={disabled}
          className="search-popover-clear"
        >
          <Trash2 className="w-3 h-3" aria-hidden="true" />
          <span>{t("search.clear")}</span>
        </button>
      </div>
      <ul className="search-popover-list">
        {history.map((item, index) => {
          const time = formatTime(item.searchedAt, relative, t("search.justNow"));
          return (
            <li key={`${item.keyword}-${item.searchedAt}-${index}`} className="search-popover-row">
              <button
                type="button"
                disabled={disabled}
                onClick={() => onItemClick(item)}
                title={item.keyword}
                className="search-popover-item"
              >
                <Clock className="w-3.5 h-3.5 search-popover-clock" aria-hidden="true" />
                <span className="search-popover-keyword">{item.keyword}</span>
                {time && <span className="search-popover-time">{time}</span>}
                <CornerDownLeft className="search-popover-enter" aria-hidden="true" />
              </button>
              <button
                type="button"
                aria-label={t("search.deleteHistory", { keyword: item.keyword })}
                onClick={() => onRemove(index)}
                disabled={disabled}
                className="search-popover-remove"
              >
                <X className="w-3.5 h-3.5" />
              </button>
            </li>
          );
        })}
      </ul>
    </div>
  );
}
