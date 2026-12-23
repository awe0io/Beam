"""账户 ID（beam-mailcode 的一部分，配了 BEAM_USERNAMES_DATABASE 才开）。

Matrix 自己的 ID 建好就不能改，所以注册时由 App 随机起（b 加 7 位数字），别人找人用的“账户 ID”在这里登记：账户 ID → 账号。
没登记过的人，账户 ID 就是 Matrix ID 里那一段。规矩和原因见 docs/ACCOUNT_ID.md。

接口都要带 Matrix 令牌（开着时 GET /_beam/email 多一个 "usernames": true，App 据此决定走不走这套）：
   GET  /_beam/username         → {"username", "next_change"}：next_change 是下次能改的时间（毫秒），现在就能改是 null
   POST /_beam/username         {username, check?} → 同上：改账户 ID；check 为 true 只问行不行，不真改
   POST /_beam/username/find    {username} → {"user_id"}，没有是 404。只认现在的账户 ID，改掉的旧名字找不到人
   POST /_beam/username/names   {user_ids}（最多 50 个）→ {"names": {Matrix ID: 账户 ID}}：只回登记过的；
                                值是 null 表示这个 Matrix ID 里那一段是别人的账户 ID，App 显示完整 ID

出错的 errcode：M_USER_IN_USE（有人用着、用过）、M_INVALID_USERNAME（不合规矩、保留的）、
IO.AWE0.BEAM_USERNAME_TOO_SOON（一年一次，带 next_change）。查不了账号（管理员令牌失效、tuwunel 不在）是 502，不说成没有这个人。
"""
import re
import sqlite3
import threading
import time
import urllib.parse

from homeserver import Refused, answer, ask, text

ACCOUNTS = "/_synapse/admin/v2/users/"
YEAR = 365 * 86400 * 1000
MAX_IDS = 50
# App 注册时起的 Matrix ID。账户 ID 不能长这样，Matrix ID 又只能长这样（tuwunel 的 forbidden_usernames），两边就撞不上。
ACCOUNT_ID = re.compile(r"b[0-9]{7}")
SHAPE = re.compile(r"[a-z][a-z0-9]*(_[a-z0-9]+)*")
# 会被当成官方的：整个是，或者下划线隔开的一段是。
OFFICIAL = {"admin", "administrator", "awe0", "beam", "moderator", "official", "root", "staff", "support", "system"}
# 只是整个不能用。
RESERVED = {"abuse", "anonymous", "contact", "deleted", "everyone", "feedback", "legal", "login", "matrix", "noreply",
            "notice", "notifications", "postmaster", "privacy", "register", "security", "server", "service", "settings",
            "signin", "signup", "terms", "tuwunel", "unknown", "username", "webmaster"}


def allowed(name):
    if not 5 <= len(name) <= 20 or not SHAPE.fullmatch(name) or ACCOUNT_ID.fullmatch(name):
        return False
    parts = {name, *name.split("_")}
    parts |= {part.rstrip("0123456789") for part in parts}
    return not parts & OFFICIAL and not {name, name.rstrip("0123456789")} & RESERVED


class Names:
    """谁登记过哪些账户 ID：一个名字一行，只加不删，别人就拿不到旧名字。每个账号最新的一行是现在的。
    注销了的账号 localpart 清成 NULL：名字还占着，但不再记着是谁的。"""

    def __init__(self, path):
        self.db = sqlite3.connect(path, check_same_thread=False, isolation_level=None)
        self.lock = threading.Lock()
        self.db.execute("CREATE TABLE IF NOT EXISTS names(name TEXT PRIMARY KEY, localpart TEXT, since INTEGER NOT NULL)")
        self.db.execute("CREATE INDEX IF NOT EXISTS by_account ON names(localpart, since)")

    def _current(self, localpart):
        return self.db.execute("SELECT name, since FROM names WHERE localpart = ? ORDER BY since DESC LIMIT 1", (localpart,)).fetchone()

    def current(self, localpart):
        """(现在的账户 ID, 什么时候改的)，没登记过是 None。"""
        with self.lock:
            return self._current(localpart)

    def owner(self, name):
        """(登记过没有, 是谁的)。"""
        with self.lock:
            row = self.db.execute("SELECT localpart FROM names WHERE name = ?", (name,)).fetchone()
        return row is not None, row and row[0]

    def take(self, name, localpart, now):
        """登记。没到时间、被别人占了抛 Refused：和写入在同一把锁里，同时来的两个只成一个。"""
        with self.lock:
            check_time(self._current(localpart), now)
            row = self.db.execute("SELECT localpart FROM names WHERE name = ?", (name,)).fetchone()
            if row and row[0] != localpart:
                raise in_use()
            self.db.execute("INSERT INTO names VALUES(?, ?, ?) ON CONFLICT(name) DO UPDATE SET since = excluded.since", (name, localpart, now))

    def accounts(self):
        with self.lock:
            return [row[0] for row in self.db.execute("SELECT DISTINCT localpart FROM names WHERE localpart IS NOT NULL")]

    def forget(self, localpart):
        with self.lock:
            self.db.execute("UPDATE names SET localpart = NULL WHERE localpart = ?", (localpart,))


