#!/usr/bin/env python3
"""Beam 的服务器协议测试：App 依赖的 tuwunel 行为逐条核对。

对着一台**全新的**测试服跑（第一个注册的账号会成为管理员），由 server/tests/run.sh 用正式服同一份
配置、同一个版本的镜像起好再调本脚本。只用标准库。

    python3 server/tests/protocol.py --base http://127.0.0.1:18991 \
        --code-base http://127.0.0.1:18992 --mails <假邮件服务器存信的目录> \
        [--logs-cmd "docker logs X"] [--signal-cmd "docker kill -s USR2 X"] [--backup-dir DIR]

每一项对应 App 或运维脚本里的一处假设（注释里写了在哪）。失败就是升级 / 改配置会弄坏的东西，
先看 docs/SERVER.md 和对应的代码再决定怎么改。
"""

import argparse
import base64
import email
import email.policy
import hashlib
import hmac
import json
import os
import queue
import re
import secrets
import shlex
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SERVER = "beam.test"
MiB = 1024 * 1024
REGISTER = "/_matrix/client/v3/register"
TOKENS = "/_synapse/admin/v1/registration_tokens"
EMAIL, INVITE = "m.login.email.identity", "m.login.registration_token"


class Failure(Exception):
    pass


def check(condition, message):
    if not condition:
        raise Failure(message)


class Server:
    def __init__(self, base):
        self.base = base.rstrip("/")

    def request(self, method, path, body=None, token=None, raw=None, content_type=None, timeout=60, ip="127.0.0.1"):
        url = self.base + path
        data = None
        headers = {"X-Real-IP": ip}  # 正式配置 ip_source = "x_real_ip"，平时由反代加
        if raw is not None:
            data = raw
            headers["Content-Type"] = content_type or "application/octet-stream"
        elif body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = "application/json"
        if token:
            headers["Authorization"] = "Bearer " + token
        req = urllib.request.Request(url, data=data, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                status, payload = resp.status, resp.read()
        except urllib.error.HTTPError as err:
            status, payload = err.code, err.read()
        try:
            parsed = json.loads(payload) if payload else {}
        except ValueError:
            parsed = {"_raw": payload[:200].decode(errors="replace")}
        return status, parsed


def http(url, data=None, method=None, headers=None):
    """直接请求一个完整地址，返回 (状态码, 响应头, 原始内容)。扫码登录用：rendezvous 要看 ETag，审批页是网页。
    data 给字典就按表单发。"""
    headers = {"X-Real-IP": "127.0.0.1", **(headers or {})}
    if isinstance(data, dict):
        data = urllib.parse.urlencode(data).encode()
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            return resp.status, resp.headers, resp.read()
    except urllib.error.HTTPError as err:
        return err.code, err.headers, err.read()


def png(size):
    """一张 size × size 的灰度图，每行颜色不同，不用装 Pillow。"""
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))

    rows = b"".join(b"\0" + bytes([y % 256]) * size for y in range(size))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 0, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def q(value):
    """路径里的一段（用户 ID、房间 ID、事件 ID）百分号编码，和 App 的 appending(component:) 一样。"""
    return urllib.parse.quote(value, safe="")


