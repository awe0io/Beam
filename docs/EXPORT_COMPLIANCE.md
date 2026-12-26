# 出口合规（加密）

用户 2026-12-17 定的：**走“开源、公开可得的加密”这条**（美国出口管理条例 EAR §734.3(b)(3)、§742.15(b)），不走大众市场豁免（那条要每年报自我分类报告）。

## 为什么能走这条

- Beam 的全部源码公开在 GitHub（`awe0io/Beam`，GPL-3.0），App Store 里的包就是用这份源码编出来的。
- 加密都来自公开的开源库，算法全是标准的，没有自创的：
  - 消息端到端加密：matrix-rust-sdk 里的 vodozemac（Olm / Megolm：Curve25519、Ed25519、AES-256-CBC、HMAC-SHA-256、HKDF-SHA-256），Apache-2.0。
  - 附件、实况照片的视频：AES-256-CTR + SHA-256（Matrix 加密附件规范；实况视频由 `BeamKit/Sources/BeamCore/LivePhoto.swift` 用系统的 CommonCrypto / CryptoKit 做）。
  - 语音、视频通话：WebRTC 的 DTLS-SRTP（BoringSSL，AES-GCM / AES-CTR + HMAC-SHA-1、ECDHE），BSD-3-Clause。
  - 密钥备份：`m.megolm_backup.v1.curve25519-aes-sha2`。本机聊天库：matrix-sdk 的存储加密（XChaCha20-Poly1305）。
  - 网络：系统自带的 TLS。
- 公开的源码不受 EAR 管辖；用这份源码编出来的目标代码（App 安装包）也一样。

## 落到哪里

- `project.yml` 里 iOS 和 Mac 两个目标都填了 `ITSAppUsesNonExemptEncryption: false`，TestFlight 和上架就不会每个版本都问一次。
- App Store Connect 里要是还问到出口合规，照这里的结论回答：用了加密，但符合 EAR 的豁免（公开的开源加密）。
- 源码要一直公开：仓库改成私有，或者往 App 里加了不公开的加密代码，这条就不成立了，要重新定。

## 通知邮件

2021 年 3 月起，用**标准算法**的公开加密源码按规定已经**不用**再发通知邮件，只有用了“非标准加密”的才要发。Beam 全是标准算法，严格说可以不发；发一封留个记录也没坏处（用户 2026-12-17 要求写好）。

发的时候：

- 用自己的邮箱发，把下面的 `<...>` 换成真实信息（姓名、邮箱不写进仓库）。
- 发一次就行，以后加的加密还是这些标准算法、源码地址也没变，就不用再发。
- 发完在下面的“记录”里记一行日期。

---

**To:** crypt@bis.doc.gov, enc@nsa.gov
**Subject:** Publicly available encryption source code notification – Beam

Pursuant to 15 CFR §742.15(b) and §734.3(b)(3) of the Export Administration Regulations, I am submitting this notification for publicly available encryption source code.

- **Product name:** Beam
- **Description:** An open-source, end-to-end encrypted messaging app for iOS and macOS, based on the Matrix protocol. Distributed free of charge on the Apple App Store.
- **Source code location (publicly available, GPL-3.0):** https://github.com/awe0io/Beam
- **Third-party encryption source code used (publicly available, Apache-2.0):**
  - matrix-rust-sdk: https://github.com/matrix-org/matrix-rust-sdk (Beam public fork for encrypted reactions: https://github.com/awe0io/matrix-rust-sdk)
  - vodozemac: https://github.com/matrix-org/vodozemac
  - matrix-rust-components-swift: https://github.com/matrix-org/matrix-rust-components-swift (Beam public fork: https://github.com/awe0io/matrix-rust-components-swift)
- **Cryptographic functionality (standard algorithms only, no non-standard cryptography):**
  - End-to-end message encryption: Olm and Megolm (X25519, Ed25519, AES-256-CBC, HMAC-SHA-256, HKDF-SHA-256)
  - Encrypted attachments: AES-256-CTR with SHA-256 integrity hashes
  - Local database encryption: XChaCha20-Poly1305
  - Transport security: TLS provided by the operating system

The object code distributed through the App Store is compiled from the source code at the location above.

Contact:
<Full name>
<Email address>

---

## 记录

- 2026-12-17 发给 crypt@bis.doc.gov、enc@nsa.gov（用户本人的邮箱发出，内容同上）。
