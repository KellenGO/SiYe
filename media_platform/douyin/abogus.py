# -*- coding: utf-8 -*-
"""Pure-Python SM3 and Douyin a_bogus request signing.

Ported from the Apache-2.0 implementations in:
- Evil0ctal/Douyin_TikTok_Download_API (src/dtk/signing/native/abogus.py, bdms.js 1.0.1.19-fix.01)
- margbug01/MyDouyin (internal/sign/sm3.go, internal/sign/abogus.go)
"""

from __future__ import annotations

import random
import struct
import threading
import time
from typing import Dict, List, Optional

SALT = "dhzx"
PAYLOAD_KEY = bytes([0xD3])
PAGE_ID = 6241
AID = 6383
FORTNIGHT_EPOCH = 1_721_836_800_000

ALPHABET_S3 = "ckdp1h4ZKsUB80/Mfvw36XIgR25+WQAlEi7NLboqYTOPuzmFjJnryx9HVGDaStCe"
ALPHABET_S4 = "Dkdpgh2ZmsQB80/MfvV36XI1R45-WUAlEixNLwoqYTOPuzKFjJnry79HbGcaStCe"
DEFAULT_BROWSER_INFO = "1920|947|1920|1032|1920|1032|1920|1080|Win32"
DEFAULT_USER_AGENT = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    "AppleWebKit/537.36 (KHTML, like Gecko) "
    "Chrome/125.0.0.0 Safari/537.36"
)

_NOISE_MASKS = (0x91, 0x42, 0x2C)
_DATA_MASKS = (0x6E, 0xBD, 0xD3)
_FIELD_ORDER = (
    34, 44, 56, 61, 73, 29, 70, 45, 35, 49, 38, 66, 51, 68, 28, 48, 64, 47, 30, 71,
    26, 55, 31, 69, 59, 40, 62, 63, 27, 72, 41, 74, 57, 52, 42, 39, 33, 67, 53, 43,
    65, 46, 36, 24, 60, 32, 79, 80, 84, 85,
)

_SM3_IV = [
    0x7380166F, 0x4914B2B9, 0x172442D7, 0xDA8A0600,
    0xA96F30BC, 0x163138AA, 0xE38DEE4D, 0xB0FB0E4E,
]


def _rotl32(x: int, n: int) -> int:
    u = x & 0xFFFFFFFF
    n &= 31
    if n == 0:
        return u
    return ((u << n) | (u >> (32 - n))) & 0xFFFFFFFF


def sm3(msg: bytes) -> bytes:
    """Compute GB/T 32905-2016 SM3 digest (32 bytes)."""
    state = list(_SM3_IV)
    bit_len = len(msg) * 8
    padded = bytearray(msg)
    padded.append(0x80)
    while len(padded) % 64 != 56:
        padded.append(0)
    padded.extend(struct.pack(">Q", bit_len))

    for off in range(0, len(padded), 64):
        w = list(struct.unpack(">16I", padded[off : off + 64]))
        for j in range(16, 68):
            x = w[j - 16] ^ w[j - 9] ^ _rotl32(w[j - 3], 15)
            p1 = x ^ _rotl32(x, 15) ^ _rotl32(x, 23)
            w.append(p1 ^ _rotl32(w[j - 13], 7) ^ w[j - 6])

        a, b, c, d, e, f, g, h = state
        for j in range(64):
            if j < 16:
                t = 0x79CC4519
                ff = a ^ b ^ c
                gg = e ^ f ^ g
            else:
                t = 0x7A879D8A
                ff = (a & b) | (a & c) | (b & c)
                gg = (e & f) | ((~e & 0xFFFFFFFF) & g)
            a12 = _rotl32(a, 12)
            ss1 = _rotl32((a12 + e + _rotl32(t, j)) & 0xFFFFFFFF, 7)
            ss2 = ss1 ^ a12
            tt1 = (ff + d + ss2 + (w[j] ^ w[j + 4])) & 0xFFFFFFFF
            tt2 = (gg + h + ss1 + w[j]) & 0xFFFFFFFF
            d = c
            c = _rotl32(b, 9)
            b = a
            a = tt1
            h = g
            g = _rotl32(f, 19)
            f = e
            e = tt2 ^ _rotl32(tt2, 9) ^ _rotl32(tt2, 17)

        for idx, val in enumerate((a, b, c, d, e, f, g, h)):
            state[idx] ^= val

    return struct.pack(">8I", *state)


def _js_bytes(text: str) -> bytes:
    encoded = text.encode("utf-16-le")
    out = bytearray()
    for off in range(0, len(encoded), 2):
        lo = encoded[off]
        hi = encoded[off + 1]
        if hi != 0:
            out.append(hi)
        out.append(lo)
    return bytes(out)


def _digest_twice(text: str) -> bytes:
    return sm3(sm3((text + SALT).encode("utf-8")))


def _canary_of(digest: bytes, sentinel: int, offset: int, fallback: int) -> int:
    for b in digest[offset:]:
        if b != sentinel:
            return b
    return fallback & 0xFF


def _rc4(key: bytes, data: bytes) -> bytes:
    box = [255 - i for i in range(256)]
    j = 0
    klen = len(key)
    for i in range(256):
        j = (j * box[i] + j + key[i % klen]) % 256
        box[i], box[j] = box[j], box[i]
    out = bytearray(len(data))
    i = 0
    j = 0
    for n, ch in enumerate(data):
        i = (i + 1) % 256
        j = (j + box[i]) % 256
        box[i], box[j] = box[j], box[i]
        out[n] = ch ^ box[(box[i] + box[j]) % 256]
    return bytes(out)


