#!/bin/sh
# 建维护账号 @beam-ops、设成管理员，再写好两个令牌（各是一个单独的设备，能分别吊销）：
#   /opt/beam/ops-token                      给 beam-media-cleanup.sh
#   /opt/beam/mailcode/secrets/lookup-token  给 beam-mailcode 查邮箱是谁的（邮箱登录）
# 用法：sudo server/deploy/beam-ops-account.sh。账号已经有了就换一遍密码和令牌，旧令牌马上失效（怀疑泄漏时也这样换）。
#
# 注册要验证邮箱，维护账号没有邮箱，所以经 tuwunel 的管理命令建：临时改 admin_signal_execute，热重载后发信号，做完改回去。
# 管理命令会把密码写进容器日志，所以登录后马上再换成一个谁也不知道的随机密码。
# 密码和令牌只在 600 的临时文件里，用 --data @文件 交给 curl，不出现在命令行（ps 看不到）。
set -eu
umask 077

API=${BEAM_API:-http://127.0.0.1:6167}
SERVER=${BEAM_SERVER:-beam.awe0.com}
CONTAINER=${BEAM_CONTAINER:-beam-tuwunel}
CONFIG=${BEAM_TUWUNEL_CONFIG:-/opt/beam/tuwunel/tuwunel.toml}
OPS_TOKEN=${BEAM_OPS_TOKEN_FILE:-/opt/beam/ops-token}
LOOKUP_TOKEN=${BEAM_LOOKUP_TOKEN_FILE:-/opt/beam/mailcode/secrets/lookup-token}
DOCKER=${DOCKER:-docker}
USER_ID="@beam-ops:$SERVER"

W=$(mktemp -d)
cp "$CONFIG" "$W/config"
restore() {
    cat "$W/config" > "$CONFIG"
    $DOCKER kill -s USR1 "$CONTAINER" > /dev/null || true
    rm -rf "$W"
}
trap restore EXIT
die() { echo "$1" >&2; exit 1; }

call() { # 方法 路径 [正文文件] [令牌文件] → 回应写到 $W/reply，打印状态码
    set -- "$1" "$2" "${3:-}" "${4:-}"
    printf 'header = "X-Real-IP: 127.0.0.1"\n' > "$W/curl"
    [ -z "$4" ] || printf 'header = "Authorization: Bearer %s"\n' "$(cat "$4")" >> "$W/curl"
    [ -z "$3" ] || printf 'data = "@%s"\n' "$3" >> "$W/curl"
    curl -s -m 30 -K "$W/curl" -X "$1" -o "$W/reply" -w '%{http_code}' "$API$2"
}
random() { head -c 32 /dev/urandom | base64 | tr -dc A-Za-z0-9; }
login() { # 设备 ID 设备名 输出文件
    jq -n --rawfile p "$W/pass" --arg u "$USER_ID" --arg d "$1" --arg n "$2" \
        '{type: "m.login.password", identifier: {type: "m.id.user", user: $u}, password: $p, device_id: $d, initial_device_display_name: $n}' > "$W/login"
    [ "$(call POST /_matrix/client/v3/login "$W/login")" = 200 ] || return 1
    jq -je .access_token "$W/reply" > "$3"
}

random > "$W/pass.nl"; tr -d '\n' < "$W/pass.nl" > "$W/pass"
status=$(call GET "/_matrix/client/v3/register/available?username=beam-ops")
case "$status $(jq -r '.errcode // ""' "$W/reply")" in
    "200 ") first="users create-user beam-ops" ;;
    "400 M_USER_IN_USE") first="users reset-password beam-ops" ;;
    *) die "问不出 beam-ops 在不在：$status" ;;
esac
grep -q '^admin_signal_execute = ' "$CONFIG" || die "$CONFIG 里没有 admin_signal_execute"
sed "s#^admin_signal_execute = .*#admin_signal_execute = [\"$first $(cat "$W/pass")\", \"users make-user-admin $USER_ID\"]#" \
    "$W/config" > "$W/edited"
cat "$W/edited" > "$CONFIG"
$DOCKER kill -s USR1 "$CONTAINER" > /dev/null; sleep 2
$DOCKER kill -s USR2 "$CONTAINER" > /dev/null

tries=0
until login BEAMOPS beam-media-cleanup "$W/ops"; do
    tries=$((tries + 1))
    [ "$tries" -lt 10 ] || die "beam-ops 登不上，看 docker logs $CONTAINER"
    sleep 2
done
login BEAMLOOKUP beam-mailcode "$W/lookup" || die "建查邮箱的设备失败"

# 换掉进过日志的密码；这两个设备不退出。
random > "$W/new.nl"; tr -d '\n' < "$W/new.nl" > "$W/new"
jq -n --rawfile p "$W/pass" --rawfile n "$W/new" --arg u "$USER_ID" \
    '{new_password: $n, logout_devices: false, auth: {type: "m.login.password", identifier: {type: "m.id.user", user: $u}, password: $p}}' > "$W/change"
[ "$(call POST /_matrix/client/v3/account/password "$W/change" "$W/ops")" = 200 ] || die "换密码失败：日志里那个还有效，重跑一次"

for token in "$W/ops" "$W/lookup"; do
    tries=0
    until [ "$(call GET "/_synapse/admin/v1/users/$USER_ID/admin" "" "$token")" = 200 ] && jq -e '.admin == true' "$W/reply" > /dev/null; do
        tries=$((tries + 1))
        [ "$tries" -lt 5 ] || die "beam-ops 不是管理员"
        sleep 1
    done
done
install -m 600 "$W/ops" "$OPS_TOKEN"
install -m 400 "$W/lookup" "$LOOKUP_TOKEN"
[ "$(id -u)" != 0 ] || chown 10001:10001 "$LOOKUP_TOKEN"
echo "beam-ops 建好了，两个令牌已写好"
