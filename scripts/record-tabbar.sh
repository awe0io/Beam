#!/usr/bin/env bash
# 录屏：在 iPhone 模拟器上边录屏边跑 BeamUITests/TabBarTransitionTests（推入、返回按钮、
# 右滑一半松手、完整右滑，“聊天”和“我”的二级页面各来一遍），录下来逐帧看底栏是不是
# 跟着转场进度淡入淡出（docs/DESIGN.md 硬规则 8）。
#
#   xcodegen generate && scripts/record-tabbar.sh [输出目录]
#
# 输出 tabbar.mp4。要 macOS 和 Xcode。CI 里只手动跑（.github/workflows/recording.yml）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "${1:-recordings}" && cd "${1:-recordings}" && pwd)"
DERIVED="$ROOT/build/DerivedData"
cd "$ROOT"

# beautify、pick_iphone、build_for_simulator、boot_simulator
source "$ROOT/scripts/simulator.sh"

build_for_simulator

udid="$(pick_iphone)"
boot_simulator "$udid"

video="$OUT/tabbar.mp4"
xcrun simctl io "$udid" recordVideo --codec=h264 --force "$video" &
recorder=$!
# 录屏起来要一点时间，别漏掉开头。
sleep 3

status=0
rm -rf "$ROOT/build/Recording-iPhone.xcresult"
xcodebuild test-without-building \
  -project Beam.xcodeproj \
  -scheme Beam \
  -destination "id=$udid" \
  -derivedDataPath "$DERIVED" \
  -resultBundlePath "$ROOT/build/Recording-iPhone.xcresult" \
  -only-testing:BeamUITests/TabBarTransitionTests | beautify || status=$?

sleep 1
# 录屏要收到 SIGINT 才会把视频写完整。
kill -INT "$recorder"
wait "$recorder" || true
ls -l "$video"

exit "$status"
