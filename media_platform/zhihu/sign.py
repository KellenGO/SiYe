# -*- coding: utf-8 -*-
"""Pure-Python Zhihu x-zse-96 signature (ported from libs/zhihu.js, zero Node/execjs overhead)."""

from __future__ import annotations

import hashlib
import random
import re
from typing import Dict, List, Optional

_INIT_STR = "6fpLRqJO8M/c3jnYxFkUVC4ZIG12SiH=5v0mXDazWBTsuw7QetbKdoPyAl+hN9rgE"

_ZK = [
    1170614578, 1024848638, 1413669199, -343334464, -766094290, -1373058082, -143119608, -297228157,
    1933479194, -971186181, -406453910, 460404854, -547427574, -1891326262, -1679095901, 2119585428,
    -2029270069, 2035090028, -1521520070, -5587175, -77751101, -2094365853, -1243052806, 1579901135,
    1321810770, 456816404, -1391643889, -229302305, 330002838, -788960546, 363569021, -1947871109,
]

_ZB = [
    20, 223, 245, 7, 248, 2, 194, 209, 87, 6, 227, 253, 240, 128, 222, 91,
    237, 9, 125, 157, 230, 93, 252, 205, 90, 79, 144, 199, 159, 197, 186, 167,
    39, 37, 156, 198, 38, 42, 43, 168, 217, 153, 15, 103, 80, 189, 71, 191,
    97, 84, 247, 95, 36, 69, 14, 35, 12, 171, 28, 114, 178, 148, 86, 182,
    32, 83, 158, 109, 22, 255, 94, 238, 151, 85, 77, 124, 254, 18, 4, 26,
    123, 176, 232, 193, 131, 172, 143, 142, 150, 30, 10, 146, 162, 62, 224, 218,
    196, 229, 1, 192, 213, 27, 110, 56, 231, 180, 138, 107, 242, 187, 54, 120,
    19, 44, 117, 228, 215, 203, 53, 239, 251, 127, 81, 11, 133, 96, 204, 132,
    41, 115, 73, 55, 249, 147, 102, 48, 122, 145, 106, 118, 74, 190, 29, 16,
    174, 5, 177, 129, 63, 113, 99, 31, 161, 76, 246, 34, 211, 13, 60, 68,
    207, 160, 65, 111, 82, 165, 67, 169, 225, 57, 112, 244, 155, 51, 236, 200,
    233, 58, 61, 47, 100, 137, 185, 64, 17, 70, 234, 163, 219, 108, 170, 166,
    59, 149, 52, 105, 24, 212, 78, 173, 45, 0, 116, 226, 119, 136, 206, 135,
    175, 195, 25, 92, 121, 208, 126, 139, 3, 75, 141, 21, 130, 98, 241, 40,
    154, 66, 184, 49, 181, 46, 243, 88, 101, 183, 8, 23, 72, 188, 104, 179,
    210, 134, 250, 201, 164, 89, 216, 202, 220, 50, 221, 152, 140, 33, 235, 214,
]

_ARRAY_OFFSET = [48, 53, 57, 48, 53, 51, 102, 55, 100, 49, 53, 101, 48, 49, 100, 55]

_TC = (
    "3_2.0aR_sn77yn6O92wOB8hPZnQr0EMYxc4f18wNBUgpTQ6nxERFZfTY0-4Lm-h3_tufIwJS8gcxTgJS_"
    "AuPZNcXCTwxI78YxEM20s4PGDwN8gGcYAupMWufIoLVqr4gxrRPOI0cY7HL8qun9g93mFukyigcmebS_"
    "FwOYPRP0E4rZUrN9DDom3hnynAUMnAVPF_PhaueTFH9fQL39OCCqYTxfb0rfi9wfPhSM6vxGDJo_rBHpQ"
    "GNmBBLqPJHK2_w8C9eTVMO9Z9NOrMtfhGH_DgpM-BNM1DOxScLG3gg1Hre1FCXKQcXKkrSL1r9GWDXMk8"
    "wqBLNmbRH96BtOFqVZ7UYG3gC8D9cMS7Y9UrHLVCLZPJO8_CL_6GNCOg_zhJS8PbXmGTcBpgxfkieOPh"
    "Nfthtf2gC_qD3YOce8nCwG2uwBOqeMoML9NBC1xb9yk6SuJhHLK7SM6LVfCve_3vLKlqcL6TxL_UosDv"
    "HLxrHmWgxBQ8Xs"
)

