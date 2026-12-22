"""协议测试用的假苹果：公钥、授权码换令牌、撤销，照苹果文档的格式；另有两个只给测试用的口子：
POST /mint 按给的内容签一张身份令牌，GET /revoked 看撤销过谁。
启动时把“Sign in with Apple 密钥”写到 /apple/key.p8，验证码服务拿它签 client_secret。"""
import json
import os
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import jwt
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec, rsa

ISSUER, CLIENT = "https://appleid.apple.com", "io.awe0.beam"
signing = rsa.generate_private_key(65537, 2048)
stranger = rsa.generate_private_key(65537, 2048)
developer = ec.generate_private_key(ec.SECP256R1())
with open("/apple/key.p8", "wb") as out:
    out.write(developer.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
os.chmod("/apple/key.p8", 0o644)
used, revoked = set(), []


def mint(claims, key=signing):
    now = int(time.time())
    return jwt.encode({"iss": ISSUER, "aud": CLIENT, "iat": now, "exp": now + 600, **claims}, key, "RS256", {"kid": "K1"})


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/auth/keys":
            key = json.loads(jwt.algorithms.RSAAlgorithm.to_jwk(signing.public_key()))
            return self.reply(200, {"keys": [{**key, "kid": "K1", "alg": "RS256", "use": "sig"}]})
        return self.reply(200, revoked)

    def do_POST(self):
        raw = self.rfile.read(int(self.headers["Content-Length"])).decode()
        if self.path == "/mint":
            claims = json.loads(raw)
            return self.reply(200, {"token": mint(claims, stranger if claims.pop("forged", False) else signing)})
        form = dict(urllib.parse.parse_qsl(raw))
        try:
            secret = jwt.decode(form["client_secret"], developer.public_key(), ["ES256"], audience=ISSUER, issuer="TEAM123456")
            assert secret["sub"] == form["client_id"] == CLIENT
            assert jwt.get_unverified_header(form["client_secret"])["kid"] == "KEY1234567"
        except (jwt.PyJWTError, AssertionError, KeyError):
            return self.reply(400, {"error": "invalid_client"})
        if self.path == "/auth/token":
            code = form.get("code", "")
            if form.get("grant_type") != "authorization_code" or not code.startswith("code:") or code in used:
                return self.reply(400, {"error": "invalid_grant"})
            used.add(code)
            sub = code.split(":")[1]
            return self.reply(200, {"access_token": "a", "refresh_token": "refresh:" + sub, "id_token": mint({"sub": sub})})
        revoked.append(form["token"])
        return self.reply(200, {})

    def log_message(self, *args):
        pass


ThreadingHTTPServer(("0.0.0.0", 8081), Handler).serve_forever()
