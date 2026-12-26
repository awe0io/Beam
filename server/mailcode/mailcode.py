#!/usr/bin/env python3
"""把 tuwunel 的英文链接邮件换成 6 位验证码邮件（beam-mailcode）。

tuwunel 注册时能要求验证邮箱，但只会发一封英文的链接邮件，文案改不了。这个小服务站在它和邮件服务器中间：

1. 收信口（SMTP，只在和 tuwunel 共用的 Docker 内网里）：收到验证邮件，取出链接里的 sid、client_secret、token，
   生成 6 位码，另写一封中英双语的邮件经真正的邮件服务器发出去。发成功才回 250，失败时 tuwunel 的
   requestToken 报错，App 能提示。别的邮件一律不收。
2. HTTP（反代转过来，只有两个接口）：
   GET  /_beam/email         App 用它认出这台服务器会发验证码 → {"code_length": 6, "code_lifetime": 600}
   POST /_beam/email/verify  {"sid", "client_secret", "code"}，对了就替用户向 tuwunel 完成验证 → 200 {}
   之后注册照标准 Matrix 走（m.login.email.identity，带 sid 和 client_secret）。

出错的回应（errcode）：
   IO.AWE0.BEAM_CODE_WRONG    400  码不对，tries_left 是还能试几次
   IO.AWE0.BEAM_CODE_EXPIRED  400  过期、试满、没有这个会话、已经发了新码：要重新发
   M_LIMIT_EXCEEDED           429  tuwunel 那边按 IP 限流，等一下再试（不算一次）
   M_UNKNOWN                  502  连不上 tuwunel（不算一次）

邮箱登录、换邮箱（配了 BEAM_LOOKUP_TOKEN_FILE 才开）在 login.py；苹果登录（配了 BEAM_APPLE_CLIENT_ID 才开）在 apple.py，接口是 /_beam/apple 开头的那几个；
账户 ID（配了 BEAM_USERNAMES_DATABASE 才开）在 usernames.py，接口是 /_beam/username 开头的那几个。

验证码只放内存，重启就要重新发。日志不写邮箱、验证码、token。
"""
import contextlib
import email
import email.policy
import hashlib
import hmac
import html
import json
import os
import re
import secrets
import smtplib
import ssl
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import deque
from email.message import EmailMessage
from email.utils import formatdate, make_msgid, parseaddr
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LIFETIME = 600  # 验证码有效期（秒）。tuwunel 的会话有一小时，比它短。
MAX_TRIES = 5
VALIDATE_PATH = "/_tuwunel/3pid/email/validate"
SUBJECT = "Verify your email address"
# tuwunel 验证成功和失败都回 200，只有正文不一样；升级后文案变了，协议测试会先失败。
VERIFIED_TEXT = "<h1>Email verified</h1>"


def log(text):
    print(f"{time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime())} {text}", flush=True)


def digest(value):
    return hashlib.sha256(value.encode()).digest()


class Rejected(Exception):
    """不收这封信。code 是给 tuwunel 的 SMTP 回应，会出现在 requestToken 的报错里，别写邮箱。"""

    def __init__(self, code, reason):
        super().__init__(reason)
        self.code = code


def parse_link(raw):
    """从 tuwunel 的验证邮件里取出 (sid, client_secret, token)，格式不对抛 Rejected。"""
    message = email.message_from_bytes(raw, policy=email.policy.default)
    if message["Subject"] != SUBJECT or message.get_content_type() != "text/html":
        raise Rejected("550 5.7.1", "not a verification mail")
    try:
        body = message.get_content()
    except (LookupError, ValueError) as err:
        raise Rejected("550 5.6.0", "unreadable mail") from err
    links = re.findall(r'<a href="([^"]+)"', body)
    if len(links) != 1:
        raise Rejected("550 5.6.0", "unexpected mail format")
    url = urllib.parse.urlsplit(html.unescape(links[0]))
    query = urllib.parse.parse_qs(url.query)
    values = [query.get(key, []) for key in ("sid", "client_secret", "token")]
    if url.path != VALIDATE_PATH or any(len(v) != 1 for v in values):
        raise Rejected("550 5.6.0", "unexpected mail format")
    return tuple(v[0] for v in values)


