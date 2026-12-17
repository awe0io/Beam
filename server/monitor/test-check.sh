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
expect "盯 GitHub 的定时器正常"           0 "$(health true 3 3 ok ok ok '' | jq --arg t "$now" '.watch_github = {last_ok: $t}')"
expect "盯 GitHub 的定时器 2 小时没成功"  1 "$(health true 3 3 ok ok ok '' | jq --arg t "$(hours_ago 2)" '.watch_github = {last_ok: $t}')"
expect "盯 GitHub 的定时器从没成功"       1 "$(health true 3 3 ok ok ok '' | jq '.watch_github = {last_ok: ""}')"

[ "$failures" -eq 0 ] && echo "全部通过" || { echo "$failures 项不对"; exit 1; }
