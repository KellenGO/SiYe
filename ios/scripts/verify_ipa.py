#!/usr/bin/env python3
"""用标准库生成或只读核验四野未签名真机包。在 Windows 上也可以执行核验。"""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path, PurePosixPath
import plistlib
import stat
import struct
import tempfile
import zipfile

BASE = "Payload/SiYe.app/"


def require(ok: bool, reason: str) -> None:
    if not ok:
        raise ValueError(reason)


def verify(ipa: Path) -> None:
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
        require(len(set(names)) == len(names), "IPA 内有重名条目")
        for member in archive.infolist():
            name = member.filename
            parts = PurePosixPath(name).parts
            require(not any(part.startswith("SiYeDemo") or part == "PreviewMedia" for part in parts),
                    "发布包不能包含离线演示素材")
            require(not stat.S_ISLNK(member.external_attr >> 16), f"IPA 不应包含符号链接 {name!r}")
            require((name == "Payload/" or name.startswith(BASE)) and ".." not in parts and "\\" not in name,
                    f"包内路径异常 {name!r}")
            require(not {"_CodeSignature", "embedded.mobileprovision", "data", "browser_data"}.intersection(parts)
                    and ".xctest" not in name, f"存在签名、测试或用户文件 {name!r}")
        require(archive.testzip() is None, "ZIP 校验失败")
        info = plistlib.loads(archive.read(BASE + "Info.plist"))
        for key, expected in {
            "MinimumOSVersion": "27.0",
            "CFBundleIdentifier": "com.kellengo.siye",
            "CFBundleExecutable": "SiYe",
            "CFBundleDisplayName": "四野",
            "CFBundlePackageType": "APPL",
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
        }.items():
            require(info.get(key) == expected, f"{key} 应为 {expected}，得到 {info.get(key)}")
        require(archive.getinfo(BASE + "Assets.car").file_size > 0, "缺少应用资源")
        require(archive.read(BASE + "LICENSE.txt").startswith(b"NON-COMMERCIAL LEARNING LICENSE"),
                "缺少离线许可证")
        require(not info.get("NSAppTransportSecurity", {}).get("NSAllowsArbitraryLoads"), "不允许任意明文加载")
        manifest = plistlib.loads(archive.read(BASE + "PrivacyInfo.xcprivacy"))
        require(any(row.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategoryUserDefaults"
                    and "CA92.1" in row.get("NSPrivacyAccessedAPITypeReasons", [])
                    for row in manifest.get("NSPrivacyAccessedAPITypes", [])), "缺少偏好设置的隐私声明")
        executable = archive.getinfo(BASE + "SiYe")
        require(bool(executable.external_attr >> 16 & 0o111), "主程序缺少执行权限")
        data = archive.read(executable)
        # 本工程只产出 arm64 真机薄二进制。模拟器的 arm64 也必须通过平台字段排除。
        require(len(data) >= 32, "主程序文件过短")
        require(not any(marker in data for marker in
                        (b"-siye.uiTestReset", b"d_c0=fixture", b"fixture.invalid", b"UITestFixtures")),
                "发布包中包含离线测试入口或样本")
        magic, cpu, _, kind, count, command_bytes = struct.unpack_from("<6I", data)
        require((magic, cpu, kind) == (0xFEEDFACF, 0x0100000C, 2), "主程序不是 arm64 Mach-O 可执行文件")
        offset = 32
        end = offset + command_bytes
        require(end <= len(data) and count <= command_bytes // 8, "Mach-O 命令区长度异常")
        versions = []
        for _ in range(count):
            require(offset + 8 <= end, "Mach-O 命令头缺失")
            cmd, size = struct.unpack_from("<2I", data, offset)
            require(8 <= size <= end - offset, "Mach-O 加载命令无效")
            require(cmd != 0x1D, "主程序已包含代码签名")  # LC_CODE_SIGNATURE
            if cmd == 0x32:  # LC_BUILD_VERSION
                require(size >= 24, "构建版本字段不完整")
                versions.append(struct.unpack_from("<2I", data, offset + 8))
            offset += size
        require(offset == end, "Mach-O 命令区长度不一致")
        require(versions == [(2, 27 << 16)], "主程序不是面向 iOS 27.0 的真机版本")
        print(f"SiYe {info['CFBundleShortVersionString']} ({info['CFBundleVersion']}) · "
              f"iOS {info['MinimumOSVersion']} · arm64 · SDK {info['DTSDKName']}")
    print(f"SHA-256  {hashlib.sha256(ipa.read_bytes()).hexdigest()}")


def pack(app: Path, output: Path) -> None:
    require(app.name == "SiYe.app" and app.is_dir(), "未找到 SiYe.app")
    require(output.suffix == ".ipa" and app.resolve() not in output.resolve().parents, "IPA 输出路径不正确")
    output.parent.mkdir(parents=True, exist_ok=True)
    # 校验成功后才替换同名旧包。不会把上次构建的 Payload 混进来。
    with tempfile.TemporaryDirectory(dir=output.parent) as folder:
        draft = Path(folder) / output.name
        with zipfile.ZipFile(draft, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            for path in sorted(app.rglob("*")):
                require(not path.is_symlink(), f"应用中有意外的符号链接 {path}")
                if path.is_file():
                    archive.write(path, BASE + path.relative_to(app).as_posix())
        verify(draft)
        draft.replace(output)
    print(output)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack", type=Path, metavar="SiYe.app")
    parser.add_argument("ipa", type=Path)
    args = parser.parse_args()
    try:
        if args.pack:
            pack(args.pack, args.ipa)
        else:
            verify(args.ipa)
    except (OSError, KeyError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        parser.exit(1, f"IPA 校验失败，{error}\n")


if __name__ == "__main__":
    main()