def in_use():
    return Refused(400, "M_USER_IN_USE", "Username is taken")


def check_time(current, now):
    if current and now < current[1] + YEAR:
        raise Refused(403, "IO.AWE0.BEAM_USERNAME_TOO_SOON", "Username was changed less than a year ago", next_change=current[1] + YEAR)


class Usernames:
    def __init__(self, homeserver, people, names, log=lambda text: None, clock=time.time):
        self.hs, self.people, self.names, self.log, self.clock = homeserver, people, names, log, clock

    def get(self, path, token, ip):
        if path != "/_beam/username":
            return 404, {"errcode": "M_UNRECOGNIZED", "error": "Not found"}
        return answer(lambda: self._state(self._whoami(token, ip)[0]))

    def post(self, path, body, token, ip):
        action = {"/_beam/username": self._change, "/_beam/username/find": self._find, "/_beam/username/names": self._names}.get(path)
        if action is None:
            return 404, {"errcode": "M_UNRECOGNIZED", "error": "Not found"}
        return answer(lambda: action(body, *self._whoami(token, ip), ip))

    def _state(self, localpart):
        current = self.names.current(localpart)
        if current is None:
            return {"username": self._shown(localpart), "next_change": None}
        ready = current[1] + YEAR
        return {"username": current[0], "next_change": ready if self._now() < ready else None}

    def _change(self, body, localpart, server, ip):
        name = clean(text(body, "username"))
        state = self._state(localpart)
        if name == state["username"]:  # 上次的回应丢了又来一遍，或者没改：不算一次
            return state
        now = self._now()
        check_time(self.names.current(localpart), now)
        taken, owner = self.names.owner(name)
        # 换回自己用过的（包括 Matrix ID 里那一段）不看规矩：老用户的 lin 只有 3 位。
        mine = owner == localpart if taken else name == localpart
        if not mine:
            if not allowed(name):
                raise Refused(400, "M_INVALID_USERNAME", "Username is not allowed")
            if taken or self._account(name, server, ip) is not None:
                raise in_use()
        if body.get("check") is not True:
            self.names.take(name, localpart, now)
            self.log("有人改了账户 ID")
        return self._state(localpart)

    def _find(self, body, localpart, server, ip):
        missing = Refused(404, "M_NOT_FOUND", "No such user")
        name = clean(text(body, "username"))
        if not re.fullmatch(r"[a-z0-9._=/+-]{1,200}", name):
            raise missing
        taken, found = self.names.owner(name)
        if not taken:
            found = name
        if found is None:
            raise missing
        current = self.names.current(found)
        if (current[0] if current else found) != name:  # 改过名字，这个是旧的
            raise missing
        if self._account(found, server, ip) is not True:
            raise missing
        return {"user_id": f"@{found}:{server}"}

    def _names(self, body, localpart, server, ip):
        ids = body.get("user_ids")
        if not isinstance(ids, list) or len(ids) > MAX_IDS or not all(isinstance(i, str) for i in ids):
            raise Refused(400, "M_BAD_JSON", f"Expected at most {MAX_IDS} user_ids")
        names = {}
        for user_id in ids:
            other, _, home = user_id.removeprefix("@").partition(":")
            if home != server:
                continue
            current = self.names.current(other)
            shown = current[0] if current else self._shown(other)
            if shown != other:
                names[user_id] = shown
        return {"names": names}

    def _shown(self, localpart):
        """没登记过的人的账户 ID：Matrix ID 里那一段；被别人登记走了就没有。"""
        return None if self.names.owner(localpart)[0] else localpart

    def _whoami(self, token, ip):
        user = ask(self.hs, "GET", "/account/whoami", token=token, ip=ip)["user_id"]
        localpart, _, server = user.removeprefix("@").partition(":")
        return localpart, server

    def _account(self, localpart, server, ip=None):
        """账号在用是 True，注销或停用了是 False，从来没有过是 None；查不了抛 OSError。"""
        path = ACCOUNTS + urllib.parse.quote(f"@{localpart}:{server}", safe="")
        status, reply = self.hs("GET", path, token=self.people.admin_token(), ip=ip)
        if status == 404 and reply.get("errcode") == "M_NOT_FOUND":
            return None
        if status != 200 or "deactivated" not in reply:
            self.log(f"查账号失败：{status} {reply.get('errcode', '')}")
            raise OSError("lookup failed")
        return not reply["deactivated"]

    def _now(self):
        return int(self.clock() * 1000)

    def sweep(self):
        """账号注销了，就不再记着哪些名字是他的（名字还占着，不放给别人）。"""
        _, server = self._whoami(self.people.admin_token(), None)
        for localpart in self.names.accounts():
            if self._account(localpart, server) is False:
                self.names.forget(localpart)
                self.log("清掉一个已注销账号的账户 ID 记录")

    def sweep_forever(self, every=86400):
        while True:
            try:
                self.sweep()
            except (OSError, Refused) as err:
                self.log(f"清理账户 ID 记录没做完：{type(err).__name__}")
            time.sleep(every)


def clean(name):
    return name.strip().removeprefix("@").lower()