def code_mail(sender, recipient, code):
    """验证码邮件。标题里就有码，锁屏通知能直接看到；码是连着的 6 位数字、紧跟“验证码”，iOS 才认得出来自动填。"""
    message = EmailMessage()
    message["Subject"] = f"{code} 是你的 Beam 验证码 / is your Beam code"
    message["From"] = sender
    message["To"] = recipient
    message["Date"] = formatdate()
    message["Message-ID"] = make_msgid(domain=parseaddr(sender)[1].rpartition("@")[2])
    message["Auto-Submitted"] = "auto-generated"
    minutes = LIFETIME // 60
    message.set_content(
        f"你的 Beam 验证码是 {code}\n"
        f"用来注册、换邮箱或者重置登录密码，{minutes} 分钟内有效。谁要都别给；不是你本人操作的话，不用管这封邮件。\n\n"
        f"Your Beam verification code is {code}\n"
        f"Use it to sign up, change your email or reset your password. It expires in {minutes} minutes. "
        f"Never share it. If you didn't request it, ignore this email.\n")
    style = "font-family:-apple-system,system-ui,sans-serif;font-size:16px;line-height:1.6;color:#111"
    big = "font-size:32px;font-weight:700;letter-spacing:2px;margin:4px 0 12px"
    message.add_alternative(
        f'<!DOCTYPE html><html><body style="{style}">'
        f'<p style="margin:0">你的 Beam 验证码是</p><p style="{big}">{code}</p>'
        f"<p>用来注册、换邮箱或者重置登录密码，{minutes} 分钟内有效。谁要都别给；不是你本人操作的话，不用管这封邮件。</p>"
        f'<p lang="en" style="color:#666">Your Beam verification code is {code}. Use it to sign up, change your email '
        f"or reset your password. It expires in {minutes} minutes. Never share it. If you didn't request it, ignore this email.</p></body></html>", subtype="html")
    return message


class Limits:
    """发信限额：同一个邮箱每小时、全站每天。只在内存里，重启清零。"""

    def __init__(self, per_address=5, per_day=200, clock=time.monotonic):
        self.per_address, self.per_day, self.clock = per_address, per_day, clock
        self.total, self.addresses, self.lock = deque(), {}, threading.Lock()

    def take(self, address):
        """占一封的份额，返回凭据；这封确定没发出去时交给 give_back 还回来。"""
        key, now = digest(address.lower()), self.clock()
        with self.lock:
            while self.total and self.total[0] <= now - 86400:
                self.total.popleft()
            for other in [k for k, times in self.addresses.items() if times[-1] <= now - 3600]:
                del self.addresses[other]
            recent = [t for t in self.addresses.get(key, []) if t > now - 3600]
            if len(recent) >= self.per_address:
                raise Rejected("450 4.7.1", "too many mails to this address")
            if len(self.total) >= self.per_day:
                log("今天的发信限额用完了")
                raise Rejected("450 4.7.1", "daily mail limit reached")
            self.addresses[key] = recent + [now]
            self.total.append(now)
        return key, now

    def give_back(self, taken):
        key, at = taken
        with self.lock:
            # 发信要等邮件服务器，这期间过了期的已经清掉了，不用还。
            if at in self.total:
                self.total.remove(at)
            times = self.addresses.get(key, [])
            if at in times:
                times.remove(at)
                if not times:
                    del self.addresses[key]


class Pending:
    def __init__(self, order, secret, token, code, expires):
        self.order, self.secret, self.token, self.code, self.expires = order, digest(secret), token, code, expires
        self.tries, self.verified, self.lock = 0, False, threading.Lock()


