export type HistoryTimeGroupKey = "today" | "week" | "month" | "earlier";

export interface HistoryGroupable {
  id: string;
  updated_at?: string;
  created_at?: string;
}

export interface HistoryTimeGroup<T extends HistoryGroupable> {
  key: HistoryTimeGroupKey;
  items: T[];
}

const GROUP_ORDER: readonly HistoryTimeGroupKey[] = ["today", "week", "month", "earlier"];
const MS_PER_DAY = 24 * 60 * 60 * 1000;

function startOfLocalDay(date: Date): number {
  return new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime();
}

export function classifyHistoryGroup(timestamp: string | undefined, now: Date = new Date()): HistoryTimeGroupKey {
  if (!timestamp) return "earlier";
  const parsed = new Date(timestamp);
  if (Number.isNaN(parsed.getTime())) return "earlier";

  const todayStart = startOfLocalDay(now);
  const itemDayStart = startOfLocalDay(parsed);
  const dayDiff = Math.floor((todayStart - itemDayStart) / MS_PER_DAY);

  if (dayDiff <= 0) return "today";
  if (dayDiff <= 7) return "week";
  if (dayDiff <= 30) return "month";
  return "earlier";
}

export function groupConversationsByTime<T extends HistoryGroupable>(
  items: readonly T[],
  now: Date = new Date(),
): HistoryTimeGroup<T>[] {
  const buckets = new Map<HistoryTimeGroupKey, T[]>();
  for (const key of GROUP_ORDER) {
    buckets.set(key, []);
  }

  for (const item of items) {
    const key = classifyHistoryGroup(item.updated_at || item.created_at, now);
    buckets.get(key)!.push(item);
  }

  return GROUP_ORDER
    .map((key) => ({ key, items: buckets.get(key)! }))
    .filter((group) => group.items.length > 0);
}
