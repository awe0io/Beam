"""mailcode.py 的单元测试（不联网）：python3 -m unittest，在 server/mailcode 里跑。真的 tuwunel 由 server/tests/run.sh 测。"""
import json
import smtplib
import threading
import unittest
import urllib.error
import urllib.request
from email.message import EmailMessage
from http.server import ThreadingHTTPServer
from unittest import mock

import mailcode
from mailcode import Codes, Limits, Mailer, NotSent, Rejected, Relay, code_mail, parse_link

FROM = "noreply@beam.test"


def tuwunel_mail(sid="s1", secret="c1", token="t1", subject=mailcode.SUBJECT, link=None):
    link = link or f"https://beam.test/_tuwunel/3pid/email/validate?sid={sid}&amp;client_secret={secret}&amp;token={token}"
    m = EmailMessage()
    m["Subject"], m["From"], m["To"] = subject, f"Beam <{FROM}>", "a@example.com"
    m.set_content(f'<html><p><a href="{link}">{link}</a></p></html>', subtype="html", cte="quoted-printable")
    return m.as_bytes()


class Clock:
    now = 1000.0

    def __call__(self):
        return self.now


class Base(unittest.TestCase):
    def setUp(self):
        self.clock, self.sent, self.validated, self.answer = Clock(), [], [], True
        self.codes = Codes(self.validate, self.clock)
        self.relay = Relay(FROM, "Beam <noreply@beam.test>", self.codes, self.sent.append, Limits(clock=self.clock))

    def validate(self, *args):
        self.validated.append(args)
        if isinstance(self.answer, Exception):
            raise self.answer
        return self.answer

    def deliver(self, to="a@example.com", **kw):
        self.relay.handle(FROM, [to], tuwunel_mail(**kw))
        return str(self.sent[-1]["Subject"])[:6]

    def verify(self, code, sid="s1", secret="c1"):
        status, body = self.codes.verify(sid, secret, code, "203.0.113.7")
        return status, body.get("errcode", "")[-7:], body.get("tries_left")


def other(code):
    return f"{(int(code) + 1) % 10 ** 6:06}"


class Verify(Base):
    def test_right_code_validates_once_and_can_be_asked_again(self):
        code = self.deliver()
        self.assertEqual(self.verify(code), (200, "", None))
        self.assertEqual(self.verify(code), (200, "", None))
        self.assertEqual(self.validated, [("s1", "c1", "t1", "203.0.113.7")])

    def test_five_wrong_tries_kill_the_code(self):
        code = self.deliver()
        for left in (4, 3, 2, 1):
            self.assertEqual(self.verify(other(code)), (400, "E_WRONG", left))
        self.assertEqual(self.verify(other(code)), (400, "EXPIRED", None))
        self.assertEqual(self.verify(code), (400, "EXPIRED", None))
        self.assertEqual(self.validated, [])

    def test_parallel_guesses_do_not_get_extra_tries(self):
        code, results = self.deliver(), []
        guesses = [threading.Thread(target=lambda: results.append(self.verify(other(code)))) for _ in range(40)]
        [t.start() for t in guesses]
        [t.join() for t in guesses]
        self.assertEqual(sum(r[1] == "E_WRONG" for r in results), 4)

    def test_expires(self):
        code = self.deliver()
        self.clock.now += mailcode.LIFETIME
        self.assertEqual(self.verify(code), (400, "EXPIRED", None))

    def test_wrong_secret_does_not_burn_tries(self):
        code = self.deliver()
        for _ in range(9):
            self.assertEqual(self.verify(code, secret="nope"), (400, "EXPIRED", None))
        self.assertEqual(self.verify(code)[0], 200)

    def test_resend_replaces_the_old_code(self):
        first, second = self.deliver(), self.deliver(token="t2")
        if first != second:
            self.assertEqual(self.verify(first)[1], "E_WRONG")
        self.assertEqual(self.verify(second)[0], 200)
        self.assertEqual(self.validated[-1][2], "t2")

    def test_late_older_mail_does_not_replace_newer(self):
        older, newer = self.codes.order(), self.codes.order()
        self.codes.add(newer, "s1", "c1", "new", "222222")
        self.codes.add(older, "s1", "c1", "old", "111111")
        self.assertEqual(self.verify("222222")[0], 200)

    def test_upstream_trouble_does_not_burn_the_code(self):
        code = self.deliver()
        self.answer = OSError()
        self.assertEqual(self.verify(code)[0], 502)
        self.answer = None
        self.assertEqual(self.verify(code)[0], 429)
        self.answer = True
        self.assertEqual(self.verify(code)[0], 200)

    def test_upstream_refusal_means_a_new_code_is_needed(self):
        code = self.deliver()
        self.answer = False
        self.assertEqual(self.verify(code), (400, "EXPIRED", None))


class Receive(Base):
    def test_only_accepts_tuwunel_verification_mails(self):
        for kw in ({"subject": "New message in room"}, {"link": "https://evil.test/other?sid=a&client_secret=b&token=c"},
                   {"link": "https://beam.test/_tuwunel/3pid/email/validate?sid=a&sid=b&client_secret=b&token=c"}):
            with self.assertRaises(Rejected):
                self.relay.handle(FROM, ["a@example.com"], tuwunel_mail(**kw))
        for sender, to in (("x@evil.test", ["a@example.com"]), (FROM, ["a@example.com", "b@example.com"])):
            with self.assertRaises(Rejected):
                self.relay.handle(sender, to, tuwunel_mail())
        self.assertEqual(self.sent, [])

    def test_failed_send_leaves_no_code(self):
        def broken(_):
            raise smtplib.SMTPServerDisconnected("a@example.com")
        self.relay.mailer = broken
        with self.assertRaises(Rejected) as caught:
            self.relay.handle(FROM, ["a@example.com"], tuwunel_mail())
        self.assertNotIn("example.com", str(caught.exception))
        self.assertEqual(self.codes.pending, {})

    def test_link_is_unescaped(self):
        self.assertEqual(parse_link(tuwunel_mail("a-b_c", "x%2By", "t")), ("a-b_c", "x+y", "t"))

    def test_mail_shows_the_code_in_subject_and_both_bodies(self):
        mail = code_mail("Beam <noreply@beam.test>", "a@example.com", "012345")
        self.assertTrue(str(mail["Subject"]).startswith("012345"))
        for kind in ("plain", "html"):
            self.assertIn("012345", mail.get_body((kind,)).get_content())


