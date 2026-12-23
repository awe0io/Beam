#!/usr/bin/env bash
# check.sh 备份告警的几种情况（Linux 上直接跑，不联网）：
#
#   server/monitor/test-check.sh
#
# 每种情况造一份健康 JSON，用 BEAM_HEALTH_FILE 喂给 check.sh，核对退出码，
# 并确认服务器报错原文（这里用 SECRET_MARKER 代替）不会出现在输出里（巡检日志公开）。
set -uo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
hours_ago() { date -u -d "@$(( $(date +%s) - $1 * 3600 ))" +%Y-%m-%dT%H:%M:%SZ; }

# 参数：异地配了没有、上次全部成功几小时前、上次异地成功几小时前、最近一次 数据库/媒体/异地 的状态、异地失败在哪一步
health() {
    jq -n --arg now "$now" --argjson configured "$1" \
        --arg last_ok "$(hours_ago "$2")" --arg offsite_last_ok "$(hours_ago "$3")" \
        --arg db "$4" --arg media "$5" --arg offsite "$6" --arg error "$7" \
        '{generated: $now, tuwunel_running: true,
          disk: {used_pct: 40, avail_bytes: 100000000000},
          data_bytes: 1, media: {bytes: 1, files: 1, growth_24h: 0}, uploads_paused: false,
          reports: {count_7d: 0, last_epoch: 0},
          drill: {last_ok: $now, last_run: {status: "ok", failed_step: null, error: "SECRET_MARKER"}},
          backup: {last_ok: $last_ok, offsite_configured: $configured, offsite_last_ok: $offsite_last_ok,
                   last_run: {db: {status: $db}, media: {status: $media},
                              offsite: {status: $offsite, error: $error}}}}'
}

failures=0
expect() { # 名字 期望退出码 JSON
    local name=$1 want=$2 out code
    printf '%s' "$3" > "$tmp/health.json"
    out=$(BEAM_HEALTH_FILE="$tmp/health.json" GITHUB_STEP_SUMMARY= ./check.sh 2>&1)
    code=$?
    if [ "$code" != "$want" ]; then
        echo "FAIL $name：退出码 $code，应为 $want"; echo "$out" | sed 's/^/    /'; failures=$((failures + 1))
    elif grep -q SECRET_MARKER <<<"$out"; then
        echo "FAIL $name：输出里有服务器报错原文"; failures=$((failures + 1))
    else
        echo "ok   $name"
    fi
}

expect "一切正常"                         0 "$(health true 3 3 ok ok ok '')"
expect "异地备份配置丢了"                 1 "$(health false 3 30 ok ok not_configured '')"
expect "最近一次异地失败，上次成功还在 26 小时内" 1 "$(health true 3 3 ok ok failed backup)"
expect "最近一次数据库备份失败"           1 "$(health true 3 3 failed failed not_configured '')"
expect "超过 26 小时没成功"               1 "$(health true 30 30 ok ok ok '')"
expect "旧格式的报错原文不外泄"           1 "$(health true 3 3 ok ok failed 'SECRET_MARKER /opt/x')"
expect "演练失败也不外泄原文"             1 "$(health true 3 3 ok ok ok '' | jq '.drill = {last_ok: "", last_run: {status: "failed", failed_step: "restore", error: "SECRET_MARKER"}}')"
expect "演练刚失败、上个月成功过"         1 "$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 600)" '.drill = {last_ok: $t, last_run: {status: "failed", failed_step: "media", error: "SECRET_MARKER"}}')"
expect "演练 25 天前成功、最近没再跑"      0 "$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 600)" '.drill = {last_ok: $t, last_run: {status: "ok", failed_step: null}}')"
expect "清理文件 30 小时没成功"           1 "$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 30)" '.media_cleanup = {last_ok: $t, last_run: {status: "failed", failed_step: "list"}}')"
expect "维护令牌没配"                     1 "$(health true 3 3 ok ok ok '' | jq '.media_cleanup = {last_ok: "", last_run: {status: "not_configured", failed_step: "token"}}')"
expect "清理文件 1 小时前成功"            0 "$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 1)" '.media_cleanup = {last_ok: $t, last_run: {status: "ok", failed_step: null}}')"
expect "维护令牌刚丢就报"                 1 "$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 1)" '.media_cleanup = {last_ok: $t, last_run: {status: "not_configured", failed_step: "token"}}')"
expect "清理偶尔失败一次不报"             0 "$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 2)" '.media_cleanup = {last_ok: $t, last_run: {status: "failed", failed_step: "list"}}')"
expect "清理连续失败 4 小时"              1 "$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 4)" '.media_cleanup = {last_ok: $t, last_run: {status: "failed", failed_step: "delete"}}')"
expect "验证码服务没装不报"               0 "$(health true 3 3 ok ok ok '' | jq '.mailcode_ok = null')"
expect "验证码服务在跑"                   0 "$(health true 3 3 ok ok ok '' | jq '.mailcode_ok = true')"
expect "验证码服务没响应"                 1 "$(health true 3 3 ok ok ok '' | jq '.mailcode_ok = false')"
expect "盯 GitHub 的定时器正常"           0 "$(health true 3 3 ok ok ok '' | jq --arg t "$now" '.watch_github = {last_ok: $t}')"
expect "盯 GitHub 的定时器 2 小时没成功"  1 "$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 2)" '.watch_github = {last_ok: $t}')"
expect "盯 GitHub 的定时器从没成功"       1 "$(health true 3 3 ok ok ok '' | jq '.watch_github = {last_ok: ""}')"