def _b64(data: bytes, alphabet: str) -> str:
    out: List[str] = []
    for off in range(0, len(data), 3):
        chunk = data[off : off + 3]
        b0 = chunk[0]
        b1 = chunk[1] if len(chunk) > 1 else 0
        b2 = chunk[2] if len(chunk) > 2 else 0
        v = (b0 << 16) | (b1 << 8) | b2
        for idx, shift in enumerate((18, 12, 6, 0)):
            if idx <= len(chunk):
                out.append(alphabet[(v >> shift) & 0x3F])
    while len(out) % 4 != 0:
        out.append("=")
    return "".join(out)


class ABogusSigner:
    """Thread-safe Douyin a_bogus signer for a browser User-Agent."""

    def __init__(
        self,
        user_agent: str = DEFAULT_USER_AGENT,
        browser_info: str = DEFAULT_BROWSER_INFO,
        seed: Optional[int] = None,
    ) -> None:
        self.user_agent = (user_agent or DEFAULT_USER_AGENT).strip()
        self.browser_info = browser_info
        self._lock = threading.Lock()
        self._rng = random.Random(seed)

    def _probe_noise(self) -> int:
        v = self._rng.randrange(240)
        if v > 109:
            v += (v % 2) + 1
        return v & 0xFF

    def _mask_pair(self, a: int, b: int, low: int = -1, high: int = -1) -> bytes:
        noise = self._rng.randrange(65535)
        if low < 0:
            low = noise & 0xFF
        if high < 0:
            high = (noise >> 8) & 0xFF
        l_val = low & 0xFF
        h_val = high & 0xFF
        return bytes([
            (l_val & 0xAA) | (a & 0x55),
            (l_val & 0x55) | (a & 0xAA),
            (h_val & 0xAA) | (b & 0x55),
            (h_val & 0x55) | (b & 0xAA),
        ])

    def _expand_noise(self, body: bytes) -> bytes:
        out = bytearray()
        for off in range(0, len(body), 3):
            g = body[off : off + 3]
            if len(g) < 3:
                out.append(g[0])
                if len(g) > 1 and g[1] != 0:
                    out.append(g[1])
                continue
            noise = self._rng.randrange(1000) & 0xFF
            for i in range(3):
                out.append((noise & _NOISE_MASKS[i]) | (g[i] & _DATA_MASKS[i]))
            out.append((g[0] & _NOISE_MASKS[0]) | (g[1] & _NOISE_MASKS[1]) | (g[2] & _NOISE_MASKS[2]))
        return bytes(out)

    def _fields(self, query: str, body: str, now_ms: int) -> Dict[int, int]:
        qd = _digest_twice(query)
        bd = _digest_twice(body)
        ud_in = _b64(_rc4(bytes([0, 1, 14]), _js_bytes(self.user_agent)), ALPHABET_S3).encode("utf-8")
        ud = sm3(ud_in)

        browser_bytes = _js_bytes(self.browser_info)
        tail_bytes = _js_bytes(f"{(now_ms + 3) & 0xFF},")

        f: Dict[int, int] = {
            24: 41,
            26: ((now_ms - FORTNIGHT_EPOCH) // (1000 * 60 * 60 * 24 * 14)) & 0xFF,
            27: 6,
            28: 3,
            35: 1,
            36: 0,
            38: 0x21,
            39: 0,
            66: 3,
            79: len(browser_bytes) & 0xFF,
            80: (len(browser_bytes) >> 8) & 0xFF,
            84: len(tail_bytes) & 0xFF,
            85: (len(tail_bytes) >> 8) & 0xFF,
        }

        def put_le(first: int, val: int, count: int) -> None:
            for i in range(count):
                f[first + i] = (val >> (8 * i)) & 0xFF

        put_le(29, now_ms, 6)
        put_le(44, 14, 4)
        put_le(40, 0, 4)
        put_le(60, now_ms - 1, 6)
        put_le(67, PAGE_ID, 4)
        put_le(71, AID, 4)

        def chain(d: bytes, slots: tuple[int, int, int], i0: int, i1: int, canary: tuple[int, int, int]) -> None:
            f[slots[0]] = d[i0]
            f[slots[1]] = d[i1]
            f[slots[2]] = _canary_of(d, canary[1], canary[0], canary[2])

        chain(qd, (48, 49, 51), 9, 18, (3, 11, 12))
        chain(bd, (52, 53, 55), 10, 19, (4, 8, 9))
        chain(ud, (56, 57, 59), 11, 21, (5, 12, 13))
        return f

    def sign(self, query: str, body: str = "", now_ms: Optional[int] = None) -> str:
        with self._lock:
            ts = int(now_ms if now_ms is not None else time.time() * 1000)
            f = self._fields(query, body, ts)
            version = bytearray(self._mask_pair(1, 0, -1, -1))
            version.extend(self._mask_pair(1, 0, self._probe_noise(), (self._rng.randrange(255) & 0x4D) | 0xB2))

            checksum = 0
            for b in version:
                checksum ^= b

            plain = bytearray()
            for n in _FIELD_ORDER:
                val = f[n] & 0xFF
                checksum ^= val
                plain.append(val)
            plain.extend(_js_bytes(self.browser_info))
            plain.extend(_js_bytes(f"{(ts + 3) & 0xFF},"))
            plain.append(checksum & 0xFF)

            header = self._mask_pair(3, 82, -1, self._rng.randrange(40))
            frame = self._expand_noise(bytes(plain))
            sealed = _rc4(PAYLOAD_KEY, bytes(version) + frame)
            return _b64(header + sealed, ALPHABET_S4)


def sign_abogus(query: str, body: str = "", user_agent: str = DEFAULT_USER_AGENT, now_ms: Optional[int] = None) -> str:
    return ABogusSigner(user_agent=user_agent).sign(query=query, body=body, now_ms=now_ms)
