#!/usr/bin/env bash
# server/deploy/beam-backup.sh 和 beam-media-cleanup.sh 出错时的几种情况（Linux 上直接跑，不联网、不碰 /opt/beam）：
#
#   server/tests/test-backup.sh
#
# 每种情况一个全新的临时目录当 /opt/beam；docker 换成假的（收到 USR2 就在 backup/meta 里多写一份），
# sleep 换成不等。真的数据库备份由 protocol.py 的“SIGUSR2 触发备份”测。
set -uo pipefail
deploy="$(cd "$(dirname "$0")/../deploy" && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failures=0
today=$(date -u +%Y%m%d)

mkdir -p "$tmp/bin"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/sleep"
cat > "$tmp/bin/docker" <<'STUB'
#!/bin/sh
[ -n "${STUB_NO_BACKUP:-}" ] || echo 8 > "$BEAM_ROOT/backup/meta/8"
STUB
# 只在 STUB_RSYNC_FAIL 时失败：先拷一点再断，像中途被杀。
cat > "$tmp/bin/rsync" <<'STUB'
#!/bin/sh
if [ -n "${STUB_RSYNC_FAIL:-}" ]; then
    for last; do :; done
    mkdir -p "$last"; touch "$last/half"
    exit 23
fi
exec "$REAL_RSYNC" "$@"
STUB
# 假 restic：调了什么记进 $BEAM_ROOT/restic-calls。$BEAM_ROOT/locked 是别人留下的死锁：挡住 forget，unlock 才删得掉。
cat > "$tmp/bin/restic" <<'STUB'
#!/bin/sh
echo "$1" >> "$BEAM_ROOT/restic-calls"
case "$1" in
    backup) [ -z "${STUB_PUSH_FAIL:-}" ] ;;
    unlock) rm -f "$BEAM_ROOT/locked" ;;
    forget) [ -z "${STUB_PRUNE_FAIL:-}" ] && [ ! -e "$BEAM_ROOT/locked" ] ;;
esac
STUB
# 假 date：只换“星期几”，别的照旧。
cat > "$tmp/bin/date" <<'STUB'
#!/bin/sh
[ "$*" = "-u +%u" ] && { echo "${STUB_DOW:-3}"; exit 0; }
exec "$REAL_DATE" "$@"
STUB
chmod +x "$tmp/bin/"*
REAL_DATE=$(command -v date)
export REAL_DATE
REAL_RSYNC=$(command -v rsync) || { echo "要装 rsync" >&2; exit 1; }
export REAL_RSYNC

new_root() {
    root=$(mktemp -d -p "$tmp")
    mkdir -p "$root/backup/meta" "$root/data/media" "$root/media-snapshots" "$root/status"
    touch "$root/backup/meta/7"
    echo photo > "$root/data/media/a"
}
run() { # 环境变量=值…
    env PATH="$tmp/bin:$PATH" BEAM_ROOT="$root" BEAM_DOCKER="$tmp/bin/docker" "$@" sh "$deploy/beam-backup.sh" > "$tmp/out" 2>&1
    code=$?
}
check() { # 名字 条件…
    local name=$1; shift
    if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/    /' "$tmp/out"; failures=$((failures + 1)); fi
}
status_is() { jq -e "$1" "$root/status/backup.json" > /dev/null 2>&1; }

new_root; run
check "正常：退出 0"                 [ "$code" = 0 ]
check "正常：状态 ok"                status_is '.db.status == "ok" and .db.bytes > 0 and .media.status == "ok" and .offsite.status == "not_configured"'
check "正常：有当天快照"             [ -f "$root/media-snapshots/$today/a" ]
check "正常：记下成功时间"           [ -s "$root/status/backup-last-ok" ]

new_root; rm -rf "$root/backup"; run
check "备份目录不在：退出非 0"       [ "$code" != 0 ]
check "备份目录不在：状态写成失败"   status_is '.db.status == "failed" and .db.bytes == 0 and .media.status == "failed"'
check "备份目录不在：不算成功"       [ ! -e "$root/status/backup-last-ok" ]

new_root; run STUB_NO_BACKUP=1
check "没出新备份：状态写成失败"     status_is '.db.status == "failed"'

new_root
mkdir -p "$root/media-snapshots/"{20200101.tmp,20200102,"$today.tmp",keep.tmp,offsite}
touch "$root/media-snapshots/20200101.tmp/x" "$root/media-snapshots/20200102/x" "$root/media-snapshots/$today.tmp/stale"
run
check "半截快照：退出 0"             [ "$code" = 0 ]
check "半截快照：旧的 .tmp 删了"     [ ! -e "$root/media-snapshots/20200101.tmp" ]
check "半截快照：做好的旧快照还在"   [ -e "$root/media-snapshots/20200102/x" ]
check "半截快照：别的目录不动"       [ -d "$root/media-snapshots/keep.tmp" ]
check "半截快照：今天的接着拍完"     [ -f "$root/media-snapshots/$today/a" ]
check "半截快照：今天的没混进残留"   [ ! -e "$root/media-snapshots/$today/stale" ]
check "半截快照：今天的 .tmp 没了"   [ ! -e "$root/media-snapshots/$today.tmp" ]

