#!/usr/bin/env bash
# watch-github.sh 的几种情况（Linux 上直接跑，不联网）：用假的 gh 代替 GitHub，核对它调了哪些接口。
#
#   server/monitor/test-watch-github.sh
set -uo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
# 假 gh：工作流状态从 $FAKE/state-<文件名> 读，最近一次运行时间从 $FAKE/last-run 读，写操作记进 $FAKE/calls。
cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = api ] || exit 2
shift
method=GET
[ "$1" = -X ] && { method=$2; shift 2; }
path=$1
if [ "$method" != GET ]; then
    echo "$method $path" >> "$FAKE/calls"
    [ -e "$FAKE/fail-writes" ] && exit 1
    exit 0
fi
case $path in
    */runs\?per_page=1) cat "$FAKE/last-run" 2>/dev/null; echo ;;
    */actions/workflows/*) wf=${path##*/}; [ -e "$FAKE/state-$wf" ] || exit 1; cat "$FAKE/state-$wf" ;;
    *) exit 2 ;;
esac
GH
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH" BEAM_REPO=o/r BEAM_SCHEDULED_WORKFLOWS="a.yml b.yml"
export BEAM_HEALTH_WORKFLOW=a.yml BEAM_HEALTH_MAX_AGE=7200

failures=0
# 参数：名字、a 的状态、b 的状态、巡检几分钟前跑过（空 = 从没跑过）、写操作是否失败、期望退出码、期望的写操作（换行分隔）
case_() {
    local name=$1 a=$2 b=$3 minutes=$4 fail_writes=$5 want_code=$6 want_calls=$7
    export FAKE="$tmp/$name"
    mkdir -p "$FAKE"
    [ -n "$a" ] && printf '%s' "$a" > "$FAKE/state-a.yml"
    [ -n "$b" ] && printf '%s' "$b" > "$FAKE/state-b.yml"
    [ -n "$minutes" ] && date -u -d "@$(( $(date +%s) - minutes * 60 ))" +%Y-%m-%dT%H:%M:%SZ > "$FAKE/last-run"
    [ "$fail_writes" = yes ] && touch "$FAKE/fail-writes"
    local out code calls
    out=$(BEAM_WATCH_STATUS="$FAKE/stamp" ./watch-github.sh 2>&1); code=$?
    calls=$(cat "$FAKE/calls" 2>/dev/null)
    # 成功才写时间戳（巡检靠它知道这一路还活着），失败不写。
    local stamped=no want_stamped=no
    [ -s "$FAKE/stamp" ] && stamped=yes
    [ "$want_code" = 0 ] && want_stamped=yes
    if [ "$code" = "$want_code" ] && [ "$calls" = "$want_calls" ] && [ "$stamped" = "$want_stamped" ]; then
        echo "PASS $name"
    else
        echo "FAIL $name：退出码 $code（要 $want_code），时间戳 $stamped（要 $want_stamped），写操作：
$calls
（要：
$want_calls）
输出：
$out"
        failures=$((failures + 1))
    fi
}

case_ all-fine active active 10 no 0 ""
case_ disabled-by-inactivity disabled_inactivity active 10 no 0 "PUT repos/o/r/actions/workflows/a.yml/enable"
case_ manual-disable-left-alone active disabled_manually 10 no 0 ""
case_ health-stale active active 180 no 0 "POST repos/o/r/actions/workflows/a.yml/dispatches"
case_ never-ran active active "" no 0 "POST repos/o/r/actions/workflows/a.yml/dispatches"
case_ reenable-and-dispatch disabled_inactivity disabled_inactivity 180 no 0 "PUT repos/o/r/actions/workflows/a.yml/enable
PUT repos/o/r/actions/workflows/b.yml/enable
POST repos/o/r/actions/workflows/a.yml/dispatches"
case_ enable-fails disabled_inactivity active 10 yes 1 "PUT repos/o/r/actions/workflows/a.yml/enable"
case_ state-unreadable "" active 10 no 1 ""

[ "$failures" = 0 ] && echo "全部通过" || { echo "$failures 个没过"; exit 1; }
