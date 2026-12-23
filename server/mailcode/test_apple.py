"""apple.py 的单元测试：断在半路的情况（真的 tuwunel 走一遍由 server/tests/run.sh 测）。"""
import os
import tempfile
import unittest

import apple
from apple import CLIENT, Accounts, Apple, Vouched, nonce_for


class FakeAppleID:
    client_id, key = "io.awe0.beam", ("T", "K", "P")

    def __init__(self):
        self.revoked, self.revoke_fails = [], False

    def verify(self, token):
        sub, challenge = token.split("|")
        return {"sub": sub, "nonce": nonce_for("beam.test", challenge), "email": f"{sub}@example.com", "email_verified": True}

    def exchange(self, code, sub):
        return "refresh:" + sub

    def revoke(self, token):
        if self.revoke_fails:
            raise OSError("apple is down")
        self.revoked.append(token)


class FakeHomeserver:
    """只有这里用得到的几个接口；drop 里的路径照做，但回应丢了。"""

    def __init__(self):
        self.users, self.gone, self.drop, self.calls = {}, set(), set(), []

    def __call__(self, method, path, body=None, token=None, ip=None):
        self.calls.append(path)
        reply = self.answer(path.removeprefix(CLIENT), body or {}, token)
        if path.removeprefix(CLIENT) in self.drop:
            raise OSError("reply lost")
        return reply

    def answer(self, path, body, token):
        if path == "/register":
            if body["username"] in self.users:
                return 400, {"errcode": "M_USER_IN_USE", "error": ""}
            if "auth" not in body:
                return 401, {"flows": [{"stages": ["m.login.dummy"]}], "session": "S"}
            self.users[body["username"]] = body["password"]
            return 200, {"user_id": f"@{body['username']}:beam.test"}
        if path == "/login":
            if body["type"] == "m.login.password":
                name = body["identifier"]["user"]
                if name in self.gone or self.users.get(name) != body["password"]:
                    return 403, {"errcode": "M_FORBIDDEN", "error": ""}
            else:
                name = body["token"]
                if name in self.gone:
                    return 403, {"errcode": "M_USER_DEACTIVATED", "error": ""}
            return 200, {"access_token": "t-" + name, "user_id": f"@{name}:beam.test"}
        if path == "/account/deactivate":
            self.gone.add(token.removeprefix("t-"))
        return 200, {}


