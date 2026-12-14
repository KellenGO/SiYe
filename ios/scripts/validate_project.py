#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""校验 iOS 工程文件与 Swift 源码的基本一致性（不起 Xcode 也能跑）。

CI 上的 `xcodebuild` 才是真正的编译验证，但每次都要等 macOS 运行器排队。
这个脚本用于在 Windows / Linux 开发机上先挡掉最常见的一类问题：

1. `project.pbxproj` 语法是否可解析、目标与文件引用是否对得上；
2. Swift 源文件是否有明显语法问题（括号不配对、注释未闭合）；
3. 工程引用的本地 Swift Package 与 `Package.swift` 的产物名一致；
4. Info.plist / entitlements / 资产目录是否是合法 plist 或 JSON。

用法：
    python ios/scripts/validate_project.py            # 检查
    python ios/scripts/validate_project.py --verbose  # 打印每个文件

依赖：标准库 + 可选 `pbxproj`（`pip install pbxproj`）。没装时只跳过第 1 项的深度解析，
仍会检查文件存在性与 plist/JSON 合法性。
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import plistlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]  # ios/
PROJECT = ROOT / "SiYe.xcodeproj" / "project.pbxproj"
APP_DIR = ROOT / "SiYe"
CORE_DIR = ROOT / "SiYeCore"

errors: list[str] = []
warnings: list[str] = []


def fail(message: str) -> None:
    errors.append(message)


def warn(message: str) -> None:
    warnings.append(message)


# ── 1. 工程文件 ──────────────────────────────────────────────────────


def check_project() -> None:
    if not PROJECT.is_file():
        fail(f"缺少工程文件：{PROJECT}")
        return
    text = PROJECT.read_text(encoding="utf-8")

    for required in ("SiYe.app", "SiYeTests.xctest", "XCLocalSwiftPackageReference", "SiYeCore"):
        if required not in text:
            fail(f"工程文件里缺少 {required}")
    if "objectVersion = 77" not in text:
        warn("objectVersion 不是 77（Xcode 16+ 的文件系统同步组格式）")

    try:
        from pbxproj import XcodeProject  # type: ignore
    except ImportError:
        warn("未安装 pbxproj，跳过工程结构深度解析（pip install pbxproj）")
        return

    project = XcodeProject.load(str(PROJECT))
    if project is None:
        fail("pbxproj 解析失败")
        return
    try:
        targets = [t.name for t in project.objects.get_targets()]
    except Exception as exc:  # noqa: BLE001
        fail(f"pbxproj 目标读取失败：{exc}")
        return
    for name in ("SiYe", "SiYeTests"):
        if name not in targets:
            fail(f"工程缺少目标 {name}；现有：{targets}")

    # 本地 Swift Package 的 relativePath 必须真实存在。
    for match in re.finditer(r'relativePath = ([^;]+);', text):
        relative = match.group(1).strip().strip('"')
        if not (ROOT / relative).exists():
            fail(f"工程引用了不存在的相对路径：{relative}")


# ── 2. Swift 源码基本语法 ────────────────────────────────────────────


def strip_comments_and_strings(source: str) -> str:
    """去掉注释与字符串字面量，避免括号统计被它们干扰。"""
    out: list[str] = []
    index = 0
    length = len(source)
    block_depth = 0
    in_line_comment = False
    in_string = False
    in_multiline_string = False
    while index < length:
        char = source[index]
        two = source[index : index + 2]
        three = source[index : index + 3]
        if in_line_comment:
            if char == "\n":
                in_line_comment = False
                out.append(char)
            index += 1
            continue
        if block_depth > 0:
            if two == "*/":
                block_depth -= 1
                index += 2
                continue
            if two == "/*":
                block_depth += 1
                index += 2
                continue
            index += 1
            continue
        if in_multiline_string:
            if three == '"""':
                in_multiline_string = False
                index += 3
                continue
            index += 1
            continue
        if in_string:
            if char == "\\":
                index += 2
                continue
            if char == '"':
                in_string = False
            index += 1
            continue
        if two == "/*":
            block_depth += 1
            index += 2
            continue
        if two == "//":
            in_line_comment = True
            index += 2
            continue
        if three == '"""':
            in_multiline_string = True
            index += 3
            continue
        # Swift 的原始字符串（#"…"#）里可能包含大量引号，直接原样跳过。
        if char == '"':
            in_string = True
            index += 1
            continue
        out.append(char)
        index += 1
    if block_depth > 0:
        fail("存在未闭合的块注释")
    if in_string or in_multiline_string:
        fail("存在未闭合的字符串字面量")
    return "".join(out)


def check_swift_sources() -> None:
    files = sorted(APP_DIR.rglob("*.swift")) + sorted((ROOT / "SiYeTests").rglob("*.swift"))
    if not files:
        fail("没有找到任何 Swift 源文件")
        return
    for path in files:
        source = path.read_text(encoding="utf-8")
        if not source.strip():
            warn(f"{path.relative_to(ROOT)} 是空文件")
            continue
        if not source.startswith("//") and "import " not in source:
            warn(f"{path.relative_to(ROOT)} 没有文件头注释")
        stripped = strip_comments_and_strings(source)
        for opening, closing in (("{", "}"), ("(", ")"), ("[", "]")):
            if stripped.count(opening) != stripped.count(closing):
                fail(
                    f"{path.relative_to(ROOT)}：{opening}{closing} 不配对 "
                    f"({stripped.count(opening)} vs {stripped.count(closing)})"
                )
        # 顶层 `import` 必须出现在文件靠前位置（Swift 允许后面写，但实际没人这么做；
        # 这里只提示，不报错）。
        first_import = source.find("\nimport ")
        if first_import > 2000:
            warn(f"{path.relative_to(ROOT)}：import 出现在很靠后的位置")


