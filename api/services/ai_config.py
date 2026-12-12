"""Local OpenAI-compatible AI configuration; credentials never appear in public responses."""

from __future__ import annotations

import base64
import ctypes
import json
import os
import threading
import uuid
from datetime import datetime, timezone
from pathlib import Path
from typing import Optional
from urllib.parse import urlsplit

from base.runtime_paths import library_data_root

DEFAULT_BASE_URL = "https://api.deepseek.com/v1"
DEFAULT_MODEL = "deepseek-chat"


def mask_api_key(raw: str) -> str:
    """Return a non-reversible display mask for an API key."""
    s = (raw or "").strip()
    if len(s) >= 10:
        return f"{s[:4]}••••{s[-4:]}"
    if len(s) >= 6:
        return f"{s[:2]}••••{s[-2:]}"
    if s:
        return "••••••••"
    return ""


def _infer_profile_name(base_url: str, model: str) -> str:
    host = (urlsplit(base_url).hostname or "").lower()
    if "deepseek.com" in host:
        return "DeepSeek"
    if "generativelanguage.googleapis.com" in host:
        return "Gemini"
    if "openai.com" in host:
        return "OpenAI"
    return host or (model or "").strip() or "自定义模型"


def _service_origin(base_url: str) -> tuple[str, str | None, int | None]:
    url = urlsplit(base_url)
    port = url.port if url.port is not None else {"http": 80, "https": 443}.get(url.scheme)
    return url.scheme, url.hostname, port


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


def protect_key(value: str, decrypt: bool = False) -> str:
    """Encrypt or decrypt a secret using Windows DPAPI (CurrentUser scope)."""
    if os.name != "nt":
        raise ValueError("API Key 的本机加密保存目前仅支持 Windows")
    from ctypes import wintypes

    class Blob(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("data", ctypes.POINTER(ctypes.c_byte))]

    raw = base64.b64decode(value, validate=True) if decrypt else value.encode("utf-8")
    buffer = ctypes.create_string_buffer(raw)
    source = Blob(len(raw), ctypes.cast(buffer, ctypes.POINTER(ctypes.c_byte)))
    target = Blob()
    crypt = ctypes.WinDLL("crypt32", use_last_error=True)
    operation = crypt.CryptUnprotectData if decrypt else crypt.CryptProtectData
    operation.argtypes = [
        ctypes.POINTER(Blob), ctypes.c_void_p, ctypes.c_void_p,
        ctypes.c_void_p, ctypes.c_void_p, wintypes.DWORD, ctypes.POINTER(Blob),
    ]
    operation.restype = wintypes.BOOL
    if not operation(ctypes.byref(source), None, None, None, None, 1, ctypes.byref(target)):
        raise ValueError("无法读取本机 API Key，请重新保存配置")
    try:
        decoded = ctypes.string_at(target.data, target.size)
        return decoded.decode("utf-8") if decrypt else base64.b64encode(decoded).decode("ascii")
    finally:
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel.LocalFree.argtypes = [ctypes.c_void_p]
        kernel.LocalFree(ctypes.cast(target.data, ctypes.c_void_p))


