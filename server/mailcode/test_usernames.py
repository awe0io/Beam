"""usernames.py 的单元测试（不联网）。真的 tuwunel 走一遍由 server/tests/run.sh 测。"""
import json
import threading
import unittest
import urllib.error
import urllib.parse
import urllib.request
from http.server import ThreadingHTTPServer

import mailcode
from homeserver import CLIENT
from usernames import ACCOUNTS, YEAR, Names, Usernames, allowed

LIN, KAI, OLD = "b1234567", "b7654321", "lin"


def uid(localpart):
    return f"@{localpart}:beam.test"


class FakePeople:
    def admin_token(self):
        return "admin-token"


class FakeHomeserver:
    def __init__(self):
        self.accounts = {LIN: False, KAI: False, OLD: False, "beam-ops": False}  # 用户 → 注销了没有
        self.broken = None

    def __call__(self, method, path, body=None, token=None, ip=None):
        if path == CLIENT + "/account/whoami":
            user = {"admin-token": "beam-ops"}.get(token, token)
            return (200, {"user_id": uid(user)}) if user in self.accounts else (401, {"errcode": "M_UNKNOWN_TOKEN", "error": ""})
        assert path.startswith(ACCOUNTS) and token == "admin-token", path
        if self.broken:
            return self.broken
        localpart = urllib.parse.unquote(path.removeprefix(ACCOUNTS)).removeprefix("@").split(":")[0]
        if localpart not in self.accounts:
            return 404, {"errcode": "M_NOT_FOUND", "error": ""}
        return 200, {"deactivated": self.accounts[localpart]}


class Base(unittest.TestCase):
    def setUp(self):
        self.hs, self.logs, self.now = FakeHomeserver(), [], 1_800_000_000
        self.names = Names(":memory:")
        self.addCleanup(self.names.db.close)
        self.service = Usernames(self.hs, FakePeople(), self.names, self.logs.append, lambda: self.now)

    def get(self, who):
        return self.service.get("/_beam/username", who, "203.0.113.5")

    def post(self, action, who=KAI, **body):
        return self.service.post("/_beam/username" + action, body, who, "203.0.113.5")

    def change(self, who, name, **more):
        return self.post("", who, username=name, **more)

    def find(self, name):
        status, reply = self.post("/find", username=name)
        return reply["user_id"] if status == 200 else reply["errcode"]

    def refused(self, got, errcode):
        self.assertEqual(got[1].get("errcode"), errcode, got)


class Rules(unittest.TestCase):
    def test_allowed(self):
        for good in ("linda", "lin_da", "a1234", "b12345678", "b123456", "lin_2024", "beamer", "steam", "matrix_fan", "x" * 20):
            self.assertTrue(allowed(good), good)
        for bad in ("lina" * 6, "lin", "Linda", "1linda", "_linda", "linda_", "lin__da", "lin-da", "lin.da", "林林林林林", "linda ",
                    "b1234567", "admin", "admin1", "beam_team", "the_official", "support24", "awe0_io", "security", "matrix"):
            self.assertFalse(allowed(bad), bad)


