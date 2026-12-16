#!/bin/sh
# 正式服每天的备份（beam-backup.service 调它，日本时间 04:00）。位置：/opt/beam/beam-backup.sh。
#
# 1. 数据库：叫 tuwunel 做一次 RocksDB 热备份，等新的一份真的出现（只发 SIGUSR2 的话，
#    备份失败 systemd 也报成功）。备份目录见 docker-compose.yml（/opt/beam/backup）。
# 2. 媒体：tuwunel 的数据库备份不含 /opt/beam/data/media（图片、文件都在这里）。
#    每天用硬链接拍一份快照到 /opt/beam/media-snapshots/<日期>，留 7 份：防误删，几乎不占空间
#    （媒体文件写完就不再改，没变的文件各快照共用同一份）。防不了整块盘坏，那靠第 3 步。
# 3. 异地：有 /opt/beam/restic.env 才做，用 restic 把数据库备份、媒体、配置（不含注册令牌）
#    推到 Cloudflare R2（加密、去重、增量），留 7 天 + 4 周。没有这个文件就跳过并记为“未配置”。
#
# 每一步的结果写进 /opt/beam/status/backup.json，beam-health.sh 汇总给外部巡检
# （.github/workflows/server-health.yml），失败、太久没成功都会发邮件。
# 巡检日志在公开仓库的 Actions 里：backup.json 只记失败在哪一步（固定的几个词），
# restic 的原始报错只打到 journal（journalctl -u beam-backup）。
set -eu

BACKUP=/opt/beam/backup
META=$BACKUP/meta
MEDIA=/opt/beam/data/media
SNAPSHOTS=/opt/beam/media-snapshots
STATUS_DIR=/opt/beam/status
RESTIC_ENV=/opt/beam/restic.env
# 库变大后热备份会变慢：等到 10 分钟（service 的 TimeoutStartSec 留了余量）。
DB_WAIT=600

mkdir -p "$STATUS_DIR" "$SNAPSHOTS"
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
t0=$(date +%s)

db_status=failed db_id=0 db_seconds=0
media_status=failed media_snapshot=""
offsite_status=not_configured offsite_seconds=0 offsite_error=""

write_status() {
    jq -n \
        --arg started "$started" \
        --arg finished "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg db_status "$db_status" --argjson db_id "$db_id" --argjson db_seconds "$db_seconds" \
        --argjson db_bytes "$(du -sb "$BACKUP" | cut -f1)" \
        --arg media_status "$media_status" --arg media_snapshot "$media_snapshot" \
        --arg offsite_status "$offsite_status" --argjson offsite_seconds "$offsite_seconds" \
        --arg offsite_error "$offsite_error" \
        '{started: $started, finished: $finished,
          db: {status: $db_status, id: $db_id, seconds: $db_seconds, bytes: $db_bytes},
          media: {status: $media_status, snapshot: $media_snapshot},
          offsite: {status: $offsite_status, seconds: $offsite_seconds, error: $offsite_error}}' \
        > "$STATUS_DIR/backup.json.tmp"
    mv "$STATUS_DIR/backup.json.tmp" "$STATUS_DIR/backup.json"
    # 最近一次全部成功的时间单独记，巡检看它有没有超过 26 小时。
    if [ "$db_status" = ok ] && [ "$media_status" = ok ] && [ "$offsite_status" != failed ]; then
        date -u +%Y-%m-%dT%H:%M:%SZ > "$STATUS_DIR/backup-last-ok"
    fi
    if [ "$offsite_status" = ok ]; then
        date -u +%Y-%m-%dT%H:%M:%SZ > "$STATUS_DIR/offsite-last-ok"
    fi
}
trap write_status EXIT

# ---- 1. 数据库热备份 ----
latest() {
    # meta 目录里每份备份一个文件，文件名是递增的备份编号；没有就是 0。
    ls "$META" 2>/dev/null | grep -E '^[0-9]+$' | sort -n | tail -n 1 || true
}
before=$(latest)
before=${before:-0}
/usr/bin/docker kill --signal USR2 beam-tuwunel >/dev/null
waited=0
while [ "$waited" -lt "$DB_WAIT" ]; do
    sleep 5
    waited=$((waited + 5))
    now=$(latest)
    now=${now:-0}
    if [ "$now" -gt "$before" ]; then
        db_status=ok db_id=$now db_seconds=$waited
        echo "数据库备份完成：编号 $now（约 ${waited} 秒）"
        break
    fi
done
if [ "$db_status" != ok ]; then
    echo "${DB_WAIT} 秒内没有出现新的数据库备份（上一份编号 $before）。看 docker logs beam-tuwunel 里 backup 相关的报错。" >&2
    exit 1
fi

# ---- 2. 媒体硬链接快照 ----
today=$(date -u +%Y%m%d)
# --link-dest 指向正在用的媒体目录：没变的文件直接硬链接到原文件，不另占空间；
# tuwunel 删掉的文件在快照里还留着，7 天后跟着快照一起删。
rsync -a --delete --link-dest="$MEDIA" "$MEDIA/" "$SNAPSHOTS/$today.tmp/"
rm -rf "$SNAPSHOTS/$today"
mv "$SNAPSHOTS/$today.tmp" "$SNAPSHOTS/$today"
ls -1 "$SNAPSHOTS" | grep -E '^[0-9]{8}$' | sort | head -n -7 | while read -r old; do
    rm -rf "${SNAPSHOTS:?}/$old"
done
media_status=ok media_snapshot=$today
echo "媒体快照完成：$SNAPSHOTS/$today（$(find "$SNAPSHOTS/$today" -type f | wc -l) 个文件）"

# ---- 3. 异地（R2） ----
if [ ! -f "$RESTIC_ENV" ]; then
    echo "没有 $RESTIC_ENV，跳过异地备份。"
    exit 0
fi
offsite_status=failed
o0=$(date +%s)
set -a
# shellcheck disable=SC1090
. "$RESTIC_ENV"
set +a
# 这个函数在 if 条件里调，set -e 不管用：每一步都要自己判断失败并返回。
# 返回码表示失败在哪一步：2 连仓库（init），3 推备份，4 清旧的。
run_offsite() {
    restic cat config >/dev/null 2>&1 || restic init || return 2
    restic backup --quiet --tag daily \
        --exclude /opt/beam/tuwunel/registration_token \
        "$BACKUP" "$MEDIA" /opt/beam/tuwunel /opt/beam/docker-compose.yml || return 3
    # 每周日清一次旧的（prune 要读写不少对象，没必要天天跑）。
    if [ "$(date -u +%u)" = 7 ]; then
        restic forget --quiet --keep-daily 7 --keep-weekly 4 --prune || return 4
    fi
    return 0
}
rc=0
out=$(run_offsite 2>&1) || rc=$?
if [ "$rc" = 0 ]; then
    offsite_status=ok
    echo "异地备份完成。"
else
    case "$rc" in
        2) offsite_error=repository ;;
        3) offsite_error=backup ;;
        4) offsite_error=prune ;;
        *) offsite_error=unknown ;;
    esac
    echo "异地备份失败（$offsite_error）：$out" >&2
fi
offsite_seconds=$(( $(date +%s) - o0 ))
[ "$offsite_status" = ok ] || exit 1
echo "全部完成，用了 $(( $(date +%s) - t0 )) 秒。"
