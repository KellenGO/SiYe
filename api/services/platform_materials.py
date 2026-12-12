"""Read selected platform posts without modifying saved search snapshots."""

import asyncio
import html
import math
import re
import time
from contextlib import AsyncExitStack
from urllib.parse import parse_qs, urlsplit

from .material_contract import MAX_SECTION_CHARS, public_url
from .public_network import public_get_subtitle
from .result_hydration import ResultHydrator
from .research_ocr import OcrService
from .acquisition_diagnostics import REASONS, AcquisitionError, classify, diagnostic


def clean_text(value):
    if not isinstance(value, str):
        return ""
    from parsel import Selector
    return html.unescape(" ".join(Selector(text=f"<div>{value}</div>").xpath("//div//text()").getall())).strip()


def component(state="missing", text="", entries=None, reason=""):
    return {"state": state, "text": text, "entries": entries or [], "reason": reason, "truncated": False}


def body_from_reading(value, provider="search_cache"):
    text = "\n\n".join(row["text"] for row in value.get("blocks", [])
                       if row.get("type") not in {"image", "unsupported"} and row.get("text"))
    result = component("ok" if text else "missing", text=text,
                       reason="；".join(value.get("notices", [])))
    result["truncated"] = bool(value.get("limited"))
    stage = {"browser": "detail_page", "session_api": "detail_api", "search_cache": "cache"}.get(provider, "search_body")
    result["diagnostics"] = diagnostic("zhihu", "body", stage, provider=provider)
    return bound_component(result)


def bound_component(value):
    used = len(value["text"])
    limited = used > MAX_SECTION_CHARS
    value["text"] = value["text"][:MAX_SECTION_CHARS]
    entries = []
    for row in value["entries"]:
        text = row.get("text", "")
        if len(entries) >= 10000 or used + len(text) > MAX_SECTION_CHARS:
            limited = True
            remaining = max(0, MAX_SECTION_CHARS - used)
            if remaining and len(entries) < 10000:
                entries.append({**row, "text": text[:remaining]})
            break
        entries.append(row)
        used += len(text)
    value["entries"] = entries
    if limited:
        value.update(truncated=True, reason=(value.get("reason") + "；" if value.get("reason") else "") + "内容超过单项上限，保留前部内容")
    return value


def material(item):
    source = item["result"]
    return {"key": item["key"], "platform": source["platform"], "title": source["title"],
            "content_type": source.get("content_type", ""),
            "url": public_url(source["url"]), "snippet": source.get("snippet") or "",
            "body": component(), "comments": component(),
            "subtitles": component("missing" if source.get("content_type") in {"video", "zvideo"} else "not_applicable"),
            "ocr": component("missing" if source["platform"] == "xhs" and source.get("content_type") not in {"video", "zvideo"} else "not_applicable")}


def failure(error, platform="", section="", stage=""):
    code, status = classify(error, stage)
    value = component("restricted" if code in {"login_required", "session_expired", "rate_limited", "restricted"} else "failed",
                      reason=REASONS[code])
    value["diagnostics"] = diagnostic(platform, section, stage, code=code, http_status=status)
    return value


def normalize_comments(rows, platform, parent=None, limit=50):
    output, seen = [], set()

    def add(row, parent_id=None):
        if not isinstance(row, dict) or len(output) >= limit:
            return
        identity = str(row.get("id") or row.get("cid") or row.get("rpid") or "")
        text = clean_text(row.get("text") or (row.get("content", {}).get("message") if isinstance(row.get("content"), dict) else row.get("content")))
        if not identity or not text or identity in seen:
            return
        seen.add(identity)
        author = row.get("user_info") or row.get("user") or row.get("member") or row.get("author") or {}
        output.append({"id": identity, "parent_id": parent_id, "text": text,
                       "author": str(author.get("nickname") or author.get("uname") or author.get("name") or "")})
        for metric, fields in (("like_count", ("like_count", "digg_count", "like", "vote_count")),
                               ("reply_count", ("sub_comment_count", "reply_comment_total", "rcount", "child_comment_count"))):
            for field in fields:
                if row.get(field) is not None:
                    try:
                        output[-1][metric] = max(0, int(row[field]))
                    except (TypeError, ValueError, OverflowError):
                        pass
                    break
        children = row.get("sub_comments") or row.get("reply_comment") or row.get("replies") or row.get("child_comments") or []
        if isinstance(children, list):
            for child in children[:3]:
                add(child, identity)

    for row in rows:
        add(row, parent)
    return output


