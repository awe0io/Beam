"""邮箱登录、换邮箱（beam-mailcode 的一部分，配了 BEAM_LOOKUP_TOKEN_FILE 才开）。

tuwunel 能把邮箱绑在账号上，但 /login 只认用户名。这里替 App 查一下邮箱是谁的，再拿密码去 tuwunel 登录：

   GET  /_beam/email          开着时多一个 "login": true，App 据此显示“邮箱 + 密码”
   POST /_beam/email/login    {email, password, device_id?, initial_device_display_name?} → 和 Matrix 的 /login 回的一样
   POST /_beam/email/change   带 Matrix 令牌 {password, sid, client_secret} → {"email"}：绑上新邮箱（验证码先核对过），
                              再解绑旧的。反代把 tuwunel 自己的 /account/3pid/add、delete 挡在外面：
                              那个 delete 只要令牌、不要密码，偷到令牌的人能把别人登录用的邮箱解绑。

没注册的邮箱和密码不对都回 M_FORBIDDEN。这不是为了藏住“谁注册过”：注册、重置密码的接口按 Matrix 规范本来就会说。
密码只经手、不存、不进日志。查邮箱要管理员令牌（只读一个接口，但 tuwunel 的令牌分不了权限），每次从文件里读，换了不用重启。
"""
import contextlib
import re
import urllib.parse

from homeserver import CLIENT, Refused, answer, ask, pass_on, password_auth, text

LOOKUP = "/_synapse/admin/v1/threepid/email/users/"


class People:
    """邮箱 → 用户 ID。"""

    def __init__(self, homeserver, token_file, log=lambda text: None):
        self.hs, self.token_file, self.log = homeserver, token_file, log

    def admin_token(self):
        with open(self.token_file, encoding="utf-8") as file:
            return file.read().strip()

    def find(self, email, ip=None):
        """没人用是 None；查不了（令牌失效、tuwunel 不在）抛 OSError，不能当成没人用。"""
        status, reply = self.hs("GET", LOOKUP + urllib.parse.quote(email.strip(), safe=""), token=self.admin_token(), ip=ip)
        if status == 404:
            return None
        user = reply.get("user_id")
        if status != 200 or not re.fullmatch(r"@[^:]+:.+", str(user)):
            self.log(f"查邮箱是谁的失败：{status} {reply.get('errcode', '')}")
            raise OSError("lookup failed")
        return user


class EmailLogin:
    def __init__(self, homeserver, people, log=lambda text: None):
        self.hs, self.people, self.log = homeserver, people, log

    def ready(self, ip=None):
        """查邮箱的令牌还能不能用（巡检问）。"""
        try:
            self.people.find("health@check.invalid", ip)
        except OSError:
            return False
        return True

    def post(self, path, body, token, ip):
        action = {"/_beam/email/login": self._login, "/_beam/email/change": self._change}.get(path)
        if action is None:
            return 404, {"errcode": "M_UNRECOGNIZED", "error": "Not found"}
        return answer(lambda: action(body, token, ip))

    def _login(self, body, token, ip):
        email, password = text(body, "email"), text(body, "password")
        user = self.people.find(email, ip)
        if user is None:
            raise Refused(403, "M_FORBIDDEN", "Wrong email or password")
        extra = {key: text(body, key) for key in ("device_id", "initial_device_display_name") if body.get(key)}
        return ask(self.hs, "POST", "/login", {**password_auth(user, password), **extra}, ip=ip)

    def _change(self, body, token, ip):
        proof = {key: text(body, key) for key in ("sid", "client_secret")}
        password = text(body, "password")
        user = ask(self.hs, "GET", "/account/whoami", token=token, ip=ip)["user_id"]
        before = self._emails(token, ip)
        # 密码由 tuwunel 核对（它按账号和 IP 限次数）；对了才用掉验证码那份证明。
        status, reply = self.hs("POST", CLIENT + "/account/3pid/add", {**proof, "auth": password_auth(user, password)}, token, ip)
        if status == 401 and "flows" in reply:
            raise Refused(403, "M_FORBIDDEN", "Wrong password")
        if status != 200:
            pass_on(status, reply)
        after = self._emails(token, ip)
        # 换成原来那个邮箱时 before 和 after 一样，留下最后绑的。
        new = max(after, key=lambda address: (address not in before, after[address]))
        for old in after:
            if old != new:
                self._unbind(old, token, ip)
        return {"email": new}

    def _emails(self, token, ip):
        found = ask(self.hs, "GET", "/account/3pid", token=token, ip=ip).get("threepids", [])
        return {entry["address"]: entry.get("added_at", 0) for entry in found if entry.get("medium") == "email"}

    def _unbind(self, address, token, ip):
        # 新的已经绑上了，旧的没解掉就还能拿它登录、重置密码：多试几次，实在不行要说出来。
        for _ in range(3):
            with contextlib.suppress(OSError):
                if self.hs("POST", CLIENT + "/account/3pid/delete", {"medium": "email", "address": address}, token, ip)[0] == 200:
                    return
        self.log("换邮箱时旧邮箱没解绑掉")
        raise OSError("old address is still bound")
