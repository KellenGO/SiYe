"""Conservative, per-turn clues for comparing community reports."""

import re

from aggregate_search.models import normalize_dedup_text

_COMPARISON = re.compile(
    r"对比|比较|区别|异同|不同|分歧|共识|相反|矛盾|反例|争议|反馈|口碑|评价|体验|实测|测评|评测|"
    r"讨论|大家|网友|利弊|优缺点|优劣|选购|推荐|值不值|值得|避坑|靠谱吗|好不好|怎么样|怎么选|哪[种个款家]|还是|"
    r"\b(?:compare|comparison|reviews?|experiences?|vs|consensus|disagree|pros and cons|worth it)\b", re.I,
)
_NEXT_SECTION = re.compile(r"\n\n【[^】\n]{1,30}】\n")


def _passage_windows(source: dict) -> set[str]:
    # Inspect only the bounded body or snippet the model actually read. Replies and
    # titles shared by distinct answers are not evidence that the answers overlap.
    text = str(source.get("context_text") or "")
    if not text.startswith(("【正文】\n", "【搜索摘要】\n")):
        return set()
    passage = _NEXT_SECTION.split(text.partition("\n")[2], 1)[0]
    clean = normalize_dedup_text(passage)
    if len(clean) < 48:
        return set()
    windows = {clean[i:i + 6] for i in range(len(clean) - 5)}
    return windows if len(windows) >= 32 else set()


def overlapping_sources(sources: list[dict]) -> list[list[str]]:
    """Group only mutually similar passages. No transitive matching or removal."""
    groups: list[list[tuple[str, set[str]]]] = []
    for source in sources:
        windows = _passage_windows(source)
        if not windows:
            continue
        for group in groups:
            if all(len(windows & other) >= 0.83 * max(len(windows), len(other)) for _, other in group):
                group.append((source["ref"], windows))
                break
        else:
            groups.append([(source["ref"], windows)])
    return [[ref for ref, _ in group] for group in groups if len(group) > 1]


def comparison_context(question: str, sources: list[dict], overlaps: list[list[str]]) -> str:
    """Only service-assigned references, never external passages, enter system instructions."""
    if not sources:
        return ""
    notes = []
    if overlaps:
        labels = "；".join(" ".join(f"[{ref}]" for ref in group) for group in overlaps)
        notes.append(f"正文或摘要高度重合的来源组：{labels}。逐项核对数字、否定词和补充内容。"
                     "重复的陈述只算一份依据，不能断言谁转载谁。不同帖下的评论仍需分别核对。")
    if _COMPARISON.search(question):
        if len(sources) == 1:
            notes.append("只有一篇来源。说清是作者自述还是评论个例，不能概括成社区共识。")
        else:
            notes.append(
                "围绕影响用户判断的具体条件比较。多份独立材料在相同条件下确实一致时，"
                "概括共同发现并就近给出至少两份出处。单例、转述和同一回复链不凑数。"
                "有分歧时并列双方的条件、结果与各自引用，主动检查反例或后续更正，"
                "优先说明哪项差异会改变选择。无法解释时指出还缺的证据，不猜原因。"
                "按需简答，不硬凑共识、分歧或固定栏目。"
            )
            by_author: dict[tuple[str, str], list[str]] = {}
            for source in sources:
                author = normalize_dedup_text(source.get("author"))
                if author and author not in {"未知", "匿名", "匿名用户", "unknown", "anonymous", "知乎用户"}:
                    by_author.setdefault((source["platform"], author), []).append(source["ref"])
            for refs in by_author.values():
                if len(refs) > 1:
                    notes.append(" ".join(f"[{ref}]" for ref in refs) + " 在同一平台署名相同，独立性未确认。")
        snippets = [s["ref"] for s in sources if not s.get("read_sections")]
        discussions = [s["ref"] for s in sources if "comments" in (s.get("read_sections") or [])]
        if snippets:
            notes.append("只有搜索摘要：" + " ".join(f"[{ref}]" for ref in snippets) + "。不能作为已核实的实测。")
        if discussions:
            notes.append("有评论节选的来源仅限 " + " ".join(f"[{ref}]" for ref in discussions)
                         + "。引用评论时注明是评论或回复，勿归给发帖人。")
        else:
            notes.append("未读到评论，不能据评论数、点赞量推断讨论倾向。")
    return "\n" + "\n".join(notes) if notes else ""