# 数字坏了（#189）：报“健康数据不可读”并点名是哪一项，后面的备份、清理、举报照样查到。
base=$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 1)" '.media_cleanup = {last_ok: $t, last_run: {status: "ok", failed_step: null}}')
expect_bad() { # 名字 字段 JSON
    local out code want
    printf '%s' "$3" > "$tmp/health.json"
    out=$(BEAM_HEALTH_FILE="$tmp/health.json" GITHUB_STEP_SUMMARY= ./check.sh 2>&1)
    code=$?
    if [ "$code" != 1 ]; then
        echo "FAIL $1：退出码 $code，应为 1"; echo "$out" | sed 's/^/    /'; failures=$((failures + 1)); return
    fi
    for want in "::error::健康数据不可读：$2 " "OK  备份 " "OK  异地备份 " "OK  已停用账号的文件 " "条举报"; do
        if ! grep -qF -- "$want" <<<"$out"; then
            echo "FAIL $1：输出里没有“$want”"; echo "$out" | sed 's/^/    /'; failures=$((failures + 1)); return
        fi
    done
    if [ "$(grep -c '^::error::' <<<"$out")" != 1 ] || grep -qE 'null|SECRET_MARKER|unbound|integer' <<<"$out"; then
        echo "FAIL $1：应该只有这一项报错"; echo "$out" | sed 's/^/    /'; failures=$((failures + 1)); return
    fi
    echo "ok   $1"
}
for field in disk.used_pct disk.avail_bytes media.bytes media.files media.growth_24h; do
    # growth_24h 的 null（还没攒够数据）和负数（删了文件）是正常值，单独测。
    if [ "$field" != media.growth_24h ]; then
        expect_bad "$field 是 null" "$field" "$(jq ".$field = null" <<<"$base")"
        expect_bad "$field 是负数" "$field" "$(jq ".$field = -1" <<<"$base")"
    fi
    expect_bad "$field 是字符串" "$field" "$(jq ".$field = \"SECRET_MARKER\"" <<<"$base")"
    expect_bad "$field 是小数" "$field" "$(jq ".$field = 1.5" <<<"$base")"
    expect_bad "$field 缺了" "$field" "$(jq "del(.$field)" <<<"$base")"
done
expect_bad "磁盘百分比超过 100"           disk.used_pct "$(jq '.disk.used_pct = 101' <<<"$base")"
expect "增量还没攒够数据"                 0 "$(jq '.media.growth_24h = null' <<<"$base")"
expect "媒体变少了"                       0 "$(jq '.media.growth_24h = -5000000' <<<"$base")"
expect "媒体涨太猛"                       1 "$(jq '.media.growth_24h = 6000000000' <<<"$base")"
expect "磁盘 84%"                         0 "$(jq '.disk.used_pct = 84' <<<"$base")"
expect "磁盘 85%"                         1 "$(jq '.disk.used_pct = 85' <<<"$base")"
expect "举报时间是字符串"                 1 "$(jq '.reports.last_epoch = "x"' <<<"$base")"
expect "整份不是 JSON"                    1 "SECRET_MARKER"
expect "整份是数组"                       1 "[]"

# 同一个故障只报一次：连着跑几轮，ALERTS_FILE 一直留着，核对每轮的退出码、报错和恢复。
round() { # 名字 期望退出码 期望的 recovered（没有写空，多个用空格隔开） JSON
    local name=$1 want=$2 want_rec=$3 out code rec
    printf '%s' "$4" > "$tmp/health.json"
    : > "$tmp/output"
    out=$(BEAM_HEALTH_FILE="$tmp/health.json" ALERTS_FILE="$tmp/alerts/open" GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY= ./check.sh 2>&1)
    code=$?
    rec=$(sed -n 's/^- \(.*\)（.* 起）$/\1/p' "$tmp/output" | paste -sd' ')
    if [ "$code" != "$want" ] || [ "$rec" != "$want_rec" ] || grep -q SECRET_MARKER <<<"$out$(cat "$tmp/alerts/open" 2>/dev/null)"; then
        echo "FAIL $name：退出码 $code（要 $want），恢复“$rec”（要“$want_rec”）"; echo "$out" | sed 's/^/    /'; failures=$((failures + 1))
    else
        echo "ok   $name"
    fi
}
prune=$(health true 3 3 ok ok failed prune)
offsite=$(health true 3 3 ok ok failed backup)
round "只报一次：一开始正常"             0 "" "$base"
round "只报一次：清理失败，报"           1 "" "$prune"
round "只报一次：还没好，不报"           0 "" "$prune"
round "只报一次：换了一步失败，再报"     1 "" "$offsite"
round "只报一次：拖过 26 小时，不再报"   0 "" "$(health true 30 30 ok ok failed backup)"
round "只报一次：又多一个别的故障，报"   1 "" "$(jq '.disk.used_pct = 90' <<<"$offsite")"
round "只报一次：健康数据坏了，报"       1 "" "[]"
round "只报一次：没查成的不算恢复"       0 "" "[]"
round "只报一次：磁盘读不出，不算恢复"   1 "健康数据" "$(jq '.disk.used_pct = null' <<<"$offsite")"
round "只报一次：磁盘还满着，不再报"     0 "健康数据里的 disk.used_pct" "$(jq '.disk.used_pct = 90' <<<"$offsite")"
round "只报一次：全好了，说一次"         0 "备份 磁盘空间" "$base"
round "只报一次：好了以后不再说"         0 "" "$base"
round "只报一次：好了又坏，再报"         1 "" "$prune"
rm -rf "$tmp/alerts"
round "只报一次：记录丢了，再报"         1 "" "$prune"
round "只报一次：好的坏的一起来"         1 "备份" "$(jq '.disk.used_pct = 86' <<<"$base")"

[ "$failures" -eq 0 ] && echo "全部通过" || { echo "$failures 项不对"; exit 1; }
