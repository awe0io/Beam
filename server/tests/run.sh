#!/usr/bin/env bash
# 用正式服同一份配置（server/deploy/tuwunel.toml）、同一个镜像版本（server/deploy/docker-compose.yml）
# 在 Docker 里起一台全新的 tuwunel，跑 server/tests/protocol.py，跑完删掉。
#
#   server/tests/run.sh                      用 docker-compose.yml 里的版本
#   server/tests/run.sh v2.1.1               指定版本（升级前先用新版本跑一遍）
#   DOCKER="sudo docker" server/tests/run.sh 本机 docker 要 sudo 时
#
# 只监听 127.0.0.1:${BEAM_TEST_PORT:-18991}，容器和临时目录都带本次的随机后缀，不碰别的服务。
# 注册要验证邮箱：连同 server/mailcode（验证码小服务）和一台假邮件服务器一起起，验证码从假邮件服务器收到的信里读，
# 不碰真的邮件服务。
# 配置里只换掉：server_name（beam.test）、well_known，再放开往私网推送（假推送网关在本机）；别的（上传上限、日志过滤、
# SIGUSR2 备份命令、不开联邦……）原样，测的就是正式服的配置。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DOCKER="${DOCKER:-docker}"
PORT="${BEAM_TEST_PORT:-18991}"
VERSION="${1:-$(sed -n 's#^ *image: ghcr.io/matrix-construct/tuwunel:\(v[0-9.]*\)$#\1#p' "$ROOT/server/deploy/docker-compose.yml")}"
[[ -n "$VERSION" ]] || { echo "从 docker-compose.yml 读不出 tuwunel 版本" >&2; exit 1; }
IMAGE="ghcr.io/matrix-construct/tuwunel:$VERSION"
NAME="beam-protocol-test-$$"
CODE_PORT="${BEAM_TEST_CODE_PORT:-18992}"
APPLE_PORT="${BEAM_TEST_APPLE_PORT:-18993}"
CODE_IMAGE="beam-mailcode:test"
WORK="$(mktemp -d)"