class Codes:
    """等着核对的验证码，按 sid 存。validate(sid, client_secret, token, ip) 向 tuwunel 完成验证：
    True 成功，False 被拒（token 失效），None 限流，连不上抛 OSError。"""

    def __init__(self, validate, clock=time.monotonic):
        self.validate, self.clock = validate, clock
        self.pending, self.orders, self.lock = {}, 0, threading.Lock()

    def order(self):
        with self.lock:
            self.orders += 1
            return self.orders

    def add(self, order, sid, secret, token, code):
        now = self.clock()
        with self.lock:
            for old in [k for k, p in self.pending.items() if p.expires <= now]:
                del self.pending[old]
            # 两封同时在发、先收到的后发完：以后收到的为准，它的 token 才有效。
            current = self.pending.get(sid)
            if current is None or current.order < order:
                self.pending[sid] = Pending(order, secret, token, code, now + LIFETIME)

    def verify(self, sid, secret, code, ip):
        """返回 (HTTP 状态, 回应)。"""
        expired = 400, {"errcode": "IO.AWE0.BEAM_CODE_EXPIRED", "error": "Code expired, request a new one"}
        with self.lock:
            entry = self.pending.get(sid)
        if entry is None or not hmac.compare_digest(entry.secret, digest(secret)):
            return expired
        with entry.lock:  # 同一个会话一次只核对一个，次数不会被并发绕过
            if entry.expires <= self.clock() or entry.tries >= MAX_TRIES:
                return expired
            if not hmac.compare_digest(entry.code.encode(), code.encode()):
                entry.tries += 1
                left = MAX_TRIES - entry.tries
                return (400, {"errcode": "IO.AWE0.BEAM_CODE_WRONG", "error": "Wrong code", "tries_left": left}) if left else expired
            if entry.verified:  # 上次的回应丢了，App 又问一遍
                return 200, {}
            try:
                result = self.validate(sid, secret, entry.token, ip)
            except OSError as err:
                log(f"连不上 tuwunel：{type(err).__name__}")
                return 502, {"errcode": "M_UNKNOWN", "error": "Homeserver unavailable"}
            if result is None:
                return 429, {"errcode": "M_LIMIT_EXCEEDED", "error": "Too many requests"}
            if not result:
                log("tuwunel 没有接受验证")
                entry.tries = MAX_TRIES
                return expired
            entry.verified = True
            return 200, {}


def tuwunel_validator(base):
    def validate(sid, secret, token, ip):
        form = urllib.parse.urlencode({"sid": sid, "client_secret": secret, "token": token}).encode()
        # tuwunel 按来源 IP 限流，带上用户的，不然所有人共用这个容器的一份额度。
        request = urllib.request.Request(base + VALIDATE_PATH, form, {"X-Real-IP": ip})
        try:
            with urllib.request.urlopen(request, timeout=15) as reply:
                return VERIFIED_TEXT in reply.read(65536).decode(errors="replace")
        except urllib.error.HTTPError as err:
            if err.code == 429:
                return None
            raise OSError(f"HTTP {err.code}") from err
    return validate


class NotSent(Exception):
    """确定没发出去，而且不怪收信地址（连不上邮件服务器、登录不上、服务器让晚点再来）：不算进限额。"""


class Mailer:
    """经真正的邮件服务器发信。security：tls（465）、starttls（587）、none（只给测试用）。

    确定没发出去抛 NotSent；别的错误说不准（信交出去了没等到回话）或者是收信地址被拒，照样算一封，
    不然反复填同一个地址能绕过限额。"""

    def __init__(self, host, port, security, user=None, password=None):
        self.host, self.port, self.security, self.user, self.password = host, port, security, user, password

    def connect(self):
        context = ssl.create_default_context()
        if self.security == "tls":
            server = smtplib.SMTP_SSL(self.host, self.port, timeout=20, context=context)
        else:
            server = smtplib.SMTP(self.host, self.port, timeout=20)
        try:
            if self.security == "starttls":
                server.starttls(context=context)
            if self.user:
                server.login(self.user, self.password)
        except BaseException:
            server.close()
            raise
        return server

    def __call__(self, message):
        try:
            server = self.connect()
        except (OSError, smtplib.SMTPException) as err:
            raise NotSent from err
        try:
            server.send_message(message)
        except smtplib.SMTPSenderRefused as err:
            raise NotSent from err
        except smtplib.SMTPDataError as err:
            if 400 <= err.smtp_code < 500:
                raise NotSent from err
            raise
        finally:
            # 信已经有结果了，道别时出错不影响。
            with contextlib.suppress(OSError, smtplib.SMTPException):
                server.quit()
            server.close()


