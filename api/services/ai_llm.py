"""Minimal OpenAI-compatible HTTP client for core AI Mode (pure httpx)."""

from __future__ import annotations

import asyncio
import json
import re
import time
from typing import Any, Awaitable, Callable, Dict, List, Optional

import httpx


def completions_endpoint(base_url: str) -> str:
    cleaned = (base_url or "").strip().rstrip("/")
    if not cleaned:
        raise ValueError("AI 服务地址不能为空")
    return f"{cleaned}/chat/completions"


def _auth_headers(api_key: str) -> Dict[str, str]:
    return {
        "Authorization": f"Bearer {api_key}",
        "Content-Type": "application/json",
    }


def _safe_http_error(status_code: int, body_text: str = "") -> str:
    lowered = (body_text or "").lower()
    if status_code in {401, 403}:
        return "AI 服务认证失败（API Key 无效或无权限），请在设置中检查"
    if status_code == 404:
        return "AI 接口地址或模型不存在（404），请检查 Base URL 和模型名称"
    if status_code == 429:
        if "quota" in lowered or "balance" in lowered or "insufficient" in lowered:
            return "AI 服务余额不足或已达配额上限（429）"
        return "AI 服务请求过于频繁（429），请稍后重试"
    if status_code >= 500:
        return f"AI 服务暂时不可用（HTTP {status_code}），请稍后重试"
    return f"AI 服务拒绝了本次请求（HTTP {status_code}）"


def extract_json_object(text: str) -> Optional[Dict[str, Any]]:
    """Extract a JSON object from raw model output, supporting fenced code blocks."""
    raw = (text or "").strip()
    if not raw:
        return None
    fenced = re.search(r"```(?:json)?\s*(\{.*?\})\s*```", raw, re.S | re.I)
    candidates = [fenced.group(1)] if fenced else []
    candidates.append(raw)
    start = raw.find("{")
    end = raw.rfind("}")
    if start != -1 and end > start:
        candidates.append(raw[start : end + 1])
    for candidate in candidates:
        try:
            parsed = json.loads(candidate)
            if isinstance(parsed, dict):
                return parsed
        except (ValueError, TypeError):
            continue
    return None


def _build_payload(
    creds: Dict[str, str],
    messages: List[Dict[str, str]],
    *,
    stream: bool,
    max_tokens: Optional[int] = None,
    temperature: Optional[float] = 0.3,
    include_reasoning: bool = True,
) -> Dict[str, Any]:
    payload: Dict[str, Any] = {
        "model": creds["model"],
        "messages": messages,
        "stream": stream,
    }
    if max_tokens is not None:
        payload["max_tokens"] = max_tokens
    if temperature is not None:
        payload["temperature"] = temperature
    effort = creds.get("reasoning_effort") or ""
    if include_reasoning and effort:
        payload["reasoning_effort"] = effort
    return payload


async def chat_json(
    creds: Dict[str, str],
    messages: List[Dict[str, str]],
    *,
    timeout: float = 45.0,
    max_tokens: int = 800,
) -> Dict[str, Any]:
    """Run a non-streaming completion and extract a JSON object."""
    url = completions_endpoint(creds["base_url"])
    headers = _auth_headers(creds["api_key"])
    try:
        async with httpx.AsyncClient(timeout=timeout, trust_env=True) as client:
            for include_reasoning in ([True, False] if creds.get("reasoning_effort") else [False]):
                payload = _build_payload(
                    creds,
                    messages,
                    stream=False,
                    max_tokens=max_tokens,
                    temperature=0.2,
                    include_reasoning=include_reasoning,
                )
                resp = await client.post(url, headers=headers, json=payload)
                if resp.status_code in {400, 422} and include_reasoning:
                    continue
                if resp.status_code >= 400:
                    raise ValueError(_safe_http_error(resp.status_code, resp.text[:400]))
                data = resp.json()
                choices = data.get("choices") or []
                content = ""
                if choices and isinstance(choices[0], dict):
                    msg = choices[0].get("message") or {}
                    content = msg.get("content") or ""
                parsed = extract_json_object(content)
                return parsed if parsed is not None else {}
    except ValueError:
        raise
    except httpx.TimeoutException:
        raise ValueError("AI 服务响应超时，请稍后重试") from None
    except httpx.HTTPError:
        raise ValueError("无法连接到 AI 服务，请检查网络或服务地址") from None
    return {}


