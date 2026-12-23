#!/bin/sh
# 正式服每天的备份（beam-backup.service 调它，日本时间 04:00）。位置：/opt/beam/beam-backup.sh。
#
# 1. 数据库：叫 tuwunel 做一次 RocksDB 热备份，等新的一份真的出现（只发 SIGUSR2 的话，
#    备份失败 systemd 也报成功）。备份目录见 docker-compose.yml（/opt/beam/backup）。
# 2. 媒体：tuwunel 的数据库备份不含 /opt/beam/data/media（图片、文件都在这里）。
#    每天用硬链接拍一份快照到 /opt/beam/media-snapshots/<日期>，留 7 份：防误删，几乎不占空间
#    （媒体文件写完就不再改，没变的文件各快照共用同一份）。防不了整块盘坏，那靠第 3 步。
# 3. 异地：有 /opt/beam/restic.env 才做，用 restic 把数据库备份、当天的媒体快照、配置（不含注册令牌）
#    推到 Cloudflare R2（加密、去重、增量），留 7 天 + 4 周。没有这个文件就跳过并记为“未配置”。
#    配置包括推送网关 /opt/beam/sygnal（sygnal.yaml 和 APNs 钥匙 apns-key.p8：钥匙在苹果后台只能下载一次，
#    丢了只能吊销重建、所有设备重新注册推送；restic 仓库是加密的）。
#    媒体推的是第 2 步拍下的那份，不是正在写的媒体目录：和第 1 步的数据库备份前后只差几秒，
#    不会出现“数据库里有、媒体里已经被删了”。快照目录每天换名字，restic 认不出昨天那份、每天要把所有
#    文件重读一遍，所以再用硬链接同步一份到固定路径 media-snapshots/offsite 给 restic 推。
#    每份异地快照带标签 media-<日期>，恢复演练拿它找本机同一天的快照逐个比对。
#
# 每一步的结果写进 /opt/beam/status/backup.json，beam-health.sh 汇总给外部巡检
# （.github/workflows/server-health.yml），失败、太久没成功都会发邮件。
# 巡检日志在公开仓库的 Actions 里：backup.json 只记失败在哪一步（固定的几个词），
# restic 的原始报错只打到 journal（journalctl -u beam-backup）。
#
# server/tests/test-backup.sh 在临时目录里跑它（BEAM_ROOT、BEAM_DOCKER 就是给测试换的）。
set -eu

ROOT=${BEAM_ROOT:-/opt/beam}
DOCKER=${BEAM_DOCKER:-/usr/bin/docker}
BACKUP=$ROOT/backup
META=$BACKUP/meta
MEDIA=$ROOT/data/media
SNAPSHOTS=$ROOT/media-snapshots
# 当天快照的硬链接副本，路径固定（见开头第 3 步）。名字不是 8 位数字，不会被下面的轮转删掉。
OFFSITE_MEDIA=$SNAPSHOTS/offsite
STATUS_DIR=$ROOT/status
RESTIC_ENV=$ROOT/restic.env
# 有这个文件就是“该清旧的异地备份了”：每周日放上，清成功才删，这周没清成第二天接着清。
PRUNE_DUE=$STATUS_DIR/offsite-prune-due
# 库变大后热备份会变慢：等到 10 分钟（service 的 TimeoutStartSec 留了余量）。
DB_WAIT=600

mkdir -p "$STATUS_DIR" "$SNAPSHOTS"
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
t0=$(date +%s)

db_status=failed db_id=0 db_seconds=0
media_status=failed media_snapshot=""
offsite_status=not_configured offsite_seconds=0 offsite_error=""
# 今天这份推上去了没有：只有清旧的那步失败时，状态是 failed，但备份本身是好的。
offsite_saved=no

write_status() {
    # 目录没了 du 会失败，不能让它把整份状态带没：那样外面只看得到“超过 26 小时没成功”，不知道坏在哪（#190）。
    db_bytes=$(du -sb "$BACKUP" 2>/dev/null | cut -f1) || true
    jq -n \
        --arg started "$started" \
        --arg finished "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg db_status "$db_status" --argjson db_id "$db_id" --argjson db_seconds "$db_seconds" \
        --argjson db_bytes "${db_bytes:-0}" \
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
    # 只是清旧的失败也算：今天的备份已经在 R2 上了，不能让巡检过一天又报“超过 26 小时没备份”。
    if [ "$db_status" = ok ] && [ "$media_status" = ok ] && { [ "$offsite_status" != failed ] || [ "$offsite_saved" = yes ]; }; then
        date -u +%Y-%m-%dT%H:%M:%SZ > "$STATUS_DIR/backup-last-ok"
    fi
    if [ "$offsite_saved" = yes ]; then
        date -u +%Y-%m-%dT%H:%M:%SZ > "$STATUS_DIR/offsite-last-ok"
    fi
}
trap write_status EXIT

# ---- 1. 数据库热备份 ----
# 从热备份到拍完媒体快照，拿着和 beam-media-cleanup.sh 共用的锁：中间不删已停用账号的文件，
# 数据库备份和媒体快照对得上（第二轮审查）。清理正在跑就等它（每轮一般几秒）。
exec 9>"$STATUS_DIR/media.lock"
if ! flock -w 600 9; then
    echo "等清理已停用账号文件的任务放锁等了 10 分钟" >&2
    exit 1
fi
latest() {
    # meta 目录里每份备份一个文件，文件名是递增的备份编号；没有就是 0。
    ls "$META" 2>/dev/null | grep -E '^[0-9]+$' | sort -n | tail -n 1 || true
}
if [ ! -d "$BACKUP" ]; then
    echo "数据库备份目录 $BACKUP 不在（盘没挂上，或被删了）" >&2
    exit 1
