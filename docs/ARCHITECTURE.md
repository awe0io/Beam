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
- 选照片：iPhone 上附件面板里是自己用 PhotoKit 画的相册网格（`PhotoGrid`；系统内嵌的 PhotosPicker 半屏 ↔ 全屏会卡，见 DESIGN.md 硬规则 24），原文件用 `PHAssetResourceManager.writeData` 拿（编辑过的拿 `.fullSizePhoto` / `.fullSizeVideo`，否则原片），不经 UIImage 重编码；没给相册权限时退回系统的 PhotosPicker（`preferredItemEncoding: .current`）。Mac 上用 PhotosPicker。iCloud 原件下载进度还没做。Live Photo = 照片 + MOV 两份：发一条普通 `m.image`（别的客户端当静态照片），内容里加 `io.awe0.beam.live_photo` 字段带上加密的 MOV（EncryptedFile v2，自己用 AES-256-CTR 加密再 `uploadMedia`，SDK 的上传不加密；格式和测试见 `BeamCore/LivePhoto.swift`）。收到后用 `PHLivePhoto.request(withResourceFileURLs:)` 播放，用 PHAssetCreationRequest（`.photo` + `.pairedVideo`）存回相册。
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
- 我：已登录设备、聊天恢复密码（状态写在行尾）、存储与自动下载（行内菜单）、账号注销；服务器等放"高级"。
- 注册/登录分步一次问一项；扫码登录电脑后双方核对两位数字确认码。
- Mac：拖进窗口发送、⌘V 粘贴原图、菜单栏快捷投递。

## 本地化（英文版，2026-12-17 定）

全球上架（除中国大陆）要有英文。方案经 Codex 严审、Gemini 补充后定的：

- **代码照旧写中文原句，中文就是 key**。英文写在各模块的 `en.lproj/Localizable.strings`：App 在 `App/Resources/`，两个包在 `BeamKit/Sources/BeamCore/Resources/`、`BeamMatrix/Sources/BeamMatrix/Resources/`（`Bundle.module`，代码里 `String(localized: "中文", bundle: .module)`）。`zh-Hans.lproj` 的表由 `scripts/l10n.py sync` 从英文表生成（值和 key 一样），不手改。
- **用 `.strings`，不用 String Catalog**：`swift test`（SwiftPM 原生构建系统）对 `.xcstrings` 只拷贝不编译，查不到；`.strings` 在 `swift test` 和 Xcode 里都能用。这台 Linux 没有 Xcode，表本来就靠脚本维护。复数用 `en.lproj/Localizable.stringsdict`。
- **开发语言是英文**（`CFBundleDevelopmentRegion: en`，两个包 `defaultLocalization: "en"`）：系统语言既不是中文也不是英文时回落英文，App 和包要一致，否则日文系统会中英混着出。代价是**中文表必须完整存在**，否则中文用户会掉到英文表上；CI 在编好的 App 里核对三份资源都带 `en`、`zh-Hans` 两张表。工程的 `developmentLanguage` 仍是 zh-Hans（key 的语言，`-exportLocalizations` 用）。
- **繁体中文**：只有简中和英文时，繁体（zh-Hant、zh-HK）落到英文，不落到简中（2026-12-17 在 CI 上实测，`LocalizationTests`）。要照顾港台再加一份 zh-Hant。
- `swift test` 编出的资源包里目录是小写的 `zh-hans.lproj`（SwiftPM 的做法），Xcode 编进 App 的是 `zh-Hans.lproj`；系统挑语言不分大小写，查表都没问题，测试里比语言名时别分大小写。
- **不翻的字**（存进服务器、协议格式、程序要认的）：“我的设备”的房间名（也用来认旧房间）、邀请文字里认关键词的解析（中英都认）、举报理由的原始值和举报内容、管理房间的处置记录、设备名、OAuth 客户端名。那一行写 `// l10n: 不翻`，成段的用 `// l10n: 不翻 开始` / `结束`。只翻界面上显示的版本（举报理由界面上用 `ReportReason.title`）。
- **发给别人的字按发的人的界面语言写**：邀请文字、临时密码转交文字、粘贴图片的文件名（“Pasted Image.png”）。对方多半和发的人说同一种话；要程序认的部分（邀请码）中英两种都认。
- **不拿界面文字做判断**：比较“昨天”“继续”、按标题分组这类都改成按日期 / 状态判断。日期数字用 FormatStyle，不手拼“月日”“周几”和中文标点。
- **语序不同的占位符**：英文表里写带位置的 `%1$@`、`%2$lld`（中文 key 里是 `%@`、`%lld`），`scripts/l10n.py check` 按位置比对类型。别拼句子片段（“两边的” + “表情” + “不一样”），整句各写一条。
- **防漏翻**：
  - Linux（`apple.yml` 的 Localization 任务）：`scripts/l10n.py check` 核对中英两表、占位符；`--strict` 时代码里每句中文都要在表里或标了不翻。
  - Mac：编完核对 App 里的表；`xcodebuild -exportLocalizations` 按编译器实际抽出的 key（`%@` / `%lld`）和英文表对（`scripts/l10n-xliff.py`）。
  - 英文版做完之前两处都只提醒，做完改成失败。
