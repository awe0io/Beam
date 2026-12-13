#!/usr/bin/env bash
# 截图：在 iPhone 模拟器上跑 UI 测试（BeamUITests），再把截图从结果包里按名字导出来，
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

beautify() {
  if command -v xcbeautify >/dev/null; then xcbeautify --renderer github-actions; else cat; fi
}

# 最新系统上的 iPhone，优先 Pro（不要 Max / Plus）。
pick_iphone() {
  xcrun simctl list devices available -j | python3 -c '
import json, re, sys
best = None
for runtime, devices in json.load(sys.stdin)["devices"].items():
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    if not match:
        continue
    version = tuple(map(int, match.groups()))
    for device in devices:
        name = device["name"]
        if not name.startswith("iPhone"):
            continue
        fit = 2 if "Pro" in name and "Max" not in name else 1 if "Max" not in name and "Plus" not in name else 0
        if best is None or (version, fit) > best[0]:
            best = ((version, fit), device["udid"], name)
if best is None:
    sys.exit("No iPhone simulator")
print(best[1])
print(f"iPhone: {best[2]} (iOS {best[0][0][0]}.{best[0][0][1]})", file=sys.stderr)
'
}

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

set -o pipefail
# 官方预编译的 Matrix SDK 只有 arm64 的模拟器库。
xcodebuild build-for-testing \
  -project Beam.xcodeproj \
  -scheme Beam \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DERIVED" \
  ARCHS=arm64 | beautify

udid="$(pick_iphone)"
# 还在启动的模拟器回应 UI 查询太慢，先等它起好。
xcrun simctl boot "$udid" 2>/dev/null || true
xcrun simctl bootstatus "$udid" -b >/dev/null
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
    -only-testing:BeamUITests | beautify; then
    status=0
    break
  fi
  echo "iPhone: attempt $attempt failed" >&2
done
[[ -d "$result" ]] && export_screenshots "$result"

exit "$status"
