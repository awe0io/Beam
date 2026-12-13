# 模拟器上跑 UI 测试共用的几个函数，screenshots.sh 和 record-tabbar.sh 用 source 引进来。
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
build_for_simulator() {
  set -o pipefail
  xcodebuild build-for-testing \
    -project "$ROOT/Beam.xcodeproj" \
    -scheme Beam \
    -configuration Debug \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$DERIVED" \
    ARCHS=arm64 | beautify
}

# 起好模拟器再跑：还在启动的模拟器回应 UI 查询太慢。
boot_simulator() {
  xcrun simctl boot "$1" 2>/dev/null || true
  xcrun simctl bootstatus "$1" -b >/dev/null
}
