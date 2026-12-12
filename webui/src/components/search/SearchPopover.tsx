import { Clock, X, Trash2 } from "lucide-react";
import type { SearchHistoryItem } from "@/lib/searchExperience";
import { useTranslation } from "react-i18next";

interface SearchPopoverProps {
  history: SearchHistoryItem[];
  disabled: boolean; // 搜索/取消/重试进行中（浮层内交互禁用）
  onItemClick: (item: SearchHistoryItem) => void;
  onRemove: (index: number) => void;
  onClear: () => void;
}

function formatTime(iso: string): string {
  try {
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return "";
    const diff = Date.now() - d.getTime();
    const minutes = Math.floor(diff / 60000);
    if (minutes < 1) return "刚刚";
    if (minutes < 60) return `${minutes}分钟前`;
    const hours = Math.floor(minutes / 60);
    if (hours < 24) return `${hours}小时前`;
    const days = Math.floor(hours / 24);
    if (days < 30) return `${days}天前`;
    return d.toLocaleDateString("zh-CN");
  } catch {
    return "";
  }
}

/**
 * 搜索下拉浮层：与外层搜索框同宽、无缝衔接。
 * - 点击历史项只填入关键词；
 * - 关闭规则由 lib/searchPopover 的 reducer 驱动（focus_left / search_started / picked）。
 */
export function SearchPopover({
  history,
  disabled,
  onItemClick,
  onRemove,
  onClear,
}: SearchPopoverProps) {
  const { t } = useTranslation();
  if (history.length === 0) return null;
  return (
    <div className="search-popover-card">
      <div className="search-popover-divider" aria-hidden="true" />
      <div className="search-popover-head">
        <span>{t("search.recent")}</span>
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
          const time = formatTime(item.searchedAt);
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