def timed_text_entries(text):
    """Parse SRT and WebVTT cues, ignoring headers, notes and invalid time ranges."""
    stamp = r"((?:\d{1,3}:)?[0-5]\d:[0-5]\d[.,]\d{3})"
    timing = re.compile(rf"^{stamp}\s+-->\s+{stamp}(?:\s+.*)?$")

    def seconds(value):
        total = 0
        for part in value.replace(",", ".").split(":"):
            total = total * 60 + float(part)
        return total

    rows = []
    for block in re.split(r"\n[ \t]*\n", text.replace("\r\n", "\n").strip()):
        lines = block.strip().splitlines()
        if not lines or lines[0].startswith(("NOTE", "STYLE", "REGION")):
            continue
        for idx, line in enumerate(lines[:2]):
            match = timing.fullmatch(line.strip())
            if match:
                rows.append({"start": seconds(match[1]), "end": seconds(match[2]), "text": " ".join(lines[idx + 1:])})
                break
        if len(rows) >= 10000:
            break
    return rows


def subtitle_entries(data):
    if isinstance(data, str):
        data = timed_text_entries(data)
    if isinstance(data, dict):
        data = data.get("body") or data.get("subtitles") or data.get("utterances") or []
    if not isinstance(data, list):
        return []
    entries = []
    for row in data[:10000]:
        if not isinstance(row, dict):
            continue
        try:
            raw = row.get("content") or row.get("text")
            if not isinstance(raw, str):
                continue
            text = " ".join((clean_text(raw) if "<" in raw or "&" in raw else raw).split())
            if not text:
                continue
            if "start_time" in row or "end_time" in row:
                # Douyin caption JSON reports milliseconds; platform subtitles report seconds.
                start, end = float(row.get("start_time", 0)) / 1000, float(row.get("end_time", 0)) / 1000
            else:
                start, end = float(row.get("from", row.get("start", 0))), float(row.get("to", row.get("end", 0)))
            if math.isfinite(start) and math.isfinite(end) and 0 <= start <= end:
                entries.append({"text": text, "start": start, "end": end})
        except (TypeError, ValueError, OverflowError):
            continue
    return entries


def caption_tracks(rows):
    """Prefer Chinese originals, then automatic Chinese and other available tracks."""
    candidates = []
    for row in rows if isinstance(rows, list) else []:
        if not isinstance(row, dict):
            continue
        url = row.get("subtitle_url") or row.get("url") or row.get("Url")
        if not isinstance(url, str) or not url:
            continue
        lang = str(row.get("lan") or row.get("lang") or row.get("language") or row.get("LanguageCodeName") or "").lower()
        priority = 0 if lang.startswith("zh") else 1 if lang.startswith("ai-zh") else 2
        candidates.append((priority, url))
    return [url for _, url in sorted(candidates, key=lambda pair: pair[0])]


def douyin_chapters(detail):
    """Extract chapter_list timestamps and titles from Douyin video detail."""
    if not isinstance(detail, dict):
        return []
    rows = detail.get("chapter_list") or []
    if not isinstance(rows, list):
        return []
    chapters = []
    for row in rows[:50]:
        if not isinstance(row, dict):
            continue
        title = clean_text(row.get("desc") or row.get("title") or "")
        if not title:
            continue
        raw_ts = row.get("timestamp")
        try:
            start = max(0.0, float(raw_ts) / 1000.0 if raw_ts is not None else 0.0)
        except (TypeError, ValueError):
            start = 0.0
        chapters.append({"start": start, "title": title})
    return chapters


def bilibili_view_points(response):
    """Extract chapter view_points from Bilibili /x/player/wbi/v2 response."""
    if not isinstance(response, dict):
        return []
    rows = response.get("view_points") or []
    if not isinstance(rows, list):
        return []
    chapters = []
    for row in rows[:50]:
        if not isinstance(row, dict):
            continue
        title = clean_text(row.get("content") or "")
        if not title:
            continue
        try:
            start = max(0.0, float(row.get("from", 0)))
            end = max(start, float(row.get("to", start)))
        except (TypeError, ValueError):
            start, end = 0.0, 0.0
        chapters.append({"start": start, "end": end, "title": title})
    return chapters