class Suite:
    def __init__(self, args):
        self.s = Server(args.base)
        self.codes = Server(args.code_base)
        self.fake_apple = Server(args.apple_base)
        self.args = args
        self.keeper = None  # 常驻码（邀请码开关），见 t_registration
        self.addresses = 0
        self.emails = {}  # localpart -> 注册用的邮箱
        self.users = {}  # localpart -> token
        self.passwords = {}
        self.results = []

    # ---------- 小工具 ----------

    def uid(self, name):
        return f"@{name}:{SERVER}"

    def call(self, method, path, body=None, user=None, **kw):
        token = self.users[user] if user else None
        return self.s.request(method, path, body, token=token, **kw)

    def expect(self, got, status, errcode=None, what=""):
        code, body = got
        ok = code == status and (errcode is None or body.get("errcode") == errcode)
        check(ok, f"{what}：应为 {status} {errcode or ''}，实际 {code} {json.dumps(body, ensure_ascii=False)[:300]}")
        return body

    def next_ip(self):
        """tuwunel 按来源 IP 限发码，测试里每次换一个。"""
        self.addresses += 1
        return f"203.0.113.{self.addresses % 250 + 1}"

    def request_code(self, address, secret=None, attempt=1, ip=None, kind="register"):
        """App 发验证码（MatrixAccountClient.requestEmailCode）。返回 (状态码, 回应, client_secret)。
        kind：register 注册、account/password 重置密码、account/3pid 换邮箱。"""
        secret = secret or secrets.token_hex(16)
        got = self.s.request("POST", f"/_matrix/client/v3/{kind}/email/requestToken",
                             {"client_secret": secret, "email": address, "send_attempt": attempt}, ip=ip or self.next_ip())
        return *got, secret

    def mailed_code(self, address):
        """收件人在信里看到的验证码。requestToken 回来时信已经发出去了，不用等。"""
        path = os.path.join(self.args.mails, address.lower() + ".eml")
        check(os.path.exists(path), f"没收到发给 {address} 的信")
        with open(path, "rb") as file:
            mail = email.message_from_binary_file(file, policy=email.policy.default)
        found = re.match(r"(\d{6}) ", mail["Subject"])
        check(found, f"标题里没有验证码：{mail['Subject']}")
        check(found[1] in mail.get_body(("plain",)).get_content(), "正文里没有验证码")
        return found[1]

    def verify_code(self, creds, code, ip=None):
        return self.codes.request("POST", "/_beam/email/verify", {**creds, "code": code}, ip=ip or self.next_ip())

    def verified_email(self, address, kind="register"):
        """发码、读信、核对，返回注册（重置密码、换邮箱）要带的 threepid_creds。"""
        status, body, secret = self.request_code(address, kind=kind)
        self.expect((status, body), 200, what=f"发验证码给 {address}")
        creds = {"sid": body["sid"], "client_secret": secret}
        self.expect(self.verify_code(creds, self.mailed_code(address)), 200, what="核对验证码")
        return creds

    def register_step(self, name, password, session, auth):
        return self.s.request("POST", REGISTER, {"username": name, "password": password, "auth": {**auth, "session": session}})

    def register(self, name, token, password=None):
        """照 App 的顺序注册：先交邮箱，服务器还要邀请码再交 token。"""
        password = password or f"pw-{name}-123456"
        first = self.expect(self.s.request("POST", REGISTER, {"username": name, "password": password}), 401, what="注册第一轮")
        session, stages = first["session"], first["flows"][0]["stages"]
        check("m.login.email.identity" in stages, f"注册没有要求验证邮箱：{stages}")
        self.emails[name] = f"{name}-{secrets.token_hex(3)}@example.com"
        creds = self.verified_email(self.emails[name])
        got = self.register_step(name, password, session, {"type": "m.login.email.identity", "threepid_creds": creds})
        if "m.login.registration_token" in stages:
            self.expect(got, 401, what="只交了邮箱")
            check(got[1].get("completed") == ["m.login.email.identity"], f"邮箱这步没算完成：{got[1]}")
            got = self.register_step(name, password, session, {"type": "m.login.registration_token", "token": token})
        return got, password

    def stages(self):
        body = self.expect(self.s.request("POST", REGISTER, {"username": "flowcheck", "password": "x" * 12}), 401, what="看注册流程")
        check(len(body["flows"]) == 1, f"注册流程应该只有一条：{body['flows']}")
        return set(body["flows"][0]["stages"])

    def new_keeper(self):
        """打开邀请码：建一个不限次数、不过期、不给人看的常驻码（ServerAdmin 的 inviteKeeper）。"""
        name = "beam-invite-required-" + secrets.token_hex(12)
        body = self.expect(self.call("POST", TOKENS + "/new", {"token": name, "uses_allowed": None, "expiry_time": None}, "adm"),
                           200, what="建常驻码")
        check(body["token"] == name and body["uses_allowed"] is None and body["expiry_time"] is None, f"常驻码不对：{body}")
        self.keeper = name

    def add_user(self, name, token):
        got, password = self.register(name, token)
        body = self.expect(got, 200, what=f"注册 {name}")
        self.users[name] = body["access_token"]
        self.passwords[name] = password
        return body

    def uia(self, method, path, body, user, password):
        """交互式认证（m.login.password）：第一轮拿 session，第二轮带密码。返回第二轮的结果。"""
        first = self.call(method, path, body, user)
        if first[0] != 401:
            return first
        session = first[1].get("session")
        auth = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": self.uid(user)},
                "password": password, "session": session}
        return self.call(method, path, dict(body, auth=auth), user)

    def admin_room(self):
        got = self.call("GET", "/_matrix/client/v3/directory/room/" + q(f"#admins:{SERVER}"), user="adm")
        return self.expect(got, 200, what="解析 #admins 别名")["room_id"]

    def bot_messages(self, since_count=0, want=1, contains=None, timeout=15):
        """管理房间里机器人 @conduit 发的消息正文，按时间从旧到新。"""
        room = self.admin_room()
        deadline = time.time() + timeout
        bodies = []
        while time.time() < deadline:
            got = self.call("GET", f"/_matrix/client/v3/rooms/{q(room)}/messages?dir=b&limit=100", user="adm")
            chunk = self.expect(got, 200, what="读管理房间")["chunk"]
            bodies = [e for e in reversed(chunk)
                      if e.get("sender") == self.uid("conduit") and e.get("type") == "m.room.message"]
            hits = [e for e in bodies if contains is None or contains in e["content"].get("body", "")]
            if len(hits) >= want:
                return hits
            time.sleep(0.5)
        raise Failure(f"等了 {timeout} 秒，管理房间里没有机器人发的含“{contains}”的消息")

    def send_text(self, user, room, text, msgtype="m.text"):
        txn = f"t{time.time_ns()}"
        got = self.call("PUT", f"/_matrix/client/v3/rooms/{q(room)}/send/m.room.message/{txn}",
                        {"msgtype": msgtype, "body": text}, user)
        return self.expect(got, 200, what="发消息")["event_id"]

    def run_media_cleanup(self, work=None):
        """跑一次 server/deploy/beam-media-cleanup.sh，返回它写的 media-cleanup.json。
        work：状态目录，同一个目录连跑几次能看到“今天已清完”的跳过。不给就每次用新的。"""
        if work is None:
            with tempfile.TemporaryDirectory() as fresh:
                return self.run_media_cleanup(fresh)
        script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "deploy", "beam-media-cleanup.sh")
        if True:
            token_file = os.path.join(work, "ops-token")
            with open(token_file, "w") as f:
                f.write(self.users["adm"])
            env = dict(os.environ, BEAM_API=self.s.base, BEAM_SERVER=SERVER,
                       BEAM_OPS_TOKEN_FILE=token_file, BEAM_STATUS_DIR=work)
            done = subprocess.run(["sh", script], env=env, capture_output=True, text=True, timeout=300)
            path = os.path.join(work, "media-cleanup.json")
            check(os.path.exists(path), f"清理脚本没写结果：{done.stderr[-300:]}")
            with open(path) as f:
                result = json.load(f)
            check((done.returncode == 0) == (result["status"] == "ok"),
                  f"退出码 {done.returncode} 和结果 {result['status']} 对不上")
            return result

    # ---------- 用例 ----------

    def t_versions_and_discovery(self):
        """App 登录第一步：/versions、.well-known（MatrixAccountClient.discoverHomeserver）。"""
        body = self.expect(self.s.request("GET", "/_matrix/client/versions"), 200, what="/versions")
        check("v1.11" in body.get("versions", []), f"/versions 没有 v1.11（带认证的媒体接口要它）：{body.get('versions')}")
        wk = self.expect(self.s.request("GET", "/.well-known/matrix/client"), 200, what=".well-known/matrix/client")
        check("m.homeserver" in wk, f".well-known 没有 m.homeserver：{wk}")

    def t_registration(self):
        """注册：邮箱、邀请码 UIAA（SignInModel / MatrixAccountClient.register），第一个账号成为管理员。"""
        got = self.s.request("GET", REGISTER + "/available?username=adm")
        check(self.expect(got, 200, what="用户名可用")["available"] is True, "adm 应该可用")
        check(self.stages() == {EMAIL}, f"还没有邀请码时应该只要邮箱：{self.stages()}")
        self.add_user("adm", None)
        self.new_keeper()
        check(self.stages() == {EMAIL, INVITE}, f"有常驻码以后应该要邀请码：{self.stages()}")
        wrong, _ = self.register("mallory", "not-the-token")
        self.expect(wrong, 401, "M_FORBIDDEN", what="错的邀请码（App 认 401 + M_FORBIDDEN 为“邀请码不对”）")
        check(wrong[1]["completed"] == [EMAIL], f"邀请码错了，邮箱那步应该还算完成：{wrong[1]}")
        self.add_user("alice", self.keeper)
        self.add_user("bob", self.keeper)
        got = self.s.request("GET", REGISTER + "/available?username=alice")
        self.expect(got, 400, "M_USER_IN_USE", what="已被占用的用户名")

    def t_email_code(self):
        """邮箱验证码（server/mailcode + App 的邮箱、验证码两步）。"""
        self.expect(self.codes.request("GET", "/_beam/email"), 200, what="App 认服务器会不会发验证码")
        password = "pw-erin-123456"
        session = self.expect(self.s.request("POST", REGISTER, {"username": "erin", "password": password}), 401, what="erin 第一轮")["session"]
        status, body, secret = self.request_code("Erin@example.com")
        creds = {"sid": self.expect((status, body), 200, what="发验证码")["sid"], "client_secret": secret}
        auth = {"type": EMAIL, "threepid_creds": creds}
        self.expect(self.register_step("erin", password, session, auth), 401, "M_FORBIDDEN", what="没核对就拿去注册")
        first = self.mailed_code("erin@example.com")
        # 同一个 send_attempt 不会再发信，加一才会，而且旧码作废。
        self.expect(self.request_code("erin@example.com", secret)[:2], 200, what="同一次重复请求")
        check(self.mailed_code("erin@example.com") == first, "send_attempt 没变却又发了一封")
        self.expect(self.request_code("erin@example.com", secret, 2)[:2], 200, what="重新发送")
        code = self.mailed_code("erin@example.com")
        wrong = f"{(int(code) + 1) % 10 ** 6:06}"
        body = self.expect(self.verify_code(creds, wrong), 400, "IO.AWE0.BEAM_CODE_WRONG", what="验证码不对")
        check(body["tries_left"] == 4, f"还能试几次不对：{body}")
        self.expect(self.verify_code({**creds, "client_secret": "x"}, code), 400, "IO.AWE0.BEAM_CODE_EXPIRED", what="别人的会话")
        self.expect(self.verify_code(creds, code), 200, what="核对验证码")
        self.expect(self.verify_code(creds, code), 200, what="回应丢了再核对一次")
        self.expect(self.register_step("erin", password, session, auth), 401, what="交邮箱")
        # App 接着注册时只带 session，服务器要说得出做完了哪几步。
        resumed = self.expect(self.register_step("erin", password, session, {}), 401, what="只带 session")
        check(resumed.get("completed") == [EMAIL], f"只带 session 时没说邮箱做完了：{resumed}")
        self.expect(self.register_step("erin", password, "gone", {}), 403, "M_FORBIDDEN", what="没有的 session")
        done = self.expect(self.register_step("erin", password, session, {"type": INVITE, "token": self.keeper}), 200, what="注册 erin")
        self.users["erin"], self.passwords["erin"] = done["access_token"], password
        # App 的“登录或注册”靠它认出老用户：先查再限流、不发信，同一个地址一直问也是这个回应。
        same = self.next_ip()
        for _ in range(8):
            self.expect(self.request_code("ERIN@example.com", ip=same)[:2], 400, "M_THREEPID_IN_USE", what="用过的邮箱")
        # 试满五次作废。
        status, body, secret = self.request_code("frank@example.com")
        creds = {"sid": self.expect((status, body), 200, what="发验证码")["sid"], "client_secret": secret}
        code = self.mailed_code("frank@example.com")
        wrong = f"{(int(code) + 1) % 10 ** 6:06}"
        for _ in range(5):
            last = self.verify_code(creds, wrong)
        self.expect(last, 400, "IO.AWE0.BEAM_CODE_EXPIRED", what="试满五次")
        self.expect(self.verify_code(creds, code), 400, "IO.AWE0.BEAM_CODE_EXPIRED", what="试满以后对的码也不行")
        # 发不出去、地址不对。
        status, body, secret = self.request_code("bounce@example.com")
        check(status >= 400, f"信发不出去应该报错：{status} {body}")
        check("bounce" not in json.dumps(body), f"报错里带了邮箱：{body}")
        self.expect(self.request_code("not-an-address")[:2], 400, "M_INVALID_PARAM", what="邮箱格式不对")
        # 内置 OIDC 的网页注册不能绕过邮箱：tuwunel 要邮箱时自己拒绝（src/api/oidc/native.rs），访客注册也关着。
        self.expect(self.s.request("POST", REGISTER + "?kind=guest", {}), 403, "M_GUEST_ACCESS_FORBIDDEN", what="访客注册")

    def t_invite_switch(self):
        """邀请码开关（ServerAdminSheet）：收回所有码就不用邀请码了，再建常驻码又要。马上生效，不用重启。"""
        kept = "pw-early-123456"
        early = self.expect(self.s.request("POST", REGISTER, {"username": "early", "password": kept}), 401, what="关之前开始注册")
        check(set(early["flows"][0]["stages"]) == {EMAIL, INVITE}, f"{early}")
        once = self.expect(self.call("POST", TOKENS + "/new", {"uses_allowed": 1}, "adm"), 200, what="发一个没用的码")["token"]
        for t in self.expect(self.call("GET", TOKENS, user="adm"), 200, what="列邀请码")["registration_tokens"]:
            if t["token"] != self.keeper:
                self.expect(self.call("DELETE", f"{TOKENS}/{t['token']}", user="adm"), 200, what="收回")
        check(self.stages() == {EMAIL, INVITE}, "还剩常驻码时应该还要邀请码")
        self.expect(self.call("DELETE", f"{TOKENS}/{self.keeper}", user="adm"), 200, what="收回常驻码")
        check(self.stages() == {EMAIL}, f"关了以后还要：{self.stages()}")
        self.add_user("grace", None)
        # 一次性的码用完，没有常驻码就等于关着：所以开着时一定要有常驻码。
        late = self.expect(self.s.request("POST", REGISTER, {"username": "late", "password": kept}), 401, what="关着时开始注册")
        self.new_keeper()
        check(self.stages() == {EMAIL, INVITE}, f"再打开以后：{self.stages()}")
        got, _ = self.register("dave", once)
        self.expect(got, 401, "M_FORBIDDEN", what="关之前发的码")
        # 已知、接受的：关着时开始的注册记的是旧流程，再打开以后仍然不用邀请码（邮箱还是要验证）。
        creds = self.verified_email("late@example.com")
        self.expect(self.register_step("late", kept, late["session"], {"type": EMAIL, "threepid_creds": creds}), 200,
                    what="关着时开始的注册")

    def apple(self, action, body, ip=None):
        return self.codes.request("POST", "/_beam/apple/" + action, body, ip=ip or self.next_ip())

    def apple_token(self, challenge, sub, server=SERVER, **claims):
        """App 里系统弹窗给的身份令牌。"""
        nonce = hashlib.sha256(f"beam-apple|{server}|{challenge}".encode()).hexdigest()
        body = {"sub": sub, "nonce": nonce, "email": f"{sub}@privaterelay.appleid.com", "email_verified": "true",
                "is_private_email": "true", **claims}
        return self.expect(self.fake_apple.request("POST", "/mint", body), 200, what="假苹果签令牌")["token"]

    def challenge(self):
        return self.expect(self.apple("challenge", {}), 200, what="拿 challenge")["challenge"]

    def apple_session(self, sub, **claims):
        challenge = self.challenge()
        return self.expect(self.apple("session", {
            "challenge": challenge, "identity_token": self.apple_token(challenge, sub, **claims),
            "authorization_code": f"code:{sub}:{secrets.token_hex(4)}"}), 200, what=f"{sub} 用苹果确认")

    def t_apple(self):
        """苹果登录（server/mailcode/apple.py + App 的“通过 Apple 继续”）。"""
        info = self.expect(self.codes.request("GET", "/_beam/apple"), 200, what="App 认服务器有没有苹果登录")
        check(info == {"client_id": "io.awe0.beam", "server": SERVER}, f"{info}")
        # 不该认的身份令牌：别的服务器骗来的、别的 App 的、过期的、签名不对的、用过的 challenge。
        for what, claims in {"别的服务器的": {"server": "evil.example"}, "别的 App 的": {"aud": "com.example.other"},
                             "过期的": {"exp": int(time.time()) - 120}, "假签名的": {"forged": True}, "没有 nonce 的": {"nonce": None}}.items():
            challenge = self.challenge()
            self.expect(self.apple("session", {"challenge": challenge, "identity_token": self.apple_token(challenge, "mallory", **claims)}),
                        403, "M_FORBIDDEN", what=what + "身份令牌")
        challenge = self.challenge()
        body = {"challenge": challenge, "identity_token": self.apple_token(challenge, "apl1")}
        self.expect(self.apple("session", body), 200, what="第一次用 challenge")
        self.expect(self.apple("session", body), 400, "IO.AWE0.BEAM_APPLE_EXPIRED", what="challenge 用第二次")
        # 注册：开着邀请码，苹果注册一样要；邮箱不用收信。
        first = self.apple_session("apl1")
        check(first["user_id"] is None and first["email"] == "apl1@privaterelay.appleid.com", f"{first}")
        check(first["hidden_email"] is True and first["email_taken"] is False, f"{first}")
        me = {"session": first["session"]}
        self.expect(self.apple("login", me), 404, "IO.AWE0.BEAM_APPLE_UNLINKED", what="还没账号就登录")
        self.expect(self.apple("register", {**me, "username": "alice", "invite": self.keeper}), 400, "M_USER_IN_USE", what="用户名被占")
        self.expect(self.apple("register", {**me, "username": "Ivy"}), 400, "IO.AWE0.BEAM_INVITE_REQUIRED", what="没带邀请码")
        self.expect(self.apple("register", {**me, "username": "ivy", "invite": "nope"}), 400, "IO.AWE0.BEAM_INVITE_WRONG", what="邀请码不对")
        done = self.expect(self.apple("register", {**me, "username": "ivy", "invite": self.keeper}), 200, what="苹果注册")
        check(done["user_id"] == self.uid("ivy"), f"{done}")
        check(not os.path.exists(os.path.join(self.args.mails, "apl1@privaterelay.appleid.com.eml")), "苹果注册不该发验证码")
        check(self.expect(self.apple("register", {**me, "username": "ivy2"}), 200, what="回应丢了再注册一次") == done, "应该还是原来那个账号")
        login = self.expect(self.apple("login", {**me, "device_id": "IVYPHONE", "device_name": "Beam iPhone"}), 200, what="苹果登录")
        check(login["user_id"] == self.uid("ivy") and login["device_id"] == "IVYPHONE", f"{login}")
        self.users["ivy"] = login["access_token"]
        self.expect(self.call("GET", "/_matrix/client/v3/account/whoami", user="ivy"), 200, what="苹果登录拿到的令牌")
        # 邮箱注册过的要去密码登录，再绑定。
        # 用单独的账号：tuwunel 按账号限密码尝试次数，别占了 alice、bob 的。
        self.add_user("kate", self.keeper)
        self.add_user("leo", self.keeper)
        taken = self.apple_session("apl2", email=self.emails["kate"], is_private_email=False)
        check(taken["email_taken"] is True and taken["hidden_email"] is False, f"{taken}")
        self.expect(self.apple("register", {"session": taken["session"], "username": "ivy3", "invite": self.keeper}),
                    400, "M_THREEPID_IN_USE", what="苹果给的邮箱注册过了")
        hidden = self.apple_session("apl3", email=None)
        self.expect(self.apple("register", {"session": hidden["session"], "username": "ivy4", "invite": self.keeper}),
                    400, "IO.AWE0.BEAM_APPLE_NO_EMAIL", what="苹果没给邮箱")
        # 绑定已有账号：要密码；一对一，不覆盖。
        link = {"session": taken["session"], "email": self.emails["kate"]}
        self.expect(self.apple("link", {**link, "password": "wrong-password"}), 403, "M_FORBIDDEN", what="密码不对不能绑")
        self.expect(self.apple("link", {**link, "password": self.passwords["kate"]}), 200, what="绑定")
        self.expect(self.apple("link", {**link, "password": self.passwords["kate"]}), 200, what="重复绑定")
        self.expect(self.apple("link", {"session": hidden["session"], "username": "kate", "password": self.passwords["kate"]}),
                    409, "IO.AWE0.BEAM_APPLE_LINKED", what="这个账号绑过别的苹果了")
        self.expect(self.apple("link", {"session": taken["session"], "email": "nobody@example.com", "password": "x"}), 403, "M_FORBIDDEN",
                    what="绑没注册的邮箱")
        self.expect(self.apple("link", {"session": first["session"], "username": "leo", "password": self.passwords["leo"]}),
                    409, "IO.AWE0.BEAM_APPLE_LINKED", what="这个苹果绑过别的账号了")
        for name, linked in (("kate", True), ("ivy", True), ("leo", False)):
            got = self.codes.request("GET", "/_beam/apple/link", token=self.users[name])
            check(self.expect(got, 200, what="看绑没绑") == {"linked": linked}, f"{name}：{got}")
        # 设登录密码（没密码的苹果账号去扫码登录电脑、删设备都要用）；原来的设备不掉线。
        self.expect(self.apple("password", {**me, "new_password": "short"}), 400, "M_WEAK_PASSWORD", what="太短的密码")
        self.expect(self.apple("password", {**me, "new_password": "ivy-own-password"}), 200, what="用苹果确认设密码")
        self.passwords["ivy"] = "ivy-own-password"
        self.expect(self.call("GET", "/_matrix/client/v3/account/whoami", user="ivy"), 200, what="设完密码原来的设备")
        devices = self.expect(self.call("GET", "/_matrix/client/v3/devices", user="ivy"), 200, what="列设备")["devices"]
        check([d["device_id"] for d in devices] == ["IVYPHONE"], f"留下了临时设备：{devices}")
        self.expect(self.uia("DELETE", "/_matrix/client/v3/devices/NOPE", {}, "ivy", self.passwords["ivy"]), 200, what="新密码能确认本人")
        # 服务重启：绑定还在，没用完的确认作废。
        subprocess.run(shlex.split(self.args.restart_code_cmd), check=True, capture_output=True, timeout=60)
        for _ in range(60):
            try:
                self.codes.request("GET", "/_beam/apple")
                break
            except OSError:
                time.sleep(0.5)
        self.expect(self.apple("login", me), 400, "IO.AWE0.BEAM_APPLE_EXPIRED", what="重启前的确认")
        again = self.apple_session("apl1", email=None)
        check(again["user_id"] == self.uid("ivy"), f"重启后绑定丢了：{again}")
        # 注销：账号没了、苹果那边撤销了、同一个苹果账号能重新注册别的用户名。
        gone = self.expect(self.apple("deactivate", {"session": again["session"], "erase": True}), 200, what="用苹果确认注销")
        check(gone == {"revoked": True}, f"{gone}")
        check(self.fake_apple.request("GET", "/revoked")[1] == ["refresh:apl1"], "苹果那边没撤销")
        self.expect(self.call("GET", "/_matrix/client/v3/account/whoami", user="ivy"), 401, what="注销后的令牌")
        fresh = self.apple_session("apl1")
        check(fresh["user_id"] is None, f"注销后还绑着：{fresh}")
        self.expect(self.apple("register", {"session": fresh["session"], "username": "ivy5", "invite": self.keeper}), 200, what="重新注册")
        # 通行证只有验证码服务签得出来。
        forged = self.s.request("POST", "/_matrix/client/v3/login", {"type": "org.matrix.login.jwt", "token": "e30.e30.x"})
        self.expect(forged, 403, "M_FORBIDDEN", what="乱写的通行证")

    def t_login(self):
        """密码登录（MatrixAccountClient.login）。"""
        body = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": "alice"},
                "password": "wrong-password"}
        self.expect(self.s.request("POST", "/_matrix/client/v3/login", body), 403, "M_FORBIDDEN", what="密码不对")
        body["password"] = self.passwords["alice"]
        got = self.expect(self.s.request("POST", "/_matrix/client/v3/login", body), 200, what="密码登录")
        check(got.get("user_id") == self.uid("alice"), f"登录回的 user_id 不对：{got.get('user_id')}")
        self.expect(self.s.request("POST", "/_matrix/client/v3/logout", {}, token=got["access_token"]), 200,
                    what="退出")

    def email_login(self, address, password, **extra):
        return self.codes.request("POST", "/_beam/email/login", {"email": address, "password": password, **extra}, ip=self.next_ip())

    def t_email_login(self):
        """邮箱登录、忘了密码、换邮箱（server/mailcode/login.py + MatrixAccountClient）。"""
        check(self.expect(self.codes.request("GET", "/_beam/email"), 200, what="认服务器")["login"] is True, "没说能用邮箱登录")
        self.expect(self.email_login("adm@example.com", "x"), 502, what="令牌还没写：不能说成密码不对")
        self.expect(self.codes.request("GET", "/_beam/email/health"), 503, what="令牌没写时的巡检")
        # 维护账号和令牌由正式服同一个脚本建；再跑一次是换令牌，旧的要失效。
        old = None
        for _ in range(2):
            done = subprocess.run(shlex.split(self.args.ops_account_cmd), capture_output=True, text=True, timeout=120)
            check(done.returncode == 0, f"beam-ops-account.sh：{done.stderr[-300:]}")
            os.chmod(self.args.lookup_token_file, 0o644)  # 正式服上是 root 跑、属主改成容器里的用户
            self.expect(self.codes.request("GET", "/_beam/email/health"), 200, what="令牌写好后的巡检")
            with open(self.args.lookup_token_file, encoding="utf-8") as file:
                token = file.read()
            if old:
                check(token != old, "令牌没换")
                self.expect(self.s.request("GET", "/_matrix/client/v3/account/whoami", token=old), 401, what="换掉的旧令牌")
            old = token
        self.add_user("nina", self.keeper)
        mail, password = self.emails["nina"], self.passwords["nina"]
        got = self.expect(self.email_login(f" {mail.upper()} ", password, device_id="NINAPHONE", initial_device_display_name="Beam iPhone"),
                          200, what="邮箱登录（大小写、空格不管）")
        check(got["user_id"] == self.uid("nina") and got["device_id"] == "NINAPHONE", f"{got}")
        phone = got["access_token"]
        self.expect(self.email_login(mail, "wrong-password"), 403, "M_FORBIDDEN", what="密码不对")
        self.expect(self.email_login("nobody@example.com", password), 403, "M_FORBIDDEN", what="没注册的邮箱")
        self.expect(self.email_login("nina", password), 403, "M_FORBIDDEN", what="拿用户名当邮箱")

        # 忘了密码：不用令牌；默认不踢别的设备。
        self.expect(self.request_code("nobody@example.com", kind="account/password")[:2], 400, "M_THREEPID_NOT_FOUND", what="重置没注册的邮箱")
        reset = "/_matrix/client/v3/account/password"
        creds = self.verified_email(mail, "account/password")
        body = {"new_password": "nina-second-pw", "logout_devices": False, "auth": {"type": EMAIL, "threepid_creds": creds}}
        self.expect(self.s.request("POST", reset, body), 200, what="重置密码")
        self.expect(self.s.request("POST", reset, body), 403, "M_FORBIDDEN", what="同一份证明用两次")
        self.expect(self.s.request("GET", "/_matrix/client/v3/account/whoami", token=phone), 200, what="重置后原来的设备")
        self.expect(self.email_login(mail, password), 403, "M_FORBIDDEN", what="旧密码")
        self.expect(self.email_login(mail, "nina-second-pw"), 200, what="新密码")
        creds = self.verified_email(mail, "account/password")
        body = {"new_password": "nina-third-pw", "logout_devices": True, "auth": {"type": EMAIL, "threepid_creds": creds}}
        self.expect(self.s.request("POST", reset, body), 200, what="重置密码并退出其他设备")
        self.expect(self.s.request("GET", "/_matrix/client/v3/account/whoami", token=phone), 401, what="退出其他设备以后")
        self.passwords["nina"] = password = "nina-third-pw"
        token = self.users["nina"] = self.expect(self.email_login(mail, password), 200, what="再登录")["access_token"]

        # 换邮箱：要登录密码和新邮箱的验证码，换完旧的不能登录。
        new = f"nina-new-{secrets.token_hex(3)}@example.com"
        self.expect(self.request_code(self.emails["alice"], kind="account/3pid")[:2], 400, "M_THREEPID_IN_USE", what="换成别人的邮箱")
        creds = self.verified_email(new, "account/3pid")
        change = lambda secret, bearer: self.codes.request(  # noqa: E731
            "POST", "/_beam/email/change", {**creds, "password": secret}, token=bearer, ip=self.next_ip())
        self.expect(change(password, "stolen"), 401, "M_UNKNOWN_TOKEN", what="令牌不对")
        self.expect(change("wrong-password", token), 403, "M_FORBIDDEN", what="换邮箱密码不对")
        check(self.expect(change(password, token), 200, what="密码不对以后再换") == {"email": new}, "换成的邮箱不对")
        bound = self.expect(self.call("GET", "/_matrix/client/v3/account/3pid", user="nina"), 200, what="看绑的邮箱")["threepids"]
        check([entry["address"] for entry in bound] == [new], f"{bound}")
        self.expect(self.email_login(mail, password), 403, "M_FORBIDDEN", what="旧邮箱")
        self.expect(self.email_login(new, password), 200, what="新邮箱")
        self.emails["nina"] = new

    def username(self, action, user, body=None):
        """账户 ID 接口（server/mailcode/usernames.py）。body 是 None 就是 GET。"""
        return self.codes.request("GET" if body is None else "POST", "/_beam/username" + action, body, token=self.users[user], ip=self.next_ip())

    def t_usernames(self):
        """账户 ID：注册时随机的 Matrix ID，进去后一年改一次（docs/ACCOUNT_ID.md）。规矩的细节在 test_usernames.py。"""
        check(self.expect(self.codes.request("GET", "/_beam/email"), 200, what="认服务器")["usernames"] is True, "没说能改账户 ID")
        self.expect(self.codes.request("GET", "/_beam/username", token="stolen", ip=self.next_ip()), 401, "M_UNKNOWN_TOKEN", what="令牌不对")
        account = "b1234567"
        self.add_user(account, self.keeper)
        got = self.expect(self.username("", account), 200, what="刚注册")
        check(got == {"username": account, "next_change": None}, f"刚注册的账户 ID：{got}")
        find = lambda name: self.username("/find", "alice", {"username": name})  # noqa: E731
        check(self.expect(find("@" + account), 200, what="用随机的找人")["user_id"] == self.uid(account), "找错人")
        self.expect(self.username("", account, {"username": "alice"}), 400, "M_USER_IN_USE", what="改成别人的 Matrix ID")
        self.expect(self.username("", account, {"username": "beam_admin"}), 400, "M_INVALID_USERNAME", what="改成像官方的")
        self.expect(self.username("", account, {"username": "linda_w", "check": True}), 200, what="先问行不行")
        got = self.expect(self.username("", account, {"username": "linda_w"}), 200, what="改账户 ID")
        check(got["username"] == "linda_w" and got["next_change"] > time.time() * 1000 + 364 * 86400 * 1000, f"{got}")
        self.expect(self.username("", account, {"username": "linda_x"}), 403, "IO.AWE0.BEAM_USERNAME_TOO_SOON", what="一年里再改")
        self.expect(self.username("", "alice", {"username": "linda_w"}), 400, "M_USER_IN_USE", what="别人用着的")
        check(self.expect(find("linda_w"), 200, what="用新的找人")["user_id"] == self.uid(account), "找错人")
        self.expect(find(account), 404, "M_NOT_FOUND", what="用旧的找人")
        self.expect(find("nobody_here"), 404, "M_NOT_FOUND", what="没有这个人")
        names = self.expect(self.username("/names", "alice", {"user_ids": [self.uid(account), self.uid("alice")]}), 200, what="批量问账户 ID")
        check(names == {"names": {self.uid(account): "linda_w"}}, f"{names}")
        # 停用了就找不到，账户 ID 也不放给别人。
        body = {"erase": False}
        self.expect(self.call("POST", f"/_synapse/admin/v1/deactivate/{q(self.uid(account))}", body, "adm"), 200, what="停用")
        self.expect(find("linda_w"), 404, "M_NOT_FOUND", what="停用以后找人")
        self.expect(self.username("", "alice", {"username": "linda_w"}), 400, "M_USER_IN_USE", what="停用的人的账户 ID")

    def t_admin_check(self):
        """服务器管理入口：问自己是不是管理员（AppModel.checkServerConsole）。"""
        got = self.call("GET", f"/_synapse/admin/v1/users/{q(self.uid('adm'))}/admin", user="adm")
        check(self.expect(got, 200, what="第一个账号是管理员")["admin"] is True, "第一个注册的账号应是管理员")
        got = self.call("GET", f"/_synapse/admin/v1/users/{q(self.uid('alice'))}/admin", user="alice")
        self.expect(got, 403, "M_FORBIDDEN", what="普通账号问管理接口（App 认 403 + M_FORBIDDEN 为“不是管理员”）")
        room = self.admin_room()
        got = self.call("GET", "/_matrix/client/v3/joined_rooms", user="adm")
        check(room in self.expect(got, 200, what="joined_rooms")["joined_rooms"], "管理员应在管理房间里")

    def t_media_config(self):
        """单个文件上限 100 MiB（max_request_size；App 和隐私政策都按这个写）。"""
        got = self.call("GET", "/_matrix/client/v1/media/config", user="alice")
        size = self.expect(got, 200, what="媒体配置")["m.upload.size"]
        check(size == 100 * MiB, f"m.upload.size 应为 100 MiB，实际 {size}")

    def t_upload_limit(self):
        got = self.call("POST", "/_matrix/media/v3/upload?filename=a.bin", user="alice", raw=b"x" * 1024)
        self.expect(got, 200, what="小文件上传")
        got = self.call("POST", "/_matrix/media/v3/upload?filename=big.bin", user="alice",
                        raw=b"\0" * (100 * MiB + 1), timeout=120)
        check(got[0] == 413, f"超过 100 MiB 的上传应为 413，实际 {got[0]} {got[1]}")

    def t_invite_tokens(self):
        """动态邀请码（ServerAdminSheet：发、列、收回）。"""
        base = TOKENS
        expiry = int((time.time() + 7 * 86400) * 1000)
        once = self.expect(self.call("POST", base + "/new", {"uses_allowed": 1, "expiry_time": expiry}, "adm"),
                           200, what="发一次性邀请码")
        token = once["token"]
        check(once.get("uses_allowed") == 1 and once.get("expiry_time") == expiry, f"邀请码字段不对：{once}")
        listed = self.expect(self.call("GET", base, user="adm"), 200, what="列邀请码")["registration_tokens"]
        check(any(t["token"] == token for t in listed), "新发的邀请码不在列表里")
        check(any(t["token"] == self.keeper for t in listed), "常驻码也应在列表里（App 靠它认出开关开着）")
        self.add_user("carol", token)
        again, _ = self.register("dave", token)
        self.expect(again, 401, "M_FORBIDDEN", what="用过的一次性邀请码")
        spare = self.expect(self.call("POST", base + "/new", {"uses_allowed": 5, "expiry_time": expiry}, "adm"),
                            200, what="发 5 人邀请码")["token"]
        self.expect(self.call("DELETE", f"{base}/{spare}", user="adm"), 200, what="收回邀请码")
        self.expect(self.call("DELETE", f"{base}/{spare}", user="adm"), 404, "M_NOT_FOUND", what="再收回一次")
        revoked, _ = self.register("dave", spare)
        self.expect(revoked, 401, "M_FORBIDDEN", what="收回的邀请码")
        self.expect(self.call("GET", base, user="alice"), 403, "M_FORBIDDEN", what="普通账号列邀请码")

    def t_reports(self):
        """举报送到管理房间，格式要和 AdminReport.parse 对得上；理由上限 2000 字节（ReportText）；不进日志。"""
        room = self.expect(self.call("POST", "/_matrix/client/v3/createRoom",
                                     {"preset": "private_chat", "invite": [self.uid("bob")]}, "alice"),
                           200, what="建房间")["room_id"]
        self.expect(self.call("POST", f"/_matrix/client/v3/join/{q(room)}", {}, "bob"), 200, what="bob 加入")
        self.room, self.bad_event = room, self.send_text("bob", room, "第一行\n第二行")
        marker = f"beam-secret-reason-{time.time_ns()}"
        reason = f"{marker}\n换行"
        got = self.call("POST", f"/_matrix/client/v3/rooms/{q(room)}/report/{q(self.bad_event)}",
                        {"reason": reason}, "alice")
        self.expect(got, 200, what="举报消息")
        message = self.bot_messages(contains=self.bad_event)[-1]
        lines = message["content"]["body"].split("\n")
        check(len(lines) == 11, f"消息举报应为 11 行，实际 {len(lines)} 行：{lines}")
        expected = [
            f"@room Event report received from {self.uid('alice')}",
            f"Report Reason: {marker} 换行",
            "",
            f"Event ID: {self.bad_event}",
            f"Room ID: {room}",
        ]
        for i, want in enumerate(expected):
            check(lines[i] == want, f"第 {i + 1} 行应为“{want}”，实际“{lines[i]}”")
        check(lines[5].startswith("Room Type: ") and lines[6].startswith("Room Alias: "), f"第 6、7 行：{lines[5:7]}")
        check(lines[7] == f"Sent By: {self.uid('bob')}", f"第 8 行：{lines[7]}")
        check(lines[8] == "Message: 第一行 第二行", f"第 9 行（换行应压成空格）：{lines[8]}")
        check(lines[9] == "" and lines[10] == f"To redact it: !admin users redact-event {self.bad_event}",
              f"最后两行：{lines[9:]}")

        got = self.call("POST", f"/_matrix/client/v3/users/{q(self.uid('bob'))}/report", {"reason": "user\nreport"},
                        "alice")
        self.expect(got, 200, what="举报用户")
        body = self.bot_messages(contains="User report received")[-1]["content"]["body"]
        check(body.startswith(f"@room User report received from {self.uid('alice')}\nReport Reason: user\nreport"),
              f"用户举报开头不对：{body!r}")
        check(body.split("\n")[-1] == f"Reported User ID: {self.uid('bob')}", f"用户举报最后一行：{body!r}")

        got = self.call("POST", f"/_matrix/client/v3/rooms/{q(room)}/report", {"reason": "room"}, "alice")
        self.expect(got, 200, what="举报聊天")
        body = self.bot_messages(contains="Room report received")[-1]["content"]["body"]
        check(body.split("\n")[-1] == f"Room ID: {room}", f"聊天举报最后一行：{body!r}")

        path = f"/_matrix/client/v3/rooms/{q(room)}/report/{q(self.bad_event)}"
        self.expect(self.call("POST", path, {"reason": "中" * 666}, "alice"), 200, what="1998 字节的理由")
        self.expect(self.call("POST", path, {"reason": "a" * 2001}, "alice"), 400, "M_INVALID_PARAM",
                    what="2001 字节的理由")

        if self.args.logs_cmd:
            time.sleep(1)
            logs = subprocess.run(self.args.logs_cmd, shell=True, capture_output=True, text=True)
            check(marker not in logs.stdout + logs.stderr, "举报理由出现在了容器日志里（检查 [global.logging] filter）")

    def t_private_receipt(self):
        """“发送已读回执”关掉时 App 发 m.read.private：未读清零、自己的设备看得到，别人看不到。"""
        room = self.expect(self.call("POST", "/_matrix/client/v3/createRoom",
                                     {"preset": "private_chat", "invite": [self.uid("bob")]}, "alice"),
                           200, what="alice 建私聊")["room_id"]
        self.expect(self.call("POST", f"/_matrix/client/v3/join/{q(room)}", {}, "bob"), 200, what="bob 加入")
        event = self.send_text("bob", room, "读了没")

        def joined(user):
            body = self.expect(self.call("GET", "/_matrix/client/v3/sync?timeout=0", user=user), 200,
                               what=f"{user} sync")
            return body.get("rooms", {}).get("join", {}).get(room, {})

        def receipt_users(entry, kind):
            users = set()
            for e in entry.get("ephemeral", {}).get("events", []):
                if e.get("type") == "m.receipt":
                    for receipts in e.get("content", {}).values():
                        users |= set(receipts.get(kind, {}))
            return users

        before = joined("alice").get("unread_notifications", {}).get("notification_count", 0)
        check(before > 0, f"bob 发了消息，alice 的未读通知数应大于 0，实际 {before}")
        self.expect(self.call("POST", f"/_matrix/client/v3/rooms/{q(room)}/receipt/m.read.private/{q(event)}",
                              {}, "alice"), 200, what="发私有已读回执")
        mine = joined("alice")
        after = mine.get("unread_notifications", {}).get("notification_count", 0)
        check(after == 0, f"私有回执后 alice 的未读通知数应清零，实际 {after}")
        check(self.uid("alice") in receipt_users(mine, "m.read.private"),
              f"alice 自己 sync 里应看到自己的私有回执：{mine.get('ephemeral')}")
        theirs = joined("bob")
        leaked = receipt_users(theirs, "m.read.private") | receipt_users(theirs, "m.read")
        check(self.uid("alice") not in leaked, f"bob 不该看到 alice 的已读：{theirs.get('ephemeral')}")

    def t_turn(self):
        """通话转发的临时账号：用户名是“过期时间:用户 ID”，密码是用共享密钥签的，coturn 按同一个算法核对。"""
        self.expect(self.call("GET", "/_matrix/client/v3/voip/turnServer"), 401, "M_MISSING_TOKEN", "没登录要转发账号")
        got = self.expect(self.call("GET", "/_matrix/client/v3/voip/turnServer", user="alice"), 200, what="要转发账号")
        check(all(uri.startswith("turn:") for uri in got["uris"]) and len(got["uris"]) == 2, f"转发地址不对：{got['uris']}")
        expires, _, user = got["username"].partition(":")
        check(user == self.uid("alice"), f"转发账号不是“过期时间:用户 ID”：{got['username']}")
        check(0 < got["ttl"] <= 86400 and abs(int(expires) - time.time() - got["ttl"]) < 60, f"过期时间不对：{got}")
        with open(self.args.turn_secret_file, encoding="utf-8") as file:
            secret = file.read().strip()
        signed = base64.b64encode(hmac.new(secret.encode(), got["username"].encode(), "sha1").digest()).decode()
        check(got["password"] == signed, "转发账号的密码不是用共享密钥签的")

    def t_push(self):
        """推送（docs/M4.md）：App 注册 event_id_only 的 pusher，网关只收到房间 ID、事件 ID、未读数和注册时的
        default_payload，不带发送者和内容；自己发的不推；删了 pusher、设备退出后不再推；
        别的账号用同一个 pushkey 注册（append=false）会顶掉旧的。
        正式服不许往私网、回环地址推（ip_range_denylist 默认值），假网关在容器里的回环地址，run.sh 只给测试配置放开了。"""
        check(self.args.push_cmd, "没给 --push-cmd（run.sh 会给）")
        # 假网关跑在 tuwunel 容器的网络里（宿主机防火墙可能挡容器访问宿主机的端口），监听容器里的 127.0.0.1。
        stub = subprocess.Popen([*shlex.split(self.args.push_cmd), sys.executable, os.path.abspath(__file__),
                                 "--serve-push"], stdout=subprocess.PIPE, text=True)
        port = int(stub.stdout.readline() or 0)
        check(port, "假推送网关没起来")
        received = queue.Queue()

        def pump():
            for line in stub.stdout:
                path, body = json.loads(line)
                received.put((path, body))

        threading.Thread(target=pump, daemon=True).start()

        badges = []  # 只有计数的推送（读了消息以后 tuwunel 发来改角标的）

        def notices(seconds, until=None):
            """这几秒里网关收到的、带事件 ID 的推送（只有计数的推送另记进 badges）；等到 until 这个事件就提前返回。"""
            found, deadline = [], time.time() + seconds
            while time.time() < deadline:
                try:
                    path, body = received.get(timeout=0.3)
                except queue.Empty:
                    continue
                check(path == "/_matrix/push/v1/notify", f"推送路径不对：{path}")
                if body.get("notification", {}).get("event_id"):
                    found.append(body)
                    if until and body["notification"]["event_id"] == until:
                        break
                else:
                    badges.append(body)
            return found

        try:
            pushkey = "dGVzdC1kZXZpY2UtdG9rZW4="  # App 填 APNs token 的 Base64（Sygnal 默认再转 hex）
            ids = {"pushkey": pushkey, "app_id": "io.awe0.beam.ios"}
            payload = {"aps": {"mutable-content": 1, "alert": {"loc-key": "新消息"}}, "beam": {"session": "s-1"}}
            pusher = dict(ids, kind="http", app_display_name="Beam", device_display_name="iPhone", lang="zh-Hans",
                          append=False, data={"url": f"http://127.0.0.1:{port}/_matrix/push/v1/notify",
                                              "format": "event_id_only", "default_payload": payload})
            self.expect(self.call("POST", "/_matrix/client/v3/pushers/set", pusher, "alice"), 200, what="设 pusher")
            listed = self.expect(self.call("GET", "/_matrix/client/v3/pushers", user="alice"), 200, what="读 pusher")
            check([p.get("pushkey") for p in listed.get("pushers", [])] == [pushkey], f"pusher 列表不对：{listed}")

            room = self.expect(self.call("POST", "/_matrix/client/v3/createRoom",
                                         {"preset": "private_chat", "is_direct": True, "invite": [self.uid("alice")]},
                                         "bob"), 200, what="bob 建私聊")["room_id"]
            self.expect(self.call("POST", f"/_matrix/client/v3/join/{q(room)}", {}, "alice"), 200, what="alice 加入")
            notices(1)
            event = self.send_text("bob", room, "推送测试：秘密内容")
            hits = [n for n in notices(20, until=event) if n["notification"]["event_id"] == event]
            check(hits, "bob 发了消息，20 秒内网关没收到给 alice 的推送")
            note = hits[0]["notification"]
            check(note.get("room_id") == room, f"推送里的房间 ID 不对：{note}")
            leaked = {"sender", "sender_display_name", "content", "type", "room_name", "room_alias"} & set(note)
            check(not leaked, f"event_id_only 不该带这些：{sorted(leaked)}")
            check("秘密内容" not in json.dumps(hits[0], ensure_ascii=False), "推送里带了消息原文")
            check(note.get("counts", {}).get("unread", 0) >= 1, f"推送里应有未读数（NSE 拿它设角标）：{note}")
            device = (note.get("devices") or [{}])[0]
            check(device.get("pushkey") == pushkey and device.get("app_id") == ids["app_id"],
                  f"推送里的设备不对：{device}")
            check(device.get("data", {}).get("default_payload") == payload,
                  f"default_payload 应原样带给网关（NSE 靠 beam.session 认账号）：{device.get('data')}")

            # 读了以后的角标推送：没有事件 ID、没有 type。Sygnal（v0.17 apnspushkin）见到没有 type 的
            # 只发 {"aps": {"badge": N}}，不套 default_payload，所以不带 mutable-content，通知扩展不跑、不弹“新消息”
            # （第二轮审查担心的“清角标的推送”）。这里核对 tuwunel 这头的形状。
            badges.clear()
            self.expect(self.call("POST", f"/_matrix/client/v3/rooms/{q(room)}/receipt/m.read/{q(event)}", {}, "alice"),
                        200, what="alice 读到最新")
            notices(8)
            zero = [b["notification"] for b in badges if b["notification"].get("counts", {}).get("unread") == 0]
            if not zero:
                print("    注意：读完以后 8 秒内没收到清角标的推送（这个版本不发，角标靠 App 回前台自己改）")
            for note in zero:
                check(not note.get("event_id") and not note.get("type"),
                      f"清角标的推送不该带事件 ID 和 type（Sygnal 会按消息推、弹“新消息”）：{note}")

            # 表情回应、取消回应都是加密事件，服务器当新消息算进未读总数；读完别的，它推来的角标还多一个。
            # App 替用户发私有回执读掉（MatrixChatService.clearServerOnlyUnread），发了要减掉。
            reaction = self.expect(self.call(
                "PUT", f"/_matrix/client/v3/rooms/{q(room)}/send/m.room.encrypted/r{time.time()}",
                {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA", "device_id": "D", "sender_key": "k",
                 "session_id": "s"}, "bob"), 200, what="bob 发加密事件")["event_id"]
            hits = [n for n in notices(20, until=reaction) if n["notification"]["event_id"] == reaction]
            check(hits, "加密的表情回应照样会推（服务器分不出来）")
            unread = hits[0]["notification"].get("counts", {}).get("unread", 0)  # 全账号的，前面的测试可能留着几条
            check(unread >= 1, f"加密事件应算进未读：{hits}")
            self.expect(self.call("POST", f"/_matrix/client/v3/rooms/{q(room)}/receipt/m.read.private/{q(reaction)}",
                                  {}, "alice"), 200, what="alice 发私有回执")
            after = self.send_text("bob", room, "私有回执以后")
            hits = [n for n in notices(20, until=after) if n["notification"]["event_id"] == after]
            check(hits and hits[0]["notification"].get("counts", {}).get("unread") == unread,
                  f"私有回执应清掉前面那条，再来一条总数还是 {unread}：{hits}")

            # 拉黑以后，对方发的消息、发来的新邀请都不推。
            self.set_blocked("alice", "bob")
            blocked = self.send_text("bob", room, "拉黑以后")
            self.expect(self.call("POST", "/_matrix/client/v3/createRoom",
                                  {"preset": "private_chat", "is_direct": True, "invite": [self.uid("alice")]}, "bob"),
                        200, what="拉黑以后 bob 又邀请 alice")
            stray = [n["notification"] for n in notices(6)]
            check(not stray, f"拉黑的人发的消息、邀请不该推（消息是 {blocked}）：{stray}")
            self.set_blocked("alice")

            # 静音了的聊天不推，取消以后照常推。
            self.set_muted("alice", room, True)
            quiet = self.send_text("bob", room, "静音以后")
            stray = [n["notification"] for n in notices(6)]
            check(not stray, f"静音了的聊天不该推（消息是 {quiet}）：{stray}")
            self.set_muted("alice", room, False)
            loud = self.send_text("bob", room, "取消静音以后")
            check(any(n["notification"]["event_id"] == loud for n in notices(20, until=loud)), "取消静音以后应照常推")

            mine = self.send_text("alice", room, "自己发的")
            self.expect(self.call("POST", "/_matrix/client/v3/pushers/set", dict(ids, kind=None), "alice"), 200,
                        what="删 pusher")
            later = self.send_text("bob", room, "删了 pusher 以后")
            stray = [n["notification"]["event_id"] for n in notices(6)
                     if n["notification"]["event_id"] in (mine, later)]
            check(not stray, f"自己发的、删了 pusher 以后的不该推：{stray}")
            listed = self.expect(self.call("GET", "/_matrix/client/v3/pushers", user="alice"), 200, what="读 pusher")
            check(not listed.get("pushers"), f"删了以后 pusher 列表应为空：{listed}")

            # 退出登录：App 先自己删 pusher，删不成（离线、超时）就靠服务器在设备退出时一起删掉。
            login = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": "alice"},
                     "password": self.passwords["alice"]}
            phone = self.expect(self.s.request("POST", "/_matrix/client/v3/login", login), 200,
                                what="alice 另登一台")["access_token"]
            self.expect(self.s.request("POST", "/_matrix/client/v3/pushers/set", pusher, token=phone), 200,
                        what="那台设 pusher")
            self.expect(self.s.request("POST", "/_matrix/client/v3/logout", {}, token=phone), 200, what="那台退出")
            listed = self.expect(self.call("GET", "/_matrix/client/v3/pushers", user="alice"), 200, what="读 pusher")
            check(not listed.get("pushers"), f"设备退出后它的 pusher 应一起删掉：{listed}")
            after = self.send_text("bob", room, "退出以后")
            stray = [n["notification"]["event_id"] for n in notices(6) if n["notification"]["event_id"] == after]
            check(not stray, "设备退出后不该再推")

            # 同一台手机换了账号：新账号用同一个 pushkey 注册（append=false），旧账号那条一起删掉，
            # 不然换号以后还会收到旧账号的推送（docs/M4.md）。
            self.expect(self.call("POST", "/_matrix/client/v3/pushers/set", pusher, "alice"), 200, what="alice 设 pusher")
            self.expect(self.call("POST", "/_matrix/client/v3/pushers/set", pusher, "bob"), 200,
                        what="bob 用同一个 pushkey 设 pusher")
            listed = self.expect(self.call("GET", "/_matrix/client/v3/pushers", user="alice"), 200, what="读 pusher")
            check(not listed.get("pushers"), f"append=false 应删掉别的账号用同一 pushkey 的 pusher：{listed}")
            self.call("POST", "/_matrix/client/v3/pushers/set", dict(ids, kind=None), "bob")
        finally:
            stub.terminate()
            stub.wait(timeout=10)

    def t_room_name(self):
        """群聊详情改群名：建群的人（权限 100）能改、改完读得回来；普通成员（private_chat 预设权限 0）改不了。"""
        room = self.expect(self.call("POST", "/_matrix/client/v3/createRoom",
                                     {"preset": "private_chat", "name": "旧群名", "invite": [self.uid("bob")]},
                                     "alice"), 200, what="alice 建群")["room_id"]
        self.expect(self.call("POST", f"/_matrix/client/v3/join/{q(room)}", {}, "bob"), 200, what="bob 加入")
        path = f"/_matrix/client/v3/rooms/{q(room)}/state/m.room.name/"
        self.expect(self.call("PUT", path, {"name": "新群名"}, "alice"), 200, what="alice 改群名")
        name = self.expect(self.call("GET", path, user="bob"), 200, what="bob 读群名").get("name")
        check(name == "新群名", f"改完读回来的群名应为“新群名”，实际 {name!r}")
        self.expect(self.call("PUT", path, {"name": "bob 改的"}, "bob"), 403, "M_FORBIDDEN", what="普通成员改群名")
        name = self.expect(self.call("GET", path, user="alice"), 200, what="再读群名").get("name")
        check(name == "新群名", f"被拒之后群名不该变，实际 {name!r}")

    def t_members_not_left(self):
        """重连后核对成员（会话多时绕过 SDK 缓存）：GET /members?not_membership=leave 只回已加入和被邀请的，
        每条是 m.room.member、state_key 是用户、content.membership 是 join / invite，里面有自己。"""
        room = self.expect(self.call("POST", "/_matrix/client/v3/createRoom",
                                     {"preset": "private_chat",
                                      "invite": [self.uid("bob"), self.uid("carol"), self.uid("adm")]},
                                     "alice"), 200, what="alice 建群")["room_id"]
        self.expect(self.call("POST", f"/_matrix/client/v3/join/{q(room)}", {}, "bob"), 200, what="bob 加入")
        self.expect(self.call("POST", f"/_matrix/client/v3/join/{q(room)}", {}, "adm"), 200, what="adm 加入")
        self.expect(self.call("POST", f"/_matrix/client/v3/rooms/{q(room)}/leave", {}, "adm"), 200, what="adm 退出")

        def members(query):
            body = self.expect(self.call("GET", f"/_matrix/client/v3/rooms/{q(room)}/members{query}", user="alice"),
                               200, what=f"/members{query}")
            got = {}
            for event in body.get("chunk", []):
                check(event.get("type") == "m.room.member", f"/members 里有别的事件：{event}")
                got[event.get("state_key")] = event.get("content", {}).get("membership")
            return got

        got = members("?not_membership=leave")
        want = {self.uid("alice"): "join", self.uid("bob"): "join", self.uid("carol"): "invite"}
        check(got == want, f"not_membership=leave 应只回已加入和被邀请的：{got}")
        everyone = members("")
        check(everyone.get(self.uid("adm")) == "leave", f"不带过滤时应看到 adm 已退出：{everyone}")

    def sliding_room(self, room, user):
        """App 的同步（Simplified Sliding Sync）里这个房间长什么样。"""
        body = self.expect(self.call(
            "POST", "/_matrix/client/unstable/org.matrix.simplified_msc3575/sync?timeout=0",
            {"lists": {"all": {"ranges": [[0, 99]], "timeline_limit": 1,
                               "required_state": [["m.room.encryption", ""], ["m.room.member", "$ME"]]}}},
            user), 200, what=f"{user} 同步")
        check(room in body.get("rooms", {}), f"{user} 的同步里没有房间 {room}")
        return body["rooms"][room]

    def t_direct_chat(self):
        """加好友开的私聊：对方的邀请里看得出是加密的私聊（“添加好友”靠它认出对方已经邀请过，不另建一个）；
        对方删掉聊天后人数变成 1，服务器的成员列表里只剩自己（不然还显示“已发送”，其实没人收）。"""
        room = self.expect(self.call("POST", "/_matrix/client/v3/createRoom", {
            "preset": "trusted_private_chat", "is_direct": True, "invite": [self.uid("bob")],
            "initial_state": [{"type": "m.room.encryption", "state_key": "",
                               "content": {"algorithm": "m.megolm.v1.aes-sha2"}}],
        }, "alice"), 200, what="alice 开私聊")["room_id"]
        invited = self.sliding_room(room, "bob")
        stripped = invited.get("invite_state") or invited.get("stripped_state") or []
        check(any(e.get("type") == "m.room.encryption" for e in stripped), f"邀请里应带加密设置：{stripped}")
        me = [e for e in stripped if e.get("type") == "m.room.member" and e.get("state_key") == self.uid("bob")]
        check(me and me[0]["content"].get("is_direct") is True and me[0].get("sender") == self.uid("alice"),
              f"邀请里应写着是谁邀请的私聊：{stripped}")

        self.expect(self.call("POST", f"/_matrix/client/v3/join/{q(room)}", {}, "bob"), 200, what="bob 接受")
        before = self.sliding_room(room, "alice")
        check(before.get("joined_count") == 2, f"两个人时 joined_count 应是 2：{before}")
        self.expect(self.call("POST", f"/_matrix/client/v3/rooms/{q(room)}/leave", {}, "bob"), 200, what="bob 删掉聊天")
        after = self.sliding_room(room, "alice")
        check((after.get("joined_count"), after.get("invited_count") or 0) == (1, 0), f"对方走了应只剩 1 人：{after}")
        body = self.expect(self.call("GET", f"/_matrix/client/v3/rooms/{q(room)}/members?not_membership=leave",
                                     user="alice"), 200, what="/members")
        left = [e.get("state_key") for e in body.get("chunk", [])]
        check(left == [self.uid("alice")], f"成员列表应只剩自己：{left}")

        # 自己在别的设备上删掉（退出再忘掉）：App 靠这几样说“你已经不在这个聊天里了”，不说成没核对清楚。
        members = f"/_matrix/client/v3/rooms/{q(room)}/members?not_membership=leave"
        self.expect(self.call("POST", f"/_matrix/client/v3/rooms/{q(room)}/leave", {}, "alice"), 200, what="alice 退出")
        body = self.expect(self.call("GET", members, user="alice"), 200, what="退出后的 /members")
        check(self.uid("alice") not in [e.get("state_key") for e in body.get("chunk", [])], f"退出后列表里不该有自己：{body}")
        self.expect(self.call("POST", f"/_matrix/client/v3/rooms/{q(room)}/forget", {}, "alice"), 200, what="alice 忘掉")
        self.expect(self.call("GET", members, user="alice"), 403, "M_FORBIDDEN", what="忘掉后的 /members")

    def set_blocked(self, user, *blocked):
        """写屏蔽名单（账号数据 m.ignored_user_list，整份覆盖），和 App 的 changeBlockedUsers 一样。"""
        self.expect(self.call("PUT", f"/_matrix/client/v3/user/{q(self.uid(user))}/account_data/m.ignored_user_list",
                              {"ignored_users": {self.uid(name): {} for name in blocked}}, user), 200, what="写屏蔽名单")

    def t_blocked_users(self):
        """拉黑：App 先问服务器现在的名单、改完整份写回去，所以刚写的要马上读得到；名单里的人发的消息、发来的新邀请
        都不同步下来（“对方的消息和邀请都不会再收到”）；取消以后新消息照常收到。"""
        path = f"/_matrix/client/v3/user/{q(self.uid('alice'))}/account_data/m.ignored_user_list"
        for names in (["bob", "carol"], ["carol"], ["bob"]):
            self.set_blocked("alice", *names)
            got = self.expect(self.call("GET", path, user="alice"), 200, what="读屏蔽名单")
            check(got == {"ignored_users": {self.uid(name): {} for name in names}}, f"读回来的名单不对：{got}")

        self.set_blocked("alice")
        room = self.expect(self.call("POST", "/_matrix/client/v3/createRoom",
                                     {"preset": "private_chat", "invite": [self.uid("bob"), self.uid("carol")]},
                                     "alice"), 200, what="alice 建群")["room_id"]
        for name in ("bob", "carol"):
            self.expect(self.call("POST", f"/_matrix/client/v3/join/{q(room)}", {}, name), 200, what=f"{name} 加入")

        def sync():
            return self.expect(self.call(
                "POST", "/_matrix/client/unstable/org.matrix.simplified_msc3575/sync?timeout=0",
                {"lists": {"all": {"ranges": [[0, 99]], "timeline_limit": 20,
                                   "required_state": [["m.room.member", "$ME"]]}}}, "alice"), 200, what="alice 同步")

        def texts():
            return [e.get("content", {}).get("body") for e in sync()["rooms"][room].get("timeline", [])
                    if e.get("type") == "m.room.message"]

        self.send_text("bob", room, "拉黑前")
        self.set_blocked("alice", "bob")
        self.send_text("bob", room, "拉黑后")
        self.send_text("carol", room, "别人发的")
        check(texts() == ["别人发的"], f"拉黑的人发的不该同步下来：{texts()}")
        back = self.expect(self.call("GET", f"/_matrix/client/v3/rooms/{q(room)}/messages?dir=b&limit=50", user="alice"),
                           200, what="往前翻")
        seen = [e["content"].get("body") for e in back["chunk"] if e.get("type") == "m.room.message"]
        check(seen == ["别人发的"], f"往前翻也不该有拉黑的人发的：{seen}")
        invite = self.expect(self.call("POST", "/_matrix/client/v3/createRoom",
                                       {"preset": "trusted_private_chat", "is_direct": True, "invite": [self.uid("alice")]},
                                       "bob"), 200, what="拉黑以后 bob 又邀请 alice")["room_id"]
        check(invite not in sync()["rooms"], "拉黑的人发来的邀请不该同步下来")

        self.set_blocked("alice")
        self.send_text("bob", room, "取消以后")
        check("取消以后" in texts(), f"取消拉黑以后新消息应收得到：{texts()}")

    def set_muted(self, user, room, muted):
        """静音一个聊天，和 App 用的 SDK 一样：按房间 ID 匹配、动作留空的 override 推送规则，取消就是删掉它。"""
        path = f"/_matrix/client/v3/pushrules/global/override/{q(room)}"
        if muted:
            rule = {"conditions": [{"kind": "event_match", "key": "room_id", "pattern": room}], "actions": []}
            self.expect(self.call("PUT", path, rule, user), 200, what="静音")
        else:
            self.expect(self.call("DELETE", path, user=user), 200, what="取消静音")

    def t_mute(self):
        """静音、取消静音：已经连着的设备增量同步时马上收到新的推送规则。App 听到它才更新聊天列表的静音标记
        （MatrixChatService.pushRulesChanged），在手机上静音、一直开着的 Mac 就靠这个跟着变。"""
        room = self.expect(self.call("POST", "/_matrix/client/v3/createRoom", {"preset": "private_chat"}, "alice"),
                           200, what="alice 建群")["room_id"]
        position = ""

        def muted():
            """同步一次，看新带来的推送规则里这个聊天静音了没有；没带推送规则是 None。"""
            nonlocal position
            body = self.expect(self.call(
                "POST", f"/_matrix/client/unstable/org.matrix.simplified_msc3575/sync?timeout=0{position}",
                {"conn_id": "mute", "lists": {"all": {"ranges": [[0, 99]], "timeline_limit": 1, "required_state": []}},
                 "extensions": {"account_data": {"enabled": True}}}, "alice"), 200, what="alice 同步")
            position = f"&pos={q(body['pos'])}"
            events = body.get("extensions", {}).get("account_data", {}).get("global", [])
            rules = [e["content"]["global"].get("override", []) for e in events if e.get("type") == "m.push_rules"]
            if not rules:
                return None
            return any(r["rule_id"] == room and r["enabled"] and not r["actions"] for r in rules[-1])

        check(not muted(), "刚建的群不该是静音的")
        self.set_muted("alice", room, True)
        got = muted()
        check(got is True, f"静音以后，增量同步应带来新的推送规则：{got}")
        self.set_muted("alice", room, False)
        got = muted()
        check(got is False, f"取消静音以后，增量同步应带来新的推送规则：{got}")

    def t_missed_messages(self):
        """切到后台再回来：App 带着上次的位置（pos）同步，每个聊天一次最多要 100 条（MatrixChatService 的
        withRoomListTimelineLimit）。漏掉的一次给齐，按先后排，不标 limited；超过 100 条给最新的 100 条，标 limited。
        列表上的未读数和最新一条只按这次带来的算，服务器少给了就会写少。"""
        room = self.expect(self.call("POST", "/_matrix/client/v3/createRoom",
                                     {"preset": "private_chat", "invite": [self.uid("bob")]}, "alice"),
                           200, what="alice 建群")["room_id"]
        self.expect(self.call("POST", f"/_matrix/client/v3/join/{q(room)}", {}, "bob"), 200, what="bob 加入")
        position = ""

        def missed():
            nonlocal position
            body = self.expect(self.call(
                "POST", f"/_matrix/client/unstable/org.matrix.simplified_msc3575/sync?timeout=0{position}",
                {"conn_id": "missed", "lists": {"all": {"ranges": [[0, 99]], "timeline_limit": 100,
                                                        "required_state": []}}}, "alice"), 200, what="alice 同步")
            position = f"&pos={q(body['pos'])}"
            return body.get("rooms", {}).get(room, {})

        missed()
        for count in (60, 120):
            sent = [f"{count}-{n}" for n in range(count)]
            for text in sent:
                self.send_text("bob", room, text)
            got = missed()
            texts = [e.get("content", {}).get("body") for e in got.get("timeline", [])]
            check(texts == sent[-100:], f"漏了 {count} 条，回来应带最新的 {min(count, 100)} 条：带了 {len(texts)} 条 {texts}")
            check(bool(got.get("limited")) == (count > 100), f"漏了 {count} 条，limited 不对：{got.get('limited')}")

    def t_master_key_query(self):
        """确认对方换了的加密身份时直接问服务器（MatrixChatRoom.serverMasterKey）：POST /keys/query 带
        {"device_keys": {对方: []}}，回 master_keys[对方].keys，里面正好一把、值是公钥；没建交叉签名的人不在
        master_keys 里；换了 master key 以后马上回新的。"""
        import base64

        def new_key():
            return base64.b64encode(os.urandom(32)).decode().rstrip("=")

        def upload(key):
            master = {"user_id": self.uid("bob"), "usage": ["master"], "keys": {f"ed25519:{key}": key}}
            self.expect(self.uia("POST", "/_matrix/client/v3/keys/device_signing/upload", {"master_key": master},
                                 "bob", self.passwords["bob"]), 200, what="bob 上传 master key")

        def query(user):
            body = self.expect(self.call("POST", "/_matrix/client/v3/keys/query",
                                         {"device_keys": {self.uid(user): []}}, "alice"), 200, what="/keys/query")
            return (body.get("master_keys") or {}).get(self.uid(user))

        check(query("carol") is None, "没建交叉签名的人不该出现在 master_keys 里")
        first = new_key()
        upload(first)
        got = query("bob")
        check(got is not None and got.get("keys") == {f"ed25519:{first}": first},
              f"master_keys 里应正好是 bob 上传的那一把：{got}")
        second = new_key()
        upload(second)
        got = query("bob")
        check(got is not None and got.get("keys") == {f"ed25519:{second}": second},
              f"换了 master key 后应马上回新的：{got}")

    def t_account_data(self):
        """“我的设备”和通行密钥找回直接问服务器账号数据：没写过是 404，写过读得回原样，再写能覆盖清空。"""
        path = f"/_matrix/client/v3/user/{q(self.uid('alice'))}/account_data/{q('io.awe0.beam.my_devices.test')}"
        self.expect(self.call("GET", path, user="alice"), 404, "M_NOT_FOUND", what="没写过的账号数据")
        self.expect(self.call("PUT", path, {"room_id": "!abc:" + SERVER}, "alice"), 200, what="写账号数据")
        got = self.expect(self.call("GET", path, user="alice"), 200, what="读回账号数据")
        check(got == {"room_id": "!abc:" + SERVER}, f"读回来的不对：{got}")
        self.expect(self.call("GET", path, user="bob"), 403, what="别人读 alice 的账号数据")

        # 通行密钥找回记录（io.awe0.beam.passkey_recovery）：读写与清空覆盖。
        pk_path = f"/_matrix/client/v3/user/{q(self.uid('alice'))}/account_data/{q('io.awe0.beam.passkey_recovery')}"
        self.expect(self.call("GET", pk_path, user="alice"), 404, "M_NOT_FOUND", what="未保存通行密钥记录")
        payload = {
            "version": 1,
            "records": [{
                "version": 1,
                "credential_id": "AQIDBA==",
                "salt": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
                "secret_storage_key_id": "key-1",
                "sealed_box": "BQYHCA==",
                "created_at": 1700000000000,
            }],
        }
        self.expect(self.call("PUT", pk_path, payload, "alice"), 200, what="写入通行密钥记录")
        got_pk = self.expect(self.call("GET", pk_path, user="alice"), 200, what="读回通行密钥记录")
        check(got_pk == payload, f"读回通行密钥记录不对：{got_pk}")
        cleared = {"version": 1, "records": []}
        self.expect(self.call("PUT", pk_path, cleared, "alice"), 200, what="清空通行密钥记录")
        got_cleared = self.expect(self.call("GET", pk_path, user="alice"), 200, what="读回清空后的通行密钥记录")
        check(got_cleared == cleared, f"清空后不对：{got_cleared}")
        self.expect(self.call("GET", pk_path, user="bob"), 403, what="别人读 alice 的通行密钥记录")

    def t_moderation(self):
        """举报卡片的按钮：核对事件、删消息（管理房间命令）、锁定 / 解锁、看账号状态。"""
        ctx = f"/_synapse/admin/v1/rooms/{q(self.room)}/context/{q(self.bad_event)}?limit=0"
        event = self.expect(self.call("GET", ctx, user="adm"), 200, what="管理接口读被举报的事件")["event"]
        check(event["sender"] == self.uid("bob") and event["type"] == "m.room.message", f"事件不对：{event}")
        check(not event.get("unsigned", {}).get("redacted_because"), "还没删就有 redacted_because")
        missing = f"/_synapse/admin/v1/rooms/{q(self.room)}/context/{q('$nope')}?limit=0"
        self.expect(self.call("GET", missing, user="adm"), 404, "M_NOT_FOUND", what="不存在的事件")

        self.send_text("adm", self.admin_room(), f"!admin users redact-event {self.bad_event}")
        deadline = time.time() + 15
        while time.time() < deadline:
            event = self.expect(self.call("GET", ctx, user="adm"), 200, what="删后再读")["event"]
            if event.get("unsigned", {}).get("redacted_because"):
                break
            time.sleep(0.5)
        else:
            raise Failure("发了 redact-event 命令，15 秒内事件还没被删")
        check(event.get("content") == {}, f"删掉的事件内容应为空：{event.get('content')}")

        status = f"/_synapse/admin/v2/users/{q(self.uid('bob'))}"
        lock = f"/_matrix/client/v1/admin/lock/{q(self.uid('bob'))}"
        body = self.expect(self.call("GET", status, user="adm"), 200, what="账号状态")
        check(body.get("locked") is False and body.get("deactivated") is False and body.get("admin") is False,
              f"bob 的状态不对：{body}")
        self.expect(self.call("GET", f"/_synapse/admin/v2/users/{q(self.uid('nobody'))}", user="adm"), 404,
                    "M_NOT_FOUND", what="不存在的账号")
        self.expect(self.call("PUT", lock, {"locked": True}, "adm"), 200, what="锁定")
        self.expect(self.call("GET", "/_matrix/client/v3/account/whoami", user="bob"), 401, "M_USER_LOCKED",
                    what="锁定后的令牌")
        check(self.expect(self.call("GET", status, user="adm"), 200, what="锁定后状态").get("locked") is True,
              "锁定后状态应为 locked")
        self.expect(self.call("PUT", lock, {"locked": False}, "adm"), 200, what="解锁")
        self.expect(self.call("GET", "/_matrix/client/v3/account/whoami", user="bob"), 200, what="解锁后")
        self.expect(self.call("PUT", f"/_matrix/client/v1/admin/lock/{q(self.uid('adm'))}", {"locked": True}, "adm"),
                    403, "M_FORBIDDEN", what="锁自己")

    def t_reset_password(self):
        """帮人重置密码（ResetPasswordSection）。"""
        path = f"/_synapse/admin/v1/reset_password/{q(self.uid('bob'))}"
        self.expect(self.call("POST", path, {"new_password": "keep-devices-1", "logout_devices": False}, "adm"),
                    200, what="重置密码（设备不动）")
        self.expect(self.call("GET", "/_matrix/client/v3/account/whoami", user="bob"), 200, what="旧令牌还能用")
        self.expect(self.call("POST", path, {"new_password": "logout-all-2", "logout_devices": True}, "adm"),
                    200, what="重置密码（全部退出）")
        self.expect(self.call("GET", "/_matrix/client/v3/account/whoami", user="bob"), 401, "M_UNKNOWN_TOKEN",
                    what="全部退出后的旧令牌")
        body = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": "bob"},
                "password": "logout-all-2"}
        self.users["bob"] = self.expect(self.s.request("POST", "/_matrix/client/v3/login", body), 200,
                                        what="新密码登录")["access_token"]
        self.passwords["bob"] = "logout-all-2"
        missing = f"/_synapse/admin/v1/reset_password/{q(self.uid('nobody'))}"
        self.expect(self.call("POST", missing, {"new_password": "x", "logout_devices": False}, "adm"), 404,
                    "M_NOT_FOUND", what="给不存在的账号重置")

    def t_deactivation(self):
        """注销真删干净（RESTMatrixSession.deactivate + 服务器的 beam-media-cleanup.sh）。"""
        user = "carol"
        for key in ("a", "b"):
            self.expect(self.call("POST", "/_matrix/client/v3/room_keys/version",
                                  {"algorithm": "m.megolm_backup.v1.curve25519-aes-sha2",
                                   "auth_data": {"public_key": key}}, user), 200, what="建密钥备份")
        mxc = self.expect(self.call("POST", "/_matrix/media/v3/upload?filename=c.bin", user=user, raw=b"c" * 2048),
                          200, what="carol 上传")["content_uri"]
        media_id = mxc.rsplit("/", 1)[1]

        # 1. 只核对密码：空列表删设备。
        verify = "/_matrix/client/v3/delete_devices"
        first = self.expect(self.call("POST", verify, {"devices": []}, user), 401, what="核对密码第一轮")
        bad = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": self.uid(user)},
               "password": "wrong", "session": first["session"]}
        self.expect(self.call("POST", verify, {"devices": [], "auth": bad}, user), 401, "M_FORBIDDEN",
                    what="核对密码：密码不对")
        self.expect(self.uia("POST", verify, {"devices": []}, user, self.passwords[user]), 200,
                    what="核对密码：密码对")
        devices = self.expect(self.call("GET", "/_matrix/client/v3/devices", user=user), 200, what="设备")["devices"]
        check(len(devices) == 1, f"核对密码不该删设备：{devices}")

        # 2. 删光备份：新的删了旧的露出来，直到 404。
        seen = []
        for _ in range(5):
            code, body = self.call("GET", "/_matrix/client/v3/room_keys/version", user=user)
            if code == 404:
                check(body.get("errcode") == "M_NOT_FOUND", f"没有备份应为 M_NOT_FOUND：{body}")
                break
            check(code == 200, f"读备份版本：{code} {body}")
            seen.append(body["version"])
            self.expect(self.call("DELETE", f"/_matrix/client/v3/room_keys/version/{body['version']}", user=user),
                        200, what="删备份版本")
        check(len(seen) == 2 and seen[0] != seen[1], f"应先后删掉两个版本：{seen}")

        # 3. 注销（erase）。
        self.expect(self.uia("POST", "/_matrix/client/v3/account/deactivate", {"erase": True}, user,
                             self.passwords[user]), 200, what="注销")
        # 第一次的回应丢了会重试：App 拿旧令牌问 whoami 确认是不是已经注销（RESTMatrixSession.deactivate，#183）。
        code, got = self.call("GET", "/_matrix/client/v3/account/whoami", user=user)
        check(code in (401, 403) and got.get("errcode") in ("M_UNKNOWN_TOKEN", "M_USER_DEACTIVATED"),
              f"注销后的旧令牌：{code} {got}")
        body = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user},
                "password": self.passwords[user]}
        # 2.1.0 回 M_USER_DEACTIVATED（App 显示“账号已注销”）；2.1.1 起和密码不对一样回 M_FORBIDDEN
        # “Invalid username or password.”（App 显示“密码不对”）。两种都只是提示不同，账号确实登不进。
        code, got = self.s.request("POST", "/_matrix/client/v3/login", body)
        check(code == 403 and got.get("errcode") in ("M_USER_DEACTIVATED", "M_FORBIDDEN"),
              f"注销后登录应为 403 M_USER_DEACTIVATED 或 M_FORBIDDEN，实际 {code} {got}")

        # 4. 服务器定时清已停用账号的文件（server/deploy/beam-media-cleanup.sh，正式服用维护账号的令牌，这里用 adm 的）。
        listed = self.expect(self.call("GET", "/_synapse/admin/v3/users?deactivated=true&limit=100", user="adm"),
                             200, what="列已停用账号")
        names = [u["name"] for u in listed["users"]]
        check(self.uid(user) in names, f"已停用账号列表里没有 carol：{names}")
        check(all(u["deactivated"] for u in listed["users"]), "deactivated=true 列出了没停用的账号")
        active = self.expect(self.call("GET", "/_synapse/admin/v3/users?deactivated=false&limit=100", user="adm"),
                             200, what="列没停用的账号")
        check(not any(u["deactivated"] for u in active["users"]), "deactivated=false 列出了已停用的账号")
        own = self.expect(self.call("GET", f"/_synapse/admin/v1/users/{q(self.uid(user))}/media", user="adm"), 200,
                          what="列 carol 的文件")
        if own.get("total", 0) == 0:
            print("    注意：这个版本注销时已经自己删了上传的文件，定时清理可以考虑去掉")
        result = self.run_media_cleanup()
        check(result["status"] == "ok" and result["unfinished"] == 0, f"清理脚本没成功：{result}")
        check(own.get("total", 0) == 0 or result["deleted"] >= 1, f"清理脚本没删到 carol 的文件：{result}")
        again = self.expect(self.call("DELETE", f"/_synapse/admin/v1/users/{q(self.uid(user))}/media", user="adm"),
                            200, what="清理后再删一次")
        check(again.get("deleted_media") == [], f"清理后应已删光：{again}")
        got = self.call("GET", f"/_matrix/client/v1/media/download/{SERVER}/{media_id}", user="adm")
        check(got[0] == 404, f"删掉的文件下载应为 404，实际 {got[0]}")
        # 再跑一轮：没东西可删也算成功，机器人 @conduit（已停用的管理员）不算进去。
        with tempfile.TemporaryDirectory() as work:
            result = self.run_media_cleanup(work)
            check(result["status"] == "ok" and result["deleted"] == 0 and result["skipped"] == 0,
                  f"第二轮应成功且一个不删：{result}")
            # 同一天再跑：清完的账号记下了，不再对它们重发 DELETE。
            again = self.run_media_cleanup(work)
            check(again["status"] == "ok" and again["users"] == result["users"] and again["skipped"] == result["users"],
                  f"同一天第三轮应全部跳过：{again}（上一轮 {result}）")

        # 邮箱跟着账号删掉，能再拿来注册（隐私政策这么写）。
        self.expect(self.request_code(self.emails[user])[:2], 200, what="注销后用同一个邮箱再注册")

        # 5. 唯一的管理员不能注销（App 先自己判断，服务器也拒）。
        #    维护账号也是管理员，先停用它，只剩 adm。
        ops = f"/_synapse/admin/v1/deactivate/{q(self.uid('beam-ops'))}"
        self.expect(self.call("POST", ops, {"erase": True}, "adm"), 200, what="停用维护账号")
        got = self.uia("POST", "/_matrix/client/v3/account/deactivate", {"erase": True}, "adm", self.passwords["adm"])
        body = self.expect(got, 403, "M_FORBIDDEN", what="唯一的管理员注销")
        check("admin" in body.get("error", "").lower(), f"错误信息里应提到 admin（App 靠它认出）：{body}")

    def t_devices(self):
        """设备列表返回最后活跃 IP，改设备名不用 UIAA（DevicesView）。"""
        listed = self.expect(self.call("GET", "/_matrix/client/v3/devices", user="alice"), 200, what="列设备")["devices"]
        check(len(listed) >= 1, f"alice 至少应有 1 台设备：{listed}")
        dev = listed[0]
        dev_id = dev["device_id"]
        check(dev.get("last_seen_ip") == "127.0.0.1", f"last_seen_ip 应记录 X-Real-IP（127.0.0.1），实际：{dev}")
        self.expect(self.call("PUT", f"/_matrix/client/v3/devices/{q(dev_id)}", {"display_name": "主力 iPhone"}, "alice"),
                    200, what="改设备名")
        after = self.expect(self.call("GET", "/_matrix/client/v3/devices", user="alice"), 200, what="改名后列设备")["devices"]
        updated = next((d for d in after if d["device_id"] == dev_id), None)
        check(updated and updated.get("display_name") == "主力 iPhone", f"改名后 display_name 不对：{updated}")

    def t_media_download(self):
        """收附件和头像（SDK 的 getMediaFile / getMediaThumbnail）：下载原样返回、要登录，缩略图是图片。"""
        blob = os.urandom(70000)
        mxc = self.expect(self.call("POST", "/_matrix/media/v3/upload?filename=enc.bin", user="alice", raw=blob), 200,
                          what="传附件")["content_uri"]
        path = "/_matrix/client/v1/media/download/" + mxc.removeprefix("mxc://")
        code, _, got = http(self.s.base + path, headers={"Authorization": "Bearer " + self.users["bob"]})
        check(code == 200 and got == blob, f"下载应原样返回：{code}，{len(got)} 字节")
        self.expect(self.s.request("GET", path), 401, "M_MISSING_TOKEN", what="没登录下载")

        mxc = self.expect(self.call("POST", "/_matrix/media/v3/upload?filename=a.png", user="alice", raw=png(400),
                                    content_type="image/png"), 200, what="传图片")["content_uri"]
        path = "/_matrix/client/v1/media/thumbnail/" + mxc.removeprefix("mxc://")
        auth = {"Authorization": "Bearer " + self.users["bob"]}
        code, headers, got = http(f"{self.s.base}{path}?width=96&height=96&method=crop", headers=auth)
        check(code == 200 and headers.get_content_maintype() == "image" and got,
              f"缩略图：{code} {headers.get('Content-Type')} {got[:200]!r}")
        self.expect(self.s.request("GET", path + "?width=96&height=96&method=crop"), 401, "M_MISSING_TOKEN",
                    what="没登录取缩略图")

    def login_device(self, user):
        body = {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user},
                "password": self.passwords[user]}
        return self.expect(self.s.request("POST", "/_matrix/client/v3/login", body), 200, what=f"{user} 再登一台设备")

    def t_to_device(self):
        """设备之间的加密消息（房间钥匙、设备验证都走它）：只送到指定的设备，确认过的不再送。"""
        phone, laptop = self.login_device("bob"), self.login_device("bob")
        kind = "io.awe0.beam.test"
        content = {"n": time.time_ns()}

        def pull(device, since=None):
            query = "?timeout=0" + (f"&since={q(since)}" if since else "")
            body = self.expect(self.s.request("GET", "/_matrix/client/v3/sync" + query, token=device["access_token"]),
                               200, what="sync")
            return [e for e in body.get("to_device", {}).get("events", []) if e["type"] == kind], body["next_batch"]

        path = f"/_matrix/client/v3/sendToDevice/{kind}/t{time.time_ns()}"
        messages = {"messages": {self.uid("bob"): {phone["device_id"]: content}}}
        for _ in range(2):  # 同一个事务号重发（断线重试）不能送两遍
            self.expect(self.call("PUT", path, messages, "alice"), 200, what="发 to-device")
        got, since = pull(phone)
        check(len(got) == 1 and got[0]["content"] == content and got[0]["sender"] == self.uid("alice"),
              f"目标设备应正好收到一条：{got}")
        check(pull(laptop)[0] == [], "别的设备不该收到")
        check(pull(phone, since)[0] == [], "带上 since 确认过的不该再送")
        for device in (phone, laptop):
            self.expect(self.s.request("POST", "/_matrix/client/v3/logout", {}, token=device["access_token"]), 200,
                        what="退出")

    def t_device_delete(self):
        """移除别的设备（DevicesView）：要密码，密码不对不删，删掉后那台的令牌马上失效、不在列表里。"""
        extra = self.login_device("alice")
        path = f"/_matrix/client/v3/devices/{q(extra['device_id'])}"
        self.expect(self.uia("DELETE", path, {}, "alice", "wrong"), 401, "M_FORBIDDEN", what="密码不对")
        who = "/_matrix/client/v3/account/whoami"
        self.expect(self.s.request("GET", who, token=extra["access_token"]), 200, what="没删成的设备")
        self.expect(self.uia("DELETE", path, {}, "alice", self.passwords["alice"]), 200, what="删设备")
        self.expect(self.s.request("GET", who, token=extra["access_token"]), 401, "M_UNKNOWN_TOKEN", what="删掉的设备")
        self.expect(self.call("GET", path, user="alice"), 404, "M_NOT_FOUND", what="查删掉的设备")

    def t_qr_login(self):
        """扫码登录电脑（docs/M2.md §1）用到的服务器接口走一遍：元数据、rendezvous、设备授权、审批、换令牌、
        刷新、吊销。两台设备之间的加密握手和传密钥在 SDK 里，这里测不到，要真机。"""
        meta = self.expect(self.s.request("GET", "/_matrix/client/v1/auth_metadata"), 200, what="OAuth 元数据")
        origin = urllib.parse.urlsplit(meta["issuer"])[:2]
        # App 只把令牌发给、只打开和 issuer 同源的地址（MatrixAccountClient.trustedOAuthURL）。
        for key in ("revocation_endpoint", "device_authorization_endpoint", "token_endpoint", "registration_endpoint"):
            check(urllib.parse.urlsplit(meta.get(key, ""))[:2] == origin, f"{key} 应和 issuer 同源：{meta.get(key)}")
        device_grant = "urn:ietf:params:oauth:grant-type:device_code"
        check(device_grant in meta["grant_types_supported"], f"没有设备授权：{meta['grant_types_supported']}")

        # rendezvous：两台设备轮流往同一个地址写，靠 ETag 不互相覆盖。
        text = {"Content-Type": "text/plain"}
        code, _, got = http(self.s.base + "/_matrix/client/unstable/org.matrix.msc4108/rendezvous", b"one", "POST", text)
        check(code == 201, f"建 rendezvous：{code} {got[:200]!r}")
        url = json.loads(got)["url"]
        code, headers, got = http(url)
        etag = headers.get("ETag", "")
        check(code == 200 and got == b"one" and etag.startswith('"'), f"读 rendezvous：{code} {got!r} ETag {etag}")
        code, headers, _ = http(url, b"two", "PUT", {**text, "If-Match": etag})
        check(code == 202 and headers.get("ETag") not in (None, etag), f"写 rendezvous：{code} {headers.get('ETag')}")
        code, _, _ = http(url, b"three", "PUT", {**text, "If-Match": etag})
        check(code == 412, f"拿旧 ETag 写应为 412：{code}")
        check(http(url)[2] == b"two", "旧 ETag 的内容不该写进去")
        code, _, _ = http(url, method="DELETE")
        check(code in (200, 204) and http(url)[0] == 404, f"删 rendezvous：{code}")

        client = self.expect(self.s.request("POST", urllib.parse.urlsplit(meta["registration_endpoint"]).path, {
            "client_name": "Beam Mac", "client_uri": "https://beam.awe0.com",
            "redirect_uris": ["http://127.0.0.1/callback"], "response_types": ["code"],
            "grant_types": ["authorization_code", "refresh_token", device_grant],
            "token_endpoint_auth_method": "none", "application_type": "native"}), 201, what="注册客户端")["client_id"]

        def form(endpoint, **fields):
            code, _, got = http(meta[endpoint], {"client_id": client, **fields})
            return code, json.loads(got) if got else {}

        def start(device):
            prefix = "urn:matrix:org.matrix.msc2967.client:"
            body = self.expect(form("device_authorization_endpoint", scope=f"{prefix}api:* {prefix}device:{device}"),
                               200, what="申请设备授权")
            page = body.get("verification_uri_complete") or body["verification_uri"]
            check(urllib.parse.urlsplit(page)[:2] == origin, f"审批页应和 issuer 同源（App 只开同源的）：{page}")
            self.expect(form("token_endpoint", grant_type=device_grant, device_code=body["device_code"]), 400,
                        what="还没批准就换令牌")
            return body

        def decide(body, action):
            """在审批页登录 alice 再点允许 / 拒绝，返回审批页的网页。"""
            code, _, page = http(self.s.base + "/_tuwunel/oidc/native",
                                 {"user_code": body["user_code"], "mode": "login", "username": "alice",
                                  "password": self.passwords["alice"]})
            page = page.decode()
            fields = dict(re.findall(r'name="(user_code|loginToken)" value="([^"]*)"', page))
            check(code == 200 and len(fields) == 2, f"审批页格式变了：{code} {page[-800:]}")
            code, _, got = http(self.s.base + "/_tuwunel/oidc/device_callback", {**fields, "action": action})
            check(code == 200, f"审批 {action}：{code} {got[:300]!r}")
            return page

        body = start("BEAMQRTEST")
        page = decide(body, "approve")
        for want in (self.uid("alice"), "Beam Mac", body["user_code"]):
            check(want in page, f"审批页上应有“{want}”（App 提示用户核对账号和设备码）")
        time.sleep(body.get("interval", 5))  # RFC 8628：两次轮询至少隔这么久
        tokens = self.expect(form("token_endpoint", grant_type=device_grant, device_code=body["device_code"]), 200,
                             what="批准后换令牌")
        who = "/_matrix/client/v3/account/whoami"
        got = self.expect(self.s.request("GET", who, token=tokens["access_token"]), 200, what="新设备 whoami")
        check(got["user_id"] == self.uid("alice") and got["device_id"] == "BEAMQRTEST", f"登录成了别的：{got}")
        fresh = self.expect(form("token_endpoint", grant_type="refresh_token", refresh_token=tokens["refresh_token"]),
                            200, what="刷新令牌")
        code, _ = form("revocation_endpoint", token=fresh["refresh_token"], token_type_hint="refresh_token")
        check(code == 200, f"吊销：{code}")
        self.expect(self.s.request("GET", who, token=fresh["access_token"]), 401, "M_UNKNOWN_TOKEN", what="吊销后")
        self.expect(self.call("GET", "/_matrix/client/v3/devices/BEAMQRTEST", user="alice"), 404, "M_NOT_FOUND",
                    what="吊销后设备应已删掉")

        body = start("BEAMQRDENY")
        decide(body, "deny")
        time.sleep(body.get("interval", 5))
        got = self.expect(form("token_endpoint", grant_type=device_grant, device_code=body["device_code"]), 400,
                          what="拒绝后换令牌")
        check(got.get("error") == "access_denied", f"拒绝后应为 access_denied：{got}")

    def t_admin_deactivate(self):
        """举报卡片的“停用账号”（erase: false）。"""
        path = f"/_synapse/admin/v1/deactivate/{q(self.uid('bob'))}"
        self.expect(self.call("POST", path, {"erase": False}, "adm"), 200, what="管理员停用账号")
        status = self.expect(self.call("GET", f"/_synapse/admin/v2/users/{q(self.uid('bob'))}", user="adm"), 200,
                             what="停用后状态")
        check(status.get("deactivated") is True, f"停用后 deactivated 应为 true：{status}")
        # tuwunel 对停用的账号也说密码不对，和用户名登录一样。
        self.expect(self.email_login(self.emails["bob"], self.passwords["bob"]), 403, "M_FORBIDDEN", what="停用后用邮箱登录")

    def t_signal_backup(self):
        """备份靠 SIGUSR2 触发 admin_signal_execute = ["server backup-database"]（beam-backup.sh）。"""
        if not (self.args.signal_cmd and self.args.backup_dir):
            print("    跳过：没给 --signal-cmd / --backup-dir")
            return
        # 和 beam-backup.sh 一样：备份完成的标志是 meta/ 里多出一个数字编号的文件（只建了目录不算，Codex 审查）。
        meta = os.path.join(self.args.backup_dir, "meta")

        def ids():
            return {n for n in os.listdir(meta) if n.isdigit()} if os.path.isdir(meta) else set()

        before = ids()
        subprocess.run(self.args.signal_cmd, shell=True, check=True)
        deadline = time.time() + 60
        while time.time() < deadline:
            if ids() - before:
                return
            time.sleep(1)
        raise Failure(f"发了 SIGUSR2，60 秒内 {meta} 里没出现新的备份编号")

    # ---------- 跑 ----------

    def run(self):
        steps = [
            ("发现服务器", self.t_versions_and_discovery),
            ("注册和邀请码 UIAA", self.t_registration),
            ("邮箱验证码", self.t_email_code),
            ("密码登录", self.t_login),
            ("邮箱登录、重置密码、换邮箱", self.t_email_login),
            ("账户 ID", self.t_usernames),
            ("管理员身份", self.t_admin_check),
            ("上传上限配置", self.t_media_config),
            ("上传上限", self.t_upload_limit),
            ("动态邀请码", self.t_invite_tokens),
            ("邀请码开关", self.t_invite_switch),
            ("苹果登录", self.t_apple),
            ("举报送达和格式", self.t_reports),
            ("私有已读回执", self.t_private_receipt),
            ("推送只带事件 ID", self.t_push),
            ("通话转发的临时账号", self.t_turn),
            ("改群名和权限", self.t_room_name),
            ("成员列表排除已退出的", self.t_members_not_left),
            ("私聊的邀请和对方离开", self.t_direct_chat),
            ("拉黑", self.t_blocked_users),
            ("静音同步到别的设备", self.t_mute),
            ("切到后台回来补齐漏掉的消息", self.t_missed_messages),
            ("问服务器对方的 master key", self.t_master_key_query),
            ("设备活跃 IP 和改名", self.t_devices),
            ("下载附件和缩略图", self.t_media_download),
            ("设备间消息", self.t_to_device),
            ("移除设备", self.t_device_delete),
            ("扫码登录电脑的接口", self.t_qr_login),
            ("账号数据读写", self.t_account_data),
            ("举报处理按钮", self.t_moderation),
            ("帮人重置密码", self.t_reset_password),
            ("管理员停用账号", self.t_admin_deactivate),
            ("注销真删干净", self.t_deactivation),
            ("SIGUSR2 触发备份", self.t_signal_backup),
        ]
        failed = 0
        for name, step in steps:
            started = time.time()
            try:
                step()
                print(f"  ✓ {name}（{time.time() - started:.1f} 秒）")
            except Failure as err:
                failed += 1
                print(f"  ✗ {name}：{err}")
            except Exception as err:  # noqa: BLE001  脚本自己的错也要报出来，不让后面的用例白跑
                failed += 1
                print(f"  ✗ {name}：{type(err).__name__}: {err}")
        print(f"{len(steps) - failed}/{len(steps)} 通过")
        return failed == 0