class AiConfig:
    """Thread-safe local AI service config with Windows DPAPI key protection."""

    def __init__(self, path=None, cipher=protect_key, legacy_path=None):
        self.path = Path(path) if path else library_data_root() / "ai-config.json"
        if legacy_path is not None:
            self.legacy_path = Path(legacy_path)
        elif path is None:
            self.legacy_path = library_data_root() / "research-ai.json"
        else:
            self.legacy_path = None
        self.cipher = cipher
        self.lock = threading.RLock()

    def _defaults(self) -> dict:
        return {"version": 2, "active_id": None, "profiles": []}

    def _normalize_store(self, raw: dict) -> dict:
        if raw.get("version") == 2 and isinstance(raw.get("profiles"), list):
            profiles = [p for p in raw["profiles"] if isinstance(p, dict) and p.get("id")]
            active_id = raw.get("active_id")
            if active_id and not any(p["id"] == active_id for p in profiles):
                active_id = profiles[0]["id"] if profiles else None
            if not active_id and profiles:
                active_id = profiles[0]["id"]
            return {"version": 2, "active_id": active_id, "profiles": profiles}

        # Migrate legacy single-profile v1 / research-ai.json format in memory
        if raw.get("key"):
            base_url = str(raw.get("base_url") or DEFAULT_BASE_URL).strip().rstrip("/")
            model = str(raw.get("model") or DEFAULT_MODEL).strip()
            effort = str(raw.get("reasoning_effort") or "")
            if effort not in {"", "low", "medium", "high"}:
                effort = ""
            profile = {
                "id": "default",
                "name": str(raw.get("name") or _infer_profile_name(base_url, model)),
                "base_url": base_url,
                "model": model,
                "key": raw["key"],
                "key_mask": str(raw.get("key_mask") or "••••••••"),
                "reasoning_effort": effort,
                "updated_at": str(raw.get("updated_at") or ""),
            }
            return {"version": 2, "active_id": "default", "profiles": [profile]}
        return self._defaults()

    def _load(self) -> dict:
        source = self.path
        if not source.exists() and self.legacy_path is not None and self.legacy_path.exists():
            source = self.legacy_path
        if not source.exists():
            return self._defaults()
        try:
            raw = json.loads(source.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            raise ValueError("AI 配置无法读取，请检查本机配置文件") from None
        if not isinstance(raw, dict):
            return self._defaults()
        return self._normalize_store(raw)

    def _write(self, data: dict) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        temporary = self.path.with_suffix(".tmp")
        temporary.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        temporary.replace(self.path)

    @staticmethod
    def _find_profile(data: dict, profile_id: Optional[str]) -> Optional[dict]:
        profiles = data.get("profiles") or []
        if profile_id:
            return next((p for p in profiles if p.get("id") == profile_id), None)
        active_id = data.get("active_id")
        if active_id:
            hit = next((p for p in profiles if p.get("id") == active_id), None)
            if hit is not None:
                return hit
        return profiles[0] if profiles else None

    @staticmethod
    def _public_profile(profile: dict, active_id: Optional[str]) -> dict:
        base_url = str(profile.get("base_url") or DEFAULT_BASE_URL)
        model = str(profile.get("model") or DEFAULT_MODEL)
        has_key = bool(profile.get("key"))
        return {
            "id": str(profile["id"]),
            "name": str(profile.get("name") or _infer_profile_name(base_url, model)),
            "base_url": base_url,
            "model": model,
            "reasoning_effort": str(profile.get("reasoning_effort") or ""),
            "vision_enabled": profile.get("vision_enabled") is True,
            "has_key": has_key,
            "key_mask": str(profile.get("key_mask") or ("••••••••" if has_key else "")) if has_key else "",
            "is_active": str(profile["id"]) == str(active_id or ""),
            "updated_at": str(profile.get("updated_at") or ""),
        }

    def public(self) -> dict:
        with self.lock:
            data = self._load()
            active = self._find_profile(data, None)
            active_id = str(active["id"]) if active is not None else None
            profiles_pub = [self._public_profile(p, active_id) for p in (data.get("profiles") or [])]
            if active is None:
                return {
                    "base_url": DEFAULT_BASE_URL,
                    "model": DEFAULT_MODEL,
                    "reasoning_effort": "",
                    "has_key": False,
                    "key_mask": "",
                    "configured": False,
                    "active_id": None,
                    "active_name": "",
                    "profiles": profiles_pub,
                }
            active_pub = self._public_profile(active, active_id)
            return {
                "base_url": active_pub["base_url"],
                "model": active_pub["model"],
                "reasoning_effort": active_pub["reasoning_effort"],
                "has_key": active_pub["has_key"],
                "key_mask": active_pub["key_mask"],
                "configured": bool(active_pub["has_key"] and active_pub["base_url"] and active_pub["model"]),
                "active_id": active_id,
                "active_name": active_pub["name"],
                "profiles": profiles_pub,
            }

    def save_profile(
        self,
        base_url: str,
        model: str,
        api_key: str | None = None,
        reasoning_effort: str | None = None,
        *,
        name: str | None = None,
        profile_id: str | None = None,
        activate: bool = True,
        vision_enabled: bool | None = None,
    ) -> dict:
        base_url = (base_url or "").strip().rstrip("/")
        model = (model or "").strip()
        url = urlsplit(base_url)
        if (
            url.scheme not in {"http", "https"}
            or not url.hostname
            or url.username
            or url.password
            or url.query
            or url.fragment
            or len(base_url) > 500
        ):
            raise ValueError("请输入有效的服务基础地址，例如 https://api.deepseek.com/v1（不要填写完整请求接口）")
        if url.path.rstrip("/").endswith(("/chat/completions", "/messages")):
            raise ValueError("请输入服务基础地址，不要包含 /chat/completions 或 /messages")
        try:
            origin = _service_origin(base_url)
        except ValueError:
            raise ValueError("请输入有效的服务基础地址和端口") from None
        if not model or len(model) > 200 or any(ord(char) < 32 for char in model):
            raise ValueError("请输入模型名称")
        if reasoning_effort is not None and reasoning_effort not in {"", "low", "medium", "high"}:
            raise ValueError("请选择支持的推理等级")

        clean_name = (name or "").strip()[:60] or _infer_profile_name(base_url, model)

        with self.lock:
            data = self._load()
            profiles = list(data.get("profiles") or [])
            existing = None
            if profile_id:
                existing = next((p for p in profiles if p.get("id") == profile_id), None)
                if existing is None:
                    raise ValueError("找不到对应的 AI 配置")

            if api_key is not None and api_key.strip():
                cleaned_key = api_key.strip()
                if len(cleaned_key) > 4096:
                    raise ValueError("API Key 长度超出限制")
                encrypted_key = self.cipher(cleaned_key)
                key_mask = mask_api_key(cleaned_key)
            elif existing and existing.get("key"):
                try:
                    existing_origin = _service_origin(str(existing.get("base_url") or ""))
                except ValueError:
                    existing_origin = None
                if existing_origin != origin:
                    raise ValueError("服务地址已更改，请重新填写对应服务的 API Key")
                encrypted_key = existing["key"]
                key_mask = str(existing.get("key_mask") or "••••••••")
            else:
                raise ValueError("请先填写 API Key")

            effort_val = (
                reasoning_effort
                if reasoning_effort is not None
                else str((existing or {}).get("reasoning_effort") or "")
            )
            now = _now_iso()
            if vision_enabled is None:
                # A quick switch of model or endpoint must not inherit permission to send images.
                vision_enabled = bool(existing and existing.get("vision_enabled") is True
                                      and existing.get("base_url") == base_url and existing.get("model") == model)

            if existing is not None:
                existing["name"] = clean_name
                existing["base_url"] = base_url
                existing["model"] = model
                existing["key"] = encrypted_key
                existing["key_mask"] = key_mask
                existing["reasoning_effort"] = effort_val
                existing["vision_enabled"] = vision_enabled
                existing["updated_at"] = now
                target_id = existing["id"]
            else:
                target_id = uuid.uuid4().hex[:10]
                profiles.append(
                    {
                        "id": target_id,
                        "name": clean_name,
                        "base_url": base_url,
                        "model": model,
                        "key": encrypted_key,
                        "key_mask": key_mask,
                        "reasoning_effort": effort_val,
                        "vision_enabled": vision_enabled,
                        "updated_at": now,
                    }
                )

            data["version"] = 2
            data["profiles"] = profiles
            if activate or not data.get("active_id"):
                data["active_id"] = target_id
            self._write(data)
            return self.public()

    def save(
        self,
        base_url: str,
        model: str,
        api_key: str | None = None,
        reasoning_effort: str | None = None,
        *,
        name: str | None = None,
        profile_id: str | None = None,
        vision_enabled: bool | None = None,
    ) -> dict:
        with self.lock:
            data = self._load()
            target_id = profile_id
            if not target_id:
                active = self._find_profile(data, None)
                target_id = active["id"] if active is not None else None
            return self.save_profile(
                base_url=base_url,
                model=model,
                api_key=api_key,
                reasoning_effort=reasoning_effort,
                name=name,
                profile_id=target_id,
                activate=True,
                vision_enabled=vision_enabled,
            )

    def activate_profile(self, profile_id: str) -> dict:
        with self.lock:
            data = self._load()
            target = self._find_profile(data, profile_id)
            if target is None or target.get("id") != profile_id:
                raise ValueError("找不到对应的 AI 配置")
            data["active_id"] = profile_id
            self._write(data)
            return self.public()

    def delete_profile(self, profile_id: str) -> dict:
        with self.lock:
            data = self._load()
            profiles = list(data.get("profiles") or [])
            remaining = [p for p in profiles if p.get("id") != profile_id]
            if len(remaining) == len(profiles):
                raise ValueError("找不到对应的 AI 配置")
            data["profiles"] = remaining
            if data.get("active_id") == profile_id:
                data["active_id"] = remaining[0]["id"] if remaining else None
            self._write(data)
            return self.public()

    def credentials(self, profile_id: str | None = None) -> dict:
        with self.lock:
            data = self._load()
            target = self._find_profile(data, profile_id)
            if profile_id and (target is None or target.get("id") != profile_id):
                raise ValueError("找不到对应的 AI 配置")
            if not target or not target.get("key") or not target.get("model") or not target.get("base_url"):
                raise ValueError("请先在设置中配置 AI 模型")
            return {
                "base_url": str(target["base_url"]).rstrip("/"),
                "model": str(target["model"]),
                "api_key": self.cipher(target["key"], decrypt=True),
                "reasoning_effort": str(target.get("reasoning_effort") or ""),
                "vision_enabled": target.get("vision_enabled") is True,
            }

    def delete(self) -> dict:
        with self.lock:
            self._write(self._defaults())
            return self.public()


ai_config = AiConfig()