class Interrupted(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.hs, self.apple_id, self.now = FakeHomeserver(), FakeAppleID(), 0
        self.start()

    def start(self):
        """起一个新的服务，绑定从磁盘读：等于重启。"""
        self.accounts = Accounts(os.path.join(self.dir.name, "apple.db"))
        self.addCleanup(self.accounts.db.close)
        self.apple = Apple("beam.test", self.apple_id, self.hs, "k" * 40, self.accounts, Vouched(), None, clock=lambda: self.now)
        self.apple._jwt = lambda localpart: localpart

    def post(self, action, **body):
        return self.apple.post("/_beam/apple/" + action, body, "203.0.113.1")

    def confirm(self, sub="lin"):
        challenge = self.post("challenge")[1]["challenge"]
        status, reply = self.post("session", challenge=challenge, identity_token=f"{sub}|{challenge}", authorization_code="c")
        self.assertEqual(status, 200, reply)
        return reply

    def test_account_created_but_reply_lost(self):
        self.hs.drop = {"/register"}
        self.hs.users = {}
        # 第一轮（还没 auth）就丢：什么都没建。
        session = self.confirm()["session"]
        self.assertEqual(self.post("register", session=session, username="lin")[0], 502)
        self.assertEqual(self.hs.users, {})

        # 建好了、回应丢了，服务还重启了：下次用苹果确认，认得出是自己建的那个。
        self.hs.drop = set()
        answer = self.hs.answer

        def lose_last(path, body, token):
            reply = answer(path, body, token)
            if path == "/register" and reply[0] == 200:
                raise OSError("reply lost")
            return reply
        self.hs.answer = lose_last
        self.assertEqual(self.post("register", session=session, username="lin")[0], 502)
        self.assertIn("lin", self.hs.users)
        self.hs.answer = answer
        self.start()
        self.assertEqual(self.confirm()["user_id"], "@lin:beam.test")
        self.assertIsNone(self.accounts.get("lin")[2], "随机密码用完要清掉")

    def test_unfinished_registration_never_claims_someone_elses_name(self):
        self.hs.users["mia"] = "mias-own-password"
        session = self.confirm()["session"]
        self.assertEqual(self.post("register", session=session, username="mia")[1]["errcode"], "M_USER_IN_USE")
        self.assertIsNone(self.confirm()["user_id"])
        self.assertFalse(self.accounts.linked("mia"))
        self.assertEqual(self.post("register", session=session, username="lin")[0], 200)

    def test_recovery_waits_when_the_homeserver_is_down(self):
        self.accounts.begin("lin", "lin", "random")
        self.hs.users["lin"] = "random"
        self.hs.drop = {"/login"}
        challenge = self.post("challenge")[1]["challenge"]
        self.assertEqual(self.post("session", challenge=challenge, identity_token=f"lin|{challenge}")[0], 502)
        self.hs.drop = set()
        self.assertEqual(self.confirm()["user_id"], "@lin:beam.test")

    def test_deactivated_but_reply_lost(self):
        self.accounts.link("lin", "lin")
        session = self.confirm()["session"]
        self.hs.drop = {"/account/deactivate"}
        self.assertEqual(self.post("deactivate", session=session)[0], 502)
        self.assertIn("lin", self.hs.gone)
        self.hs.drop = set()
        self.start()
        self.assertIsNone(self.confirm()["user_id"], "注销过的能重新注册")

    def test_deactivation_that_never_happened_keeps_the_account(self):
        self.accounts.link("lin", "lin")
        self.accounts.mark("lin", "deleting")
        self.assertEqual(self.confirm()["user_id"], "@lin:beam.test")
        self.assertEqual(self.accounts.get("lin")[1], "linked")

    def test_admin_deactivation_does_not_free_the_link(self):
        self.accounts.link("lin", "lin")
        self.hs.gone.add("lin")
        reply = self.confirm()
        self.assertEqual(reply["user_id"], "@lin:beam.test")
        self.assertEqual(self.post("login", session=reply["session"])[1]["errcode"], "M_USER_DEACTIVATED")
        self.assertEqual(self.post("register", session=reply["session"], username="new")[1], {"user_id": "@lin:beam.test"})

    def test_apple_being_down_does_not_stop_deactivation(self):
        self.accounts.link("lin", "lin")
        self.apple_id.revoke_fails = True
        self.assertEqual(self.post("deactivate", session=self.confirm()["session"]), (200, {"revoked": False}))
        self.assertIn("lin", self.hs.gone)

    def test_sensitive_actions_need_a_fresh_confirmation(self):
        self.accounts.link("lin", "lin")
        session = self.confirm()["session"]
        self.now = apple.RECENT + 1
        for action, body in {"password": {"new_password": "long-enough"}, "deactivate": {}, "link": {"username": "lin", "password": "x"}}.items():
            self.assertEqual(self.post(action, session=session, **body)[1]["errcode"], "IO.AWE0.BEAM_APPLE_EXPIRED", action)
        self.assertEqual(self.post("login", session=session)[0], 200)
        self.now = apple.SESSION_LIFETIME + 1
        self.assertEqual(self.post("login", session=session)[1]["errcode"], "IO.AWE0.BEAM_APPLE_EXPIRED")

    def test_bad_input(self):
        for body in ({}, {"challenge": 1}, {"challenge": "x"}):
            self.assertEqual(self.apple.post("/_beam/apple/session", body, "")[0], 400)
        self.assertEqual(self.post("nope")[0], 404)


class Mail(unittest.TestCase):
    def test_only_the_matching_address_and_secret_are_vouched_for(self):
        vouched = Vouched()
        vouched.expect("s1", "Lin@example.com")
        self.assertFalse(vouched.take("lin@example.com", "sid", "s2", "t"))
        self.assertFalse(vouched.take("mia@example.com", "sid", "s1", "t"))
        self.assertTrue(vouched.take("lin@example.com", "sid", "s1", "t"))
        self.assertEqual(vouched.collect("s1"), ("sid", "t"))
        self.assertFalse(vouched.take("lin@example.com", "sid", "s1", "t"))


if __name__ == "__main__":
    unittest.main()