def douyin_caption_urls(detail):
    """Caption JSON addresses in the official Douyin detail, Chinese tracks first.

    Field locations follow the maintained yt-dlp Douyin extractor: stickers carry the
    auto captions, ``cla_info`` and ``subtitleInfos`` are the feed and webpage lists.
    """
    video = detail.get("video") if isinstance(detail, dict) else None
    if not isinstance(video, dict):
        return []
    rows = []

    def add(url, language):
        if isinstance(url, str) and url:
            rows.append((not str(language or "").lower().startswith("zh"), url))

    info = video.get("cla_info")
    captions = info.get("caption_infos") if isinstance(info, dict) else None
    for row in captions if isinstance(captions, list) else []:
        if isinstance(row, dict):
            add(row.get("url"), row.get("lang"))
    for row in video.get("subtitleInfos") or []:
        if isinstance(row, dict):
            add(row.get("Url"), row.get("LanguageCodeName"))
    for sticker in detail.get("interaction_stickers") or []:
        info = sticker.get("auto_video_caption_info") if isinstance(sticker, dict) else None
        captions = info.get("auto_captions") if isinstance(info, dict) else None
        for row in captions if isinstance(captions, list) else []:
            if not isinstance(row, dict):
                continue
            address = row.get("url")
            urls = address.get("url_list") if isinstance(address, dict) else [address]
            for url in urls if isinstance(urls, list) else []:
                add(url, row.get("language"))
    ordered, seen = [], set()
    for _, url in sorted(rows, key=lambda row: row[0]):
        if url not in seen:
            seen.add(url)
            ordered.append(url)
    return ordered[:8]


