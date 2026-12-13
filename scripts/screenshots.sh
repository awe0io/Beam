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

# beautify、pick_iphone、build_for_simulator、boot_simulator
source "$ROOT/scripts/simulator.sh"

# 把结果包里的截图按附件名导出来。
export_screenshots() {
  local raw
  raw="$(mktemp -d)"
  xcrun xcresulttool export attachments --path "$1" --output-path "$raw" >/dev/null
  python3 - "$raw" "$OUT" <<'PY'
import json, os, re, shutil, sys
raw, out = sys.argv[1:3]
copied = 0
try:
    with open(os.path.join(raw, "manifest.json")) as f:
        manifest = json.load(f)
    for test in manifest:
        for item in test.get("attachments", []):
            name = item.get("suggestedHumanReadableName") or item["exportedFileName"]
            name = re.sub(r"_\d+_[0-9A-Fa-f-]{36}(?=\.\w+$)", "", name)
            name = re.sub(r'[\\/:*?"<>|\r\n]', "-", name)
            # 测试自己起名的截图放外面；XCTest 失败时自己加的（元素树、它的截图）放 debug/。
            if re.match(r"iphone-.*\.(png|jpe?g|heic)$", name, re.I):
                shutil.copy(os.path.join(raw, item["exportedFileName"]), os.path.join(out, name))
                copied += 1
            else:
                debug = os.path.join(out, "debug")
                os.makedirs(debug, exist_ok=True)
                shutil.copy(os.path.join(raw, item["exportedFileName"]), os.path.join(debug, name))
except (OSError, KeyError, TypeError, ValueError) as error:
    print(f"manifest.json not as expected ({error}); copying the files as they are")
    for name in os.listdir(raw):
        if name.lower().endswith((".png", ".jpg", ".jpeg", ".heic")):
            shutil.copy(os.path.join(raw, name), os.path.join(out, name))
            copied += 1
print(f"{copied} screenshots → {out}")
PY
}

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
[[ -d "$result" ]] && export_screenshots "$result"

exit "$status"