class Relay:
    """收一封 tuwunel 的信，换成验证码发出去。"""

    def __init__(self, envelope_from, sender, codes, mailer, limits, vouched=None):
        self.envelope_from, self.sender, self.vouched = envelope_from, sender, vouched
        self.codes, self.mailer, self.limits = codes, mailer, limits

    def handle(self, mail_from, recipients, raw):
        if mail_from != self.envelope_from or len(recipients) != 1:
            raise Rejected("550 5.7.1", "unexpected envelope")
        order = self.codes.order()
        sid, secret, token = parse_link(raw)
        if self.vouched and self.vouched.take(recipients[0], sid, secret, token):
            return  # 苹果担保过的邮箱，不用发信
        taken = self.limits.take(recipients[0])
        code = f"{secrets.randbelow(10 ** 6):06}"
        try:
            self.mailer(code_mail(self.sender, recipients[0], code))
        except (NotSent, OSError, smtplib.SMTPException) as err:
            cause = err.__cause__ if isinstance(err, NotSent) else err
            log(f"发信失败：{type(cause).__name__} {getattr(cause, 'smtp_code', '')}")
            if isinstance(err, NotSent):
                self.limits.give_back(taken)
            raise Rejected("451 4.4.0", "mail server unavailable") from err
        self.codes.add(order, sid, secret, token, code)
        log("发出一封验证码")

    # aiosmtpd 的回调
    async def handle_DATA(self, server, session, envelope):
        import asyncio
        try:
            await asyncio.to_thread(self.handle, envelope.mail_from, envelope.rcpt_tos, envelope.original_content)
        except Rejected as err:
            return f"{err.code} {err}"
        except Exception as err:  # noqa: BLE001  不让一封怪信把连接弄断，也不把内容带进日志
            log(f"处理邮件出错：{type(err).__name__}")
            return "451 4.3.0 internal error"
        return "250 OK"


def http_handler(codes, apple=None, login=None, usernames=None):
    class Handler(BaseHTTPRequestHandler):
        timeout = 10

        def reply(self, status, body):
            data = json.dumps(body).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def bearer(self):
            kind, _, token = self.headers.get("Authorization", "").partition(" ")
            return token.strip() if kind.lower() == "bearer" else ""

        def ip(self):
            return self.headers.get("X-Real-IP") or self.client_address[0]

        def body(self, limit):
            """请求正文（JSON 对象），不对返回 None。"""
            length = self.headers.get("Content-Length", "")
            if not (length.isascii() and length.isdigit()) or int(length) > limit:
                self.close_connection = True
                return None
            try:
                body = json.loads(self.rfile.read(int(length)))
            except ValueError:
                return None
            return body if isinstance(body, dict) else None

        def do_GET(self):
            if apple and self.path.startswith("/_beam/apple"):
                return self.reply(*apple.get(self.path, self.bearer(), self.ip()))
            if usernames and self.path.startswith("/_beam/username"):
                return self.reply(*usernames.get(self.path, self.bearer(), self.ip()))
            if self.path == "/_beam/email":
                self.reply(200, {"code_length": 6, "code_lifetime": LIFETIME, **({"login": True} if login else {}),
                                 **({"usernames": True} if usernames else {})})
            elif self.path == "/_beam/email/health":  # 只给本机的 beam-health.sh，反代不转
                ready = login is None or login.ready()
                self.reply(200 if ready else 503, {})
            else:
                self.reply(404, {"errcode": "M_UNRECOGNIZED", "error": "Not found"})

        def do_POST(self):
            if apple and self.path.startswith("/_beam/apple/"):
                body = self.body(16384)
                if body is None:
                    return self.reply(400, {"errcode": "M_NOT_JSON", "error": "Expected a JSON object"})
                return self.reply(*apple.post(self.path, body, self.ip()))
            if login and self.path in ("/_beam/email/login", "/_beam/email/change"):
                body = self.body(4096)
                if body is None:
                    return self.reply(400, {"errcode": "M_NOT_JSON", "error": "Expected a JSON object"})
                return self.reply(*login.post(self.path, body, self.bearer(), self.ip()))
            if usernames and self.path.startswith("/_beam/username"):
                body = self.body(16384)
                if body is None:
                    return self.reply(400, {"errcode": "M_NOT_JSON", "error": "Expected a JSON object"})
                return self.reply(*usernames.post(self.path, body, self.bearer(), self.ip()))
            if self.path != "/_beam/email/verify":
                return self.reply(404, {"errcode": "M_UNRECOGNIZED", "error": "Not found"})
            body = self.body(4096)
            values = [(body or {}).get(key) for key in ("sid", "client_secret", "code")]
            if not all(isinstance(v, str) for v in values):
                return self.reply(400, {"errcode": "M_BAD_JSON", "error": "Expected sid, client_secret and code"})
            self.reply(*codes.verify(*values, self.ip()))

        def log_message(self, *args):
            pass

    return Handler


