#!/usr/bin/env bash
# 截图：在 iPhone 模拟器上跑截图的 UI 测试（BeamUITests/ScreenshotTests），再把截图从结果包里按名字导出来，
# 例如 `iphone-dark-1-chats.png`。
#
#   xcodegen generate && scripts/screenshots.sh [输出目录]
#
# 要 macOS 和 Xcode。CI 里只手动跑（.github/workflows/screenshots.yml）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "${1:-screenshots}" && cd "${1:-screenshots}" && pwd)"
DERIVED="$ROOT/build/DerivedData"
cd "$ROOT"

# beautify、pick_iphone、build_for_simulator、boot_simulator、export_screenshots
source "$ROOT/scripts/simulator.sh"

build_for_simulator

udid="$(pick_iphone)"
boot_simulator "$udid"
result="$ROOT/build/Screens-iPhone.xcresult"
status=1
# 模拟器偶尔抽风，再给一次机会。
for attempt in 1 2; do
  rm -rf "$result"
  if xcodebuild test-without-building \
    -project Beam.xcodeproj \
    -scheme Beam \
    -destination "id=$udid" \
    -derivedDataPath "$DERIVED" \
    -resultBundlePath "$result" \
    -only-testing:BeamUITests/ScreenshotTests | beautify; then
    status=0
    break
  fi
  echo "iPhone: attempt $attempt failed" >&2
done
[[ -d "$result" ]] && export_screenshots "$result" "$OUT"

exit "$status"
