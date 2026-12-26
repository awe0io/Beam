# 语音、视频通话（方案）

用户 2026-12-25 要的，转发服务放在现在这台服务器上。先做一对一；群通话以后用 LiveKit（tuwunel 2.1.1 自带 `[global.livekit]` 发令牌）。

## 选型

- 媒体：WebRTC 点对点（[stasel/WebRTC](https://github.com/stasel/WebRTC) 159.0.0，BSD，预编译 xcframework，iOS + macOS）。不用 Element Call（AGPL，不能进 App Store 的 Beam）。
- 加密：DTLS-SRTP，证书指纹写在 SDP 里，SDP 走 Matrix 加密的 to-device 消息，中间人（包括我们的服务器）换不了指纹。收到的消息只认 `encryptionInfo` 里的发送者和设备；没有它（明文来的）一律丢掉，不看 `sender`。
- 信令：`sendEncryptedToDeviceMessage` / `subscribeToCustomToDeviceMessages`，只有一个事件类型 `io.awe0.beam.call`，种类写在 `kind` 里（BeamCore 的 `CallSignal`）。
- 转发：coturn 容器。tuwunel `[global.turn]` 配密钥，客户端问 `/_matrix/client/v3/voip/turnServer` 拿临时账号。

## 谁能打进来

`invite` 过了下面全部才响铃，不过就静默丢掉，也不回“忙”（免得被拿来探在不在线）：

- `room_id` 是两个人都已加入的一对一加密私聊，发送者就是对方；
- 没拉黑对方，对方的身份没有还没确认的变化（`identityChanges`）；
- 没过期（`expires_at`，也不接受离谱的未来时间），这个 `call_id` 没处理过。

## 一次通话

1. 主叫：给对方所有设备发 `invite {call_id, room_id, video, expires_at}`，每 4 秒重发一次（通知扩展解密时可能把第一次的收走），30 秒没人接就取消；同时往会话里发一条加密的来电事件 `io.awe0.beam.call.ring.voice|video`：to-device 不触发推送，对方 App 没开着时靠它叫醒。它是自定义事件，不算未读、聊天里不显示。
2. 被叫：App 开着就走系统来电界面响铃；没开着由通知扩展解密后发一条带长铃声（不超过 30 秒）的“语音来电”，点了打开 App 进来电页。
3. 被叫某台设备点接听：给主叫那台设备发 `accept`。主叫只认第一个，给它发 `offer`，给别的设备发 `answered_elsewhere`。
4. `offer` / `answer` / `candidates` 只在这两台设备之间走。**接听之前两边都不收集、不发网络地址**，不接就不会暴露 IP。
5. `hangup {reason}` 结束；拒接、忙、没人接、断线、取消各有原因码。
6. 两边同时互打：用户 ID 按字典序小的那边的 `call_id` 留下，另一个自动作废，直接接通。
7. 网络换了（Wi-Fi 换蜂窝）：ICE restart，界面写“正在重连…”，20 秒没连回来就结束。
8. 结束后主叫往会话里发一条记录：`m.room.message`，`msgtype` 是 `io.awe0.beam.call.<voice|video>.<结果>`（聊天列表、通知扩展只读得到 `msgtype` 和 `body`，所以种类和结果写在里面），时长放自定义字段；旧版 App 看到的是 `body` 那句普通的话。接过的电话在被叫那边自动算已读。通知扩展收到“没接 / 取消”时，把那条来电通知换成“未接来电”。

## iPhone

- CallKit：App 活着时来电、去电、通话中都交给它（锁屏、和电话互相挤占），音频会话在 `didActivate` 之后再开。来电时先停掉录音和语音消息播放。
- **`UIBackgroundModes` 只加 `audio`，不加 `voip`**：没接 PushKit 就声明 `voip` 审核会拒。
- App 没开着：PushKit 的 VoIP 推送要求每条都报给 CallKit，而服务器分不出哪条加密事件是来电，没法只推来电。让通知扩展转交（`CXProvider.reportNewIncomingVoIPPushPayload`）要苹果单独批 `com.apple.developer.usernotifications.filtering`，2026-12-26 已提交申请，等苹果回信（同一项特权也能让通知扩展静默丢掉表情回应、改字这些不是新消息的推送）。批下来之前用长铃声通知。申请页写着“提供位置共享功能的 App 不符合条件”，申请里说明了 Beam 只能发一次性的静态位置；**批下来之前别加实时位置共享**。
- 语音默认听筒、贴耳黑屏；视频默认扬声器；蓝牙耳机连着就用耳机，通话中可以换。
- 视频退到后台停掉自己的摄像头，声音继续；回来自动打开。
- 通话页可以收起回到聊天，留一颗能拖的浮标，点了回来。应用锁开着时，系统来电界面照样能接，进 App 先解锁才看到通话页（通话页的窗口在锁屏窗口下面）。App 没开着又开了应用锁时，来电通知和别的通知一样只写“新消息”、不响长铃声。
- 画中画、背景虚化、Mac 上选麦克风和摄像头以后再说。

## 代码

- BeamCore：`CallSignal`（信令格式、`CallTransport` 协议）、`CallMachine`（状态机，不碰网络和界面，测试都在这层）、`CallRecord`（记录、来电事件）。
- BeamMatrix：`CallTransport.swift`（收发、核对能不能通话、问转发账号）。
- App（只有 iPhone）：`App/Calls/`：`CallCenter`（接在一起）、`CallKitBridge`、`PeerLink` / `CallMedia`（WebRTC）、`CallWindow` / `CallView`（通话页、收起来的浮标）。铃声由 `scripts/call-sounds.py` 合成。
- 声音和画面两路一开始就都协商好，开关摄像头只发一句 `camera`，不重新协商。只有主叫发 `offer`，断线了被叫发 `restart` 请主叫重来。
- 通话中退到后台不停同步（信令还要收），打完了再停（`AppModel.callEnded`）。

## 隐私

- 直连会让对方知道你的 IP。“隐私和安全”里加一个开关“通话总是经服务器转发”，默认关；开了就只用转发的地址（`.relay`），自己的地址不发给对方。
- 转发的服务器只看到密文和两边的 IP，不记日志。隐私政策里要写上。

## 服务器

- `server/deploy/turnserver.conf`。临时账号靠密钥签，密钥只在服务器上；禁止转发到内网、本机和云的元数据地址，限单个会话的带宽和会话数。
- 用主机网络：转发要开一段 UDP 口，一个个映射没必要。
- 端口：3478 UDP / TCP，转发段 49160–49259 UDP。本机 iptables 和甲骨文云控制台的安全列表都要放行（后者用户来点）。
- 2026-12-26 在隔开的容器里核实过（coturn 4.19.2）：临时账号能分到转发口，密钥不对、过期的不行；两边都走转发时能互通；公网对端放行，本机、内网、Docker 网段、元数据地址都被拒。没核实的：真手机在蜂窝网络下经公网连。
- 2026-12-26 已上线（部署、换密钥、回滚见 `server/deploy/README.md`“通话转发”）。
