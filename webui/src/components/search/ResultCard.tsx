import { memo, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { ArrowUpRight, ChevronDown, Info, Trash2 } from "lucide-react";
import { ContentMetric, LocalContentCover } from "@/components/favorites/LocalContentCard";
import type { GroupedSource, UnifiedSearchResult } from "@/types/search";
import { PLATFORM_COLORS, PLATFORM_LABELS } from "@/types/search";
import { highlightSegments, orderedMetrics, safeContentUrl as safeUrl } from "@/lib/resultTools";
import { recordView } from "@/lib/historyApi";
import { supportsReading } from "@/lib/reading";
import { answerMetrics } from "@/lib/zhihuQuestions";

interface ResultCardProps {
  result: UnifiedSearchResult;
  index?: number | string;
  openInDrawer?: boolean;
  selection?: { checked: boolean; toggle: () => void };
  expandedContent?: ReactNode;
  highlightQuery?: string;
  renderBookmark?: (result: UnifiedSearchResult) => ReactNode;
  /** 历史页：删除单条记录的回调（点击时不会触发跳转）。 */
  onDelete?: () => void;
  onOpenDetails?: () => void;
  detailsExpanded: boolean;
  onExpandedChange: (expanded: boolean) => void;
}

function Highlight({ text, query }: { text: string; query: string }) {
  return <>{highlightSegments(text, query).map((segment, index) => segment.matched
    ? <mark key={index} className="result-highlight">{segment.text}</mark>
    : segment.text)}</>;
}

function formatTime(iso: string | null): string {
  if (!iso) return "";
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return "";
  const minutes = Math.floor((Date.now() - date.getTime()) / 60000);
  if (minutes < 1) return "刚刚";
  if (minutes < 60) return `${minutes} 分钟前`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours} 小时前`;
  const days = Math.floor(hours / 24);
  if (days < 30) return `${days} 天前`;
  return date.toLocaleDateString("zh-CN");
}

function SourceLine({ source, query, onOpen }: { source: GroupedSource; query: string; onOpen?: () => void }) {
  const url = safeUrl(source.url);
  const row = <div className="result-source-line"><i className="pd" style={{ backgroundColor: PLATFORM_COLORS[source.platform] }} /><span className="result-source-platform">{PLATFORM_LABELS[source.platform]}</span><span className="result-source-title"><Highlight text={source.title} query={query} /></span><span className="result-source-meta">{source.author}</span><ArrowUpRight className="result-source-arrow" /></div>;
  return url ? <a href={url} target="_blank" rel="noreferrer" onClick={onOpen}>{row}</a> : row;
}

function ResultCardView({ result, index = 0, openInDrawer, selection, expandedContent, highlightQuery = "", renderBookmark, onDelete, onOpenDetails, detailsExpanded, onExpandedChange }: ResultCardProps) {
  const [contentClipped, setContentClipped] = useState(false);
  const titleRef = useRef<HTMLHeadingElement>(null);
  const descriptionRef = useRef<HTMLParagraphElement>(null);
  const bylineRef = useRef<HTMLDivElement>(null);
  const metaRef = useRef<HTMLDivElement>(null);
  const url = safeUrl(result.url);
  const readsHere = !!onOpenDetails && (openInDrawer || supportsReading(result));
  // 用户点开结果链接即记一条观看历史；fire-and-forget，失败不阻塞跳转。
  const handleOpen = () => { void recordView(result); };
  const groupedSources = result.grouped_sources && result.grouped_sources.length >= 2 ? result.grouped_sources : null;
  const title = <><Highlight text={result.title || "无标题内容"} query={highlightQuery} />{url && !readsHere && <ArrowUpRight />}</>;
  const metrics = orderedMetrics(answerMetrics(result));
  const platforms = Array.from(new Set((groupedSources || [result]).map((source) => source.platform)));
  const hasDetails = detailsExpanded || contentClipped || !!groupedSources || !!expandedContent;

  useLayoutEffect(() => {
    if (detailsExpanded) return;
    const elements = [titleRef.current, descriptionRef.current, bylineRef.current, metaRef.current].filter(Boolean) as HTMLElement[];
    const checkOverflow = () => setContentClipped(elements.some((element) =>
      element.scrollHeight > element.clientHeight + 1 || element.scrollWidth > element.clientWidth + 1));
    checkOverflow();
    if (typeof ResizeObserver === "undefined") return;
    const observer = new ResizeObserver(checkOverflow);
    elements.forEach((element) => observer.observe(element));
    return () => observer.disconnect();
  // 依赖必须是**稳定标量**：`result.metrics` 是每次过滤都新建的对象，
  // 放进依赖会让每帧 disconnect + new ResizeObserver + 一次强制布局读取。
  }, [detailsExpanded, result.title, result.snippet, result.author, result.published_at,
    result.metrics_status, metrics.length]);

  return (
    <article className="result-row" onClick={selection ? event => {
      if ((event.target as Element).closest("a, button, label, input") || window.getSelection()?.toString()) return;
      selection.toggle();
    } : undefined}>
      {selection ? (
        <label className="result-row-check">
          <input type="checkbox" aria-label={`选择 ${result.title}`} checked={selection.checked} onChange={selection.toggle} />
        </label>
      ) : <span className="result-number">{typeof index === "string" ? index : String(index + 1).padStart(2, "0")}</span>}
      <div className="result-cover">{readsHere && !selection ? <button type="button" className="result-reader-cover" aria-label={`站内阅读：${result.title}`} onClick={onOpenDetails}><LocalContentCover result={result} /></button> : <LocalContentCover result={result} />}</div>
      <div className="result-content">
        <div className={`result-preview ${detailsExpanded ? "is-expanded" : ""}`}>
          <h2 ref={titleRef}>{selection ? <span className="result-title">{title}</span> : readsHere ? <button type="button" className="result-title result-reader-title" onClick={onOpenDetails}>{title}</button> : url ? <a className="result-title" href={url} target="_blank" rel="noreferrer" onClick={handleOpen}>{title}</a> : <span className="result-title">{title}</span>}</h2>
          {result.snippet && <p ref={descriptionRef} className="result-description"><Highlight text={result.snippet} query={highlightQuery} /></p>}
          <div className="content-card-platform result-platform" title={platforms.map((platform) => PLATFORM_LABELS[platform]).join(" / ")}>
            {platforms.map((platform) => <i key={platform} className="pd" style={{ backgroundColor: PLATFORM_COLORS[platform] }} aria-hidden="true" />)}
            {groupedSources ? `${groupedSources.length} 个平台版本` : PLATFORM_LABELS[result.platform]}
          </div>
          <div ref={bylineRef} className="result-byline">
            {result.author && <span>{result.author}</span>}
            {result.published_at && <span>{formatTime(result.published_at)}</span>}
          </div>
          {metrics.length > 0 && <div ref={metaRef} className="result-meta">
            {metrics.map((metric) => <ContentMetric key={metric.key} result={result} metric={metric} className="result-metric" />)}
          </div>}
          {detailsExpanded && expandedContent}
          {detailsExpanded && groupedSources && <div className="result-expanded-sources">
            <div className="result-details-heading">{groupedSources.length} 个平台的内容版本</div>
            {groupedSources.map((source) => <SourceLine key={`${source.platform}-${source.content_id}`} source={source} query={highlightQuery} onOpen={() => { void recordView({ ...source, grouped_sources: null }); }} />)}
          </div>}
        </div>
      </div>
      {(renderBookmark || hasDetails || onDelete || onOpenDetails) && <div className="row-actions content-card-actions">
        {renderBookmark?.(result)}
        {hasDetails && <button
          type="button"
          className="details-toggle"
          aria-expanded={detailsExpanded}
          aria-label={detailsExpanded ? "收起完整内容" : "展开完整内容"}
          title={detailsExpanded ? "收起完整内容" : "展开完整内容"}
          onClick={() => onExpandedChange(!detailsExpanded)}
        ><ChevronDown /></button>}
        {onOpenDetails && <button type="button" className="details-toggle" aria-label={`查看内容信息：${result.title || "无标题内容"}`} title="查看内容信息" onClick={onOpenDetails}><Info aria-hidden="true" /></button>}
        {onDelete && <button
          type="button"
          className="details-toggle"
          aria-label="从历史中移除"
          title="从历史中移除"
          onClick={(event) => { event.stopPropagation(); onDelete(); }}
        ><Trash2 /></button>}
      </div>}
    </article>
  );
}

/**
 * 卡片用 `memo` 包住。
 *
 * 结果列表每帧都会重新 map 一遍（筛选/排序/渐进补全都触发渲染），
 * 而每张卡片各带一个 ResizeObserver 与若干布局读取。props 未变时跳过渲染，
 * 是这条渲染路径上性价比最高的一处。
 *
 * 注意 `renderBookmark` 通常是内联箭头函数、每帧新引用；调用方已经按
 * `result` 闭合，这里用一个稳定的比较器忽略它的引用变化，只比较
 * 真正影响画面的字段（标题/摘要/指标/封面/平台）。
 */
function sameCardProps(prev: ResultCardProps, next: ResultCardProps): boolean {
  if (prev.index !== next.index || prev.selection !== next.selection) return false;
  if (prev.openInDrawer !== next.openInDrawer || prev.expandedContent !== next.expandedContent) return false;
  if (prev.highlightQuery !== next.highlightQuery) return false;
  if (prev.detailsExpanded !== next.detailsExpanded) return false;
  if (prev.onOpenDetails !== next.onOpenDetails) return false;
  if (prev.onDelete !== next.onDelete) return false;
  const a = prev.result;
  const b = next.result;
  return a === b
    || (
      a.platform === b.platform
      && a.content_id === b.content_id
      && a.title === b.title
      && a.snippet === b.snippet
      && a.author === b.author
      && a.published_at === b.published_at
      && a.cover_url === b.cover_url
      && a.duration_seconds === b.duration_seconds
      && a.metrics_status === b.metrics_status
      && (a.grouped_sources?.length ?? 0) === (b.grouped_sources?.length ?? 0)
      && sameMetrics(a.metrics, b.metrics)
    );
}

function sameMetrics(a: Record<string, number>, b: Record<string, number>): boolean {
  const aKeys = Object.keys(a);
  if (aKeys.length !== Object.keys(b).length) return false;
  return aKeys.every((key) => a[key] === b[key]);
}

export const ResultCard = memo(ResultCardView, sameCardProps);