class MaterialCollector(ResultHydrator):
    def __init__(self, sessions=None, emit=lambda _: None, workdir=None, session_errors=None,
                 comment_limit=50, max_ocr_images=60, reply_page_limit=None, ocr_concurrency=1):
        super().__init__()
        self.sessions = sessions or {}
        self.session_errors = session_errors or {}
        self.last_request = 0.0
        self.playwright = None
        self.douyin_crawler = None
        self.browser_sessions = AsyncExitStack()
        from .platform_browser import ResearchBrowserProvider
        self.browser_provider = ResearchBrowserProvider(self.browser_sessions, self.sessions)
        self.fallback_diagnostics = {}
        self.douyin_error = None
        self.zhihu_searches = set()
        self.zhihu_bodies = {}
        self.emit = emit
        self.comment_limit = max(1, min(int(comment_limit or 50), 50))
        self.reply_page_limit = reply_page_limit
        self.ocr = OcrService(temporary_root=workdir, max_images=max_ocr_images, concurrency=ocr_concurrency)

    async def request(self, method, *args, **kwargs):
        await asyncio.sleep(max(0, self.last_request + 1.0 - time.monotonic()))
        self.last_request = time.monotonic()
        return await asyncio.wait_for(method(*args, **kwargs), timeout=25)

    async def browser_fallback(self, platform, section, stage, method, *args):
        value = diagnostic(platform, section, stage, provider="browser", fallback_attempted=True, fallback_outcome="failed")
        self.fallback_diagnostics[section] = value
        response = await self.request(method, *args)
        value["fallback_outcome"] = "succeeded"
        return response

    async def douyin_client(self):
        if self.douyin_error is not None:
            raise self.douyin_error
        if "douyin" not in self._clients:
            from media_platform.douyin.core import DouYinCrawler
            from .accounts import platform_session_context
            from base.crawler_runtime import CrawlerRuntimeOptions
            from base.runtime_paths import resource_path

            crawler = self.douyin_crawler = DouYinCrawler()
            crawler.runtime_options = CrawlerRuntimeOptions(headless=True, reuse_http_client=True, login_policy="fail_fast")
            owner, attached = AsyncExitStack(), False
            try:
                crawler.browser_context = await owner.enter_async_context(
                    platform_session_context("douyin", self.sessions.get("douyin")))
                await crawler.browser_context.add_init_script(path=str(resource_path("libs", "stealth.min.js")))
                async def block_media(route):
                    if route.request.resource_type in {"image", "media", "font"}:
                        await route.abort()
                    else:
                        await route.continue_()
                await crawler.browser_context.route("**/*", block_media)
                crawler.context_page = await crawler.browser_context.new_page()
                await crawler.context_page.goto(crawler.index_url, wait_until="domcontentloaded", timeout=20000)
                client = await crawler.create_douyin_client(None)
                if not await client.pong(browser_context=crawler.browser_context):
                    await client.aclose()
                    raise PermissionError("session required")
                self._clients["douyin"] = client
                self.browser_sessions.push_async_callback(owner.aclose)
                attached = True
            except Exception as error:
                code, status = classify(error, "session")
                self.douyin_error = AcquisitionError(code, status)
                raise self.douyin_error from None
            finally:
                if not attached:
                    await owner.aclose()
        return self._clients["douyin"]

    async def client(self, platform):
        snapshot = self.sessions.get(platform) or {}
        if platform in self.session_errors:
            error = self.session_errors[platform]
            raise AcquisitionError(error.get("code"), error.get("http_status"))
        if platform == "bilibili":
            from media_platform.bilibili.client import BilibiliClient
            if platform not in self._clients:
                self._clients[platform] = BilibiliClient(timeout=15, proxy=None, headers={
                    "User-Agent": "Mozilla/5.0", "Cookie": "; ".join(f"{key}={value}" for key, value in snapshot.items()),
                    "Origin": "https://www.bilibili.com", "Referer": "https://www.bilibili.com"},
                    playwright_page=None, cookie_dict=snapshot, reuse_http_client=True)
            return self._clients[platform]
        if platform == "xhs":
            if not snapshot.get("a1"):
                raise PermissionError("session required")
            return await self._get_xhs(snapshot)
        if platform == "zhihu":
            if not snapshot.get("d_c0"):
                raise PermissionError("session required")
            return await self._get_zhihu(snapshot)
        return await self.douyin_client()

    async def zhihu_search_body(self, client, source):
        from aggregate_search.adapters.zhihu import search_reading_payload
        from aggregate_search.models import clean_title, clean_snippet
        from aggregate_search.worker import _ZHIHU_USER_AGENT
        from .reading_content import reading_detail, reading_reference

        kind, identity = source["content_type"], str(source["content_id"])
        canonical = reading_reference(kind, identity, source["url"])
        parts = urlsplit(canonical).path.strip("/").split("/")
        question = parts[1] if len(parts) == 4 else None
        queries = [(clean_title(source.get("title") or "") or "")[:200],
                   (clean_snippet(source.get("snippet") or "") or "")[:80]]
        client.default_headers.update({"user-agent": _ZHIHU_USER_AGENT, "priority": "u=1, i"})
        for query in queries:
            if (kind, identity) not in self.zhihu_bodies and query and query not in self.zhihu_searches:
                self.zhihu_searches.add(query)
                response = await self.request(client.get, "/api/v4/search_v3", {
                    "gk_version": "gz-gaokao", "t": "general", "q": query, "correction": 1,
                    "offset": 0, "limit": 20, "filter_fields": "", "lc_idx": 0,
                    "show_all_topics": 0, "search_source": "Normal", "sort": ""})
                if not isinstance(response, dict) or not isinstance(response.get("data"), list):
                    raise AcquisitionError("malformed_response")
                for row in response["data"][:20]:
                    obj = row.get("object") if isinstance(row, dict) else None
                    payload = search_reading_payload(obj)
                    if payload:
                        question_info = obj.get("question")
                        question_id = str(question_info.get("id") or "") if isinstance(question_info, dict) else ""
                        self.zhihu_bodies[(payload["content_type"], payload["content_id"])] = (
                            question_id, payload["detail"])
                        while len(self.zhihu_bodies) > 40:
                            self.zhihu_bodies.pop(next(iter(self.zhihu_bodies)))
            found = self.zhihu_bodies.get((kind, identity))
            if found:
                question_id, detail = found
                if question and question_id != question:
                    raise AcquisitionError("invalid_identity")
                try:
                    return body_from_reading(reading_detail(detail, kind, identity), "search_api")
                except PermissionError:
                    raise AcquisitionError("restricted") from None
        return None

    async def collect(self, item, previous=None):
        self.fallback_diagnostics = {}
        result = material(item) if previous is None else previous
        result.setdefault("ocr", material(item)["ocr"])
        source, platform = item["result"], item["result"]["platform"]
        try:
            client = await self.client(platform)
        except PermissionError as error:
            for name in ("body", "comments", "subtitles", "ocr"):
                if result[name]["state"] not in {"ok", "not_applicable"}:
                    result[name].update(failure(error, platform, name, "session"),
                                        entries=result[name]["entries"], text=result[name]["text"])
                    result[name]["truncated"] = bool(result[name]["entries"] or result[name]["text"])
            return result
        except Exception as error:
            for name in ("body", "comments", "subtitles", "ocr"):
                if result[name]["state"] not in {"ok", "not_applicable"}:
                    failed = failure(error, platform, name, "session")
                    result[name].update(state=failed["state"], reason=failed["reason"],
                                        diagnostics=failed["diagnostics"],
                                        truncated=bool(result[name]["entries"] or result[name]["text"]))
            return result
        detail = None
        try:
            if platform == "bilibili":
                identity = source["content_id"]
                response = await self.request(client.get_video_info, bvid=identity if identity.upper().startswith("BV") else None,
                                              aid=int(identity) if identity.isdigit() else None)
                detail = response.get("View", response)
                actual = detail.get("bvid") if identity.upper().startswith("BV") else detail.get("aid")
                if actual is not None and str(actual) != str(identity):
                    detail = None
                    raise AcquisitionError("invalid_identity")
                body = clean_text(detail.get("desc"))
            elif platform == "xhs":
                query = parse_qs(urlsplit(source["url"]).query)
                detail = await self.request(client.get_note_by_id, source["content_id"],
                                            (query.get("xsec_source") or ["pc_search"])[0], (query.get("xsec_token") or [""])[0])
                actual = detail.get("note_id") or detail.get("id")
                if actual is not None and str(actual) != str(source["content_id"]):
                    detail = None
                    raise AcquisitionError("invalid_identity")
                body = clean_text(detail.get("desc") or detail.get("description"))
            elif platform == "douyin":
                detail = await self.browser_provider.douyin_detail(client, source)
                if not isinstance(detail, dict) or str(detail.get("aweme_id")) != str(source["content_id"]):
                    detail = None
                    raise AcquisitionError("malformed_response")
                # Search may label a photo gallery with background music as a video.
                if detail.get("images") or (detail.get("image_post_info") or {}).get("images"):
                    result["subtitles"] = component("not_applicable")
                    if result["ocr"]["state"] == "not_applicable":
                        result["ocr"] = component()
                body = clean_text(detail.get("desc"))
                result["body"]["diagnostics"] = diagnostic(platform, "body", "detail_page", provider="browser")
            elif platform == "zhihu" and result["body"]["state"] == "ok":
                body = result["body"]["text"]
            else:
                kind, identity = source.get("content_type"), source["content_id"]
                if kind not in {"answer", "article", "zvideo"} or not str(identity).isdigit():
                    raise AcquisitionError("invalid_identity")
                if kind in {"answer", "article"}:
                    from .reading_content import reading_reference
                    try:
                        reading_reference(kind, str(identity), source["url"])
                    except ValueError:
                        raise AcquisitionError("invalid_identity") from None
                if kind == "answer":
                    parts = urlsplit(source["url"]).path.strip("/").split("/")
                    if len(parts) == 4:
                        detail = await self.request(client.get_answer_info, parts[1], identity)
                    else:
                        from .reading_content import reading_detail
                        raw = await self.request(client.get, f"/api/v4/answers/{identity}", {"include": "content"})
                        result["body"] = body_from_reading(reading_detail(raw, kind, str(identity)), "session_api")
                        body = result["body"]["text"]
                else:
                    detail = await self.request(client.get_article_info if kind == "article" else client.get_video_info, identity)
                if detail is None and result["body"]["state"] != "ok":
                    raise AcquisitionError("malformed_response")
                if detail:
                    body = clean_text(detail.content_text or detail.desc)
            if result["body"]["state"] != "ok":
                diagnostics = result["body"].get("diagnostics")
                result["body"] = component("ok" if body else "missing", text=body, reason="" if body else "原帖未返回正文")
                result["body"]["diagnostics"] = diagnostics or diagnostic(platform, "body", "detail_api")
        except Exception as error:
            if result["body"]["state"] != "ok":
                result["body"] = failure(error, platform, "body", "detail_api")
                if platform == "zhihu" and classify(error)[0] in {"restricted", "malformed_response"}:
                    try:
                        recovered = await self.zhihu_search_body(client, source) if source["content_type"] in {"answer", "article"} else None
                        if recovered and recovered["state"] == "ok":
                            result["body"] = recovered
                        else:
                            detail = await self.browser_fallback(platform, "body", "detail_page", self.browser_provider.zhihu_detail, client, source)
                            if isinstance(detail, dict):
                                result["body"] = body_from_reading(detail, "browser")
                            else:
                                body = clean_text(detail.content_text or detail.desc)
                                result["body"] = component("ok" if body else "missing", text=body)
                    except Exception as fallback_error:
                        result["body"] = failure(fallback_error, platform, "body", "detail_page")
                    result["body"]["diagnostics"] = {**result["body"].get("diagnostics", {}),
                        **diagnostic(platform, "body", result["body"].get("diagnostics", {}).get("stage", "detail_page"),
                            provider=result["body"].get("diagnostics", {}).get("provider", "browser"), fallback_attempted=True,
                            fallback_outcome="succeeded" if result["body"]["state"] == "ok" else "failed")}
        self.emit({"type": "material", "material": result})
        previous_components = {name: result[name] for name in ("comments", "subtitles")}
        if result["comments"]["state"] != "ok":
            try:
                result["comments"] = await self.comments(client, source, detail)
            except Exception as error:
                result["comments"] = failure(error, platform, "comments", "comment_api")
                self.browser_provider.comment_diagnostic(result["comments"], platform)
        if result["subtitles"]["state"] not in {"ok", "not_applicable"}:
            try:
                result["subtitles"] = await self.subtitles(client, source, detail)
            except Exception as error:
                result["subtitles"] = failure(error, platform, "subtitles", "native_subtitle")
            if result["subtitles"]["entries"]:
                ends = {}
                for row in result["subtitles"]["entries"]:
                    part = row.get("part", 1)
                    ends[part] = max(ends.get(part, 0), row.get("end", 0))
                result["subtitles"]["metadata"] = {**result["subtitles"].get("metadata", {}), "source": "native", "duration": sum(ends.values())}
            for name in ("body", "comments", "subtitles"):
                bound_component(result[name])
            self.emit({"type": "material", "material": result})
        for name, previous_component in previous_components.items():
            current = result[name]
            if current["state"] in {"missing", "failed", "restricted"} and previous_component["entries"]:
                combined = previous_component["entries"] + current["entries"]
                seen, merged = set(), []
                for row in combined:
                    identity = row.get("id") if name == "comments" else (row.get("part"), row.get("start"), row.get("text"))
                    if identity not in seen:
                        seen.add(identity)
                        merged.append(row)
                current.update(entries=merged[:self.comment_limit] if name == "comments" else merged, truncated=True)
                if name == "subtitles" and "metadata" not in current and previous_component.get("metadata"):
                    current["metadata"] = previous_component["metadata"]
        for name in ("body", "comments", "subtitles"):
            bound_component(result[name])
            result[name].setdefault("diagnostics", diagnostic(platform, name,
                {"body": "detail_api", "comments": "comment_api", "subtitles": "native_subtitle"}[name]))
            result[name]["diagnostics"]["platform"] = platform
            if name in self.fallback_diagnostics:
                result[name]["diagnostics"].update(self.fallback_diagnostics[name])
        if result["ocr"]["state"] not in {"ok", "not_applicable"}:
            self.emit({"type": "material", "material": result})
            def publish_ocr(value, message):
                result["ocr"] = bound_component(value)
                self.emit({"type": "material", "material": result, "checkpoint": True})
                self.emit({"type": "progress", "phase": "ocr", "message": message})
            try:
                result["ocr"] = await self.ocr.collect(source, detail, result["ocr"], publish_ocr)
            except Exception:
                result["ocr"].update(state="failed", reason="图片文字识别未完成，已取得的文字保留，可重试", truncated=True)
            bound_component(result["ocr"])
        return result

    async def bilibili_player(self, client, uri, params):
        try:
            return await self.request(client.get, uri, params)
        except Exception as error:
            if classify(error)[0] not in {"rate_limited", "restricted"}:
                raise
            return await self.browser_fallback("bilibili", "subtitles", "playurl" if uri.endswith("playurl") else "native_subtitle",
                self.browser_provider.bilibili_player, client, uri, params)

    @staticmethod
    def check_douyin(response):
        if not isinstance(response, dict) or response.get("status_code") != 0:
            code = response.get("status_code") if isinstance(response, dict) else None
            raise AcquisitionError("rate_limited" if code in {21111, 21004, -20} else "malformed_response")

    async def comments(self, client, source, detail):
        platform, identity = source["platform"], source["content_id"]
        entries, seen = [], set()
        cursor, has_more, replies_incomplete = "", True, False
        reply_access_restricted = False
        reply_pages = 0
        sort = "热门" if platform in {"bilibili", "zhihu"} else "平台默认"
        for _ in range(5):
            try:
                if platform == "xhs":
                    token = (parse_qs(urlsplit(source["url"]).query).get("xsec_token") or [""])[0]
                    response = await self.request(self.browser_provider.xhs_comments, client, {
                        "note_id": identity, "cursor": cursor, "top_comment_id": "", "image_formats": "jpg,webp,avif", "xsec_token": token})
                    rows, next_cursor, has_more = response.get("comments"), response.get("cursor", ""), bool(response.get("has_more"))
                elif platform == "douyin":
                    response = await self.request(client.get, "/aweme/v1/web/comment/list/", {
                        "aweme_id": identity, "cursor": int(cursor or 0), "count": 20, "item_type": 0})
                    self.check_douyin(response)
                    rows, next_cursor, has_more = response.get("comments"), response.get("cursor", 0), bool(response.get("has_more"))
                elif platform == "bilibili":
                    if not isinstance(detail, dict) or not detail.get("aid"):
                        raise ValueError("missing video identity")
                    response = await self.request(client.get, "/x/v2/reply/main", {
                        "type": 1, "oid": detail["aid"], "mode": 3, "next": int(cursor or 0), "ps": 20}, enable_params_sign=False)
                    rows = response.get("replies")
                    paging = response.get("cursor") or {}
                    next_cursor, has_more = paging.get("next", 0), not paging.get("is_end", True)
                    if rows is None and not has_more:
                        rows = []
                else:
                    kind = source.get("content_type") or "answer"
                    uri = f"/api/v4/comment_v5/{kind}s/{identity}/root_comment"
                    params = {"order": "score", "offset": cursor, "limit": 20}
                    if platform in self.browser_provider.pages:
                        response = await self.browser_fallback(platform, "comments", "comment_api",
                            self.browser_provider.zhihu_comments, client, uri, params)
                    else:
                        try:
                            response = await self.request(client.get, uri, params)
                        except Exception as error:
                            if classify(error)[0] != "restricted":
                                raise
                            response = await self.browser_fallback(platform, "comments", "comment_api", self.browser_provider.zhihu_comments, client, uri, params)
                    rows = response.get("data")
                    paging = response.get("paging") or {}
                    next_cursor = (parse_qs(urlsplit(paging.get("next", "")).query).get("offset") or [""])[0]
                    has_more = not paging.get("is_end", True)
                if not isinstance(rows, list):
                    raise ValueError("invalid comments response")
                # Fetch a small reply page when the root response contains only a count.
                for row in rows[:5]:
                    if not isinstance(row, dict):
                        continue
                    root = str(row.get("id") or row.get("cid") or row.get("rpid") or "")
                    children = row.get("sub_comments") or row.get("reply_comment") or row.get("replies") or row.get("child_comments")
                    count = row.get("sub_comment_count") or row.get("reply_comment_total") or row.get("rcount") or row.get("child_comment_count") or 0
                    if not children and count and count != "0" and root and not reply_access_restricted:
                        if self.reply_page_limit is not None and reply_pages >= self.reply_page_limit:
                            replies_incomplete = True
                            break
                        reply_pages += 1
                        try:
                            if platform == "xhs":
                                reply = await self.request(self.browser_provider.xhs_replies, client, {"note_id": identity,
                                    "root_comment_id": root, "xsec_token": token, "num": "3", "cursor": "", "image_formats": "jpg,webp,avif"})
                                row["sub_comments"] = reply.get("comments", [])
                            elif platform == "douyin":
                                reply = await self.request(client.get, "/aweme/v1/web/comment/list/reply/", {"comment_id": root,
                                    "cursor": 0, "count": 3, "item_type": 0, "item_id": identity})
                                self.check_douyin(reply)
                                row["reply_comment"] = reply.get("comments", [])
                            elif platform == "bilibili":
                                reply = await self.request(client.get, "/x/v2/reply/reply", {"type": 1, "oid": detail["aid"],
                                    "root": root, "pn": 1, "ps": 3}, enable_params_sign=False)
                                row["replies"] = reply.get("replies", [])
                            else:
                                method = self.browser_provider.zhihu_comments if platform in self.browser_provider.pages else client.get
                                args = (client,) if platform in self.browser_provider.pages else ()
                                reply = await self.request(method, *args, f"/api/v4/comment_v5/comment/{root}/child_comment", {"offset": "", "limit": 3, "order": "sort"})
                                row["child_comments"] = reply.get("data", [])
                        except Exception as error:
                            replies_incomplete = True
                            reply_access_restricted = classify(error)[0] in {"rate_limited", "restricted", "session_expired"}
                page = normalize_comments(rows, platform, limit=self.comment_limit)
                for row in page:
                    if row["id"] not in seen and len(entries) < self.comment_limit:
                        seen.add(row["id"])
                        entries.append(row)
                replies_incomplete |= any(int(row.get("sub_comment_count") or row.get("reply_comment_total") or row.get("rcount") or row.get("child_comment_count") or 0) > 3 for row in rows if isinstance(row, dict))
                if len(entries) >= self.comment_limit or not rows or not has_more or str(next_cursor) == str(cursor):
                    break
                cursor = next_cursor
            except Exception as error:
                if not entries:
                    raise
                result = failure(error, platform, "comments", "comment_api")
                result.update(entries=entries, sort=sort, truncated=True)
                self.browser_provider.comment_diagnostic(result, platform)
                return result
        result = component("ok", entries=entries)
        result.update(sort=sort, truncated=has_more or replies_incomplete or len(entries) >= self.comment_limit)
        result["diagnostics"] = diagnostic(platform, "comments", "comment_api")
        self.browser_provider.comment_diagnostic(result, platform)
        return result

    async def caption_entries(self, urls):
        last_error = None
        normalized = ["https:" + url if url.startswith("//") else url for url in urls if isinstance(url, str)]
        for url in list(dict.fromkeys(normalized))[:3]:
            try:
                data = await self.request(public_get_subtitle, url)
                entries = subtitle_entries(data)
                if entries:
                    return entries
            except Exception as error:
                if classify(error)[0] in {"rate_limited", "login_required", "session_expired"}:
                    raise
                last_error = error
        if last_error:
            raise last_error
        return []

    async def subtitles(self, client, source, detail):
        platform = source["platform"]
        if not isinstance(detail, dict):
            return component("missing", reason="未取得视频详情")
        if platform != "bilibili":
            chapters = douyin_chapters(detail) if platform == "douyin" else []
            video = detail.get("video") if isinstance(detail.get("video"), dict) else {}
            urls = douyin_caption_urls(detail) if platform == "douyin" else []
            tracks = []
            for rows in (video.get("caption_list"), video.get("subtitle_list"), detail.get("subtitles")):
                if isinstance(rows, list):
                    tracks.extend(rows)
            urls.extend(caption_tracks(tracks))
            try:
                entries = subtitle_entries([row for row in tracks if isinstance(row, dict)
                                            and any(k in row for k in ("start", "from", "start_time"))])
                partial = bool(entries) and detail.get("subtitles_truncated") is True
                entries = entries or await self.caption_entries(urls)
                result = component("ok", entries=entries) if entries else component("missing", reason="原帖未提供可读取的平台字幕")
                result["truncated"] = partial
            except Exception as error:
                result = failure(error, platform, "subtitles", "native_subtitle")
            if chapters:
                result["metadata"] = {"chapters": chapters}
            return result

        pages = detail.get("pages") or [{"cid": detail.get("cid"), "page": 1}]
        if not detail.get("aid") or not isinstance(pages, list):
            return component("failed", reason="视频详情缺少字幕所需标识")
        entries, chapters, incomplete = [], [], False
        last_error = None
        for index, part in enumerate(pages[:20], 1):
            if not isinstance(part, dict) or not part.get("cid"):
                incomplete = True
                continue
            try:
                response = await self.bilibili_player(client, "/x/player/wbi/v2", {"aid": detail["aid"], "cid": part["cid"]})
                number = int(part.get("page") or index)
                chapters.extend({**ch, "part": number} for ch in bilibili_view_points(response))
                tracks = (response.get("subtitle") or {}).get("subtitles") or []
                urls = caption_tracks(tracks)
                if part["cid"] == detail.get("cid"):
                    urls.extend(caption_tracks((detail.get("subtitle") or {}).get("list")))
                rows = await self.caption_entries(urls)
                if not rows:
                    incomplete = True
                entries.extend({**row, "part": number} for row in rows)
            except Exception as error:
                incomplete, last_error = True, error
                if classify(error)[0] in {"rate_limited", "restricted", "login_required", "session_expired"}:
                    break
        if not entries and last_error:
            result = failure(last_error, platform, "subtitles", "native_subtitle")
        else:
            result = component("ok" if entries else "missing", entries=entries,
                               reason="部分分集没有可读取字幕" if incomplete else "")
        result["truncated"] = incomplete or len(pages) > 20
        if chapters:
            result["metadata"] = {"chapters": chapters[:50]}
        return result

    async def close(self):
        try:
            await super().close()
        finally:
            await self.browser_sessions.aclose()