fi
before=$(latest)
before=${before:-0}
"$DOCKER" kill --signal USR2 beam-tuwunel >/dev/null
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
# 以前拍到一半断掉的快照（<日期>.tmp）没人用，下面的轮转也只认 8 位数字，会一直留着（#190）。
# 今天的留给 rsync 接着拍。做好的快照名字没有 .tmp，删不到。
for stale in "$SNAPSHOTS"/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9].tmp; do
    [ -d "$stale" ] && [ "$stale" != "$SNAPSHOTS/$today.tmp" ] && rm -rf "$stale"
done
# --link-dest 指向正在用的媒体目录：没变的文件直接硬链接到原文件，不另占空间；
# tuwunel 删掉的文件在快照里还留着，7 天后跟着快照一起删。
rsync -a --delete --link-dest="$MEDIA" "$MEDIA/" "$SNAPSHOTS/$today.tmp/"
rm -rf "$SNAPSHOTS/$today"
mv "$SNAPSHOTS/$today.tmp" "$SNAPSHOTS/$today"
ls -1 "$SNAPSHOTS" | grep -E '^[0-9]{8}$' | sort | head -n -7 | while read -r old; do
    rm -rf "${SNAPSHOTS:?}/$old"
done
# 推异地用的固定路径：内容和当天快照一样，文件都是硬链接（--link-dest 指向当天快照）。
rsync -a --delete --link-dest="$SNAPSHOTS/$today" "$SNAPSHOTS/$today/" "$OFFSITE_MEDIA/"
media_status=ok media_snapshot=$today
exec 9>&-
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
# 返回码表示失败在哪一步：2 连仓库（init），3 推备份，4 清旧的，5 拷验证码服务的数据库。
COPY_DB='
import os, sqlite3, sys
path = sys.argv[1]
os.umask(0o077)
if os.path.exists(path + ".tmp"):
    os.remove(path + ".tmp")
source, copy = sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=30), sqlite3.connect(path + ".tmp")
with copy:
    source.backup(copy)
assert copy.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
copy.close()
os.replace(path + ".tmp", path + ".bak")
'
run_offsite() {
    # 先记下该清了：今天推备份就失败的话，明天推成功了接着清，不用等下个周日。
    [ "$(date -u +%u)" != 7 ] || : > "$PRUNE_DUE"
    restic cat config >/dev/null 2>&1 || restic init || return 2
    # 邮箱验证码服务（server/mailcode/），没装就跳过：推配置和苹果账号的绑定，不推密钥（secrets/、apple.env）。
    # data 里的 *.db 正被 beam-mailcode 写着，直接拷可能拷到写了一半的：用 SQLite 自己的在线备份各存一份 *.db.bak，推那份。
    mailcode=
    if [ -d "$ROOT/mailcode" ]; then
        mailcode="$ROOT/mailcode"
        for db in "$ROOT"/mailcode/data/*.db; do
            [ ! -e "$db" ] || python3 -I -c "$COPY_DB" "$db" || return 5
        done
    fi
    # --ignore-ctime：每天拍快照都会给媒体文件多加一个硬链接，ctime 跟着变；只看 ctime 的话
    # restic 每天都要把所有媒体重读一遍。媒体写完就不再改，大小、修改时间、inode 没变就是没变。
    # shellcheck disable=SC2086  空的时候不能留一个空参数
    restic backup --quiet --tag daily --tag "media-$today" --ignore-ctime \
        --exclude "$ROOT/tuwunel/registration_token" --exclude "$ROOT/mailcode/data/*.db" --exclude "$ROOT/mailcode/data/*.db-*" --exclude "$ROOT/mailcode/secrets" --exclude "$ROOT/mailcode/apple.env" \
        "$BACKUP" "$OFFSITE_MEDIA" "$ROOT/tuwunel" "$ROOT/sygnal" "$ROOT/docker-compose.yml" $mailcode || return 3
    # 每周日清一次旧的（prune 要读写不少对象，没必要天天跑）。
    # --group-by host：默认还按路径分组，2026-12 以前的快照推的是 data/media，单独成组就永远不过期。
    # 清旧的要独占仓库，别的 restic 进程半路被杀留下的锁会一直挡着它（2026-12-20 就是 12-16 演练留下的 3 把锁）。
    # unlock 不带 --remove-all，只删没人用的锁（进程不在了，或 30 分钟没续）；正在跑的演练的锁不动，等它 10 分钟。
    if [ -e "$PRUNE_DUE" ]; then
        restic unlock || return 4
        restic forget --quiet --retry-lock 10m --group-by host --keep-daily 7 --keep-weekly 4 --prune || return 4
        rm -f "$PRUNE_DUE"
    fi
    return 0
}
rc=0
out=$(run_offsite 2>&1) || rc=$?
case "$rc" in 0|4) offsite_saved=yes ;; esac
if [ "$rc" = 0 ]; then
    offsite_status=ok
    echo "异地备份完成。"
else
    case "$rc" in
        2) offsite_error=repository ;;
        3) offsite_error=backup ;;
        4) offsite_error=prune ;;
        5) offsite_error=mailcode ;;
        *) offsite_error=unknown ;;
    esac
    echo "异地备份失败（$offsite_error）：$out" >&2
fi
offsite_seconds=$(( $(date +%s) - o0 ))
[ "$offsite_status" = ok ] || exit 1
echo "全部完成，用了 $(( $(date +%s) - t0 )) 秒。"
