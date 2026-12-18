#!/usr/bin/env python3
"""云端传 TestFlight 时 Xcode 自动建的开发证书（“Apple Development: Created via API”）的清理。

每轮 runner 都是新机器、钥匙串里没有开发证书，`xcodebuild archive -allowProvisioningUpdates`
就在账号里新建一张；私钥留在用完即删的 runner 上，证书从此没用，攒到上限（2026-12-18 第 11 张时）
签名就失败：“Your account has reached the maximum number of certificates”。

用法（钥匙从环境变量 ASC_KEY_PATH / ASC_KEY_ID / ASC_ISSUER_ID 读）：
  asc-dev-certs.py list                  列出 CI 建的开发证书 ID，一行一个
  asc-dev-certs.py revoke-except FILE    吊销 CI 建的、不在 FILE（上面 list 的输出）里的开发证书
  asc-dev-certs.py revoke-older HOURS    吊销 CI 建的、超过 HOURS 小时的开发证书（别的轮还在用的不碰）

只碰名字是“Created via API”的开发证书；人在 Xcode 里建的（用户名字的那几张）和发布证书都不碰。
"""
import datetime
import json
import os
import sys
import time
import urllib.request

import jwt  # pyjwt[crypto]

API = "https://api.appstoreconnect.apple.com/v1/certificates"
CI_NAME = "Created via API"


def token() -> str:
    with open(os.environ["ASC_KEY_PATH"]) as f:
        key = f.read()
    now = int(time.time())
    return jwt.encode(
        {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
        key, algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"], "typ": "JWT"})


def request(method: str, url: str):
    req = urllib.request.Request(url, method=method, headers={"Authorization": "Bearer " + token()})
    with urllib.request.urlopen(req, timeout=30) as resp:
        body = resp.read()
    return json.loads(body) if body else None


def ci_certs() -> list[dict]:
    data = request("GET", API + "?limit=200&filter[certificateType]=DEVELOPMENT")
    return [c for c in data["data"] if c["attributes"].get("displayName") == CI_NAME]


def created(cert: dict) -> datetime.datetime:
    # 接口不给创建时间；开发证书有效期一年，按到期时间倒推。
    expires = datetime.datetime.fromisoformat(cert["attributes"]["expirationDate"].replace("Z", "+00:00"))
    return expires - datetime.timedelta(days=365)


def revoke(certs: list[dict]) -> None:
    for cert in certs:
        request("DELETE", f"{API}/{cert['id']}")
        print(f"吊销 {cert['attributes']['name']}（{cert['id']}）")


def main() -> None:
    command = sys.argv[1] if len(sys.argv) > 1 else ""
    if command == "list":
        for cert in ci_certs():
            print(cert["id"])
    elif command == "revoke-except":
        with open(sys.argv[2]) as f:
            keep = {line.strip() for line in f if line.strip()}
        revoke([c for c in ci_certs() if c["id"] not in keep])
    elif command == "revoke-older":
        cutoff = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(hours=float(sys.argv[2]))
        revoke([c for c in ci_certs() if created(c) < cutoff])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
