#!/bin/sh
# 每 5 分钟汇总一次正式服的状态，写成 JSON 给外部巡检读（beam-health.timer 调它）。
# 位置：/opt/beam/beam-health.sh。输出：/opt/1panel/www/sites/beam/health/health.json，
# OpenResty 在 https://beam.awe0.com/_beam/health 上返回它，要带令牌（没带回 404）。
# 只放数字和时间，不放用户、房间、文件的任何信息。
# 巡检：.github/workflows/server-health.yml → server/monitor/check.sh，不对就发邮件。
set -eu

OUT_DIR=/opt/1panel/www/sites/beam/health
STATUS_DIR=/opt/beam/status
# 盯 GitHub 的用户级定时器（server/monitor/watch-github.sh，ubuntu 用户跑）每次成功写的时间。
WATCH_STAMP=/home/ubuntu/.local/state/beam/watch-github-last-ok
mkdir -p "$OUT_DIR"

read_or_empty() { cat "$1" 2>/dev/null || true; }
backup_json=$(read_or_empty "$STATUS_DIR/backup.json")
[ -n "$backup_json" ] || backup_json=null
drill_json=$(read_or_empty "$STATUS_DIR/drill.json")
[ -n "$drill_json" ] || drill_json=null
cleanup_json=$(read_or_empty "$STATUS_DIR/media-cleanup.json")
[ -n "$cleanup_json" ] || cleanup_json=null

running=$(/usr/bin/docker inspect -f '{{.State.Running}}' beam-tuwunel 2>/dev/null || echo false)
# 推送网关（Sygnal）：本机的 /health 通就算在跑。
sygnal=$(curl -fsS -m 5 -o /dev/null http://127.0.0.1:5000/health 2>/dev/null && echo true || echo false)
# 邮箱验证码服务（beam-mailcode）：没装是 null；没响应、或者查邮箱的管理员令牌失效了是 false（注册收不到验证码、邮箱登录不了）。
mailcode=null
if [ -d /opt/beam/mailcode ]; then
    mailcode=$(curl -fsS -m 5 -o /dev/null http://127.0.0.1:6168/_beam/email/health 2>/dev/null && echo true || echo false)
fi
disk_pct=$(df --output=pcent /opt/beam/data | tail -n 1 | tr -dc 0-9)
media_bytes=$(du -sb /opt/beam/data/media | cut -f1)
now=$(date +%s)

# 磁盘快满就暂停上传：反代看到 uploads-paused 文件直接回 507，免得数据库所在的盘被写满
# （RocksDB 写满盘可能损坏）。92% 暂停，降到 90% 以下才恢复，免得来回跳。
PAUSE=$OUT_DIR/uploads-paused
if [ "$disk_pct" -ge 92 ]; then
    [ -f "$PAUSE" ] || date -u +%Y-%m-%dT%H:%M:%SZ > "$PAUSE"
elif [ "$disk_pct" -lt 90 ]; then
    rm -f "$PAUSE"
fi
uploads_paused=$([ -f "$PAUSE" ] && echo true || echo false)

# 媒体 24 小时涨了多少：每次记一行“时间 字节数”，留 30 小时，拿 24 小时前最近的一行比。
# 涨得太猛（有人刷）由外部巡检报警；具体是谁占的，用 tuwunel 管理命令查（见 server/deploy/README.md）。
HIST=$STATUS_DIR/media-history
echo "$now $media_bytes" >> "$HIST"
awk -v cut=$((now - 108000)) '$1 >= cut' "$HIST" > "$HIST.tmp" && mv "$HIST.tmp" "$HIST"
base=$(awk -v t=$((now - 86400)) '$1 <= t {b = $2} END {print b}' "$HIST")
if [ -n "$base" ]; then growth=$((media_bytes - base)); else growth=null; fi

# 举报：反代把举报接口单独记在 reports.log（只有时间、方法、状态码），数最近 7 天（日志留 7 天）成功的。
# 外部巡检看到最新一条比上次见过的新，就报警发邮件，提醒去管理员房间看；内容只在管理员房间里。
REPORT_LOG=/opt/1panel/www/sites/beam/log/reports.log
set -- $(for f in "$REPORT_LOG" "$REPORT_LOG".*; do [ -f "$f" ] && zcat -f "$f"; done |
    awk '$2 == "POST" && $3 ~ /^2/ {n++; t = int($1); if (t > m) m = t} END {print n + 0, m + 0}')
reports_7d=$1 reports_last=$2

jq -n \
    --arg generated "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson running "$running" \
    --argjson disk_pct "$disk_pct" \
    --argjson disk_avail "$(df --output=avail -B1 /opt/beam/data | tail -n 1 | tr -dc 0-9)" \
    --argjson data_bytes "$(du -sb /opt/beam/data | cut -f1)" \
    --argjson media_bytes "$media_bytes" --argjson growth "$growth" --argjson uploads_paused "$uploads_paused" \
    --argjson media_files "$(find /opt/beam/data/media -type f | wc -l)" \
    --arg backup_last_ok "$(read_or_empty "$STATUS_DIR/backup-last-ok")" \
    --arg offsite_last_ok "$(read_or_empty "$STATUS_DIR/offsite-last-ok")" \
    --argjson offsite_configured "$([ -f /opt/beam/restic.env ] && echo true || echo false)" \
    --argjson last_backup "$backup_json" \
    --argjson sygnal "$sygnal" --argjson mailcode "$mailcode" \
    --arg drill_last_ok "$(read_or_empty "$STATUS_DIR/drill-last-ok")" \
    --argjson last_drill "$drill_json" \
    --arg cleanup_last_ok "$(read_or_empty "$STATUS_DIR/media-cleanup-last-ok")" \
    --argjson last_cleanup "$cleanup_json" \
    --arg watch_last_ok "$(read_or_empty "$WATCH_STAMP")" \
    --argjson reports_7d "$reports_7d" --argjson reports_last "$reports_last" \
    '{generated: $generated, tuwunel_running: $running, sygnal_ok: $sygnal, mailcode_ok: $mailcode,
      disk: {used_pct: $disk_pct, avail_bytes: $disk_avail},
      data_bytes: $data_bytes, media: {bytes: $media_bytes, files: $media_files, growth_24h: $growth},
      uploads_paused: $uploads_paused,
      reports: {count_7d: $reports_7d, last_epoch: $reports_last},
      drill: {last_ok: $drill_last_ok, last_run: $last_drill},
      media_cleanup: {last_ok: $cleanup_last_ok, last_run: $last_cleanup},
      watch_github: {last_ok: $watch_last_ok},
      backup: {last_ok: $backup_last_ok, offsite_configured: $offsite_configured,
               offsite_last_ok: $offsite_last_ok, last_run: $last_backup}}' \
    > "$OUT_DIR/health.json.tmp"
chmod 644 "$OUT_DIR/health.json.tmp"
mv "$OUT_DIR/health.json.tmp" "$OUT_DIR/health.json"