async def stream_chat(
    creds: Dict[str, str],
    messages: List[Dict[str, str]],
    on_delta: Callable[[str], Awaitable[None] | None],
    *,
    timeout: float = 180.0,
    cancel_event: Optional[asyncio.Event] = None,
) -> str:
    """Stream completion deltas from an OpenAI-compatible SSE endpoint."""
    url = completions_endpoint(creds["base_url"])
    headers = _auth_headers(creds["api_key"])
    accumulated: List[str] = []
    try:
        async with httpx.AsyncClient(timeout=httpx.Timeout(timeout, connect=20.0), trust_env=True) as client:
            attempts = [True, False] if creds.get("reasoning_effort") else [False]
            for include_reasoning in attempts:
                if cancel_event and cancel_event.is_set():
                    raise asyncio.CancelledError()
                payload = _build_payload(
                    creds,
                    messages,
                    stream=True,
                    temperature=0.4,
                    include_reasoning=include_reasoning,
                )
                async with client.stream("POST", url, headers=headers, json=payload) as resp:
                    if resp.status_code in {400, 422} and include_reasoning:
                        await resp.aread()
                        continue
                    if resp.status_code >= 400:
                        raw = (await resp.aread()).decode("utf-8", errors="replace")
                        raise ValueError(_safe_http_error(resp.status_code, raw[:400]))

                    ctype = (resp.headers.get("content-type") or "").lower()
                    if "application/json" in ctype and "text/event-stream" not in ctype:
                        raw = (await resp.aread()).decode("utf-8", errors="replace")
                        data = json.loads(raw)
                        choices = data.get("choices") or []
                        content = ((choices[0].get("message") or {}).get("content") or "") if choices else ""
                        if content:
                            accumulated.append(content)
                            maybe = on_delta(content)
                            if asyncio.iscoroutine(maybe):
                                await maybe
                        return "".join(accumulated)

                    async for line in resp.aiter_lines():
                        if cancel_event and cancel_event.is_set():
                            raise asyncio.CancelledError()
                        text = line.strip()
                        if not text or text.startswith(":"):
                            continue
                        if not text.startswith("data:"):
                            continue
                        data_part = text[5:].strip()
                        if data_part == "[DONE]":
                            break
                        try:
                            chunk = json.loads(data_part)
                        except ValueError:
                            continue
                        choices = chunk.get("choices") or []
                        if not choices or not isinstance(choices[0], dict):
                            continue
                        delta = choices[0].get("delta") or {}
                        piece = delta.get("content")
                        if isinstance(piece, str) and piece:
                            accumulated.append(piece)
                            maybe = on_delta(piece)
                            if asyncio.iscoroutine(maybe):
                                await maybe
                    return "".join(accumulated)
    except (ValueError, asyncio.CancelledError):
        raise
    except httpx.TimeoutException:
        raise ValueError("AI 生成超时，请重试或缩短问题范围") from None
    except httpx.HTTPError:
        raise ValueError("连接 AI 服务中断，请检查网络后重试") from None
    return "".join(accumulated)


async def test_connection(creds: Dict[str, str], timeout: float = 25.0) -> Dict[str, Any]:
    """Send a minimal completion request to verify Base URL, model, and API key."""
    url = completions_endpoint(creds["base_url"])
    headers = _auth_headers(creds["api_key"])
    started = time.perf_counter()
    try:
        async with httpx.AsyncClient(timeout=timeout, trust_env=True) as client:
            attempts = [True, False] if creds.get("reasoning_effort") else [False]
            for include_reasoning in attempts:
                payload = _build_payload(
                    creds,
                    [{"role": "user", "content": "Reply with OK."}],
                    stream=False,
                    max_tokens=16,
                    temperature=0,
                    include_reasoning=include_reasoning,
                )
                resp = await client.post(url, headers=headers, json=payload)
                if resp.status_code in {400, 422} and include_reasoning:
                    continue
                if resp.status_code >= 400:
                    raise ValueError(_safe_http_error(resp.status_code, resp.text[:400]))
                data = resp.json()
                choices = data.get("choices") or []
                if not choices:
                    raise ValueError("AI 服务返回格式异常，未包含可用回复")
                latency_ms = int((time.perf_counter() - started) * 1000)
                return {"ok": True, "model": creds["model"], "latency_ms": latency_ms}
    except ValueError:
        raise
    except httpx.TimeoutException:
        raise ValueError("连接测试超时，请检查接口地址或网络状态") from None
    except httpx.HTTPError:
        raise ValueError("无法连接到 AI 服务，请检查接口地址和网络") from None
    raise ValueError("连接测试失败，请检查模型配置")