- **英文语气**：短句、句首大写（sentence case），和中文一样不用技术词；Apple 的专有名词照 Apple 的写（Live Photo、Face ID、Passwords app、系统设置路径按英文系统实名）。术语：聊天恢复密码 = recovery key，我的设备 = My Devices，注销账号（自己）= Delete account，停用账号（管理员）= Deactivate account。
- 推送（以后的通知扩展）读不到主程序的表：通知里用的字放 BeamKit。

## 合规（上架才需要）
举报/拉黑 + EULA（1.2）、App 内注销账号（5.1.1(v)）、出口加密申报（用了非系统加密库）、PrivacyInfo.xcprivacy；中国区 IM 需要备案。

## 里程碑

2026-12-14 重排（用户决定开付费开发者账号、走 TestFlight、上架 App Store 全球除中国大陆、用通行密钥；Gemini 补漏，Claude 核实后定）：先把签名、推送、通行密钥和上架硬性要求做完，iOS 1.0 上架跑通日常聊天和 100 MiB 以内的原画质互传，再做大文件传输引擎和桌面端。

已完成：
- M0 仓库、AGENTS.md、DESIGN.md、云端工作流；服务器 tuwunel，反向代理用这台机器上 1Panel 的 OpenResty（原计划 Caddy，见 server/deploy/README.md），邀请码注册。
- M1 注册登录、聊天列表、会话、E2EE 文本、小文件原画质收发、“我的设备”、密钥备份。
- M2-1 OAuth 底座、M2-2 扫码登录电脑、M2-3 设备验证（方案见 [docs/M2.md](M2.md)）。