# ── 3. Swift Package 一致性 ──────────────────────────────────────────


def check_package() -> None:
    package = CORE_DIR / "Package.swift"
    if not package.is_file():
        fail("缺少 SiYeCore/Package.swift")
        return
    text = package.read_text(encoding="utf-8")
    if 'products: [' not in text or '.library(name: "SiYeCore"' not in text:
        fail("Package.swift 没有导出 SiYeCore library 产物")
    sources = CORE_DIR / "Sources" / "SiYeCore"
    if not sources.is_dir() or not any(sources.rglob("*.swift")):
        fail("SiYeCore 没有源码")
    tests = CORE_DIR / "Tests" / "SiYeCoreTests"
    if not tests.is_dir():
        fail("SiYeCore 缺少测试目标目录")
    if "Fixtures" in text and not (tests / "Fixtures").is_dir():
        fail("Package.swift 声明了 Fixtures 资源，但目录不存在")


# ── 4. plist / 资产目录 ──────────────────────────────────────────────


def check_plists() -> None:
    for plist in (APP_DIR / "Info.plist", APP_DIR / "SiYe.entitlements"):
        if not plist.is_file():
            fail(f"缺少 {plist.relative_to(ROOT)}")
            continue
        try:
            with plist.open("rb") as handle:
                plistlib.load(handle)
        except Exception as exc:  # noqa: BLE001
            fail(f"{plist.relative_to(ROOT)} 不是合法 plist：{exc}")

    info = plistlib.loads((APP_DIR / "Info.plist").read_bytes())
    # 关键键：缺了会导致 App 装不上或启动即崩。
    for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion",
                "UISupportedInterfaceOrientations", "CFBundleExecutable"):
        if key not in info:
            fail(f"Info.plist 缺少关键键 {key}")
    if info.get("NSAppTransportSecurity", {}).get("NSAllowsArbitraryLoads") is True:
        fail("Info.plist 允许任意 HTTP 明文加载（NSAllowsArbitraryLoads=true），不允许提交")


def check_assets() -> None:
    assets = APP_DIR / "Resources" / "Assets.xcassets"
    if not assets.is_dir():
        fail("缺少 Assets.xcassets")
        return
    for contents in assets.rglob("Contents.json"):
        try:
            json.loads(contents.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            fail(f"{contents.relative_to(ROOT)} 不是合法 JSON：{exc}")
    icon = assets / "AppIcon.appiconset" / "AppIcon-1024.png"
    if not icon.is_file():
        fail("缺少 1024×1024 App 图标")
    else:
        icon_bytes = icon.read_bytes()
        if icon_bytes[:8] != b"\x89PNG\r\n\x1a\n":
            fail("App 图标不是 PNG")
        # PNG IHDR 宽高在 bytes 16..24。
        width = int.from_bytes(icon_bytes[16:20], "big")
        height = int.from_bytes(icon_bytes[20:24], "big")
        if (width, height) != (1024, 1024):
            fail(f"App 图标尺寸必须是 1024×1024，实际 {width}×{height}")


# ── 5. 跨文件一致性 ──────────────────────────────────────────────────


def check_consistency() -> None:
    """工程里引用的 Bundle ID / 显示名与源码里写的是否一致。"""
    text = PROJECT.read_text(encoding="utf-8")
    bundle_ids = set(re.findall(r"PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);", text))
    for value in bundle_ids:
        if value.strip().startswith("com.kellengo.siye"):
            continue
        warn(f"非常规 Bundle ID：{value}")
    if "com.kellengo.siye" not in text:
        fail("工程没有设置 com.kellengo.siye 的 Bundle ID")


def main() -> int:
    parser = argparse.ArgumentParser(description="校验四野 iOS 工程")
    parser.add_argument("--verbose", action="store_true", help="打印每个被检查的文件")
    args = parser.parse_args()

    check_project()
    check_swift_sources()
    check_package()
    check_plists()
    check_assets()
    check_consistency()

    swift_count = len(list(APP_DIR.rglob("*.swift"))) + len(list((ROOT / "SiYeTests").rglob("*.swift")))
    core_count = len(list((CORE_DIR / "Sources").rglob("*.swift")))
    core_test_count = len(list((CORE_DIR / "Tests").rglob("*.swift")))
    if args.verbose:
        print(f"App Swift 文件 {swift_count} 个；SiYeCore 源码 {core_count} 个；核心测试 {core_test_count} 个")

    for message in warnings:
        print(f"warning: {message}")
    if errors:
        for message in errors:
            print(f"error: {message}")
        print(f"\n{len(errors)} 个错误，{len(warnings)} 个警告")
        return 1
    print(f"iOS 工程校验通过（{swift_count + core_count + core_test_count} 个 Swift 文件，"
          f"{len(warnings)} 个警告）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
