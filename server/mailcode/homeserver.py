"""调 tuwunel 的客户端接口，和苹果登录、邮箱登录共用的小工具。"""
import json
import urllib.error
import urllib.request

CLIENT = "/_matrix/client/v3"


class Refused(Exception):
    def __init__(self, status, errcode, error, **extra):
        super().__init__(error)
        self.status, self.body = status, {"errcode": errcode, "error": error, **extra}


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


def answer(action):
    """把 action 的结果、Refused、连不上都变成 (状态码, 回应)。"""
    try:
        return 200, action()
    except Refused as err:
        return err.status, err.body
    except OSError:
        return 502, {"errcode": "M_UNKNOWN", "error": "Service unavailable"}


def text(body, key, *default):
    """正文里的一个字符串；没有就报错，给了 default 就当它是可选的、返回 None。"""
    value = body.get(key)
    if value in (None, "") and default:
        return None
    if not isinstance(value, str) or not value:
        raise Refused(400, "M_BAD_JSON", f"Expected {key}")
    return value


def password_auth(user, password):
    return {"type": "m.login.password", "identifier": {"type": "m.id.user", "user": user}, "password": password}


def pass_on(status, reply):
    if status < 400 or "errcode" not in reply:
        raise Refused(502, "M_UNKNOWN", "Homeserver unavailable")
    extra = {k: reply[k] for k in ("retry_after_ms", "soft_logout") if k in reply}
    raise Refused(status, reply["errcode"], str(reply.get("error", "")), **extra)


def ask(homeserver, method, path, body=None, token=None, ip=None):
    status, reply = homeserver(method, CLIENT + path, body, token, ip)
    if status != 200:
        pass_on(status, reply)
    return reply
