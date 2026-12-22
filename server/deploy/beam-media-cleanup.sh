#!/bin/sh
# 每小时删一次已停用账号上传过的文件（beam-media-cleanup.timer 调它）。位置：/opt/beam/beam-media-cleanup.sh。
#
# tuwunel 停用账号（App 里自己注销、管理员停用都一样）不删他上传的文件，也没有这项配置，
# 隐私政策承诺“一般一天之内”删掉。以前靠管理员打开 App 时顺手清，管理员不开 App 就一直不删（#118）。
#
# 用专门的维护账号 @beam-ops（服务器管理员，不进任何聊天，别人搜不到）的令牌调管理接口：
#   1. GET /_synapse/admin/v3/users?deactivated=true 列出所有已停用账号（翻页到底，翻不完算失败）；
#   2. 逐个 DELETE /_synapse/admin/v1/users/{id}/media，一次删一页，删到删不出来为止。
#      一个账号失败不影响别的，记下几个没清完，下一轮再试。
#      清完的账号记进当天的 media-cleanup-done-<日期>，当天后面几轮跳过（以前每小时把所有历史停用账号重删一遍）；
#      第二天换一个文件，所有停用账号重新核一遍（万一管理员重新启用过、又停用了）。
# 令牌在 /opt/beam/ops-token（root 600），只从标准输入交给 curl，不出现在命令行（ps 看不到）。
# 能读到这个文件的人本来就能读数据库，所以放在这台机器上不多给什么权限。怎么建这个账号见 server/deploy/README.md。
#
# 结果写 /opt/beam/status/media-cleanup.json（只有数字和固定的词，不写账号），beam-health.sh 汇总给外部巡检，
# 超过 26 小时没清成功就报警。
#
# server/tests/protocol.py 对着测试服跑它（下面几个环境变量就是给测试换地址、令牌、服务器名用的）。
set -eu

API=${BEAM_API:-http://127.0.0.1:6167}
SERVER=${BEAM_SERVER:-beam.awe0.com}
TOKEN_FILE=${BEAM_OPS_TOKEN_FILE:-/opt/beam/ops-token}
STATUS_DIR=${BEAM_STATUS_DIR:-/opt/beam/status}
# 和每天的备份（beam-backup.sh）共用这把锁：备份做数据库热备份到拍媒体快照之间不删文件，
# 两份对得上（第二轮审查）。
LOCK=${BEAM_MEDIA_LOCK:-$STATUS_DIR/media.lock}
# 服务器自己的机器人（tuwunel 把它算作“已停用的管理员”）和维护账号不清。
BOT=@conduit:$SERVER
OPS=@beam-ops:$SERVER
# 列表一页 100 个；删文件一次一页（服务器默认 100 个）。到这个数还没完就当失败，不拿半截当清完了。
MAX_ROUNDS=1000

mkdir -p "$STATUS_DIR"
DONE=$STATUS_DIR/media-cleanup-done-$(date -u +%Y%m%d)
tmp=$(mktemp -d)
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
status=failed step=start users=0 deleted=0 unfinished=0 skipped=0

finish() {
    rm -rf "$tmp"
    jq -n --arg started "$started" --arg finished "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --arg status "$status" --arg step "$step" \
        --argjson users "$users" --argjson deleted "$deleted" --argjson unfinished "$unfinished" \
        --argjson skipped "$skipped" \
        '{started: $started, finished: $finished, status: $status,
          failed_step: (if $status == "ok" then null else $step end),
          users: $users, skipped: $skipped, deleted: $deleted, unfinished: $unfinished}' \
        > "$STATUS_DIR/media-cleanup.json.tmp"
    mv "$STATUS_DIR/media-cleanup.json.tmp" "$STATUS_DIR/media-cleanup.json"
    [ "$status" = ok ] && date -u +%Y-%m-%dT%H:%M:%SZ > "$STATUS_DIR/media-cleanup-last-ok"
    echo "清理已停用账号的文件：$status（$step）账号 $users 个（今天已清完跳过 $skipped 个），删了 $deleted 个文件，没清完 $unfinished 个账号"
}
trap finish EXIT
trap 'exit 1' INT TERM HUP
fail() { echo "$1" >&2; exit 1; }

step=token
if [ ! -s "$TOKEN_FILE" ]; then
    status=not_configured
    fail "没有 $TOKEN_FILE，维护账号没建（见 server/deploy/README.md“注销和已停用账号的文件”）"
fi
token=$(tr -d '[:space:]' < "$TOKEN_FILE")

