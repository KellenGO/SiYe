#!/bin/bash
# 在 macOS 上用 Xcode 构建。默认不签名，不读取开发者身份。
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-package}"
case "$mode" in
    package|test|ui) ;;
    *) echo "Usage: bash scripts/ios.sh [package|test|ui]" >&2; exit 2 ;;
esac
mkdir -p build
out="$PWD/build"
project=(-project SiYe.xcodeproj -scheme SiYe -derivedDataPath "$out/DerivedData")
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version

if [[ "$mode" == package ]]; then
    feedback=""
    branch="${GITHUB_REF_NAME:-$(git branch --show-current 2>/dev/null || true)}"
    if [[ "$branch" == codex/* || "${SIYE_FEEDBACK:-0}" == 1 ]]; then
        feedback=SIYE_FEEDBACK
    fi
    revision="$(git rev-parse --short HEAD 2>/dev/null || echo local)"
    xcodebuild build "${project[@]}" -configuration Release -sdk iphoneos \
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS=\$(inherited) $feedback" "SIYE_REVISION=$revision" \
        -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO \
        CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" | tee "$out/device.log"
    app="$out/DerivedData/Build/Products/Release-iphoneos/SiYe.app"
    /usr/bin/lipo -verify_arch arm64 "$app/SiYe"
    /usr/bin/lipo -info "$app/SiYe" | tee "$out/lipo.txt"
    python3 scripts/verify_ipa.py --pack "$app" "$out/SiYe-iOS-unsigned.ipa"
    (cd "$out" && /usr/bin/shasum -a 256 SiYe-iOS-unsigned.ipa > SiYe-iOS-unsigned.ipa.sha256)
    exit 0
fi

# 只选择可用的 iOS 27+ iPhone，优先 27.0。不同镜像中的设备名称可能不一样。
device="${SIYE_SIMULATOR_ID:-}"
if [[ -z "$device" ]]; then
    device=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
candidates = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"\.iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = tuple(map(int, match.groups()))
    for dev in devices:
        if version >= (27, 0) and dev.get("isAvailable", True) and dev["name"].startswith("iPhone"):
            candidates.append((version, dev["state"] != "Booted", dev["name"].endswith("Max"), dev["udid"]))
if not candidates:
    sys.exit("Install an iOS 27 or newer iPhone simulator in Xcode.")
print(min(candidates)[-1])
')
fi
echo "Simulator $device"
xcrun simctl bootstatus "$device" -b
destination="platform=iOS Simulator,id=$device"
suite=SiYeTests
if [[ "$mode" == ui ]]; then suite=SiYeUITests; fi
options=("${project[@]}" -configuration Debug -destination "$destination" \
    -parallel-testing-enabled NO -only-testing:"$suite" CODE_SIGNING_ALLOWED=NO)
xcodebuild build-for-testing "${options[@]}" | tee "$out/$mode-build.log"
product="$out/DerivedData/Build/Products/Debug-iphonesimulator"
if [[ "$mode" == ui && "${CI:-}" == true ]]; then
    # 新建的托管模拟器先完成应用与动态库的首次加载，再启动 XCTest。
    xcrun simctl install "$device" "$product/SiYe.app"
    xcrun simctl launch "$device" com.kellengo.siye -siye.uiTestReset YES
    xcrun simctl io "$device" screenshot "$out/boot.png"
    xcrun simctl terminate "$device" com.kellengo.siye
fi

results=$(mktemp -d "$out/$mode-results.XXXXXXXX")
echo "Result directory: $results"
run_tests() {
    xcodebuild test-without-building "${options[@]}" \
        -resultBundlePath "$results/$1.xcresult" 2>&1 | tee "$out/$mode-$1.log"
}
if ! run_tests first; then
    # 仅重试 XCTest 进程在进入用例前崩溃的情况，不吞掉任何用例失败。
    if [[ "$mode" == ui ]] && grep -q 'Early unexpected exit.*bootstrapping' "$out/$mode-first.log" \
        && ! grep -q "Test Case .* started" "$out/$mode-first.log"; then
        run_tests retry
    else
        exit 1
    fi
fi
if [[ "$mode" == test ]]; then
    # 另建 Release 模拟器包，不把 XCTest 或 Debug 测试数据带入产物。
    xcodebuild build "${project[@]}" -configuration Release -sdk iphonesimulator \
        -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO | tee "$out/simulator.log"
    /usr/bin/ditto -c -k --norsrc --keepParent \
        "$out/DerivedData/Build/Products/Release-iphonesimulator/SiYe.app" "$out/SiYe-iOS-simulator.app.zip"
fi
