# 设计定稿 v1：端到端加密聊天 + 原画质文件互传

需求：iOS 聊天 App，可以和别人聊（账号、好友、群）；也是手机↔电脑互传工具，不压缩画质；整体用系统原生液态玻璃；传输端到端加密；电脑端支持 Mac + Windows；局域网优先，外网走中转。

## 架构
| 层 | 选型 | 说明 |
|---|---|---|
| 聊天协议、E2EE | Matrix（Olm/Megolm，vodozemac） | 账号、私聊、群、多设备、交叉签名都现成 |
| 服务器 | tuwunel（Rust，Apache-2.0） | 原生支持 Simplified Sliding Sync、内置 OIDC、扫码登录（MSC4108/4388）。关闭公开注册（邀请码），联邦默认关 |
| iOS / Mac 聊天层 | matrix-rust-components-swift（官方预编译 matrix-sdk-ffi） | 不自己重包 matrix-sdk，云端编译快；NSE 多进程锁照 Element X 的做法 |
| 传输引擎（自研 Rust，UniFFI） | iroh（QUIC，Ed25519 公钥直连）+ 分块 AEAD 加密 | 双方在线：局域网直连 → 外网打洞 → iroh-relay 回退；断点续传、分块校验 |
| 离线中转 | tusd（Apache-2.0）存密文 + TTL 清理 + 用户配额 | 对方不在线时先存后取；小文件（如 < 50 MB）直接走 Matrix 加密附件 |
| Windows | Tauri 2（Rust 后端直接用 matrix-sdk / matrix-sdk-ui + 同一传输引擎） | Mica/Acrylic 近似玻璃；文件字节不过 IPC |
| 推送 | APNs + Sygnal；NSE 本机解密 | 需要付费开发者账号 |

信令一律走 Matrix **to-device 加密消息**（只发给对方已验证的设备），不写进聊天时间线；票据 60 秒过期、用一次就作废；文件分块根哈希写在信令里防篡改。

## iOS 细节
- 选照片用 PHPicker，`preferredAssetRepresentationMode = .current`，`loadFileRepresentation` 取原文件，不经 UIImage 重编码；iCloud 原件下载显示进度。Live Photo = 照片 + MOV 两份：发一条普通 `m.image`（别的客户端当静态照片），内容里加 `io.awe0.beam.live_photo` 字段带上加密的 MOV（EncryptedFile v2，自己用 AES-256-CTR 加密再 `uploadMedia`，SDK 的上传不加密；格式和测试见 `BeamCore/LivePhoto.swift`）。收到后用 `PHLivePhoto.request(withResourceFileURLs:)` 播放，用 PHAssetCreationRequest（`.photo` + `.pairedVideo`）存回相册。
- 发给"我的设备"保留全部 EXIF；发给别人时提示可去掉位置信息。HDR 缩略图做色调映射。
- 局域网发现用 Network.framework（NWBrowser/NWListener + NSBonjourServices），不用原始 UDP 多播（要特殊权限）。mDNS 只广播一次性匿名标识。
- 局域网直传要求停在前台（屏幕常亮）；切后台自动转成 URLSession 后台分块中转，Live Activity 显示进度。
- 分享扩展只把文件引用交给主 App 排队，自己不加密不上传。
- 首次注册就自动开启密钥备份，引导保存"聊天恢复密码"（可存 iCloud 钥匙串）。

## Mac 端的 Matrix SDK（定了）
M1 起 iOS 和 Mac 都用 **matrix-org/matrix-rust-components-swift**（Apache-2.0，官方每两周发一版）。它的 `Package.swift` 声明 iOS 16 + macOS 12，`MatrixSDKFFI.xcframework` 里有 `ios-arm64`、`ios-arm64_x86_64-simulator`、`macos-arm64_x86_64` 三份，静态链接。版本钉在 `BeamMatrix/Package.swift` 的 `matrixSDK`（26.12.07 = matrix-rust-sdk `190527d`）。

M0/M1 前半用的是 **element-hq**/matrix-rust-components-swift（Element X 专用，只有 iOS 切片、动态库），所以当时 Mac 只能登录不能聊天；Gemini 查方案时发现了 matrix-org 这一份，就不用自己编了。

`BeamMatrix` 仍是单独的包、不并回 `BeamKit`：BeamKit 的 `swift test` 不用拉 100 多 MB 的二进制。

## 界面（按 ui-design 规范）
- 底栏：聊天 / 文件 / 我。随滚动收放；正在传输时挂底栏附件（iOS 26.1+，没有传输时不显示）。
- 聊天列表顶部固定"我的设备"（自己所有设备的私人房间）；右上角"+"：添加好友、扫码登录电脑、新建群。
- 会话页：悬浮玻璃输入栏（一个 GlassEffectContainer），气泡和文件卡片用纯色表面；文件卡片显示大小、进度、"局域网直连 / 经服务器加密传送"，蓝=进行中、绿=完成、红=失败。
- 文件页：所有文件的库，筛选胶囊（全部/照片/视频/文档），批量存相册或"文件"。
- 我：已登录设备、聊天恢复密码（状态卡片放顶部）、存储与自动下载（行内菜单）、账号注销；服务器等放"高级"。
- 注册/登录分步一次问一项；扫码登录电脑后双方核对两位数字确认码。
- Mac：拖进窗口发送、⌘V 粘贴原图、菜单栏快捷投递。

## 合规（上架才需要）
举报/拉黑 + EULA（1.2）、App 内注销账号（5.1.1(v)）、出口加密申报（用了非系统加密库）、PrivacyInfo.xcprivacy；中国区 IM 需要备案。

## 里程碑
- M0 仓库、AGENTS.md、DESIGN.md、云端工作流（照 Keel）；服务器 tuwunel + Caddy + tusd 部署，邀请码注册。
- M1 iOS/Mac：注册登录、聊天列表、会话、E2EE 文本、小文件原画质收发、"我的设备"、密钥备份。
- M2 扫码登录电脑、设备验证、Mac 端完善。方案见 [docs/M2.md](M2.md)。
- M3 传输引擎：iroh 直连/打洞 + tusd 离线中转 + 断点续传 + 后台转中转。
- M4 Windows（Tauri）。
- M5 推送、分享扩展、Live Activity、Live Photo。
- M6 群聊细节、搜索、举报拉黑、打磨。

## 开源复用
matrix-rust-sdk / matrix-rust-components-swift、tuwunel、iroh、tusd、Tauri、Sygnal（都是 Apache/MIT）。Element X iOS（AGPL）只参考做法、不拷代码。
