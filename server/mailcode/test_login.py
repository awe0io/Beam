"""login.py 的单元测试（不联网）。真的 tuwunel 走一遍由 server/tests/run.sh 测。"""
import json
import os
import tempfile
import unittest

from homeserver import CLIENT
from login import LOOKUP, EmailLogin, People

USER = "@lin:beam.test"


class FakeHomeserver:
    def __init__(self):
        self.calls, self.emails, self.password = [], {"lin@example.com": 1}, "right"
        self.lookup = 200, {"user_id": USER}
        self.lost = 0  # 解绑丢几次

    def __call__(self, method, path, body=None, token=None, ip=None):
        self.calls.append((path, body, token, ip))
        if path.startswith(LOOKUP):
            return self.lookup
        path = path.removeprefix(CLIENT)
        if path == "/login":
            if body["password"] != self.password:
                return 403, {"errcode": "M_FORBIDDEN", "error": "no"}
            return 200, {"access_token": "t", "user_id": body["identifier"]["user"], "device_id": body.get("device_id", "D")}
        if path == "/account/whoami":
            return (200, {"user_id": USER}) if token == "t" else (401, {"errcode": "M_UNKNOWN_TOKEN", "error": ""})
        if path == "/account/3pid":
            return 200, {"threepids": [{"medium": "email", "address": a, "added_at": t} for a, t in self.emails.items()]}
        if path == "/account/3pid/add":
            if body["auth"]["password"] != self.password:
                return 401, {"flows": [], "errcode": "M_FORBIDDEN", "error": ""}
            self.emails["new@example.com"] = 9
            return 200, {}
        if path == "/account/3pid/delete":
            if self.lost:
                self.lost -= 1
                raise OSError("lost")
            self.emails.pop(body["address"])
            return 200, {}
        raise AssertionError(path)


class Login(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.token = os.path.join(self.dir.name, "token")
        with open(self.token, "w", encoding="utf-8") as file:
            file.write("admin-token\n")
        self.hs, self.logs = FakeHomeserver(), []
        self.login = EmailLogin(self.hs, People(self.hs, self.token, self.logs.append), self.logs.append)

    def post(self, action, token="", **body):
        return self.login.post("/_beam/email/" + action, body, token, "203.0.113.5")

    def test_login_passes_the_users_address_and_device(self):
        status, reply = self.post("login", email=" Lin+a@example.com ", password="right", device_id="PHONE")
        self.assertEqual((status, reply["device_id"]), (200, "PHONE"))
        self.assertEqual(self.hs.calls[0], (LOOKUP + "Lin%2Ba%40example.com", None, "admin-token", "203.0.113.5"))
        self.assertEqual(self.hs.calls[1][1]["identifier"]["user"], USER)
        self.assertEqual(self.hs.calls[1][3], "203.0.113.5")

    def test_wrong_password_and_unknown_address_look_the_same(self):
        wrong = self.post("login", email="lin@example.com", password="nope")
        self.hs.lookup = 404, {"errcode": "M_NOT_FOUND"}
        unknown = self.post("login", email="who@example.com", password="nope")
        self.assertEqual([(s, r["errcode"]) for s, r in (wrong, unknown)], [(403, "M_FORBIDDEN")] * 2)

    def test_dead_lookup_token_is_not_no_such_account(self):
        for bad in ((401, {"errcode": "M_UNKNOWN_TOKEN"}), (403, {"errcode": "M_FORBIDDEN"}), (200, {}), (500, {})):
            self.hs.lookup = bad
            self.assertEqual(self.post("login", email="lin@example.com", password="right")[0], 502)
        self.assertFalse(self.login.ready())
        self.assertNotIn("lin@", json.dumps(self.logs))
        self.hs.lookup = 404, {"errcode": "M_NOT_FOUND"}
        self.assertTrue(self.login.ready())
        os.remove(self.token)
        self.assertFalse(self.login.ready())

    def test_bad_input(self):
        for body in ({}, {"email": "a"}, {"email": 1, "password": "x"}, {"email": "a", "password": "x", "device_id": 5}):
            self.assertEqual(self.post("login", **body)[0], 400)
        self.assertEqual(self.post("other")[0], 404)

    def test_change_replaces_the_old_address(self):
        change = {"password": "right", "sid": "s", "client_secret": "c"}
        self.hs.emails["older@example.com"] = 0
        self.hs.lost = 2
        self.assertEqual(self.post("change", "t", **change), (200, {"email": "new@example.com"}))
        self.assertEqual(list(self.hs.emails), ["new@example.com"])

    def test_change_needs_token_and_password(self):
        change = {"sid": "s", "client_secret": "c"}
        self.assertEqual(self.post("change", "stolen", password="right", **change)[0], 401)
        self.assertEqual(self.post("change", "t", password="nope", **change)[1]["errcode"], "M_FORBIDDEN")
        self.assertEqual(self.post("change", "t", **change)[0], 400)
        self.assertEqual(list(self.hs.emails), ["lin@example.com"])

    def test_change_says_so_when_the_old_address_stays(self):
        self.hs.lost = 9
        self.assertEqual(self.post("change", "t", password="right", sid="s", client_secret="c")[0], 502)


if __name__ == "__main__":
    unittest.main()
