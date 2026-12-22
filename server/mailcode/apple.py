"""苹果登录（beam-mailcode 的一部分，配了才开）。App 弹系统的苹果登录，把身份令牌交到这里核对。

接口（反代转 /_beam/apple 和 /_beam/apple/…，都是 JSON；没配苹果登录时一律 404，App 就不显示按钮）：
   GET  /_beam/apple             {"client_id", "server"}
   POST /_beam/apple/challenge   {} → {"challenge"}，5 分钟内用一次
   POST /_beam/apple/session     {challenge, identity_token, authorization_code?} → {"session", "user_id"（没账号是 null）, "email"}
                                 身份令牌里的 nonce 要是 hex(SHA256("beam-apple|<server>|<challenge>"))。
                                 服务器名放在里面：别的服务器骗到的身份令牌拿到这里不能用。
   POST /_beam/apple/login       {session, device_id?, device_name?} → 和 Matrix 的 /login 回的一样
   POST /_beam/apple/register    {session, username, invite?} → {"user_id"}。邀请码、验证邮箱照服务器的注册流程来，
                                 邮箱由苹果担保，不用收验证码
   POST /_beam/apple/link        {session, username, password} → {"user_id"}：给已有的账号绑苹果，要当场输密码
   POST /_beam/apple/password    {session, new_password} → {}：设登录密码（没密码、忘了密码都行），别的设备不退出
   POST /_beam/apple/deactivate  {session, erase?} → {"revoked"}：注销账号，再撤销苹果那边的授权
   GET  /_beam/apple/link        带 Matrix 令牌 → {"linked"}

出错的 errcode：M_FORBIDDEN（苹果那边没核对上）、IO.AWE0.BEAM_APPLE_EXPIRED（session 过期，重新点一次苹果登录）、
IO.AWE0.BEAM_APPLE_UNLINKED（还没账号）、IO.AWE0.BEAM_APPLE_LINKED（这个苹果账号或这个 Beam 账号绑过别的了）、
IO.AWE0.BEAM_APPLE_NO_EMAIL（苹果没给验证过的邮箱）、IO.AWE0.BEAM_INVITE_REQUIRED、IO.AWE0.BEAM_INVITE_WRONG；
别的是 tuwunel 原样的（M_USER_IN_USE、M_THREEPID_IN_USE、M_USER_DEACTIVATED……）。

能登录别人账号的东西（给 tuwunel 看的 JWT）只在这里签、在这里用，不交给 App。
注册前先记下“谁在注册哪个用户名、用的什么随机密码”，建号成功但回应丢了、服务重启了，下次来都接得上。
"""
import contextlib
import hashlib
import hmac
import json
import re
import secrets
import sqlite3
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

APPLE = "https://appleid.apple.com"
CHALLENGE_LIFETIME = 300
SESSION_LIFETIME = 3600
# 改密码、绑定、注销这类操作要刚刚确认过，不能用一小时前的。
RECENT = 300
MAX_ENTRIES = 10_000
CLIENT = "/_matrix/client/v3"
EMAIL, INVITE, DUMMY = "m.login.email.identity", "m.login.registration_token", "m.login.dummy"
JWT = "org.matrix.login.jwt"


class Refused(Exception):
    def __init__(self, status, errcode, error, **extra):
        super().__init__(error)
        self.status, self.body = status, {"errcode": errcode, "error": error, **extra}


def expired():
    return Refused(400, "IO.AWE0.BEAM_APPLE_EXPIRED", "Session expired, sign in with Apple again")


def nonce_for(server, challenge):
    return hashlib.sha256(f"beam-apple|{server}|{challenge}".encode()).hexdigest()


