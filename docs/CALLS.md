# 语音、视频通话（方案，草案）

用户 2026-12-25 要的，转发服务定了放在现在这台服务器上。先做一对一；群通话以后用 LiveKit（tuwunel 2.1.1 自带 `[global.livekit]` 发令牌）。

## 选型

- 媒体：WebRTC 点对点（[stasel/WebRTC](https://github.com/stasel/WebRTC)，BSD，预编译 xcframework，iOS + macOS）。不用 Element Call（AGPL，不能进 App Store 的 Beam）。
- 加密：DTLS-SRTP，证书指纹写在 SDP 里，SDP 走 Matrix 加密的 to-device 消息，所以中间人（包括我们的服务器）换不了指纹。收到的 SDP 要核对 `encryption_info` 里的发送者和设备，不看明文的 `sender`。
- 信令：`sendEncryptedToDeviceMessage` / `subscribeToCustomToDeviceMessages`，事件类型 `io.awe0.beam.call.*`。
- 转发：coturn 容器。tuwunel `[global.turn]` 配密钥，客户端问 `/_matrix/client/v3/voip/turnServer` 拿临时账号。

## 一次通话

1. 主叫：给对方所有设备发 `invite {call_id, room_id, video, expires_at}`（60 秒过期），同时往会话里发一条加密的 `org.matrix.msc4075.rtc.notification`（ring）：to-device 不触发推送，对方 App 没开着时靠它叫醒。
2. 被叫：App 开着就响铃；没开着由通知扩展解密后发一条带长铃声的“语音来电”通知，点了打开 App 进来电页。
3. 被叫某台设备点接听：给主叫那台设备发 `accept`。主叫只认第一个，给它发 `offer`，给别的设备发 `answered_elsewhere`。
4. `offer` / `answer` / `candidates` 只在两台设备之间走；`hangup {reason}` 结束。忙、拒接、超时、断线各有原因码。
5. 结束后主叫往会话里发一条加密的记录（语音 / 视频、时长、没接），画成一行。

## iPhone

- CallKit：App 活着时来电、去电、通话中都交给 CallKit（锁屏、系统通话界面、和电话互相挤占都由它管），音频会话由 `didActivate` 之后再开。`UIBackgroundModes: audio, voip`。
- App 没开着：PushKit 的 VoIP 推送要求每条都报给 CallKit，而服务器分不出哪条加密事件是来电，没法只推来电。让通知扩展转交（`CXProvider.reportNewIncomingVoIPPushPayload`）要苹果单独批 `com.apple.developer.usernotifications.filtering`。批下来之前用长铃声通知，申请同时交。

## 隐私

- 直连会让对方知道你的 IP。“隐私和安全”里加一个开关“通话总是经服务器转发”，默认关。转发的服务器只看到密文和两边的 IP，不记日志。

## 服务器

- coturn 用 `use-auth-secret`，密钥只在服务器上；禁止转发到内网、本机和云的元数据地址（`denied-peer-ip`），限每人的带宽和会话数。
- 端口：3478 UDP/TCP，转发段 49160–49259 UDP；本机 iptables 和甲骨文云控制台的安全列表都要放行（后者用户来点）。
- 回滚：去掉 `[global.turn]`、停掉容器，聊天不受影响。
