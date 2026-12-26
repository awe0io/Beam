# 模拟器上跑 UI 测试共用的几个函数，screenshots.sh 和 record-signin.sh 用 source 引进来。
# 要先设好 ROOT（仓库根目录）和 DERIVED（DerivedData 目录）。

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

# 给模拟器编译 App 和 UI 测试。官方预编译的 Matrix SDK 只有 arm64 的模拟器库。
# SWIFT_OPT=-O 时开编译优化（仍是 Debug 配置，测试用的启动参数还在）：录动画用，没优化的包一帧要算好几秒。
build_for_simulator() {
  set -o pipefail
  xcodebuild build-for-testing \
    -project "$ROOT/Beam.xcodeproj" \
    -scheme Beam \
    -configuration Debug \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$DERIVED" \
    SWIFT_OPTIMIZATION_LEVEL="${SWIFT_OPT:--Onone}" \
    ARCHS=arm64 | beautify
}

# 起好模拟器再跑：还在启动的模拟器回应 UI 查询太慢。
boot_simulator() {
  xcrun simctl boot "$1" 2>/dev/null || true
  xcrun simctl bootstatus "$1" -b >/dev/null
}

# 把结果包里的截图按附件名导出来：export_screenshots <结果包> <输出目录>
export_screenshots() {
  local raw
  raw="$(mktemp -d)"
  xcrun xcresulttool export attachments --path "$1" --output-path "$raw" >/dev/null
  python3 - "$raw" "$2" <<'PY'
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