new_root; mkdir "$root/media-snapshots/20200102"; run STUB_RSYNC_FAIL=1
check "拍快照断了：状态写成失败"     status_is '.db.status == "ok" and .media.status == "failed"'
check "拍快照断了：旧快照还在"       [ -d "$root/media-snapshots/20200102" ]
check "拍快照断了：半截的不当成快照" [ ! -e "$root/media-snapshots/$today" ]

# 异地备份和每周清旧的。
calls() { paste -sd' ' "$root/restic-calls"; }
offsite_root() { new_root; echo 'RESTIC_REPOSITORY=test' > "$root/restic.env"; }
offsite_root; run
check "异地：平时只推不清"           [ "$code $(calls)" = "0 cat backup" ]
check "异地：记下成功时间"           [ -s "$root/status/offsite-last-ok" ]

# 验证码服务的数据库（谁用着哪个账户 ID、苹果账号绑着谁）：推的是在线备份出来的那份。
mailcode_db() { mkdir -p "$root/mailcode/data"; python3 -c "import sqlite3,sys; d=sqlite3.connect(sys.argv[1]); d.execute('CREATE TABLE names(name)'); d.execute(\"INSERT INTO names VALUES('linda')\"); d.commit()" "$root/mailcode/data/usernames.db"; }
offsite_root; mailcode_db; run
check "验证码服务的库：备份成功"     [ "$code $(calls)" = "0 cat backup" ]
check "验证码服务的库：拷出一份"     [ "$(python3 -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute('SELECT name FROM names').fetchone()[0])" "$root/mailcode/data/usernames.db.bak")" = linda ]
check "验证码服务的库：不留半截的"   [ ! -e "$root/mailcode/data/usernames.db.tmp" ]

offsite_root; mailcode_db; echo broken > "$root/mailcode/data/usernames.db"; run
check "验证码服务的库坏了：不推"     [ "$(calls)" = "cat" ]
check "验证码服务的库坏了：写明白"   status_is '.offsite.status == "failed" and .offsite.error == "mailcode"'

offsite_root; touch "$root/locked"; run STUB_DOW=7
check "周日有死锁：先解锁再清"       [ "$code $(calls)" = "0 cat backup unlock forget" ]
check "周日有死锁：状态 ok"          status_is '.offsite.status == "ok"'
check "周日清完：不用再清"           [ ! -e "$root/status/offsite-prune-due" ]

offsite_root; run STUB_DOW=7 STUB_PRUNE_FAIL=1
check "清旧的失败：退出非 0"         [ "$code" != 0 ]
check "清旧的失败：状态写成 prune"   status_is '.offsite.status == "failed" and .offsite.error == "prune"'
check "清旧的失败：备份算成功"       [ -s "$root/status/backup-last-ok" -a -s "$root/status/offsite-last-ok" ]
rm "$root/restic-calls"; touch "$root/backup/meta/7"; rm -f "$root/backup/meta/8"; run STUB_DOW=1
check "清旧的失败：第二天接着清"     [ "$code $(calls)" = "0 cat backup unlock forget" ]

offsite_root; run STUB_DOW=7 STUB_PUSH_FAIL=1
check "推备份失败：不清旧的"         [ "$(calls)" = "cat backup" ]
check "推备份失败：不算成功"         [ ! -e "$root/status/backup-last-ok" -a ! -e "$root/status/offsite-last-ok" ]
check "推备份失败：记着还要清"       [ -e "$root/status/offsite-prune-due" ]

# 清理已停用账号的文件：连不上服务器时报 HTTP 000，不是 000000。
new_root; echo token > "$root/ops-token"
env BEAM_API=http://127.0.0.1:1 BEAM_OPS_TOKEN_FILE="$root/ops-token" BEAM_STATUS_DIR="$root/status" \
    sh "$deploy/beam-media-cleanup.sh" > "$tmp/out" 2>&1
code=$?
check "清理连不上：退出非 0"         [ "$code" != 0 ]
check "清理连不上：HTTP 000"         grep -qE 'HTTP 000$' "$tmp/out"
check "清理连不上：停在 list"        [ "$(jq -r '"\(.status) \(.failed_step)"' "$root/status/media-cleanup.json")" = "failed list" ]

[ "$failures" -eq 0 ] && echo "全部通过" || { echo "$failures 项不对"; exit 1; }