cleanup() {
  $DOCKER rm -f "$NAME" "$NAME-code" "$NAME-mail" "$NAME-apple" >/dev/null 2>&1 || true
  $DOCKER network rm "$NAME-in" "$NAME-out" >/dev/null 2>&1 || true
  # 数据目录是容器里的 root 建的，普通用户删不掉，交给容器删。
  $DOCKER run --rm -v "$WORK:/w" --entrypoint /bin/sh "$IMAGE" -c 'rm -rf /w/*' >/dev/null 2>&1 || true
  rm -rf "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

mkdir -p "$WORK/etc" "$WORK/data" "$WORK/backup" "$WORK/mails" "$WORK/apple" "$WORK/secrets"
sed -e 's#^server_name = .*#server_name = "beam.test"#' \
    -e "s#^client = \"https://beam.awe0.com\"#client = \"http://127.0.0.1:$PORT\"#" \
    "$ROOT/server/deploy/tuwunel.toml" > "$WORK/etc/tuwunel.toml"
grep -q '^server_name = "beam.test"' "$WORK/etc/tuwunel.toml" || { echo "改 server_name 失败" >&2; exit 1; }
# 通话转发的密钥（正式服上也是这个位置），protocol.py 按它核对临时账号的签名。
printf 'turn-secret-for-tests\n' > "$WORK/etc/turn-secret"
# 推送测试的假网关跑在容器的网络里、监听回环地址。正式服不许往私网、回环推，只有测试配置放开。
grep -q '^\[global.network' "$WORK/etc/tuwunel.toml" && { echo "正式配置里有 [global.network…]，这里追加会重复" >&2; exit 1; }
printf '\n[global.network.http]\nip_range_denylist = []\n' >> "$WORK/etc/tuwunel.toml"
# 苹果登录：tuwunel 和验证码服务读同一份 apple.env（server/mailcode/apple.env.example），密钥现生成，苹果换成假的。
sed -e "s#^TUWUNEL_JWT__KEY=.*#TUWUNEL_JWT__KEY=$(head -c 32 /dev/urandom | base64 | tr -d '/+=\n')#" \
    -e 's#beam.example.com#beam.test#g' -e 's#^BEAM_APPLE_TEAM_ID=.*#BEAM_APPLE_TEAM_ID=TEAM123456#' \
    -e 's#^BEAM_APPLE_KEY_ID=.*#BEAM_APPLE_KEY_ID=KEY1234567#' "$ROOT/server/mailcode/apple.env.example" > "$WORK/apple.env"
chmod -R a+rwX "$WORK"

echo "tuwunel $VERSION，配置 server/deploy/tuwunel.toml"
$DOCKER pull -q "$IMAGE" >/dev/null
$DOCKER run -d --name "$NAME" \
  -e TUWUNEL_CONFIG=/etc/tuwunel/tuwunel.toml --env-file "$WORK/apple.env" \
  -v "$WORK/etc:/etc/tuwunel:ro" -v "$WORK/data:/var/lib/tuwunel" -v "$WORK/backup:/var/lib/tuwunel-backup" \
  -p "127.0.0.1:$PORT:8008" "$IMAGE" >/dev/null

# 网络照 docker-compose.yml：tuwunel 和验证码服务之间一个出不了外网的内网，验证码服务往外发信另一个。
$DOCKER build -q -t "$CODE_IMAGE" "$ROOT/server/mailcode" >/dev/null
$DOCKER run --rm --network none -v "$ROOT/server/mailcode:/src:ro" -w /src -e PYTHONDONTWRITEBYTECODE=1 "$CODE_IMAGE" \
  python -m unittest -b
$DOCKER network create --internal "$NAME-in" >/dev/null
$DOCKER network create "$NAME-out" >/dev/null
$DOCKER network connect --alias beam-tuwunel "$NAME-in" "$NAME"
$DOCKER run -d --name "$NAME-mail" --network "$NAME-out" --network-alias mail.test --user 0 \
  -v "$ROOT/server/tests/fake_smtp.py:/fake_smtp.py:ro" -v "$WORK/mails:/mails" "$CODE_IMAGE" python /fake_smtp.py >/dev/null
$DOCKER run -d --name "$NAME-apple" --network "$NAME-out" --network-alias apple.test --user 0 -p "127.0.0.1:$APPLE_PORT:8081" \
  -v "$ROOT/server/tests/fake_apple.py:/fake_apple.py:ro" -v "$WORK/apple:/apple" "$CODE_IMAGE" python /fake_apple.py >/dev/null
for _ in $(seq 1 60); do curl -fsS -o /dev/null "http://127.0.0.1:$APPLE_PORT/auth/keys" 2>/dev/null && break; sleep 0.5; done
$DOCKER create --name "$NAME-code" --network "$NAME-out" -p "127.0.0.1:$CODE_PORT:8080" \
  --read-only --cap-drop ALL --security-opt no-new-privileges:true \
  -e BEAM_HOMESERVER=http://beam-tuwunel:8008 -e BEAM_TUWUNEL_SENDER=noreply@beam.awe0.com \
  -e BEAM_SMTP_LISTEN=beam-mailcode-smtp -e BEAM_MAIL_HOST=mail.test -e BEAM_MAIL_PORT=2526 -e BEAM_MAIL_SECURITY=none \
  --env-file "$WORK/apple.env" -e BEAM_APPLE_URL=http://apple.test:8081 -v "$WORK/apple:/data" -v "$WORK/secrets:/run/secrets:ro" \
  -e BEAM_APPLE_KEY_FILE=/run/apple-key.p8 -v "$WORK/apple/key.p8:/run/apple-key.p8:ro" -e BEAM_LOOKUP_TOKEN_FILE=/run/secrets/lookup-token \
  -e BEAM_USERNAMES_DATABASE=/data/usernames.db \
  -e "BEAM_MAIL_FROM=Beam <noreply@beam.test>" "$CODE_IMAGE" >/dev/null
$DOCKER network connect --alias beam-mailcode-smtp "$NAME-in" "$NAME-code"
$DOCKER start "$NAME-code" >/dev/null
for _ in $(seq 1 60); do
  curl -fsS -o /dev/null "http://127.0.0.1:$CODE_PORT/_beam/email" 2>/dev/null && break
  sleep 0.5
done

for _ in $(seq 1 120); do
  curl -fsS -o /dev/null "http://127.0.0.1:$PORT/_matrix/client/versions" 2>/dev/null && break
  if [[ "$($DOCKER inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" != "true" ]]; then
    echo "tuwunel 没起来：" >&2; $DOCKER logs "$NAME" >&2; exit 1
  fi
  sleep 0.5
done

# 进容器网络要 root（nsenter）；GitHub 的 runner 和正式服上 sudo 都不用密码。
PUSH_CMD="sudo -n nsenter -t $($DOCKER inspect -f '{{.State.Pid}}' "$NAME") -n"

OPS_CMD="env BEAM_API=http://127.0.0.1:$PORT BEAM_SERVER=beam.test BEAM_CONTAINER=$NAME BEAM_TUWUNEL_CONFIG=$WORK/etc/tuwunel.toml \
  BEAM_OPS_TOKEN_FILE=$WORK/ops-token BEAM_LOOKUP_TOKEN_FILE=$WORK/secrets/lookup-token DOCKER='$DOCKER' sh $ROOT/server/deploy/beam-ops-account.sh"

python3 "$ROOT/server/tests/protocol.py" --base "http://127.0.0.1:$PORT" --code-base "http://127.0.0.1:$CODE_PORT" --mails "$WORK/mails" --apple-base "http://127.0.0.1:$APPLE_PORT" --lookup-token-file "$WORK/secrets/lookup-token" --ops-account-cmd "$OPS_CMD" --restart-code-cmd "$DOCKER restart -t 1 $NAME-code" \
  --logs-cmd "$DOCKER logs $NAME" --signal-cmd "$DOCKER kill -s USR2 $NAME" --backup-dir "$WORK/backup" --push-cmd "$PUSH_CMD" --turn-secret-file "$WORK/etc/turn-secret" \
  || { echo "--- 服务器日志（最后 40 行）"; $DOCKER logs --tail 40 "$NAME" 2>&1; echo "--- 验证码服务"; $DOCKER logs --tail 20 "$NAME-code" 2>&1; exit 1; }