# 备份正在做就等它（最多 15 分钟，service 的超时是 30 分钟），等不到这一轮算失败、下一轮再来。
step=lock
exec 9>"$LOCK"
flock -w 900 9 || fail "等备份放锁等了 15 分钟"

# 调一次接口：响应体写进 $tmp/body，打印状态码。连不上时打印 000。
api() {
    # X-Real-IP：tuwunel 配了 ip_source = "x_real_ip"，平时由反代加；这里直连本机端口，自己带上。
    # curl 失败时 -w 自己也会打印 000（或者断在半路时的 200），所以先接住，失败一律只报一个 000（#190）。
    http_code=$(printf 'header = "Authorization: Bearer %s"\nheader = "X-Real-IP: 127.0.0.1"\n' "$token" |
        curl -sS -K - -o "$tmp/body" -w '%{http_code}' -X "$1" --max-time 120 "$API$2" 2>/dev/null) || http_code=000
    printf '%s' "$http_code"
}
uri() { jq -rn --arg v "$1" '$v | @uri'; }

# ---- 1. 列出已停用账号 ----
step=list
: > "$tmp/users"
from="" round=0
while :; do
    round=$((round + 1))
    [ "$round" -le "$MAX_ROUNDS" ] || fail "已停用账号翻了 $MAX_ROUNDS 页还没完"
    query="deactivated=true&limit=100"
    [ -z "$from" ] || query="$query&from=$(uri "$from")"
    code=$(api GET "/_synapse/admin/v3/users?$query")
    [ "$code" = 200 ] || fail "列已停用账号：HTTP $code"
    # 每个都得明确标着已停用：服务器哪天不认 deactivated=true 这个过滤、把在用的账号也列出来，
    # 不能去删在用账号的文件（第二轮审查）。
    jq -e '(.users | type) == "array" and all(.users[]; .deactivated == true and (.name | type) == "string")' \
        "$tmp/body" > /dev/null || fail "列已停用账号：返回里有没标停用的账号，或者格式看不懂"
    jq -r '.users[].name' "$tmp/body" >> "$tmp/users" || fail "列已停用账号：返回的东西看不懂"
    count=$(jq '.users | length' "$tmp/body")
    from=$(jq -r '.next_token // empty' "$tmp/body")
    [ -n "$from" ] && [ "$count" -gt 0 ] || break
done

# ---- 2. 逐个删文件 ----
step=delete
# 只要本服务器的账号（ID 以 :服务器名 结尾）。
awk -v s=":$SERVER" -v bot="$BOT" -v ops="$OPS" \
    'length($0) > length(s) && substr($0, length($0) - length(s) + 1) == s && $0 != bot && $0 != ops' \
    "$tmp/users" | sort -u > "$tmp/targets"
# 只留今天这份“已清完”，前几天的删掉。
for f in "$STATUS_DIR"/media-cleanup-done-*; do
    [ -e "$f" ] && [ "$f" != "$DONE" ] && rm -f "$f"
done
touch "$DONE"
chmod 600 "$DONE"
while read -r user; do
    users=$((users + 1))
    if grep -qxF -- "$user" "$DONE"; then
        skipped=$((skipped + 1))
        continue
    fi
    path="/_synapse/admin/v1/users/$(uri "$user")/media"
    done_user=no round=0
    while [ "$round" -lt "$MAX_ROUNDS" ]; do
        round=$((round + 1))
        code=$(api DELETE "$path")
        if [ "$code" = 200 ]; then
            # 只认数组：字段没了（null 的长度是 0）、成了字符串，都不当成“删完了”（第二轮审查）。
            n=$(jq -e '.deleted_media | arrays | length' "$tmp/body" 2>/dev/null) || break
            # 一轮删了 0 个就停：删不掉的（比如磁盘上已经没了）服务器会跳过，再删也还是 0。
            if [ "$n" -eq 0 ]; then done_user=yes; break; fi
            deleted=$((deleted + n))
        elif [ "$code" = 404 ] && [ "$(jq -r '.errcode // empty' "$tmp/body" 2>/dev/null)" = M_NOT_FOUND ]; then
            done_user=yes
            break
        else
            # 不写账号 ID：journal 里只留状态码，下一轮会再试。
            echo "有一个账号删文件失败：HTTP $code" >&2
            break
        fi
    done
    if [ "$done_user" = yes ]; then
        printf '%s\n' "$user" >> "$DONE"
    else
        unfinished=$((unfinished + 1))
    fi
done < "$tmp/targets"

[ "$unfinished" -eq 0 ] || fail "$unfinished 个账号的文件没清完，下一轮再试"
step=done
status=ok