def serve_push():
    """假推送网关：打印端口，之后每收到一个推送打印一行 [路径, 内容]。"""

    class Gateway(BaseHTTPRequestHandler):
        def do_POST(self):
            length = int(self.headers.get("Content-Length") or 0)
            body = json.loads(self.rfile.read(length) or b"{}")
            print(json.dumps([self.path, body], ensure_ascii=False), flush=True)
            out = b'{"rejected":[]}'
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(out)))
            self.end_headers()
            self.wfile.write(out)

        def log_message(self, *args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Gateway)
    print(server.server_address[1], flush=True)
    server.serve_forever()


def main():
    if sys.argv[1:] == ["--serve-push"]:
        serve_push()
        return
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", required=True)
    parser.add_argument("--code-base", required=True, help="验证码服务（server/mailcode）的地址")
    parser.add_argument("--mails", required=True, help="假邮件服务器存信的目录")
    parser.add_argument("--apple-base", required=True, help="假苹果（fake_apple.py）的地址")
    parser.add_argument("--lookup-token-file", required=True, help="验证码服务读的查邮箱令牌")
    parser.add_argument("--ops-account-cmd", required=True, help="建维护账号、写令牌的命令（server/deploy/beam-ops-account.sh）")
    parser.add_argument("--restart-code-cmd", required=True, help="重启验证码服务的命令")
    parser.add_argument("--logs-cmd", help="打印服务器日志的命令，用来确认举报理由不进日志")
    parser.add_argument("--signal-cmd", help="给服务器发 SIGUSR2 的命令")
    parser.add_argument("--backup-dir", help="数据库备份目录（宿主机上的路径）")
    parser.add_argument("--push-cmd", help="进 tuwunel 容器网络的命令前缀（如 sudo nsenter -t <pid> -n），假推送网关在里面跑")
    parser.add_argument("--turn-secret-file", required=True, help="通话转发的共享密钥（tuwunel.toml 的 [global.turn]）")
    sys.exit(0 if Suite(parser.parse_args()).run() else 1)


if __name__ == "__main__":
    main()
