"""Local OpenAI-compatible AI configuration; credentials never appear in public responses."""

from __future__ import annotations

import base64
import ctypes
import json
import os
import threading
from pathlib import Path
from urllib.parse import urlsplit

from base.runtime_paths import library_data_root

DEFAULT_BASE_URL = "https://api.deepseek.com/v1"
DEFAULT_MODEL = "deepseek-chat"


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
        return {"base_url": DEFAULT_BASE_URL, "model": DEFAULT_MODEL, "reasoning_effort": ""}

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
        return raw

    def _write(self, data: dict) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        temporary = self.path.with_suffix(".tmp")
        temporary.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        temporary.replace(self.path)

    def public(self) -> dict:
        with self.lock:
            data = self._load()
            base_url = str(data.get("base_url") or DEFAULT_BASE_URL)
            model = str(data.get("model") or DEFAULT_MODEL)
            has_key = bool(data.get("key"))
            return {
                "base_url": base_url,
                "model": model,
                "reasoning_effort": str(data.get("reasoning_effort") or ""),
                "has_key": has_key,
                "key_mask": "••••••••" if has_key else "",
                "configured": bool(has_key and base_url and model),
            }

    def save(
        self,
        base_url: str,
        model: str,
        api_key: str | None = None,
        reasoning_effort: str | None = None,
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
        if not model or len(model) > 200 or any(ord(char) < 32 for char in model):
            raise ValueError("请输入模型名称")
        with self.lock:
            data = self._load()
            if api_key is not None and api_key.strip():
                if len(api_key) > 4096:
                    raise ValueError("API Key 长度超出限制")
                data["key"] = self.cipher(api_key.strip())
            if not data.get("key"):
                raise ValueError("请先填写 API Key")
            data["base_url"] = base_url
            data["model"] = model
            data.pop("protocol", None)
            data.pop("preferences", None)
            data.pop("web_check", None)
            if reasoning_effort is not None:
                if reasoning_effort not in {"", "low", "medium", "high"}:
                    raise ValueError("请选择支持的推理等级")
                if reasoning_effort:
                    data["reasoning_effort"] = reasoning_effort
                else:
                    data.pop("reasoning_effort", None)
            self._write(data)
            return self.public()

    def credentials(self) -> dict:
        with self.lock:
            data = self._load()
            if not data.get("key") or not data.get("model") or not data.get("base_url"):
                raise ValueError("请先在设置中配置 AI 模型")
            row = {
                "base_url": str(data["base_url"]).rstrip("/"),
                "model": str(data["model"]),
                "api_key": self.cipher(data["key"], decrypt=True),
                "reasoning_effort": str(data.get("reasoning_effort") or ""),
            }
            return row

    def delete(self) -> dict:
        with self.lock:
            self._write(self._defaults())
            return self.public()


ai_config = AiConfig()
