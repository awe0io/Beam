#!/bin/sh
# 每月一次恢复演练（beam-restore-drill.timer 调它）。位置：/opt/beam/beam-restore-drill.sh。
# 证明“坏盘以后真能从 R2 恢复”，而不是只证明“每天都在往上传”：
#   1. 从 R2 把最新一份异地备份整份取回到 /opt/beam/drill（先确认磁盘够：要备份大小的 2.5 倍）。
#   2. 媒体：取回的每个文件和正在用的同名文件比哈希（媒体写完就不再改）；正式服上已经删掉的跳过。
#   3. 数据库：起一个断网的临时 tuwunel 容器（--network none，不监听、不连外网、不碰正式服数据），
#      照官方恢复步骤 --restore-backup，清一次性密钥，数一下账号，关掉。打不开就算失败。
#   4. 删掉 /opt/beam/drill。结果写 /opt/beam/status/drill.json，只记数字，不记账号名。
# 外部巡检（server/monitor/check.sh）看最近一次成功是不是在 35 天内。
set -eu

DRILL=/opt/beam/drill
STATUS_DIR=/opt/beam/status
RESTIC_ENV=/opt/beam/restic.env
IMAGE=$(awk '/image:/ {print $2; exit}' /opt/beam/docker-compose.yml)

mkdir -p "$STATUS_DIR"
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
t0=$(date +%s)
status=failed step=start snapshot="" checked=0 mismatched=0 users=0 db_backup_id=0 error=""

finish() {
    # 超时被 systemd 停掉（SIGTERM）时也要走到这里：停掉临时容器、删演练目录。
    docker rm -f beam-restore-drill >/dev/null 2>&1 || true
    rm -rf "$DRILL"
    jq -n --arg started "$started" --arg finished "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg status "$status" --arg step "$step" --arg snapshot "$snapshot" \
        --argjson checked "$checked" --argjson mismatched "$mismatched" --argjson users "$users" \
        --argjson db_backup_id "$db_backup_id" --argjson seconds "$(( $(date +%s) - t0 ))" --arg error "$error" \
        '{started: $started, finished: $finished, status: $status, failed_step: (if $status == "ok" then null else $step end),
          snapshot: $snapshot, media_checked: $checked, media_mismatched: $mismatched,
          users: $users, db_backup_id: $db_backup_id, seconds: $seconds, error: $error}' \
        > "$STATUS_DIR/drill.json.tmp"
    mv "$STATUS_DIR/drill.json.tmp" "$STATUS_DIR/drill.json"
    [ "$status" = ok ] && date -u +%Y-%m-%dT%H:%M:%SZ > "$STATUS_DIR/drill-last-ok"
    echo "恢复演练：$status（${step}）快照 $snapshot，媒体比对 $checked 个、不一致 $mismatched 个，账号 $users 个"
}
trap finish EXIT
# sh 收到信号默认直接退出、不走 EXIT trap：先转成 exit，让 finish 照常清理、记下失败。
trap 'error="被信号终止（超时？）"; exit 1' INT TERM HUP
fail() { error=$1; echo "$1" >&2; exit 1; }

[ -f "$RESTIC_ENV" ] || fail "没有 $RESTIC_ENV，异地备份没配，没东西可演练"
set -a
# shellcheck disable=SC1090
. "$RESTIC_ENV"
set +a

# ---- 1. 取回 ----
step=space
need=$(restic stats latest --mode restore-size --json 2>/dev/null | jq -r '.total_size // empty') || true
case "$need" in ''|*[!0-9]*) fail "连不上 R2 或读不到最新一份备份的大小" ;; esac
avail=$(df --output=avail -B1 /opt/beam | tail -n 1 | tr -dc 0-9)
[ "$avail" -gt $(( need * 5 / 2 )) ] || fail "磁盘不够：备份 $need 字节，要留 2.5 倍，只剩 $avail"
step=restore
snapshot=$(restic snapshots latest --json 2>/dev/null | jq -r '.[0].short_id // empty') || true
[ -n "$snapshot" ] || fail "R2 上没有备份"
rm -rf "$DRILL"
mkdir -p "$DRILL"
restic restore latest --target "$DRILL/restore" --quiet || fail "从 R2 取回失败"
R=$DRILL/restore/opt/beam

# ---- 2. 媒体比对 ----
step=media
[ -d "$R/data/media" ] || fail "取回的备份里没有媒体目录"
for f in "$R"/data/media/*; do
    [ -f "$f" ] || continue
    live=/opt/beam/data/media/$(basename "$f")
    [ -f "$live" ] || continue
    checked=$((checked + 1))
    if [ "$(sha256sum < "$f")" != "$(sha256sum < "$live")" ]; then
        mismatched=$((mismatched + 1))
    fi
done
[ "$mismatched" -eq 0 ] || fail "$mismatched 个媒体文件和正式服的不一致"

# ---- 3. 数据库：断网容器里照官方步骤恢复 ----
step=database
[ -d "$R/backup/meta" ] || fail "取回的备份里没有数据库备份"
mkdir -p "$DRILL/db" "$DRILL/conf"
cat > "$DRILL/conf/tuwunel.toml" <<'TOML'
# 恢复演练的临时配置：断网容器里用一次，演练完连目录一起删。
[global]
server_name = "beam.awe0.com"
database_path = "/drill/db"
database_backup_path = "/drill/backup"
[global.registration]
enable = false
[global.federation]
enable = false
TOML
# 输出先写文件再判断退出码（接管道的话 docker 失败会被 sed 盖掉）。文件里有账号名，演练完随目录删。
if ! docker run --rm --network none --name beam-restore-drill \
    -e TUWUNEL_CONFIG=/etc/tuwunel/tuwunel.toml \
    -v "$DRILL/conf:/etc/tuwunel:ro" -v "$DRILL/db:/drill/db" -v "$R/backup:/drill/backup" \
    "$IMAGE" --restore-backup --maintenance \
    --execute "users clear-one-time-keys" --execute "users list-users" --execute "server shutdown" \
    > "$DRILL/tuwunel.log" 2>&1; then
    # 日志原文只打到 journal：drill.json 会被巡检读，巡检日志在公开仓库的 Actions 里。
    sed 's/\x1b\[[0-9;]*m//g' "$DRILL/tuwunel.log" | grep -E 'ERROR|panicked' | tail -n 2 | cut -c1-300 >&2 || true
    fail "临时 tuwunel 退出码不为 0（报错看 journalctl -u beam-restore-drill）"
fi
out=$(sed 's/\x1b\[[0-9;]*m//g' "$DRILL/tuwunel.log")
db_backup_id=$(printf '%s' "$out" | sed -n 's/.*Restored database backup backup_id=\([0-9]*\).*/\1/p' | tail -n 1)
db_backup_id=${db_backup_id:-0}
[ "$db_backup_id" -gt 0 ] || fail "没看到“Restored database backup”，数据库没恢复成功"
printf '%s' "$out" | grep -q 'Opened database' || fail "恢复后的数据库打不开"
users=$(printf '%s' "$out" | sed -n 's/.*Found \([0-9]*\) local user account.*/\1/p' | tail -n 1)
users=${users:-0}
[ "$users" -gt 0 ] || fail "恢复出来的库里一个账号都没有"

step=done
status=ok
