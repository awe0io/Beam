#!/usr/bin/env bash
# 在本机起一个临时 tuwunel（Matrix 服务器），开发和核实协议用。
#
#   scripts/dev-tuwunel.sh start   下载（只下一次）、清空数据、启动
#   scripts/dev-tuwunel.sh stop    停掉
#   scripts/dev-tuwunel.sh status  看是否在跑
#   scripts/dev-tuwunel.sh url     打印地址
#
# 只监听 127.0.0.1:18990（BEAM_TUWUNEL_PORT 可改），数据、日志、pid 都在
# 自己的目录（默认 ~/.cache/beam-tuwunel），每次 start 清空数据。
# 只能用令牌注册（beam-dev-token），不开联邦，不碰本机别的服务和端口。
# 只有 Linux（x86_64 / aarch64）的官方二进制；macOS 上没有，CI 暂不起它。
set -euo pipefail

# 默认和正式服同一个版本（server/deploy/docker-compose.yml）。
COMPOSE="$(cd "$(dirname "$0")/.." && pwd)/server/deploy/docker-compose.yml"
VERSION="${BEAM_TUWUNEL_VERSION:-$(sed -n 's#^ *image: ghcr.io/matrix-construct/tuwunel:\(v[0-9.]*\)$#\1#p' "$COMPOSE")}"
VERSION="${VERSION:-v2.1.1}"
PORT="${BEAM_TUWUNEL_PORT:-18990}"
SERVER_NAME="${BEAM_TUWUNEL_SERVER_NAME:-beam.test}"
TOKEN="${BEAM_TUWUNEL_TOKEN:-beam-dev-token}"
ROOT="${BEAM_TUWUNEL_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/beam-tuwunel}"
BASE_URL="http://127.0.0.1:$PORT"
PID_FILE="$ROOT/tuwunel.pid"
BIN="$ROOT/bin/$VERSION/tuwunel"

asset() {
  case "$(uname -s)-$(uname -m)" in
    Linux-aarch64 | Linux-arm64) echo "$VERSION-release-default-aarch64-v8-linux-gnu-tuwunel.zst" ;;
    Linux-x86_64) echo "$VERSION-release-default-x86_64-v1-linux-gnu-tuwunel.zst" ;;
    *) echo "tuwunel 只发布 Linux 二进制，这台是 $(uname -s)-$(uname -m)" >&2; exit 1 ;;
  esac
}

install_binary() {
  local name url tmp expected actual
  [[ -x "$BIN" ]] && return
  command -v zstd >/dev/null || { echo "需要 zstd 解压（apt install zstd）" >&2; exit 1; }
  name="$(asset)"
  url="https://github.com/matrix-construct/tuwunel/releases/download/$VERSION"
  tmp="$(mktemp -d)"
  echo "下载 tuwunel ${VERSION}（${name}）" >&2
  curl -fsSL --retry 3 -o "$tmp/$name" "$url/$name"
  curl -fsSL --retry 3 -o "$tmp/SHA256SUMS" "$url/SHA256SUMS"
  expected="$(awk -v n="$name" '$2 == n { print $1 }' "$tmp/SHA256SUMS")"
  actual="$(sha256sum "$tmp/$name" | cut -d' ' -f1)"
  if [[ -z "$expected" || "$expected" != "$actual" ]]; then
    echo "$name 校验和不对：应为 ${expected:-（SHA256SUMS 里没有）}，实际 $actual" >&2
    exit 1
  fi
  mkdir -p "$(dirname "$BIN")"
  zstd -q -d "$tmp/$name" -o "$BIN"
  chmod +x "$BIN"
  rm -rf "$tmp"
}

# PID 文件里的进程还是不是本脚本起的 tuwunel：PID 可能被系统复用给了别的进程，不是就别去杀它（#71）。
# 认本脚本下载过的任何版本（$ROOT/bin/<版本>/tuwunel）：默认版本跟着正式服变了，旧版本起的也要能停（Codex 审查）。
ours() {
  local pid="$1" exe bin_dir
  exe="$(readlink "/proc/$pid/exe" 2>/dev/null || true)"
  bin_dir="$(readlink -f "$ROOT/bin" 2>/dev/null || true)"
  [[ -n "$exe" && -n "$bin_dir" && "$exe" == "$bin_dir"/*/tuwunel ]]
}

running() {
  [[ -f "$PID_FILE" ]] && ours "$(cat "$PID_FILE")"
}

stop() {
  if [[ -f "$PID_FILE" ]]; then
    local pid
    pid="$(cat "$PID_FILE")"
    if kill -0 "$pid" 2>/dev/null && ! ours "$pid"; then
      echo "PID $pid 已经不是本脚本起的 tuwunel 了，只清掉旧的 PID 文件" >&2
    elif kill -0 "$pid" 2>/dev/null; then
      kill "$pid"
      for _ in $(seq 1 100); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
      kill -0 "$pid" 2>/dev/null && kill -9 "$pid"
    fi
    rm -f "$PID_FILE"
  fi
}

start() {
  install_binary
  stop
  # 端口被别的进程占着就不起，不去动它。
  if (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then
    echo "127.0.0.1:$PORT 已被别的进程占用，换一个：BEAM_TUWUNEL_PORT=<端口> $0 start" >&2
    exit 1
  fi
  rm -rf "$ROOT/data"
  mkdir -p "$ROOT/data"
  cat > "$ROOT/tuwunel.toml" <<EOF
[global]
server_name = "$SERVER_NAME"
database_path = "$ROOT/data"

[global.http.listen]
address = ["127.0.0.1"]
port = $PORT

[global.registration]
enable = true
token = "$TOKEN"

[global.federation]
enable = false

EOF
  TUWUNEL_CONFIG="$ROOT/tuwunel.toml" nohup "$BIN" > "$ROOT/tuwunel.log" 2>&1 &
  echo $! > "$PID_FILE"
  for _ in $(seq 1 150); do
    if curl -fsS -o /dev/null "$BASE_URL/_matrix/client/versions" 2>/dev/null; then
      echo "tuwunel $VERSION 已在 ${BASE_URL}（server_name ${SERVER_NAME}，注册令牌 ${TOKEN}，日志 $ROOT/tuwunel.log）" >&2
      return
    fi
    if ! running; then break; fi
    sleep 0.2
  done
  echo "tuwunel 没起来，日志：" >&2
  cat "$ROOT/tuwunel.log" >&2
  stop
  exit 1
}

case "${1:-}" in
  start) start ;;
  stop) stop ;;
  status) if running; then echo "在跑：${BASE_URL}（pid $(cat "$PID_FILE")）"; else echo "没在跑"; exit 1; fi ;;
  url) echo "$BASE_URL" ;;
  *) echo "用法：$0 start|stop|status|url" >&2; exit 2 ;;
esac