class Change(Base):
    def test_starts_as_the_account_id(self):
        self.assertEqual(self.get(LIN), (200, {"username": LIN, "next_change": None}))
        self.assertEqual(self.find(LIN), uid(LIN))

    def test_once_a_year(self):
        start = self.now * 1000
        self.assertEqual(self.change(LIN, " @Linda "), (200, {"username": "linda", "next_change": start + YEAR}))
        self.now += 364 * 86400
        too_soon = self.change(LIN, "linda_two")
        self.refused(too_soon, "IO.AWE0.BEAM_USERNAME_TOO_SOON")
        self.assertEqual(too_soon[1]["next_change"], start + YEAR)
        self.assertEqual(self.get(LIN)[1]["username"], "linda")
        self.now += 86400
        self.assertEqual(self.get(LIN)[1]["next_change"], None)
        self.assertEqual(self.change(LIN, "linda_two")[0], 200)

    def test_same_name_again_does_not_count(self):
        first = self.change(LIN, "linda")
        self.now += 86400
        self.assertEqual(self.change(LIN, "linda"), first)
        self.assertEqual(self.change(KAI, KAI), (200, {"username": KAI, "next_change": None}))

    def test_check_does_not_change(self):
        self.assertEqual(self.change(LIN, "linda", check=True), (200, {"username": LIN, "next_change": None}))
        self.refused(self.change(LIN, "admin", check=True), "M_INVALID_USERNAME")
        self.assertEqual(self.get(LIN)[1]["username"], LIN)

    def test_old_name_finds_nobody_and_stays_taken(self):
        self.change(LIN, "linda")
        self.assertEqual((self.find("linda"), self.find(LIN)), (uid(LIN), "M_NOT_FOUND"))
        self.now += 366 * 86400
        self.change(LIN, "linda_two")
        self.assertEqual((self.find("linda"), self.find("linda_two")), ("M_NOT_FOUND", uid(LIN)))
        self.refused(self.change(KAI, "linda"), "M_USER_IN_USE")

    def test_back_to_own_old_name(self):
        self.change(OLD, "linda")
        self.refused(self.change(OLD, OLD), "IO.AWE0.BEAM_USERNAME_TOO_SOON")
        self.now += 366 * 86400
        self.assertEqual(self.change(OLD, OLD)[1]["username"], OLD)  # 3 位，但本来就是自己的
        self.assertEqual((self.find(OLD), self.find("linda")), (uid(OLD), "M_NOT_FOUND"))
        self.now += 366 * 86400
        self.assertEqual(self.change(OLD, "linda")[1]["username"], "linda")

    def test_cannot_take_someone_elses_account_id(self):
        self.hs.accounts["marie"] = False
        self.refused(self.change(LIN, "marie"), "M_USER_IN_USE")
        self.hs.accounts["marie"] = True  # 注销了也不放出来
        self.refused(self.change(LIN, "marie"), "M_USER_IN_USE")

    def test_two_at_once(self):
        results, barrier = [], threading.Barrier(2)
        lookup = self.service._account

        def slow(*args):
            found = lookup(*args)
            barrier.wait(5)
            return found
        self.service._account = slow
        threads = [threading.Thread(target=lambda who=who: results.append(self.change(who, "linda")[0])) for who in (LIN, KAI)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(sorted(results), [200, 400])


class Find(Base):
    def test_unknown_and_odd_input(self):
        for name in ("nobody", "", "a b", "@", "x" * 300, "林"):
            self.assertNotIn("@", self.find(name))
        self.assertEqual(self.post("/find", username=5)[0], 400)

    def test_deactivated(self):
        self.change(LIN, "linda")
        self.hs.accounts[LIN] = True
        self.assertEqual(self.find("linda"), "M_NOT_FOUND")
        self.service.sweep()
        self.assertEqual(self.names.accounts(), [])
        self.assertEqual(self.find("linda"), "M_NOT_FOUND")
        self.refused(self.change(KAI, "linda"), "M_USER_IN_USE")
        self.assertNotIn("linda", json.dumps(self.logs))

    def test_sweep_keeps_the_living(self):
        self.change(LIN, "linda")
        self.hs.broken = 500, {}
        self.assertRaises(OSError, self.service.sweep)
        self.hs.broken = None
        self.service.sweep()
        self.assertEqual(self.find("linda"), uid(LIN))

    def test_dead_admin_token_is_not_no_such_user(self):
        for bad in ((401, {"errcode": "M_UNKNOWN_TOKEN"}), (403, {"errcode": "M_FORBIDDEN"}), (404, {}), (200, {}), (500, {})):
            self.hs.broken = bad
            self.assertEqual(self.post("/find", username=LIN)[0], 502, bad)
            self.assertEqual(self.change(LIN, "linda")[0], 502, bad)

    def test_needs_a_token(self):
        self.assertEqual(self.get("stolen")[0], 401)
        for action in ("", "/find", "/names"):
            self.assertEqual(self.post(action, "stolen", username="linda", user_ids=[])[0], 401)


class Shown(Base):
    def names_of(self, *localparts):
        return self.post("/names", user_ids=[uid(one) for one in localparts])[1]["names"]

    def test_only_changed_ones(self):
        self.change(LIN, "linda")
        self.assertEqual(self.names_of(LIN, KAI), {uid(LIN): "linda"})
        self.assertEqual(self.post("/names", user_ids=["@b1234567:other.test", "junk"])[1], {"names": {}})
        self.assertEqual(self.post("/names", user_ids=["x"] * 51)[0], 400)
        self.assertEqual(self.post("/names", user_ids="x")[0], 400)

    def test_account_id_that_is_someone_elses_username(self):
        self.change(LIN, "marie")
        self.hs.accounts["marie"] = False  # 锁上注册之前，别的客户端还能自己起 Matrix ID
        self.assertEqual(self.find("marie"), uid(LIN))
        self.assertEqual(self.names_of("marie"), {uid("marie"): None})
        self.assertEqual(self.get("marie"), (200, {"username": None, "next_change": None}))


class Http(Base):
    def test_endpoints(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), mailcode.http_handler(mailcode.Codes(None), usernames=self.service))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

        def ask(path, data=None):
            request = urllib.request.Request(f"http://127.0.0.1:{server.server_address[1]}{path}", data, {"Authorization": "Bearer " + LIN})
            try:
                with urllib.request.urlopen(request, timeout=5) as reply:
                    return reply.status, json.load(reply)
            except urllib.error.HTTPError as err:
                return err.code, json.load(err)
        self.assertIs(ask("/_beam/email")[1]["usernames"], True)
        self.assertEqual(ask("/_beam/username", b'{"username":"linda"}')[1]["username"], "linda")
        self.assertEqual(ask("/_beam/username")[1]["username"], "linda")
        self.assertEqual(ask("/_beam/username/find", b'{"username":"linda"}'), (200, {"user_id": uid(LIN)}))
        self.assertEqual(ask("/_beam/username", b"[]")[0], 400)
        self.assertEqual((ask("/_beam/username/other")[0], ask("/_beam/username/other", b"{}")[0]), (404, 404))


if __name__ == "__main__":
    unittest.main()
