#!/usr/bin/env bash
# 用正式服同一份配置（server/deploy/tuwunel.toml）、同一个镜像版本（server/deploy/docker-compose.yml）
# 在 Docker 里起一台全新的 tuwunel，跑 server/tests/protocol.py，跑完删掉。
#
#   server/tests/run.sh                      用 docker-compose.yml 里的版本
#   server/tests/run.sh v2.1.1               指定版本（升级前先用新版本跑一遍）
#   DOCKER="sudo docker" server/tests/run.sh 本机 docker 要 sudo 时
#
# 只监听 127.0.0.1:${BEAM_TEST_PORT:-18991}，容器和临时目录都带本次的随机后缀，不碰别的服务。
# 配置里只换掉：server_name（beam.test）、well_known、注册令牌文件，再放开往私网推送（假推送网关在本机）；别的（上传上限、日志过滤、
# SIGUSR2 备份命令、不开联邦……）原样，测的就是正式服的配置。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DOCKER="${DOCKER:-docker}"
PORT="${BEAM_TEST_PORT:-18991}"
VERSION="${1:-$(sed -n 's#^ *image: ghcr.io/matrix-construct/tuwunel:\(v[0-9.]*\)$#\1#p' "$ROOT/server/deploy/docker-compose.yml")}"
[[ -n "$VERSION" ]] || { echo "从 docker-compose.yml 读不出 tuwunel 版本" >&2; exit 1; }
IMAGE="ghcr.io/matrix-construct/tuwunel:$VERSION"
NAME="beam-protocol-test-$$"
TOKEN="beam-test-$RANDOM$RANDOM"
WORK="$(mktemp -d)"

cleanup() {
  $DOCKER rm -f "$NAME" >/dev/null 2>&1 || true
  # 数据目录是容器里的 root 建的，普通用户删不掉，交给容器删。
  $DOCKER run --rm -v "$WORK:/w" --entrypoint /bin/sh "$IMAGE" -c 'rm -rf /w/*' >/dev/null 2>&1 || true
  rm -rf "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

mkdir -p "$WORK/etc" "$WORK/data" "$WORK/backup"
sed -e 's#^server_name = .*#server_name = "beam.test"#' \
    -e "s#^client = \"https://beam.awe0.com\"#client = \"http://127.0.0.1:$PORT\"#" \
    "$ROOT/server/deploy/tuwunel.toml" > "$WORK/etc/tuwunel.toml"
grep -q '^server_name = "beam.test"' "$WORK/etc/tuwunel.toml" || { echo "改 server_name 失败" >&2; exit 1; }
# 推送测试的假网关跑在容器的网络里、监听回环地址。正式服不许往私网、回环推，只有测试配置放开。
grep -q '^\[global.network' "$WORK/etc/tuwunel.toml" && { echo "正式配置里有 [global.network…]，这里追加会重复" >&2; exit 1; }
printf '\n[global.network.http]\nip_range_denylist = []\n' >> "$WORK/etc/tuwunel.toml"
printf '%s' "$TOKEN" > "$WORK/etc/registration_token"
chmod -R a+rwX "$WORK"

echo "tuwunel $VERSION，配置 server/deploy/tuwunel.toml"
$DOCKER pull -q "$IMAGE" >/dev/null
$DOCKER run -d --name "$NAME" \
  -e TUWUNEL_CONFIG=/etc/tuwunel/tuwunel.toml \
  -v "$WORK/etc:/etc/tuwunel:ro" -v "$WORK/data:/var/lib/tuwunel" -v "$WORK/backup:/var/lib/tuwunel-backup" \
  -p "127.0.0.1:$PORT:8008" "$IMAGE" >/dev/null

for _ in $(seq 1 120); do
  curl -fsS -o /dev/null "http://127.0.0.1:$PORT/_matrix/client/versions" 2>/dev/null && break
  if [[ "$($DOCKER inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null)" != "true" ]]; then
    echo "tuwunel 没起来：" >&2; $DOCKER logs "$NAME" >&2; exit 1
  fi
  sleep 0.5
done

# 进容器网络要 root（nsenter）；GitHub 的 runner 和正式服上 sudo 都不用密码。
PUSH_CMD="sudo -n nsenter -t $($DOCKER inspect -f '{{.State.Pid}}' "$NAME") -n"

python3 "$ROOT/server/tests/protocol.py" --base "http://127.0.0.1:$PORT" --token "$TOKEN" \
  --logs-cmd "$DOCKER logs $NAME" --signal-cmd "$DOCKER kill -s USR2 $NAME" --backup-dir "$WORK/backup" --push-cmd "$PUSH_CMD" \
  || { echo "--- 服务器日志（最后 40 行）"; $DOCKER logs --tail 40 "$NAME" 2>&1; exit 1; }
