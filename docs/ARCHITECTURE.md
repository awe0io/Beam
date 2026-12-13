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
- 选照片用 PHPicker，`preferredAssetRepresentationMode = .current`，`loadFileRepresentation` 取原文件，不经 UIImage 重编码；iCloud 原件下载显示进度。Live Photo = 照片 + MOV 两份，收到后用 PHAssetCreationRequest 合回实况照片。
- 发给"我的设备"保留全部 EXIF；发给别人时提示可去掉位置信息。HDR 缩略图做色调映射。
- 局域网发现用 Network.framework（NWBrowser/NWListener + NSBonjourServices），不用原始 UDP 多播（要特殊权限）。mDNS 只广播一次性匿名标识。
- 局域网直传要求停在前台（屏幕常亮）；切后台自动转成 URLSession 后台分块中转，Live Activity 显示进度。
- 分享扩展只把文件引用交给主 App 排队，自己不加密不上传。
- 首次注册就自动开启密钥备份，引导保存"聊天恢复密码"（可存 iCloud 钥匙串）。

## Mac 端的 Matrix SDK（待定）
M0 查到的事实（matrix-rust-components-swift 26.12.11，对应 matrix-rust-sdk `e80ca8e`）：
- 它的 `Package.swift` 只声明了 iOS 16，二进制 `MatrixSDKFFI.xcframework` 里只有 `ios-arm64` 和 `ios-arm64-simulator` 两份静态库，**没有 macOS，也没有 Mac Catalyst 和 x86_64 模拟器**。导入的模块名是 `MatrixRustSDK`。
- 上游 matrix-rust-sdk 的 `cargo xtask swift build-framework` 本身支持 macOS 目标（有 `--macos-deployment-target`），只是官方发布时没编。

现在的做法：`BeamKit` 包里纯 Swift 的 `BeamCore`（`MatrixSession` 协议、格式化、校验）两个平台都用，在 macOS 上 `swift test`；连 Matrix 的是单独的 `BeamMatrix` 包，只给 iOS 用。不放进同一个包用平台条件依赖：SwiftPM 的条件只管链接、不管编译，`swift test` 在 macOS 上照样去编 `MatrixRustSDK`，找不到 macOS 的库就失败（M0 第一轮 CI 踩过）。Mac 目标只链接 `BeamCore`，登录先用占位实现。模拟器只编 arm64。

可选的路（M2“Mac 端完善”之前要定，需要用户拍板）：
1. **自己编带 macOS 的 xcframework**：在 CI 的 mac 上用上游 xtask，钉在和官方 Swift 绑定同一个 matrix-rust-sdk 提交，加 `aarch64-apple-darwin`（需要的话再加 x86_64），产物发到本仓库 Release，`BeamKit` 用 `binaryTarget(url:checksum:)` 引用。Mac 是原生 SwiftUI。代价：和“不自己重包 matrix-sdk”这条冲突；每次升级 SDK 要在 mac 上编一次 Rust（几十分钟）。
2. **Mac 上先跑 iPad 版**（Apple 芯片的 Mac 直接运行 iOS App）：零成本，但不是原生 Mac 界面（菜单栏快捷投递、拖放、窗口行为受限），Intel Mac 不能用。
3. **请上游加 macOS 切片**：给 element-hq/matrix-rust-components-swift 提 issue。上游工具已支持，改动小，但时间不由我们定。

建议：先做 3，同时按 1 准备；上游一直不加就走 1。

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
- M2 扫码登录电脑、设备验证、Mac 端完善。
- M3 传输引擎：iroh 直连/打洞 + tusd 离线中转 + 断点续传 + 后台转中转。
- M4 Windows（Tauri）。
- M5 推送、分享扩展、Live Activity、Live Photo。
- M6 群聊细节、搜索、举报拉黑、打磨。

## 开源复用
matrix-rust-sdk / matrix-rust-components-swift、tuwunel、iroh、tusd、Tauri、Sygnal（都是 Apache/MIT）。Element X iOS（AGPL）只参考做法、不拷代码。