class Homeserver:
    """调 tuwunel 的客户端接口。连不上抛 OSError。"""

    def __init__(self, base):
        self.base = base

    def __call__(self, method, path, body=None, token=None, ip=None):
        headers = {"Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        if ip:
            headers["X-Real-IP"] = ip
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(self.base + path, data, headers, method=method)
        try:
            with urllib.request.urlopen(request, timeout=30) as reply:
                status, raw = reply.status, reply.read()
        except urllib.error.HTTPError as err:
            status, raw = err.code, err.read()
        try:
            parsed = json.loads(raw) if raw else {}
        except ValueError:
            parsed = {}
        return status, parsed if isinstance(parsed, dict) else {}


class AppleID:
    """和苹果打交道：核对身份令牌、用授权码换令牌、撤销。key 是 (Team ID, Key ID, 私钥)，没有就不能撤销。"""

    def __init__(self, client_id, key=None, base=APPLE):
        import jwt
        self.jwt, self.client_id, self.key, self.base = jwt, client_id, key, base
        self.keys = jwt.PyJWKClient(base + "/auth/keys", lifespan=86400, timeout=15)

    def verify(self, token):
        """返回令牌里的内容；对不上抛 Refused，拿不到苹果公钥抛 OSError。"""
        try:
            signing = self.keys.get_signing_key_from_jwt(token)
            return self.jwt.decode(token, signing.key, algorithms=["RS256"], audience=self.client_id, issuer=APPLE,
                                   leeway=30, options={"require": ["exp", "iat", "sub", "aud", "iss"]})
        except self.jwt.PyJWKClientConnectionError as err:
            raise OSError("cannot fetch Apple keys") from err
        except self.jwt.PyJWTError as err:
            raise Refused(403, "M_FORBIDDEN", "Apple identity token was not accepted") from err

    def _post(self, path, fields):
        team, key_id, private = self.key
        now = int(time.time())
        secret = self.jwt.encode({"iss": team, "iat": now, "exp": now + 300, "aud": APPLE, "sub": self.client_id},
                                 private, algorithm="ES256", headers={"kid": key_id})
        form = urllib.parse.urlencode({"client_id": self.client_id, "client_secret": secret, **fields}).encode()
        with urllib.request.urlopen(urllib.request.Request(self.base + path, form), timeout=15) as reply:
            return reply.read()

    def exchange(self, code, sub):
        """授权码换 refresh token。换来的不是同一个人就不算数。"""
        reply = json.loads(self._post("/auth/token", {"code": code, "grant_type": "authorization_code"}))
        if self.verify(reply["id_token"])["sub"] != sub:
            raise ValueError("authorization code belongs to someone else")
        return reply["refresh_token"]

    def revoke(self, refresh_token):
        self._post("/auth/revoke", {"token": refresh_token, "token_type_hint": "refresh_token"})


class Accounts:
    """苹果账号（sub）和 Beam 用户名的对应，一对一。state：
    pending 正在注册（password 是这次用的随机密码，建好就清掉）、linked 绑好了、deleting 正在注销。"""

    def __init__(self, path):
        self.db = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self.lock = threading.Lock()
        self.db.execute("""CREATE TABLE IF NOT EXISTS apple(
            sub TEXT PRIMARY KEY, localpart TEXT NOT NULL, state TEXT NOT NULL, password TEXT, created INTEGER NOT NULL)""")
        # 正在注册的不占名额：有没有被占由 tuwunel 说了算。
        self.db.execute("CREATE UNIQUE INDEX IF NOT EXISTS one_each ON apple(localpart) WHERE state != 'pending'")

    def run(self, sql, *values):
        with self.lock:
            return self.db.execute(sql, values).fetchall()

    def get(self, sub):
        rows = self.run("SELECT localpart, state, password FROM apple WHERE sub = ?", sub)
        return rows[0] if rows else None

    def linked(self, localpart):
        return bool(self.run("SELECT 1 FROM apple WHERE localpart = ? AND state != 'pending'", localpart))

    def begin(self, sub, localpart, password):
        self.run("INSERT INTO apple VALUES(?, ?, 'pending', ?, ?) ON CONFLICT(sub) DO UPDATE SET "
                 "localpart = excluded.localpart, password = excluded.password WHERE state = 'pending'",
                 sub, localpart, password, int(time.time()))

    def finish(self, sub, localpart):
        self.run("UPDATE apple SET state = 'linked', localpart = ?, password = NULL WHERE sub = ?", localpart, sub)

    def link(self, sub, localpart):
        """已经绑过（哪一头都算）返回 False，不覆盖。"""
        try:
            self.run("INSERT INTO apple VALUES(?, ?, 'linked', NULL, ?)", sub, localpart, int(time.time()))
        except sqlite3.IntegrityError:
            return False
        return True

    def mark(self, sub, state):
        self.run("UPDATE apple SET state = ? WHERE sub = ?", state, sub)

    def forget(self, sub):
        self.run("DELETE FROM apple WHERE sub = ?", sub)


class Session:
    def __init__(self, sub, email, code, now):
        self.sub, self.email, self.code, self.created = sub, email, code, now
        self.uiaa = None  # 注册填到一半（等邀请码）的会话
        self.proof = None  # 验证过的邮箱 (sid, client_secret)


class Vouched:
    """苹果担保过的邮箱：tuwunel 的验证信到了，client_secret 和邮箱都对得上就收下 token，不发信。"""

    def __init__(self):
        self.waiting, self.lock = {}, threading.Lock()

    def expect(self, secret, email):
        with self.lock:
            self.waiting[secret] = [email.lower(), None]

    def take(self, recipient, sid, secret, token):
        with self.lock:
            entry = self.waiting.get(secret)
            if entry is None or entry[0] != recipient.lower():
                return False
            entry[1] = (sid, token)
            return True

    def collect(self, secret):
        with self.lock:
            return self.waiting.pop(secret, [None, None])[1]


class Apple:
    def __init__(self, server, apple_id, homeserver, jwt_secret, accounts, vouched, validate, clock=time.monotonic):
        if len(jwt_secret) < 32:
            raise ValueError("JWT 密钥太短")
        self.server, self.apple_id, self.hs, self.secret = server, apple_id, homeserver, jwt_secret.encode()
        self.accounts, self.vouched, self.validate, self.clock = accounts, vouched, validate, clock
        self.challenges, self.sessions, self.lock = {}, {}, threading.Lock()
        self.busy = {}  # sub → 锁：同一个苹果账号的操作一个一个来

    # ---------- HTTP 入口：返回 (状态码, 回应) ----------

    def get(self, path, token, ip):
        if path == "/_beam/apple":
            return 200, {"client_id": self.apple_id.client_id, "server": self.server}
        if path == "/_beam/apple/link":
            return self._answer(lambda: {"linked": self.accounts.linked(self._whoami(token, ip))})
        return 404, {"errcode": "M_UNRECOGNIZED", "error": "Not found"}

    def post(self, path, body, ip):
        actions = {"challenge": self._challenge, "session": self._session, "login": self._login, "register": self._register,
                   "link": self._link, "password": self._password, "deactivate": self._deactivate}
        action = actions.get(path.removeprefix("/_beam/apple/"))
        if action is None:
            return 404, {"errcode": "M_UNRECOGNIZED", "error": "Not found"}
        return self._answer(lambda: action(body, ip))

    def _answer(self, action):
        try:
            return 200, action()
        except Refused as err:
            return err.status, err.body
        except OSError:
            return 502, {"errcode": "M_UNKNOWN", "error": "Service unavailable"}

    # ---------- 确认是谁 ----------

    def _challenge(self, body, ip):
        value, now = secrets.token_urlsafe(32), self.clock()
        with self.lock:
            self._drop_old(self.challenges, lambda expires: expires <= now)
            self.challenges[value] = now + CHALLENGE_LIFETIME
        return {"challenge": value}

    def _session(self, body, ip):
        with self.lock:
            expires = self.challenges.pop(self._text(body, "challenge"), 0)
        if expires <= self.clock():
            raise expired()
        claims = self.apple_id.verify(self._text(body, "identity_token"))
        expected = nonce_for(self.server, body["challenge"])
        if not hmac.compare_digest(str(claims.get("nonce", "")).encode(), expected.encode()):
            raise Refused(403, "M_FORBIDDEN", "Apple identity token was not issued for this sign-in")
        email = claims.get("email") if str(claims.get("email_verified", "")).lower() == "true" else None
        session = Session(claims["sub"], email, self._text(body, "authorization_code", None), self.clock())
        value = secrets.token_urlsafe(32)
        with self._alone(session.sub):
            localpart = self._settle(session.sub, ip)
        with self.lock:
            self._drop_old(self.sessions, lambda s: s.created <= self.clock() - SESSION_LIFETIME)
            self.sessions[value] = session
        return {"session": value, "user_id": self._user_id(localpart), "email": email}

    def _settle(self, sub, ip):
        """这个苹果账号绑着谁，没有是 None。上次注册、注销到一半断了的，在这里收尾。"""
        entry = self.accounts.get(sub)
        if entry is None:
            return None
        localpart, state, password = entry
        if state == "pending":
            # 号建成了没有：拿那次的随机密码登一下。登得上就是我们建的，不会认领别人的账号。
            status, reply = self.hs("POST", CLIENT + "/login", {
                "type": "m.login.password", "identifier": {"type": "m.id.user", "user": localpart}, "password": password}, ip=ip)
            if status == 200:
                self._logout(reply["access_token"], ip)
                self.accounts.finish(sub, localpart)
                return localpart
            if status != 403:
                self._pass_on(status, reply)
            return None  # 没建成；记录留着，下次注册会盖掉
        if state == "deleting":
            try:
                with self._acting_as(localpart, ip):
                    self.accounts.mark(sub, "linked")
            except Refused as err:
                if err.body["errcode"] != "M_USER_DEACTIVATED":
                    raise
                self.accounts.forget(sub)
                return None
        return localpart

    # ---------- 登录、注册、绑定 ----------

    def _login(self, body, ip):
        session = self._find(body)
        device_id, name = self._text(body, "device_id", None), self._text(body, "device_name", None)
        with self._alone(session.sub):
            return self._jwt_login(self._localpart(session), ip, device_id, name)

    def _register(self, body, ip):
        session = self._find(body)
        username, invite = self._text(body, "username").lower(), (self._text(body, "invite", None) or "").strip()
        with self._alone(session.sub):
            done = self._settle(session.sub, ip)
            if done:  # 上次其实注册好了，只是回应丢了
                return {"user_id": self._user_id(done)}
            password = secrets.token_urlsafe(32)
            self.accounts.begin(session.sub, username, password)
            account = {"username": username, "password": password, "inhibit_login": True}
            reply = self._walk(session, account, invite, ip)
            localpart = str(reply.get("user_id", "")).removeprefix("@").split(":")[0] or username
            self.accounts.finish(session.sub, localpart)
            return {"user_id": self._user_id(localpart)}

    def _walk(self, session, account, invite, ip):
        """照服务器的注册流程走完，返回最后那次 200 的回应。"""
        auth, sent = ({"session": session.uiaa} if session.uiaa else None), None
        for _ in range(8):
            status, reply = self.hs("POST", CLIENT + "/register", {**account, **({"auth": auth} if auth else {})}, ip=ip)
            if status == 200:
                return reply
            if status == 403 and reply.get("errcode") == "M_FORBIDDEN" and session.uiaa and sent is None:
                # 上次的会话不在了（tuwunel 重启、太久），邮箱证明绑在它上面，一起重来。
                session.uiaa = session.proof = auth = None
                continue
            if status != 401 or "flows" not in reply:
                self._pass_on(status, reply)
            session.uiaa = reply.get("session")
            completed = set(reply.get("completed", []))
            if reply.get("errcode"):
                if sent == EMAIL or (sent == INVITE and session.proof and EMAIL not in completed):
                    session.uiaa = session.proof = None
                    raise expired()
                if sent == INVITE:
                    raise Refused(400, "IO.AWE0.BEAM_INVITE_WRONG", "Invite code was not accepted")
                self._pass_on(403, reply)
            stages = next((f["stages"] for f in reply["flows"] if set(f["stages"]) <= {EMAIL, INVITE, DUMMY}), None)
            if stages is None:
                raise Refused(403, "M_FORBIDDEN", "Registration is not available")
            left = [stage for stage in stages if stage not in completed]
            sent = EMAIL if EMAIL in left else left[0]
            auth = {"type": sent, "session": session.uiaa}
            if sent == EMAIL:
                session.proof = session.proof or self._prove_email(session, ip)
                auth["threepid_creds"] = {"sid": session.proof[0], "client_secret": session.proof[1]}
            elif sent == INVITE:
                if not invite:
                    raise Refused(400, "IO.AWE0.BEAM_INVITE_REQUIRED", "Invite code required")
                auth["token"] = invite
        raise Refused(502, "M_UNKNOWN", "Registration did not finish")

    def _prove_email(self, session, ip):
        if not session.email:
            raise Refused(400, "IO.AWE0.BEAM_APPLE_NO_EMAIL", "Apple did not share a verified email address")
        secret = secrets.token_urlsafe(32)
        self.vouched.expect(secret, session.email)
        try:
            status, reply = self.hs("POST", CLIENT + "/register/email/requestToken",
                                    {"client_secret": secret, "email": session.email, "send_attempt": 1}, ip=ip)
        finally:
            taken = self.vouched.collect(secret)
        if status != 200:
            self._pass_on(status, reply)
        if taken is None or not self.validate(taken[0], secret, taken[1], ip):
            raise Refused(502, "M_UNKNOWN", "Could not confirm the email address")
        return taken[0], secret

    def _link(self, body, ip):
        session = self._find(body, recent=True)
        status, reply = self.hs("POST", CLIENT + "/login", {
            "type": "m.login.password", "identifier": {"type": "m.id.user", "user": self._text(body, "username")},
            "password": self._text(body, "password")}, ip=ip)
        if status != 200:
            self._pass_on(status, reply)
        self._logout(reply["access_token"], ip)
        localpart = self._local(reply.get("user_id"))
        with self._alone(session.sub):
            current = self._settle(session.sub, ip)
            if current != localpart:
                if current is None:
                    self.accounts.run("DELETE FROM apple WHERE sub = ? AND state = 'pending'", session.sub)
                if current is not None or not self.accounts.link(session.sub, localpart):
                    raise Refused(409, "IO.AWE0.BEAM_APPLE_LINKED", "Already linked to another account")
        return {"user_id": self._user_id(localpart)}

    # ---------- 用苹果确认是本人 ----------

    def _password(self, body, ip):
        session, new = self._find(body, recent=True), self._text(body, "new_password")
        if len(new) < 8:
            raise Refused(400, "M_WEAK_PASSWORD", "Password is too short")
        with self._alone(session.sub):
            localpart = self._localpart(session)
            with self._acting_as(localpart, ip) as token:
                status, reply = self.hs("POST", CLIENT + "/account/password", {
                    "new_password": new, "logout_devices": False,
                    "auth": {"type": JWT, "token": self._jwt(localpart)}}, token, ip)
                if status != 200:
                    self._pass_on(status, reply)
        return {}

    def _deactivate(self, body, ip):
        session, erase = self._find(body, recent=True), body.get("erase") is True
        with self._alone(session.sub):
            localpart = self._localpart(session)
            refresh = self._refresh_token(session)
            with self._acting_as(localpart, ip) as token:
                # 先记下：注销成了但回应丢了，下次来能认出来，不会把人挡在外面。
                self.accounts.mark(session.sub, "deleting")
                status, reply = self.hs("POST", CLIENT + "/account/deactivate", {
                    "erase": erase, "auth": {"type": JWT, "token": self._jwt(localpart)}}, token, ip)
                if status != 200:
                    self.accounts.mark(session.sub, "linked")
                    self._pass_on(status, reply)
            self.accounts.forget(session.sub)
        # 账号已经没了，撤销成不成都算注销成功；没撤销掉 App 会教人自己去苹果账号里移除。
        revoked = False
        if refresh:
            with contextlib.suppress(OSError):
                self.apple_id.revoke(refresh)
                revoked = True
        return {"revoked": revoked}

    def _refresh_token(self, session):
        code, session.code = session.code, None  # 只能用一次
        if not code or not self.apple_id.key:
            return None
        try:
            return self.apple_id.exchange(code, session.sub)
        except (OSError, ValueError, KeyError, Refused):
            return None

    # ---------- 小工具 ----------

    def _text(self, body, key, *default):
        value = body.get(key)
        if value in (None, "") and default:
            return None
        if not isinstance(value, str) or not value:
            raise Refused(400, "M_BAD_JSON", f"Expected {key}")
        return value

    def _find(self, body, recent=False):
        with self.lock:
            session = self.sessions.get(self._text(body, "session"))
        if session is None or session.created <= self.clock() - (RECENT if recent else SESSION_LIFETIME):
            raise expired()
        return session

    def _localpart(self, session):
        entry = self.accounts.get(session.sub)
        if entry is None or entry[1] == "pending":
            raise Refused(404, "IO.AWE0.BEAM_APPLE_UNLINKED", "No account for this Apple Account")
        return entry[0]

    def _user_id(self, localpart):
        return f"@{localpart}:{self.server}" if localpart else None

    def _local(self, user_id):
        match = re.fullmatch(r"@([^:]+):(.+)", str(user_id))
        if not match or match[2] != self.server:
            raise Refused(502, "M_UNKNOWN", "Unexpected user ID")
        return match[1]

    def _whoami(self, token, ip):
        status, reply = self.hs("GET", CLIENT + "/account/whoami", token=token, ip=ip)
        if status != 200:
            self._pass_on(status, reply)
        return self._local(reply.get("user_id"))

    def _pass_on(self, status, reply):
        if status < 400 or "errcode" not in reply:
            raise Refused(502, "M_UNKNOWN", "Homeserver unavailable")
        extra = {k: reply[k] for k in ("retry_after_ms", "soft_logout") if k in reply}
        raise Refused(status, reply["errcode"], str(reply.get("error", "")), **extra)

    def _jwt(self, localpart):
        """给 tuwunel 看的一分钟通行证（HS256），[global.jwt] 里要求核对 iss、aud、exp。"""
        import jwt
        now = int(time.time())
        return jwt.encode({"sub": localpart, "iss": "beam-apple", "aud": self.server, "iat": now, "exp": now + 60},
                          self.secret, algorithm="HS256")

    def _jwt_login(self, localpart, ip, device_id=None, name=None):
        body = {"type": JWT, "token": self._jwt(localpart)}
        if device_id:
            body["device_id"] = device_id
        if name:
            body["initial_device_display_name"] = name
        status, reply = self.hs("POST", CLIENT + "/login", body, ip=ip)
        if status != 200:
            self._pass_on(status, reply)
        return reply

    @contextlib.contextmanager
    def _acting_as(self, localpart, ip):
        token = self._jwt_login(localpart, ip, name="Beam")["access_token"]
        try:
            yield token
        finally:
            self._logout(token, ip)

    def _logout(self, token, ip):
        with contextlib.suppress(OSError):
            self.hs("POST", CLIENT + "/logout", {}, token, ip)

    @contextlib.contextmanager
    def _alone(self, sub):
        with self.lock:
            entry = self.busy.setdefault(sub, [threading.Lock(), 0])
            entry[1] += 1
        try:
            with entry[0]:
                yield
        finally:
            with self.lock:
                entry[1] -= 1
                if not entry[1]:
                    del self.busy[sub]

    def _drop_old(self, entries, is_old):
        for key in [k for k, v in entries.items() if is_old(v)]:
            del entries[key]
        # 有人猛刷也不会把内存吃光：满了先丢最早的。
        while len(entries) >= MAX_ENTRIES:
            del entries[next(iter(entries))]
