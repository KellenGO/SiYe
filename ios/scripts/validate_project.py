#!/usr/bin/env python3
"""在 Xcode 编译前检查工程、资源和 Swift 语法。只需 Python 3.10+ 和 Swift 6。

python ios/scripts/validate_project.py --verbose
未安装 Swift 时只检查工程文件和资源，并明确报告缺少的语法检查。
"""
from __future__ import annotations

import argparse
from collections import Counter
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "SiYe"
XCODE = ROOT / "SiYe.xcodeproj"
CORE = ROOT / "SiYeCore"
TARGETS = ("SiYe", "SiYeTests", "SiYeUITests")
BUNDLE = "com.kellengo.siye"
MINIMUM = "27.0"


def check(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def check_project() -> None:
    path = XCODE / "project.pbxproj"
    project = path.read_text(encoding="utf-8")
    versions = re.findall(r"IPHONEOS_DEPLOYMENT_TARGET\s*=\s*([^;]+);", project)
    check(bool(versions) and set(versions) == {MINIMUM}, f"工程与测试的部署版本须为 {MINIMUM}，当前 {versions}")
    identifiers = Counter(re.findall(r"PRODUCT_BUNDLE_IDENTIFIER\s*=\s*([^;]+);", project))
    check(identifiers == {BUNDLE: 2, BUNDLE + ".tests": 2, BUNDLE + ".uitests": 2},
          f"检查三个目标各自的 Debug 和 Release 包名，当前 {dict(identifiers)}")
    check("XCLocalSwiftPackageReference" in project and "relativePath = SiYeCore;" in project,
          "缺少 SiYeCore 本地包引用")
    for relative in re.findall(r"\b(?:relativePath|INFOPLIST_FILE|CODE_SIGN_ENTITLEMENTS)\s*=\s*([^;]+);", project):
        file = ROOT / relative.strip('"')
        check(file.exists(), f"工程引用的路径不存在 {file}")

    scheme = ET.parse(XCODE / "xcshareddata/xcschemes/SiYe.xcscheme")
    tests = {node.get("BlueprintName") for node in
             scheme.findall(".//TestableReference[@skipped='NO']/BuildableReference")}
    check(tests == set(TARGETS[1:]), "共享方案须包含应用单测与界面测试")
    check(scheme.find(".//BuildActionEntry[@buildForArchiving='YES']/BuildableReference[@BlueprintName='SiYe']")
          is not None, "共享方案没有归档 SiYe")
    for name in TARGETS:
        check(f"path = {name};" in project and (ROOT / name).is_dir(), f"缺少同步目录 {name}")
        ref = scheme.find(f".//BuildableReference[@BlueprintName='{name}']")
        check(ref is not None and ref.get("ReferencedContainer") == "container:SiYe.xcodeproj",
              f"共享方案没有引用 {name}")
        target_id = ref.get("BlueprintIdentifier", "")
        check(bool(re.search(re.escape(target_id) + r" /\* " + name + r" \*/ = \{\s+isa = PBXNativeTarget;", project)),
              f"共享方案引用的目标不存在 {name}")
    try:
        from pbxproj import XcodeProject
    except ImportError:
        return  # 基本路径与方案校验不依赖第三方解析器。
    try:
        names = {target.name for target in XcodeProject.load(str(path)).objects.get_targets()}
    except Exception as error:
        raise ValueError(f"pbxproj 解析失败 {error}") from error
    check(set(TARGETS) <= names, f"pbxproj 解析出的目标不完整 {names}")


def check_package() -> None:
    text = (CORE / "Package.swift").read_text(encoding="utf-8")
    check(f'.iOS("{MINIMUM}")' in text, f"SiYeCore 部署版本须为 iOS {MINIMUM}")
    check('.library(name: "SiYeCore"' in text, "SiYeCore 产物缺失")
    check((CORE / "Tests/SiYeCoreTests/Fixtures").is_dir(), "缺少核心测试样本目录")


def read_plist(file: Path) -> dict:
    try:
        value = plistlib.loads(file.read_bytes())
    except Exception as error:
        raise ValueError(f"{file.relative_to(ROOT)} 无法读取 {error}") from error
    check(isinstance(value, dict), f"{file.name} 根节点须为字典")
    return value


def check_plists() -> None:
    info = read_plist(APP / "Info.plist")
    expected = {
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "CFBundleShortVersionString": "$(MARKETING_VERSION)",
        "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
        "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "CFBundleDisplayName": "四野",
        "CFBundleIconName": "AppIcon",
    }
    for key, value in expected.items():
        check(info.get(key) == value, f"Info.plist 中的 {key} 应为 {value}")
    check(bool(info.get("UISupportedInterfaceOrientations")), "未指定支持的设备方向")
    check(info.get("UILaunchScreen", {}).get("UIColorName") == "LaunchBackground", "启动背景资源不一致")
    ats = info.get("NSAppTransportSecurity", {})
    check(not any(ats.get(key) for key in ("NSAllowsArbitraryLoads", "NSAllowsArbitraryLoadsInWebContent")),
          "不允许放开任意明文加载")
    check(not read_plist(APP / "SiYe.entitlements"), "自签版不应依赖额外的签名能力")
    privacy = read_plist(APP / "Resources/PrivacyInfo.xcprivacy")
    check(any(entry.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategoryUserDefaults"
              and "CA92.1" in entry.get("NSPrivacyAccessedAPITypeReasons", [])
              for entry in privacy.get("NSPrivacyAccessedAPITypes", [])), "缺少 UserDefaults 隐私声明")
    check((APP / "Resources/LICENSE.txt").stat().st_size > 0, "离线许可证为空")


def check_assets() -> None:
    assets = APP / "Resources/Assets.xcassets"
    for name in ("", "AccentColor.colorset", "LaunchBackground.colorset", "AppIcon.appiconset",
                 "Platform-xhs.imageset", "Platform-douyin.imageset", "Platform-bilibili.imageset",
                 "Platform-zhihu.imageset"):
        contents = assets / name / "Contents.json"
        value = json.loads(contents.read_text(encoding="utf-8"))
        if name.endswith(".colorset"):
            check(bool(value.get("colors")), f"缺少颜色定义 {name}")
        if name.endswith((".imageset", ".appiconset")):
            files = [entry["filename"] for entry in value.get("images", []) if entry.get("filename")]
            check(bool(files), f"没有引用图像 {name}")
            for filename in files:
                path = contents.parent / filename
                check(path.is_file() and path.stat().st_size > 0, f"缺少图像 {filename}")
                if path.suffix == ".svg":
                    ET.parse(path)
                if name == "AppIcon.appiconset":
                    data = path.read_bytes()
                    check(data[:8] == b"\x89PNG\r\n\x1a\n" and len(data) >= 26, "App 图标必须为 PNG")
                    size = (int.from_bytes(data[16:20], "big"), int.from_bytes(data[20:24], "big"))
                    check(size == (1024, 1024) and data[25] == 2, "App 图标必须为不带透明通道的 1024×1024 RGB 图像")


def check_swift(verbose: bool, require_swift: bool) -> None:
    compiler = shutil.which("swiftc")
    files = []
    for directory in [*(ROOT / name for name in TARGETS), CORE / "Sources/SiYeCore", CORE / "Tests/SiYeCoreTests"]:
        sources = sorted(directory.rglob("*.swift"))
        check(bool(sources), f"没有 Swift 源码 {directory}")
        names = Counter(path.name.casefold() for path in sources)
        check(len(names) == len(sources), f"{directory.name} 包含重名的 Swift 文件")
        for path in sources:
            check(path.stat().st_size > 0, f"{path.name} 为空")
            if verbose:
                print(path.relative_to(ROOT))
        files.extend(sources)
    if not compiler:
        check(not require_swift, "未安装 Swift 编译器，无法进行语法检查")
        print("warning: 未找到 swiftc，本次没有检查 Swift 语法")
        return
    result = subprocess.run([compiler, "-frontend", "-parse", *files], cwd=ROOT, check=False)
    check(result.returncode == 0, "Swift 语法检查失败")
    print(f"Swift 语法通过，包含应用、单元测试、界面测试和核心库共 {len(files)} 个文件")


def main() -> int:
    parser = argparse.ArgumentParser(description="校验四野 iOS 工程")
    parser.add_argument("--verbose", action="store_true", help="打印每个 Swift 文件")
    parser.add_argument("--require-swift", action="store_true", help="缺少 Swift 编译器时失败")
    args = parser.parse_args()
    errors = 0
    for validation in (check_project, check_package, check_plists, check_assets,
                       lambda: check_swift(args.verbose, args.require_swift)):
        try:
            validation()
        except (ValueError, OSError, ET.ParseError, TypeError, AttributeError) as error:
            print(f"error: {error}", file=sys.stderr)
            errors += 1
    if errors:
        return 1
    print(f"四野 iOS {MINIMUM} 工程校验通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
