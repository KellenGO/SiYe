#!/usr/bin/env python3
"""用标准库生成或只读核验四野未签名真机包。在 Windows 上也可以执行核验。"""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path, PurePosixPath
import plistlib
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
        for name in names:
            parts = PurePosixPath(name).parts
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
            "CFBundlePackageType": "APPL",
            "CFBundleSupportedPlatforms": ["iPhoneOS"],
        }.items():
            require(info.get(key) == expected, f"{key} 应为 {expected}，得到 {info.get(key)}")
        require(archive.getinfo(BASE + "Assets.car").file_size > 0, "缺少应用资源")
        manifest = plistlib.loads(archive.read(BASE + "PrivacyInfo.xcprivacy"))
        require(any(row.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategoryUserDefaults"
                    and "CA92.1" in row.get("NSPrivacyAccessedAPITypeReasons", [])
                    for row in manifest.get("NSPrivacyAccessedAPITypes", [])), "缺少偏好设置的隐私声明")
        executable = archive.getinfo(BASE + "SiYe")
        require(bool(executable.external_attr >> 16 & 0o111), "主程序缺少执行权限")
        data = archive.read(executable)
        # 本工程只产出 arm64 真机薄二进制。模拟器的 arm64 也必须通过平台字段排除。
        magic, cpu, _, kind, count = struct.unpack_from("<5I", data)
        require((magic, cpu, kind) == (0xFEEDFACF, 0x0100000C, 2), "主程序不是 arm64 Mach-O 可执行文件")
        offset = 32
        version_ok = False
        for _ in range(count):
            cmd, size = struct.unpack_from("<2I", data, offset)
            require(8 <= size <= len(data) - offset, "Mach-O 加载命令无效")
            if cmd == 0x32:  # LC_BUILD_VERSION
                platform, minimum = struct.unpack_from("<2I", data, offset + 8)
                version_ok = platform == 2 and minimum == 27 << 16
            offset += size
        require(version_ok, "主程序不是面向 iOS 27.0 的真机版本")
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
    if args.pack:
        pack(args.pack, args.ipa)
    else:
        verify(args.ipa)


if __name__ == "__main__":
    main()