接下来（后面的依赖前面的）：
- **服务端底座（和 M2 收尾并行，M3 前完成）**：备份补上媒体并异地加密、恢复演练、带外告警、防爆盘限流、部署脚本、服务器协议测试。服务端各组件的做法统一见 [docs/SERVER.md](SERVER.md)。
- **M2 收尾**：合并 #35、#30、#33（已登录的设备页、忘了恢复密码重置身份）、#37；做 M2-5“对方身份变了”（#33 能重置身份后，好友那边不处理就会卡住发不出去，不能拖）；修 #34 里的高危项（refresh token 没存上会重放删设备、钥匙串读失败当成没登录、退出时没取消下载、验证控制器建得太晚和并发请求覆盖）。
- **M3 签名和底座**（等付费账号）：GitHub Actions 上用 App Store Connect API 钥匙自动签名、传 TestFlight（版本号单调递增）；定 App Group 和钥匙串共享组，聊天数据库、缓存挪进共享容器并排除 iCloud 备份（推送扩展要用）；`PrivacyInfo.xcprivacy`、出口合规键；服务器加通行密钥要的 `apple-app-site-association` 和数据库定时异地备份、磁盘告警；隐私政策和支持页。从免签包换到 TestFlight 是另一个 App，本机数据不带过去：换之前先存好恢复密码或留一台登录着的设备。
- **M4 推送和通行密钥**：部署 Sygnal + APNs；客户端注册只带事件 ID 的 pusher（服务器和网关看不到内容），退出时删掉；通知服务扩展用 SDK 的 NotificationClient 在本机解密显示（扩展内存只有约 24 MB，不能跑完整同步），主程序和扩展切 `.multiProcess` 跨进程锁。通行密钥（WebAuthn PRF）加密恢复密码存账号数据，新设备刷一次 Face ID 就找回；恢复密码只作备用，用过一次就换新并重新加密写回。
  - 令牌以共享钥匙串为准（2026-12-14 Gemini 审查，#52）：`CredentialVault` 现在优先用进程内存里的令牌。有了扩展就是两个进程：扩展刷新了令牌写进钥匙串，主程序还拿内存里的旧 refresh token 去刷，会撞上服务器的 `refresh_token_reuse_revoke`，整台设备被删。做 M4 时每次刷新前从共享钥匙串重读、写回也在跨进程锁里；进后台用 `beginBackgroundTask` 等同步和数据库停稳再挂起（防 `0xdead10cc`）。
  - 通行密钥用 Matrix 4S 的多把解锁键：通行密钥一把、恢复密码一把，互不影响。“恢复密码用一次就换新再加密写回”在拿不到 PRF 的设备上（Windows、不支持 PRF 的密码管理器）写不回去，单把钥匙会把这些设备锁在外面。
- **M5 iOS 1.0 上架**：App 内注销账号（`account/deactivate`，5.1.1(v)）；举报、拉黑和注册前用户协议（1.2）；去掉占位页（文件库、新建群聊：做出最小版或先藏起入口，2.1）；首版只上 iPhone（iPad 适配以后再说）；审核演示账号两个 + 一个邀请码；欧盟交易者声明；第三方资源许可核对（见 THIRD_PARTY_NOTICES.md）；正式图标。
- **M6 Mac 完善**：M2-6a/6b Mac 端完善；群聊管理细节、本机加密搜索、存储管理。
- **M7 Windows**：Windows（Tauri 2）。


## 以后再说：大文件传输（附加功能）

用户 2026-12-16 定：互传是附加功能，不和聊天并行。现在文件走 Matrix 加密附件（100 MiB 以内）就够用；下面这些等聊天稳定、上架以后真有需要再做，原来的设计留着备查。

- 原 M6 的大文件部分：自研传输引擎（iroh 直连 / 打洞 + 分块 AEAD）+ 部署 tusd 离线中转（配额、过期清理）；切后台转系统后台上传（要先落成加密文件）、Live Activity、传输时底栏附件、分享扩展。
  - 切后台转中转对几 GB 的文件不现实（后台时间不够落盘加密，公网又慢又费带宽）：局域网大文件切后台先暂停并提醒，回前台接着传；只有小文件转中转。
  - 信令“只发给已验证设备”：自己的设备有验证流程，好友的没有。做 M6 前先做好友验证（扫码 / 比对表情），或者对好友放宽为“只发给对方当前的身份”（身份变了照 M2-5 先确认）。
  - 直传不进聊天时间线，文件页就查不到：每次传完在会话里发一条加密的索引事件（文件名、大小、哈希，不带内容），文件页和搜索都看它。
  - Windows 端落盘前过滤 NTFS 非法字符（`<>:"/\|?*`、结尾的点和空格、`CON` 这类保留名）。

## 开源复用
matrix-rust-sdk / matrix-rust-components-swift、tuwunel、iroh、tusd、Tauri、Sygnal（都是 Apache/MIT）。Element X iOS（AGPL）只参考做法、不拷代码。
