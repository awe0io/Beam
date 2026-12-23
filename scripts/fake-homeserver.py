#!/usr/bin/env python3
"""登录 / 注册走查用的假 Matrix 服务器（scripts/record-signin.sh 起它）。

mac runner 上跑不了 tuwunel（只有 Linux 二进制，也没有 Docker），这里只做登录注册用到的几个接口，
状态码和回的 JSON 照 tuwunel v2.1.1 在本机的实际回应写（要验证邮箱、要邀请码的服务器）。不管同步和聊天，
别的接口一律 404 M_UNRECOGNIZED。真服务器的行为由 server/tests/ 核对，不靠它。

    scripts/fake-homeserver.py [端口]

- 已有账号 alice（邮箱 alice@example.com）/ password123；账户 ID taken 已被占用；邀请码 beam-dev-token。
- 不真发邮件：邮箱验证码固定是 246810，used@example.com 已经注册过、别的都没注册过（回应格式照 server/mailcode/）。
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
emails = {"alice@example.com": "alice", "used@example.com": "taken"}
tokens = {}
sessions = {}  # 会话 -> 做完的步骤
account_ids = {}  # 改过的：账号 -> 账户 ID
mails = {}  # sid -> {"email", "secret", "tries", "ok"}
CODE = "246810"
INVITE_STAGE, EMAIL_STAGE = "m.login.registration_token", "m.login.email.identity"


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
    flows = [{"stages": [INVITE_STAGE, EMAIL_STAGE]}]
    if not auth:
        session = secrets.token_urlsafe(24)
        sessions[session] = []
        return 401, {"flows": flows, "session": session}
    if auth.get("session") not in sessions:
        return error(403, "M_FORBIDDEN", "UIAA session does not exist.")
    done = sessions[auth["session"]]
    failure = None
    if auth.get("type") == EMAIL_STAGE:
        creds = auth.get("threepid_creds") or {}
        if proven(creds):
            done.append(EMAIL_STAGE)
            sessions[auth["session"] + "/email"] = proven(creds)
        else:
            failure = "Email address has not been validated."
    elif auth.get("type") == INVITE_STAGE:
        if auth.get("token") == INVITE:
            done.append(INVITE_STAGE)
        else:
            failure = "Invalid registration token."
    if not failure and {INVITE_STAGE, EMAIL_STAGE} <= set(done):
        users[name] = password
        emails[sessions[auth["session"] + "/email"]] = name
        return 200, grant(name)
    reply = {"flows": flows, "session": auth["session"], "completed": done}
    if failure:
        reply.update(errcode="M_FORBIDDEN", error=failure)
    return 401, reply


def proven(creds):
    """核对过验证码的邮箱，没有是 None。"""
    mail = mails.get(creds.get("sid"))
    return mail["email"] if mail and mail["ok"] and mail["secret"] == creds.get("client_secret") else None


def send_code(body, registered):
    email = body.get("email", "").lower()
    if email in emails and not registered:
        return error(400, "M_THREEPID_IN_USE", "That email address is already in use")
    if email not in emails and registered:
        return error(400, "M_THREEPID_NOT_FOUND", "No account uses that email address")
    sid = secrets.token_urlsafe(24)
    mails[sid] = {"email": email, "secret": body.get("client_secret"), "tries": 0, "ok": False}
    return 200, {"sid": sid}


def verify_code(body):
    mail = mails.get(body.get("sid"))
    if not mail or mail["secret"] != body.get("client_secret") or mail["tries"] >= 5:
        return 400, {"errcode": "IO.AWE0.BEAM_CODE_EXPIRED", "error": "Code expired, request a new one"}
    if body.get("code") != CODE:
        mail["tries"] += 1
        return 400, {"errcode": "IO.AWE0.BEAM_CODE_WRONG", "error": "Wrong code", "tries_left": 5 - mail["tries"]}
    mail["ok"] = True
    return 200, {}


def email_login(body):
    name = emails.get(body.get("email", "").lower())
    if not name or users[name] != body.get("password"):
        return error(403, "M_FORBIDDEN", "Invalid email or password.")
    return 200, grant(name)


def reset_password(body):
    auth = body.get("auth") or {}
    email = proven(auth.get("threepid_creds") or {})
    if not email:
        return 401, {"flows": [{"stages": [EMAIL_STAGE]}], "session": secrets.token_urlsafe(24),
                     "errcode": "M_FORBIDDEN", "error": "Email address has not been validated."}
    users[emails[email]] = body.get("new_password")
    return 200, {}


def login(body):
    name = body.get("identifier", {}).get("user", "").removeprefix("@").split(":")[0]
    if name not in users or users[name] != body.get("password"):
        return error(403, "M_FORBIDDEN", "Invalid username or password.")
    return 200, {**grant(name), "home_server": SERVER_NAME}


def account_id(method, name, body):
    """自己的账户 ID（server/mailcode/usernames.py）：看、问行不行、改。"""
    if method == "POST":
        wanted = body.get("username", "")
        if name in account_ids:
            return 403, {"errcode": "IO.AWE0.BEAM_USERNAME_TOO_SOON", "error": "Username was changed less than a year ago",
                         "next_change": account_ids[name][1]}
        if wanted in users or any(wanted == taken for taken, _ in account_ids.values()):
            return error(400, "M_USER_IN_USE", "Username is taken")
        if not body.get("check"):
            account_ids[name] = wanted, int((time.time() + 365 * 86400) * 1000)
    now, next_change = account_ids.get(name, (name, None))
    return 200, {"username": now, "next_change": next_change}


def answer(method, path, query, token, body):
    if path == "/.well-known/matrix/client":
        return error(404, "M_NOT_FOUND", "Not found.")
    if path == "/_matrix/client/versions":
        return 200, {"versions": ["v1.11", "v1.12"], "unstable_features": {}}
    if method == "GET" and path == "/_matrix/client/v3/register/available":
        return available(query.get("username", [""])[0])
    if method == "POST" and path == "/_matrix/client/v3/register":
        return register(body)
    if method == "POST" and path == "/_matrix/client/v3/register/email/requestToken":
        return send_code(body, registered=False)
    if method == "POST" and path == "/_matrix/client/v3/account/password/email/requestToken":
        return send_code(body, registered=True)
    if method == "POST" and path == "/_matrix/client/v3/account/password":
        return reset_password(body)
    if method == "POST" and path == "/_beam/email/login":
        return email_login(body)
    if method == "GET" and path == "/_beam/email":
        return 200, {"code_length": 6, "code_lifetime": 600, "login": True, "usernames": True}
    if method == "POST" and path == "/_beam/email/verify":
        return verify_code(body)
    if path == "/_beam/username":
        return account_id(method, tokens[token][0], body) if token in tokens else error(401, "M_UNKNOWN_TOKEN", "Unknown access token.")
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