class Limit(Base):
    def test_per_address_hour_and_total_day(self):
        for _ in range(5):
            self.deliver(to="A@example.com")
        with self.assertRaises(Rejected):
            self.deliver(to="a@example.com")
        self.clock.now += 3600
        self.deliver(to="a@example.com")
        self.relay.limits.per_day = 6
        with self.assertRaises(Rejected):
            self.deliver(to="b@example.com")
        self.clock.now += 86400
        self.deliver(to="b@example.com")

    def fail(self, error, times):
        def broken(_):
            raise error
        working, self.relay.mailer = self.relay.mailer, broken
        for _ in range(times):
            with self.assertRaises(Rejected) as caught:
                self.relay.handle(FROM, ["a@example.com"], tuwunel_mail())
            self.assertEqual(caught.exception.code, "451 4.4.0")
        self.relay.mailer = working

    def test_mail_that_never_left_does_not_count(self):
        self.deliver()
        self.fail(NotSent(), 9)
        for _ in range(4):
            self.deliver()
        with self.assertRaises(Rejected):
            self.deliver()
        self.assertEqual(len(self.relay.limits.total), 5)

    def test_unclear_or_refused_address_still_counts(self):
        self.fail(smtplib.SMTPServerDisconnected(), 2)
        self.fail(smtplib.SMTPRecipientsRefused({}), 3)
        with self.assertRaises(Rejected) as caught:
            self.deliver()
        self.assertEqual(caught.exception.code, "450 4.7.1")

    def test_give_back_after_it_expired(self):
        limits = Limits(clock=self.clock)
        taken = limits.take("a@example.com")
        self.clock.now += 86400
        limits.take("b@example.com")
        limits.give_back(taken)
        self.assertEqual((len(limits.total), len(limits.addresses)), (1, 1))


class FakeServer:
    """按 fail 里写的在某一步出错的 smtplib.SMTP。"""

    def __init__(self, **fail):
        self.fail, self.closed = fail, False

    def __call__(self, *_, **__):
        self.step("connect")
        return self

    def step(self, name):
        if name in self.fail:
            raise self.fail[name]

    def login(self, *_):
        self.step("login")

    def send_message(self, _):
        self.step("send")

    def quit(self):
        self.step("quit")

    def close(self):
        self.closed = True


class Send(unittest.TestCase):
    def send(self, **fail):
        server = FakeServer(**fail)
        with mock.patch.object(smtplib, "SMTP", server):
            try:
                Mailer("mail.test", 25, "none", "user", "password")(EmailMessage())
            finally:
                self.assertEqual(server.closed, "connect" not in fail)

    def test_knows_when_nothing_was_sent(self):
        for fail in ({"connect": ConnectionRefusedError()}, {"login": smtplib.SMTPAuthenticationError(535, b"no")},
                     {"send": smtplib.SMTPSenderRefused(451, b"later", FROM)}, {"send": smtplib.SMTPDataError(451, b"later")}):
            with self.subTest(fail), self.assertRaises(NotSent):
                self.send(**fail)

    def test_other_failures_are_not_called_unsent(self):
        for error in (smtplib.SMTPServerDisconnected(), TimeoutError(), smtplib.SMTPDataError(554, b"spam"),
                      smtplib.SMTPRecipientsRefused({})):
            with self.subTest(error), self.assertRaises(type(error)):
                self.send(send=error)

    def test_trouble_saying_goodbye_is_not_a_failure(self):
        self.send(quit=smtplib.SMTPResponseException(451, b"bye"))


class Http(Base):
    def setUp(self):
        super().setUp()
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), mailcode.http_handler(self.codes))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def ask(self, path, data=None):
        request = urllib.request.Request(f"http://127.0.0.1:{self.server.server_address[1]}{path}", data)
        request.add_header("X-Real-IP", "203.0.113.9")
        try:
            with urllib.request.urlopen(request, timeout=5) as reply:
                return reply.status, json.load(reply)
        except urllib.error.HTTPError as err:
            return err.code, json.load(err)

    def test_endpoints(self):
        self.assertEqual(self.ask("/_beam/email"), (200, {"code_length": 6, "code_lifetime": 600}))
        code = self.deliver()
        body = json.dumps({"sid": "s1", "client_secret": "c1", "code": code}).encode()
        self.assertEqual(self.ask("/_beam/email/verify", body), (200, {}))
        self.assertEqual(self.validated[0][3], "203.0.113.9")
        for bad in (b"", b"[]", b"{}", b'{"sid":1,"client_secret":2,"code":3}', b"x" * 5000):
            self.assertEqual(self.ask("/_beam/email/verify", bad or b" ")[0], 400)
        self.assertEqual(self.ask("/other")[0], 404)
        self.assertEqual((self.ask("/_beam/username")[0], self.ask("/_beam/username", b"{}")[0]), (404, 404))  # 没开


if __name__ == "__main__":
    unittest.main()
