#!/bin/sh
# 每 5 分钟汇总一次正式服的状态，写成 JSON 给外部巡检读（beam-health.timer 调它）。
# 位置：/opt/beam/beam-health.sh。输出：/opt/1panel/www/sites/beam/health/health.json，
# OpenResty 在 https://beam.awe0.com/_beam/health 上返回它，要带令牌（没带回 404）。
# 只放数字和时间，不放用户、房间、文件的任何信息。
# 巡检：.github/workflows/server-health.yml → server/monitor/check.sh，不对就发邮件。
set -eu

OUT_DIR=/opt/1panel/www/sites/beam/health
STATUS_DIR=/opt/beam/status
mkdir -p "$OUT_DIR"

read_or_empty() { cat "$1" 2>/dev/null || true; }
backup_json=$(read_or_empty "$STATUS_DIR/backup.json")
[ -n "$backup_json" ] || backup_json=null

running=$(/usr/bin/docker inspect -f '{{.State.Running}}' beam-tuwunel 2>/dev/null || echo false)

jq -n \
    --arg generated "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --argjson running "$running" \
    --argjson disk_pct "$(df --output=pcent /opt/beam/data | tail -n 1 | tr -dc 0-9)" \
    --argjson disk_avail "$(df --output=avail -B1 /opt/beam/data | tail -n 1 | tr -dc 0-9)" \
    --argjson data_bytes "$(du -sb /opt/beam/data | cut -f1)" \
    --argjson media_bytes "$(du -sb /opt/beam/data/media | cut -f1)" \
    --argjson media_files "$(find /opt/beam/data/media -type f | wc -l)" \
    --arg backup_last_ok "$(read_or_empty "$STATUS_DIR/backup-last-ok")" \
    --arg offsite_last_ok "$(read_or_empty "$STATUS_DIR/offsite-last-ok")" \
    --argjson offsite_configured "$([ -f /opt/beam/restic.env ] && echo true || echo false)" \
    --argjson last_backup "$backup_json" \
    '{generated: $generated, tuwunel_running: $running,
      disk: {used_pct: $disk_pct, avail_bytes: $disk_avail},
      data_bytes: $data_bytes, media: {bytes: $media_bytes, files: $media_files},
      backup: {last_ok: $backup_last_ok, offsite_configured: $offsite_configured,
               offsite_last_ok: $offsite_last_ok, last_run: $last_backup}}' \
    > "$OUT_DIR/health.json.tmp"
chmod 644 "$OUT_DIR/health.json.tmp"
mv "$OUT_DIR/health.json.tmp" "$OUT_DIR/health.json"
