"""协议测试用的假邮件服务器：收到的信一封存一个文件（/mails/<收件人>.eml，新的盖旧的），不往外发。
收件人是 bounce@ 开头的一律拒收，用来测发不出去的情况。"""
import asyncio
import os

from aiosmtpd.controller import Controller


class Keep:
    async def handle_DATA(self, server, session, envelope):
        name = envelope.rcpt_tos[0].lower()
        if name.startswith("bounce@") or "/" in name:
            return "550 5.1.1 no such user"
        with open(f"/mails/{name}.tmp", "wb") as file:
            file.write(envelope.content)
        os.chmod(f"/mails/{name}.tmp", 0o644)
        os.replace(f"/mails/{name}.tmp", f"/mails/{name}.eml")
        return "250 OK"


Controller(Keep(), hostname="0.0.0.0", port=2526).start()
asyncio.new_event_loop().run_forever()