def apple_service(env, hs, vouched, people):
    """配了苹果登录才返回，没配是 None。"""
    if not env.get("BEAM_APPLE_CLIENT_ID"):
        return None
    import apple

    key = None
    if env.get("BEAM_APPLE_KEY_FILE"):
        with open(env["BEAM_APPLE_KEY_FILE"], encoding="utf-8") as file:
            key = env["BEAM_APPLE_TEAM_ID"], env["BEAM_APPLE_KEY_ID"], file.read()
    else:
        log("没有苹果的密钥，注销账号时不能替用户撤销苹果授权")
    log("开着苹果登录")
    return apple.Apple(
        env["BEAM_SERVER_NAME"], apple.AppleID(env["BEAM_APPLE_CLIENT_ID"], key, env.get("BEAM_APPLE_URL", apple.APPLE)),
        hs, env["TUWUNEL_JWT__KEY"], apple.Accounts(env["BEAM_APPLE_DATABASE"]),
        vouched, tuwunel_validator(hs.base), people=people)


def main():
    from aiosmtpd.controller import Controller
    from aiosmtpd.smtp import SMTP

    env = os.environ
    security = env.get("BEAM_MAIL_SECURITY", "tls")
    if security not in ("tls", "starttls", "none"):
        sys.exit("BEAM_MAIL_SECURITY 只能是 tls、starttls、none")
    password = None
    if env.get("BEAM_MAIL_USER"):
        if security == "none":
            sys.exit("不加密的连接不发密码")
        with open(env["BEAM_MAIL_PASSWORD_FILE"], encoding="utf-8") as file:
            password = file.read().strip()
    base = env["BEAM_HOMESERVER"].rstrip("/")
    codes = Codes(tuwunel_validator(base))
    mailer = Mailer(env["BEAM_MAIL_HOST"], int(env.get("BEAM_MAIL_PORT", "465")), security,
                    env.get("BEAM_MAIL_USER"), password)
    limits = Limits(per_day=int(env.get("BEAM_MAIL_DAILY_LIMIT", "200")))
    from apple import Vouched
    from homeserver import Homeserver
    from login import EmailLogin, People
    vouched, hs, people = Vouched(), Homeserver(base), None
    if env.get("BEAM_LOOKUP_TOKEN_FILE"):
        people = People(hs, env["BEAM_LOOKUP_TOKEN_FILE"], log)
        log("开着邮箱登录")
    apple = apple_service(env, hs, vouched, people)
    usernames = None
    if env.get("BEAM_USERNAMES_DATABASE"):
        if people is None:
            sys.exit("账户 ID 要查账号在不在，先配好 BEAM_LOOKUP_TOKEN_FILE")
        from usernames import Names, Usernames
        usernames = Usernames(hs, people, Names(env["BEAM_USERNAMES_DATABASE"]), log)
        threading.Thread(target=usernames.sweep_forever, daemon=True).start()
        log("开着账户 ID")
    relay = Relay(env["BEAM_TUWUNEL_SENDER"], env["BEAM_MAIL_FROM"], codes, mailer, limits, vouched)

    class Receiver(Controller):
        def factory(self):
            return SMTP(self.handler, data_size_limit=65536, enable_SMTPUTF8=True, ident="beam-mailcode", timeout=60)

    # 只监听和 tuwunel 共用的那个内网的地址（BEAM_SMTP_LISTEN），别的网络连不到收信口。
    Receiver(relay, hostname=env.get("BEAM_SMTP_LISTEN", "127.0.0.1"), port=2525).start()
    log("开始收信")
    server = ThreadingHTTPServer(("0.0.0.0", 8080), http_handler(codes, apple, people and EmailLogin(hs, people, log), usernames))
    server.daemon_threads = True
    server.serve_forever()


if __name__ == "__main__":
    main()
