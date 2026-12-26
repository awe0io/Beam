#!/usr/bin/env bash
# 登录 / 注册走查：在 iPhone 模拟器上连一台假服务器（fake-homeserver.py），把注册、登录真的走一遍
# （BeamUITests/SignInWalkthroughTests），全程录屏，每一步截图。看动画、键盘掉没掉就看录屏。
#
#   xcodegen generate && scripts/record-signin.sh [输出目录]
#
# 要 macOS 和 Xcode。CI 里只手动跑（.github/workflows/screenshots.yml 勾 signin）。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "${1:-screenshots}" && cd "${1:-screenshots}" && pwd)"
DERIVED="$ROOT/build/DerivedData"
cd "$ROOT"

source "$ROOT/scripts/simulator.sh"

server=""
recorder=""
cleanup() {
  [[ -z "$recorder" ]] || kill -INT "$recorder" 2>/dev/null || true
  [[ -z "$server" ]] || kill "$server" 2>/dev/null || true
}
trap cleanup EXIT

python3 "$ROOT/scripts/fake-homeserver.py" 18990 > "$OUT/server.log" 2>&1 &
server=$!

SWIFT_OPT=-O build_for_simulator

udid="$(pick_iphone)"
# 要看软件键盘：不接电脑的键盘，也不弹“滑动输入”的介绍。
defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
boot_simulator "$udid"
xcrun simctl spawn "$udid" defaults write com.apple.keyboard.preferences DidShowContinuousPathIntroduction -bool true

curl -fsS --retry 5 --retry-connrefused -o /dev/null http://127.0.0.1:18990/_matrix/client/versions

result="$ROOT/build/SignIn.xcresult"
rm -rf "$result"
xcrun simctl io "$udid" recordVideo --codec h264 --force "$OUT/signin.mp4" &
recorder=$!
status=0
xcodebuild test-without-building \
  -project Beam.xcodeproj \
  -scheme Beam \
  -destination "id=$udid" \
  -derivedDataPath "$DERIVED" \
  -resultBundlePath "$result" \
  -only-testing:BeamUITests/SignInWalkthroughTests | beautify || status=$?
# 收到 INT 才把视频写完整。
kill -INT "$recorder" 2>/dev/null || true
wait "$recorder" || true
recorder=""
# 输入框什么时候拿到、丢掉焦点，是谁收的（SteadyTextField 只在 UI 测试里记）。
xcrun simctl spawn "$udid" log show --last 30m --style compact \
  --predicate 'subsystem == "io.awe0.beam" AND category == "focus"' > "$OUT/focus.log" 2>&1 || true
[[ ! -d "$result" ]] || export_screenshots "$result" "$OUT"

exit "$status"
