#!/usr/bin/env python3
"""登录 / 注册走查用的假 Matrix 服务器（scripts/record-signin.sh 起它）。

mac runner 上跑不了 tuwunel（只有 Linux 二进制，也没有 Docker），这里只做登录注册用到的几个接口，
状态码和回的 JSON 照 tuwunel v2.1.1 在本机的实际回应写（要邀请码的服务器）。不管同步和聊天，
别的接口一律 404 M_UNRECOGNIZED。真服务器的行为由 server/tests/ 核对，不靠它。

    scripts/fake-homeserver.py [端口]

- 已有账号 alice / password123；用户名 taken 已被占用；邀请码 beam-dev-token。
- 每个请求慢 0.6 秒，才看得到“正在输入”（BEAM_FAKE_DELAY 可改，单位秒）。
- 只监听 127.0.0.1；日志只写方法、路径、状态码，不写请求内容。
"""
import json
import os
import re
import secrets
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

SERVER_NAME = "beam.test"
INVITE = "beam-dev-token"
DELAY = float(os.environ.get("BEAM_FAKE_DELAY", "0.6"))

lock = threading.Lock()
users = {"alice": "password123", "taken": secrets.token_hex(16)}
tokens = {}
sessions = set()


def error(status, code, text):
    return status, {"errcode": code, "error": f"{code}: {text}"}


def grant(name):
    token, device = secrets.token_urlsafe(24), secrets.token_hex(5)
    tokens[token] = (name, device)
    return {"access_token": token, "user_id": f"@{name}:{SERVER_NAME}", "device_id": device}


def available(name):
    if not re.fullmatch(r"[a-z0-9._=\-/+]+", name):
        return error(400, "M_INVALID_USERNAME", "Username contains disallowed characters or spaces")
    if name in users:
        return error(400, "M_USER_IN_USE", "User ID is not available.")
    return 200, {"available": True}


def register(body):
    name, password, auth = body.get("username", ""), body.get("password", ""), body.get("auth")
    status, reply = available(name)
    if status != 200:
        return status, reply
    flows = [{"stages": ["m.login.registration_token"]}]
    if not auth or auth.get("session") not in sessions:
        session = secrets.token_urlsafe(24)
        sessions.add(session)
        return 401, {"flows": flows, "session": session}
    if auth.get("type") != "m.login.registration_token" or auth.get("token") != INVITE:
        return 401, {"flows": flows, "session": auth["session"],
                     "errcode": "M_FORBIDDEN", "error": "Invalid registration token."}
    users[name] = password
    return 200, grant(name)


def login(body):
    name = body.get("identifier", {}).get("user", "").removeprefix("@").split(":")[0]
    if name not in users or users[name] != body.get("password"):
        return error(403, "M_FORBIDDEN", "Invalid username or password.")
    return 200, {**grant(name), "home_server": SERVER_NAME}


def answer(method, path, query, token, body):
    if path == "/.well-known/matrix/client":
        return error(404, "M_NOT_FOUND", "Not found.")
    if path == "/_matrix/client/versions":
        return 200, {"versions": ["v1.11", "v1.12"], "unstable_features": {}}
    if method == "GET" and path == "/_matrix/client/v3/register/available":
        return available(query.get("username", [""])[0])
    if method == "POST" and path == "/_matrix/client/v3/register":
        return register(body)
    if method == "POST" and path == "/_matrix/client/v3/login":
        return login(body)
    if path in ("/_matrix/client/v3/account/whoami", "/_matrix/client/v3/logout"):
        if token not in tokens:
            return error(401, "M_UNKNOWN_TOKEN", "Unknown access token.")
        if path.endswith("logout"):
            del tokens[token]
            return 200, {}
        name, device = tokens[token]
        return 200, {"user_id": f"@{name}:{SERVER_NAME}", "device_id": device}
    return error(404, "M_UNRECOGNIZED", "Not Found")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def handle_any(self):
        url = urlparse(self.path)
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            body = None
        time.sleep(DELAY)
        if isinstance(body, dict):
            token = (self.headers.get("Authorization") or "").removeprefix("Bearer ")
            with lock:
                status, reply = answer(self.command, url.path, parse_qs(url.query), token, body)
        else:
            status, reply = error(400, "M_NOT_JSON", "Not JSON")
        data = json.dumps(reply).encode()
        try:
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except ConnectionError:
            # App 没等回应就断开了（测试退出 App、SDK 超时）：不算错，别往日志里刷一屏。
            self.close_connection = True
        print(f"{time.strftime('%H:%M:%S')} {self.command} {url.path} {status}", flush=True)

    do_GET = do_POST = do_PUT = do_DELETE = handle_any

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18990
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
