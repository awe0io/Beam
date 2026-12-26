# Beam 隐私政策 / Privacy Policy

最后更新 / Last updated: 2026-12-22

[中文](#中文) · [English](#english)

---

## 中文

Beam 是一个端到端加密的聊天和文件互传 App，基于开放的 Matrix 协议。本政策说明 Beam App 和默认服务器 `beam.awe0.com`（下称“我们的服务器”）会处理哪些数据。如果你在 App 里换成了别的 Matrix 服务器，那台服务器上的数据由它的运营者负责，适用它的隐私政策。

### 我们看不到的

- **消息和文件的内容。** 消息、表情回应、照片、视频、文件在你的设备上加密后才发出去，只有聊天里的设备能解开。我们的服务器只存加密后的数据，没有解开的钥匙。
- **你的聊天备份钥匙。** 聊天记录的加密备份由你的通行密钥在本机保护后存在服务器上，解开的钥匙只在你的设备与通行密钥里，不落盘、也不给我们。

例外：
- **举报时你主动交给我们的内容。** 举报一条消息时，App 会把那条的内容（太长的截到约 2000 字节）随举报一起发给我们审核（见用户协议）。
- **服务器管理房间。** 只有服务器管理员能看到的“服务器管理”会话按服务器的要求不加密，App 里会标明“这里不加密”。普通用户不会遇到。

### 我们的服务器存了什么

为了让聊天能用，服务器需要存这些（Matrix 协议本身决定的）：

| 数据 | 用来做什么 |
|---|---|
| 账号：姓名、头像、账户 ID（和你以前用过的，免得给了别人）、密码的哈希值 | 登录，让好友找到你 |
| 设备：设备名、设备 ID、最近一次使用的时间和 IP 地址 | 在“已登录的设备”里给你看，发现陌生设备 |
| 加密后的消息、文件和加密钥匙备份 | 送达到你和对方的各台设备 |
| 通行密钥找回记录（开启通行密钥保护后才有）：凭据 ID、随机盐、加密后的聊天备份密钥密文 | 换设备时用通行密钥解开备份、找回以前的消息。服务器只见密文，解不开；可随时在“隐私和安全 → 通行密钥”里管理或重置 |
| 聊天的元数据：你在哪些聊天里、聊天成员、消息的时间和大小、已读到哪一条（已读回执；“我”页关掉后别人看不到，服务器照样记着）；你对聊天的设置（置顶、静音、标为未读） | 把消息送到对的人、同步你各台设备的已读状态和聊天设置；这部分不是加密的 |
| 举报：谁举报的、举报的消息 / 用户 / 聊天、原因和 App 附上的消息内容 | 审核和处理举报。存在服务器上只有管理员在的房间里（这个房间不是端到端加密的），不写进日志。管理员怎么处理的（时间、动作、对象，比如“锁定了某个账号”）也记在这个房间里 |
| 推送注册（开了通知才有）：这台手机的推送令牌（Apple 给的设备 token）、App 标识、语言、手机名 | 有新消息时通知你。退出登录时删除 |
| 访问日志：IP 地址、时间、请求的接口；计时日志另记每个请求的耗时和收发字节数（路径只记接口种类，不记设备、聊天、文件的 ID） | 排查故障和速度问题、防止滥用（比如限制猜密码），每天轮转，留 7 天 |
| 邮箱（服务器打开了邮箱验证以后，注册时要填） | 登录、找回密码、发验证码、防止批量注册。和账号存在一起，别的用户看不到，注销账号时删除。验证码邮件由我们自己的邮件服务器发给你的邮箱服务商，发信日志里会有你的邮箱和发送结果 |
| Apple 登录（用“通过 Apple 继续”登录、注册或者关联过才有） | Apple 给这个 App 的用户标识，只用来认出是你。注册时还会用 Apple 给的邮箱（可以选“隐藏邮件地址”），和上面的邮箱一样处理。不存 Apple 的登录令牌；Apple 给的姓名只用来填好你的 Beam 姓名。用 Apple 确认来注销时，马上删除并撤销授权；用密码注销的，这个标识会留着，授权要你自己到 Apple 账号里移除。 |

我们不要求手机号，不收集通讯录，不往你的邮箱发广告。

### 语音和视频通话

- 通话端到端加密：声音和画面只有你和对方的手机解得开，我们的服务器解不开。
- 平时两台手机直接连，这时对方能知道你的 IP 地址（接听以后才会，不接不会）。不想让对方知道，打开“隐私和安全 → 通话经服务器转发”。
- 直接连不上、或者打开了上面那个开关时，经 `beam.awe0.com` 上的转发服务中转。它只看到双方的 IP 地址和加密后的数据，不写日志，打完就没有了。
- 打完后聊天里留一条记录（语音还是视频、接没接通、多长），和消息一样端到端加密。不写进系统的“最近通话”。

### 推送通知

- 你允许通知后，有新消息时，服务器只把“哪个聊天、哪条消息、未读数”和这台手机的推送令牌交给我们的推送网关（`beam.awe0.com` 上的 Sygnal），网关再经 Apple 的推送服务（APNs）送到你的手机。推送里**不带**发送者和消息内容。
- 手机收到后在本机打开加密的聊天记录，解出是谁发的、说了什么再显示；解不开时只显示“新消息”。打开了应用锁时通知也只显示“新消息”。
- 推送网关的日志只记出错的推送（可能包括推送令牌、聊天和消息的 ID），不记消息内容，写满后自动覆盖，不长期保存。
- 用自己的 Matrix 服务器也一样：开了通知，推送同样经过我们的网关和 Apple。不想经过可以在系统设置里关掉 Beam 的通知。
- Mac 版目前不使用推送网关和 Apple 推送服务：只要 Beam 在后台运行（包括最小化或关闭窗口留在程序坞），App 会直接与你的 Matrix 服务器同步并在本机发本地通知；开了应用锁时同样只显示“新消息”。

### App 在你设备上做的

- 聊天记录存在设备上，用存放在钥匙串里的钥匙加密。登录凭据存在钥匙串里，不存你的密码。
- 在聊天里选照片和视频要相册权限（可以只给部分照片，不给也能用系统的照片选择器）。相册只在你的手机上读，用来显示可选的照片；只有你选中发送的那几张才会加密发出。发给别人的照片、视频带拍摄位置时会先问你要不要去掉（读不出来的按可能带位置处理）；发到只有你自己的“我的设备”不问。
- 扫一扫（加好友、登录电脑）时用相机，只在手机上认二维码，画面不保存、不上传。
- 发送位置时才定位：只在“发送位置”那一页开着时用你的位置，点了发送才把这一个点加密发出，不持续共享。那一页的地图和地址由 Apple 地图提供，所在位置会发给 Apple；收到别人的位置只显示地名和坐标，不加载地图，点开才交给“地图”App。
- 通话和录语音消息时才用麦克风，视频通话时才用摄像头，声音和画面边录边加密发给对方，不存下来。录音加密发出后，临时文件就从设备上删掉；没发就删掉的不会离开设备。
- 在聊天里，App 只看剪贴板里有没有图片（只看类型，不读内容），有就提示可以一键发送；你点了发送才读出图片，加密发出。
- 打开应用锁后，Face ID / Touch ID 由系统在设备上验证，App 只知道“通过了没有”，拿不到你的面容或指纹数据。
- **通行密钥找回聊天记录。** 开启通行密钥保护后，系统只在你的设备上算出加密钥匙，把聊天备份的恢复密钥加密后存进你的 Matrix 账号数据，服务器和 Beam 都拿不到明文。因为 Apple 平台通行密钥需要绑定域名，App 统一关联 `beam.awe0.com`（使用自托管 Matrix 服务器时，这一步也会向 Apple 校验 `beam.awe0.com` 的关联文件，但通行密钥不会把你的账号或聊天数据发给 `beam.awe0.com`）。
- **没有**广告、统计分析、追踪，也没有任何第三方 SDK 收集你的数据。

### 分享数据

我们不出售、不出租你的数据，也不和广告商或数据商分享。只有在法律要求时，才会提供我们实际持有的数据；消息和文件的内容是加密的，我们无法提供。

### 保存多久、怎么删除

数据保存到你注销账号为止。在 App 的“我 → 注销账号”里输入登录密码（或者用 Apple 确认）就能注销，也可以通过下面的方式联系我们删除。注销时：

- 在 App 里注销的，服务器上的加密钥匙备份马上删除。通过联系我们删除的，我们没有办法删这份备份，它会留在服务器上；它用你的备份密钥加密，我们解不开。
- 账号停用，登录凭据、设备、个人资料（名字、头像）和账号设置删除，你退出所有聊天。用过的账户 ID 只留下名字本身，不再记着是谁的，也不会再给别人用。
- 你上传过的文件（加密的照片、视频、附件，以及头像）随后从服务器删除，一般在一天之内；删除后聊天里的对方也打不开了。
- 你发过的加密消息仍在聊天记录里（服务器只有密文，读不了），对方设备上已经收到的副本不受影响。
- 服务器的备份里还有注销前的数据：本机备份 7 天、异地加密备份最多 5 周后自动删除。备份只在整台服务器出故障时用来恢复。

退出登录时，App 会删掉这台设备上的聊天数据。

### 儿童

Beam 不面向 13 岁以下的儿童（在欧盟为 16 岁以下）。

### 变更和联系

本政策有变化时会更新这个页面并修改上面的日期。问题和请求请在 <https://github.com/awe0io/Beam/issues> 联系我们。

---

## English

Beam is an end-to-end encrypted messaging and file-transfer app built on the open Matrix protocol. This policy explains what data the Beam app and the default server `beam.awe0.com` ("our server") handle. If you switch to another Matrix server in the app, that server's operator is responsible for the data there and their privacy policy applies.

### What we cannot see

- **The content of your messages and files.** Messages, emoji reactions, photos, videos and files are encrypted on your device before they are sent, and only the devices in the conversation can decrypt them. Our server stores only encrypted data and has no keys to decrypt it.
- **Your chat backup key.** The encrypted backup of your message keys is protected on your device by your passkey before it is stored on the server; the unlocking key stays with your device and passkey, and we never have it.

Exceptions:
- **Content you hand to us when reporting.** When you report a message, the app sends that message's content (cut to about 2000 bytes if longer) to us with the report for review (see the Terms).
- **The server admin room.** The "server admin" conversation, visible only to server administrators, is unencrypted as the server requires, and the app labels it as not encrypted. Regular users never see it.

### What our server stores

To make messaging work, the server has to store the following (as required by the Matrix protocol):

| Data | Purpose |
|---|---|
| Account: display name, avatar, account ID (and ones you used before, so nobody else gets them), password hash | Signing in, letting friends find you |
| Devices: device name, device ID, last-seen time and IP address | Showing you your signed-in devices so you can spot unknown ones |
| Encrypted messages, files and encrypted key backups | Delivering them to your and your contacts' devices |
| Passkey recovery records (once passkey protection is enabled): credential ID, random salt and encrypted chat-backup key ciphertext | Recovering your past messages on another device with your passkey. The server stores only ciphertext it cannot decrypt; you can manage or reset it anytime under Privacy & Security → Passkey |
| Conversation metadata: which conversations you are in, their members, message times and sizes, and how far you have read (read receipts; if you turn them off under "Me", others no longer see them, but the server still records them), and your chat settings (pinned, muted, marked as unread) | Routing messages to the right people and syncing what you have read and your chat settings across your devices; this part is not encrypted |
| Reports: who reported, the reported message / user / conversation, the reason and the message content the app attaches | Reviewing and acting on reports. Kept on the server in a room only administrators are in (this room is not end-to-end encrypted); not written to logs. How administrators handled it (time, action and target, such as "locked an account") is recorded in the same room |
| Push registration (only if you allow notifications): this phone's push token (the device token from Apple), app identifier, language and phone name | Notifying you of new messages. Removed when you sign out |
| Access logs: IP address, time, requested endpoint; a timing log also records each request's duration and bytes sent and received (paths are reduced to the endpoint type, without device, conversation or file IDs) | Troubleshooting failures and slowness, preventing abuse (such as password guessing); rotated daily and kept for 7 days |
| Email address (required at sign-up once the server turns on email verification) | Signing in, resetting your password, sending verification codes and preventing bulk registration. Stored with your account, not visible to other users, and deleted when you delete your account. Codes are sent by our own mail server to your email provider; its delivery log includes your address and the result |
| Sign in with Apple (only if you signed in, signed up or linked with "Continue with Apple") | The user identifier Apple gives this app, used only to recognize you. Sign-up also uses the email address Apple provides (you can choose "Hide My Email"), handled like the email address above. We don't store Apple sign-in tokens; the name Apple provides is only used to fill in your Beam name. If you confirm account deletion with Apple, it is deleted immediately and the authorization is revoked; if you delete with your password, the identifier is kept and you need to remove the authorization in your Apple Account yourself. |

We do not ask for a phone number, do not collect your contacts, and do not send marketing email.

### Voice and video calls

- Calls are end-to-end encrypted: only your phone and the other person's phone can decrypt the audio and video; our server cannot.
- Calls normally connect the two phones directly, which lets the other person learn your IP address (only after the call is answered). To hide it, turn on "Privacy & Security → Relay Calls".
- When a direct connection isn't possible, or that setting is on, calls go through our relay on `beam.awe0.com`. It sees only both IP addresses and encrypted data, writes no logs, and keeps nothing after the call.
- After a call, a record (voice or video, whether it connected, how long) stays in the chat, end-to-end encrypted like messages. Calls are not added to the system's Recents.

### Push notifications

- After you allow notifications, when a new message arrives the server passes only "which conversation, which message, how many unread" plus this phone's push token to our push gateway (Sygnal on `beam.awe0.com`), which delivers it to your phone through Apple Push Notification service (APNs). Pushes do **not** include the sender or the message content.
- Your phone then opens its encrypted local message store and works out who sent what before showing it; if it can't, it just shows "New message". With the app lock on, notifications also show only "New message".
- The push gateway logs only failed pushes (which may include the push token and conversation and message IDs), never message content; the log is overwritten when full and not kept long-term.
- The same applies if you use your own Matrix server: with notifications on, pushes still go through our gateway and Apple. If you'd rather they didn't, turn off Beam's notifications in system Settings.
- On macOS, Beam does not use the push gateway or APNs: while Beam stays running (including when minimized or with all windows closed in the Dock), the app syncs directly with your Matrix server and posts local notifications on your Mac. With the app lock on, local notifications also show only "New message".

### What the app does on your device

- Your message history is stored on the device, encrypted with a key kept in the Keychain. Sign-in credentials are kept in the Keychain; your password is not stored.
- Picking photos and videos in a chat uses photo library access (you can allow only selected photos, or decline and use the system photo picker instead). The library is read only on your phone to show what you can pick; only the items you choose to send are encrypted and sent. If a photo or video you send to someone else contains a location, the app asks whether to remove it first (items whose metadata cannot be read are treated as possibly containing one); items sent to your own "My devices" are not asked about.
- When using Scan (adding a friend or signing in on a computer by QR code), the camera is used only to read the QR code on your phone; images are not saved or uploaded.
- Your location is looked up only while the Send Location page is open, and only that one point is encrypted and sent when you tap send; it is never shared continuously. The map and address on that page come from Apple Maps, so your location is sent to Apple. Locations you receive show only the place name and coordinates without loading a map; opening one hands it to the Maps app.
- The microphone is used only during calls and while you record a voice message, and the camera only during video calls; call audio and video are encrypted and sent as they are captured, never saved. The temporary recording is deleted from your device once it has been encrypted and sent; a recording you discard never leaves the device.
- In a chat, the app only checks whether the clipboard holds an image (by its type, without reading the content) so it can offer to send it. The image is read, encrypted and sent only when you tap send.
- If you turn on the app lock, Face ID / Touch ID is checked by the system on your device. The app only learns whether it succeeded and never receives your face or fingerprint data.
- **Passkey recovery for chat history.** Once you enable passkey protection, the system derives an encryption key only on your device and stores the encrypted backup key in your Matrix account data; neither Beam nor the server ever sees the plaintext. Because Apple passkeys must be bound to a domain, the app associates with `beam.awe0.com` (even when using a self-hosted Matrix server, Apple verifies the association file on `beam.awe0.com`, though no account or chat data is sent to `beam.awe0.com`).
- There are **no** ads, analytics or tracking, and no third-party SDKs collecting your data.

### Sharing

We do not sell or rent your data or share it with advertisers or data brokers. We disclose data only when legally required, and only what we actually hold; the content of messages and files is encrypted and we cannot provide it.

### Retention and deletion

Data is kept until you delete your account. You can delete it in the app under "Me → Delete account" by entering your password (or confirming with Apple), or contact us to have it deleted. When you delete your account:

- If you delete your account in the app, your encrypted key backup on the server is deleted immediately. If you ask us to delete it instead, we have no way to remove that backup and it stays on the server; it is encrypted with your backup key, which we cannot decrypt.
- The account is deactivated, your credentials, devices, profile (name and avatar) and account settings are removed, and you leave all chats. Account IDs you used are kept only as names, no longer linked to you, and are never given to anyone else.
- Files you uploaded (encrypted photos, videos and attachments, plus your avatar) are then deleted from the server, usually within a day; after that the people you chatted with can no longer open them.
- Encrypted messages you sent stay in the chat history (the server only holds ciphertext it cannot read), and copies already delivered to other people's devices are not affected.
- Server backups still contain data from before the deletion: local backups are deleted after 7 days and encrypted off-site backups after at most 5 weeks. Backups are used only to restore the whole server after a failure.

Signing out removes the message data from that device.

### Children

Beam is not directed at children under 13 (under 16 in the EU).

### Changes and contact

If this policy changes, we will update this page and the date above. For questions or requests, contact us at <https://github.com/awe0io/Beam/issues>.
