#!/bin/sh
# 每月一次恢复演练（beam-restore-drill.timer 调它）。位置：/opt/beam/beam-restore-drill.sh。
# 证明“坏盘以后真能从 R2 恢复”，而不是只证明“每天都在往上传”：
#   1. 从 R2 把最新一份异地备份里的数据库备份取回到 /opt/beam/drill（先确认磁盘够：要数据库备份大小的 2.5 倍）。
#   2. 媒体：不落盘（媒体多了以后整份取回要 2.5 倍磁盘，演练会一直因空间不够失败，第二轮审查）。
#      异地快照带标签 media-<日期>，用 restic dump 把那份媒体按 tar 流出来，边流边算哈希，
#      和本机同一天的硬链接快照（/opt/beam/media-snapshots/<日期>）逐个比，文件一个不能多、一个不能少。
#      不和正在用的媒体目录比：那边每天在变，以前只比两边都有的，一个都没比上也算通过。
#   3. 数据库：起一个断网的临时 tuwunel 容器（--network none，不监听、不连外网、不碰正式服数据），
#      照官方恢复步骤 --restore-backup，清一次性密钥，数一下账号，关掉。打不开就算失败。
#   4. 删掉 /opt/beam/drill。结果写 /opt/beam/status/drill.json，只记数字，不记账号名。
# 外部巡检（server/monitor/check.sh）看最近一次成功是不是在 35 天内。
set -eu

DRILL=/opt/beam/drill
STATUS_DIR=/opt/beam/status
RESTIC_ENV=/opt/beam/restic.env
# 只认 tuwunel 的镜像（compose 里还有 sygnal，顺序一换取第一个 image: 就拿错了）。
IMAGE=$(awk '$1 == "image:" && $2 ~ /\/tuwunel:/ {print $2; exit}' /opt/beam/docker-compose.yml)

mkdir -p "$STATUS_DIR"
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
t0=$(date +%s)
SNAPSHOTS=/opt/beam/media-snapshots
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

# ---- 1. 取回数据库备份 ----
# 先定下是哪一份，后面量大小、取回、比媒体都用它的 ID：中途正好有新备份推上来时，几处的 latest 不是同一份（第二轮审查）。
step=space
[ -n "$IMAGE" ] || fail "docker-compose.yml 里找不到 tuwunel 的镜像"
latest=$(restic snapshots latest --json 2>/dev/null) || true
snapshot_id=$(printf '%s' "$latest" | jq -r '.[0].id // empty' 2>/dev/null) || true
snapshot=$(printf '%s' "$latest" | jq -r '.[0].short_id // empty' 2>/dev/null) || true
[ -n "$snapshot_id" ] || fail "连不上 R2 或 R2 上没有备份"
# 只取回数据库备份：取回一份，恢复时 tuwunel 再拷一份，留 2.5 倍。媒体在第 2 步流式比，不占磁盘。
need=$(restic ls --recursive --json "$snapshot_id" /opt/beam/backup 2>/dev/null |
    jq -s '[.[] | select(.struct_type == "node" and .type == "file") | .size] | add // empty') || true
case "$need" in ''|*[!0-9]*) fail "连不上 R2 或读不到最新一份数据库备份的大小" ;; esac
avail=$(df --output=avail -B1 /opt/beam | tail -n 1 | tr -dc 0-9)
[ "$avail" -gt $(( need * 5 / 2 )) ] || fail "磁盘不够：数据库备份 $need 字节，要留 2.5 倍，只剩 $avail"
step=restore
media_day=$(printf '%s' "$latest" | jq -r '[.[0].tags[]? | select(test("^media-[0-9]{8}$"))][0] // "" | ltrimstr("media-")')
[ -n "$media_day" ] || fail "最新一份异地备份没有 media-<日期> 标签（旧格式），等下一次备份后再演练"
rm -rf "$DRILL"
mkdir -p "$DRILL"
restic restore "$snapshot_id" --target "$DRILL/restore" --include /opt/beam/backup --quiet || fail "从 R2 取回数据库备份失败"
R=$DRILL/restore/opt/beam

# ---- 2. 媒体比对（流式，不落盘） ----
step=media
local_media=$SNAPSHOTS/$media_day
[ -d "$local_media" ] || fail "本机没有 $media_day 的媒体快照（只留 7 天），比不了"
# 两边各列一份“哈希  ./相对路径”，按路径排好序比。文件名是 tuwunel 生成的 base64url，没有空格和换行。
# 异地那份：restic dump 出 tar 流，GNU tar 对每个文件调一次 --to-command（内容从标准输入进、
# 文件名在 TAR_FILENAME 里），只算哈希不写盘。sh 没有 pipefail，restic 失败另记一个文件。
prefix=opt/beam/media-snapshots/offsite/
{ restic dump --archive tar "$snapshot_id" /opt/beam/media-snapshots/offsite || : > "$DRILL/dump.failed"; } |
    PREFIX=$prefix tar -x --to-command='h=$(sha256sum | cut -d" " -f1); printf "%s  ./%s\n" "$h" "${TAR_FILENAME#"$PREFIX"}"' \
    > "$DRILL/restored.unsorted" || : > "$DRILL/dump.failed"
[ ! -e "$DRILL/dump.failed" ] || fail "从 R2 流式读媒体失败（或备份里没有媒体目录）"
LC_ALL=C sort -k2 "$DRILL/restored.unsorted" > "$DRILL/restored.sha256"
(cd "$local_media" && find . -type f -print0 | xargs -0 -r sha256sum) | LC_ALL=C sort -k2 > "$DRILL/local.sha256"
checked=$(wc -l < "$DRILL/local.sha256")
# 哈希不同、只在一边有的，都按路径数一次。
mismatched=$(diff "$DRILL/restored.sha256" "$DRILL/local.sha256" | awk '/^[<>]/ {print $3}' | sort -u | wc -l)
[ "$mismatched" -eq 0 ] || fail "$mismatched 个媒体文件和本机 $media_day 的快照对不上（缺了、多了或内容不同）"
# 快照是空的而正式服有媒体：备份那边出了问题，不能拿“0 个全对”当通过。
if [ "$checked" -eq 0 ] && [ -n "$(ls -A /opt/beam/data/media 2>/dev/null)" ]; then
    fail "本机 $media_day 的媒体快照是空的，正式服却有媒体"
fi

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