_DC0_RE = re.compile(r"d_c0=([^;]+)")


def _u32(x: int) -> int:
    return x & 0xFFFFFFFF


def _rotl32(e: int, t: int) -> int:
    u = _u32(e)
    return _u32((u << t) | (u >> (32 - t)))


def _put_u32(e: int, out: List[int], idx: int) -> None:
    u = _u32(e)
    out[idx] = (u >> 24) & 0xFF
    out[idx + 1] = (u >> 16) & 0xFF
    out[idx + 2] = (u >> 8) & 0xFF
    out[idx + 3] = u & 0xFF


def _get_u32(buf: List[int], idx: int) -> int:
    return (
        ((buf[idx] & 0xFF) << 24)
        | ((buf[idx + 1] & 0xFF) << 16)
        | ((buf[idx + 2] & 0xFF) << 8)
        | (buf[idx + 3] & 0xFF)
    )


def _round_g(e: int) -> int:
    u = _u32(e)
    n0 = _ZB[(u >> 24) & 0xFF]
    n1 = _ZB[(u >> 16) & 0xFF]
    n2 = _ZB[(u >> 8) & 0xFF]
    n3 = _ZB[u & 0xFF]
    r = (n0 << 24) | (n1 << 16) | (n2 << 8) | n3
    return r ^ _rotl32(r, 2) ^ _rotl32(r, 10) ^ _rotl32(r, 18) ^ _rotl32(r, 24)


def _block_round(e: List[int]) -> List[int]:
    n = [0] * 36
    n[0] = _get_u32(e, 0)
    n[1] = _get_u32(e, 4)
    n[2] = _get_u32(e, 8)
    n[3] = _get_u32(e, 12)
    for r in range(32):
        o = _round_g(n[r + 1] ^ n[r + 2] ^ n[r + 3] ^ _u32(_ZK[r]))
        n[r + 4] = n[r] ^ o
    out = [0] * 16
    _put_u32(n[35], out, 0)
    _put_u32(n[34], out, 4)
    _put_u32(n[33], out, 8)
    _put_u32(n[32], out, 12)
    return out


def _chain_blocks(e: List[int], t: List[int]) -> List[int]:
    out: List[int] = []
    for i in range(0, len(e), 16):
        block = e[i : i + 16]
        mixed = [block[c] ^ t[c] for c in range(16)]
        t = _block_round(mixed)
        out.extend(t)
    return out


def _encode_head(head: List[int]) -> List[int]:
    mixed = [(head[i] ^ _ARRAY_OFFSET[i]) ^ 42 for i in range(len(head))]
    return _block_round(mixed)


def _encode_triplet(ar: List[int]) -> List[int]:
    e = (ar[0] & 0xFF) | ((ar[1] & 0xFF) << 8) | ((ar[2] & 0xFF) << 16)
    return [e & 63, (e >> 6) & 63, (e >> 12) & 63, (e >> 18) & 63]


def get_zse_96(encode_md5: str, rand_byte: Optional[int] = None) -> str:
    prefix = int(rand_byte) & 0x7F if rand_byte is not None else random.randrange(127)
    init_array: List[int] = [prefix, 0] + [ord(ch) for ch in encode_md5]
    while len(init_array) < 48:
        init_array.append(14)
    head = _encode_head(init_array[:16])
    tail = _chain_blocks(init_array[16:48], head)
    buf = head + tail
    for idx in range(47, -1, -4):
        buf[idx] ^= 58
    buf.reverse()
    encoded_idx: List[int] = []
    for j in range(3, len(buf) + 1, 3):
        encoded_idx.extend(_encode_triplet(buf[j - 3 : j]))
    body = "".join(_INIT_STR[i] for i in encoded_idx)
    return f"2.0_{body}"


def get_sign(url: str, cookies: str, *, rand_byte: Optional[int] = None) -> Dict[str, str]:
    match = _DC0_RE.search(cookies or "")
    dc0 = match.group(1) if match else ""
    joined = f"101_3_3.0+{url}+{dc0}+{_TC}"
    md5_hex = hashlib.md5(joined.encode("utf-8")).hexdigest()
    return {
        "x-zst-81": _TC,
        "x-zse-96": get_zse_96(md5_hex, rand_byte=rand_byte),
    }
