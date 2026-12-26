# Beam

端到端加密的聊天 App；附带“我的设备”，自己的手机和电脑之间发原画质文件。iOS / macOS 原生 SwiftUI（液态玻璃），Windows 用 Tauri。Claude Code、Codex、Antigravity 都读这份。

## 产品定位

- **能和别人聊**：账号、好友私聊、群聊，基于 Matrix 协议，消息和文件全部端到端加密，服务器只见密文。
- **互传是附加功能，不和聊天并行**（用户 2026-12-16 定）：聊天列表顶部固定“我的设备”，自己的设备之间互传，走的就是普通的加密聊天附件。聊天的事优先，互传不单独排里程碑、不抢聊天的人手；服务端也一样，先把聊天要的（推送、上架要求、稳定）做完。
- **邮箱用来登录，账户 ID 用来找人，姓名是别人看到的名字**（用户 2026-12-22、23 定）：登录、找回密码认邮箱；加好友、二维码认账户 ID；界面上显示姓名，可以重名、随时改。账户 ID 注册时随机给，进去后一年能改一次，**只有点进一个人的主页才看得到**（私聊的聊天详情、`PersonSheet`），列表、群成员、弹窗里都只写姓名。界面上不说“用户名”。做法见 `docs/ACCOUNT_ID.md`；拿到账户 ID 一律问服务器是谁（`AccountIDs.find`），不自己拼 Matrix ID。
- **不压缩**：任何时候发的都是原文件（HEIC、ProRes、RAW、Live Photo 原样），不提供“压缩”选项。
- **大文件、局域网直连以后再说**：现在文件都走 Matrix 加密附件（单个 100 MiB 以内）。自研传输引擎（iroh 局域网直连、打洞）和 tusd 离线中转，等聊天稳定、上架以后真有需要再做。
- 中文优先，另有英文版（2026-12-17 起做）：代码照旧写中文，英文写进各模块的 `en.lproj/Localizable.strings`，改完跑 `scripts/l10n.py sync`；存进服务器、发给别人的字不翻，那一行标 `// l10n: 不翻`。做法和原因见 `docs/ARCHITECTURE.md`“本地化”。界面先读 `docs/DESIGN.md`，它优先于全局的 `~/.claude/skills/ui-design/SKILL.md`，两者冲突先指出来。
- 最低 iOS 26 / macOS 26，液态玻璃直接用，不做低版本退回。
- **要上架 App Store，全球除中国大陆**（用户 2026-12-14 定的，不用办备案）。付费开发者账号（个人）2026-12-17 开通：App Store Connect 里的 App 叫“Beam: Encrypted Chat”（主要语言英文，bundle ID `io.awe0.beam`，iOS + macOS）；签名在 GitHub Actions 的 Mac 上用 App Store Connect API 钥匙自动做，先走 TestFlight 内部测试（不审核）。上架审核要满足：聊天里能举报、拉黑；App 内注销账号（“我 → 注销账号”，`DeactivateAccountView`）；去掉占位页；隐私政策网址；给审核员的演示账号；出口合规（端到端加密，用户 2026-12-17 定：走开源公开可得的加密豁免，`ITSAppUsesNonExemptEncryption` 填 false，依据和通知邮件见 `docs/EXPORT_COMPLIANCE.md`；源码要一直公开，这条才成立）；欧盟要声明是否为交易者。
- 许可和法律文档（用户 2026-12-14 定的）：Beam 保持 GPL-3.0（用户是唯一版权人，可以上架；收外部贡献前再议）。“我”页灵动岛头像（Yohaku 移植、遮罩关键帧来自 Telegram）先保留，用户去问原作者要许可。隐私政策、用户协议在 `docs/PRIVACY.md`、`docs/TERMS.md`（中英），App 里链 GitHub 上的这两页；内容要和服务器实际存的、App 实际做的一致，改功能时顺手核对；隐私清单 `App/Resources/PrivacyInfo.xcprivacy`（用到的“要说明原因”的接口、收集的数据）也一起核对。不另设联系邮箱（用户 2026-12-16 定的）：Beam 是可以自托管的开源项目，App 里能自己注销账号；App Store Connect 的隐私政策网址、技术支持网址填 GitHub 上的这两页和仓库。

## 先看

- `docs/ARCHITECTURE.md`：整体方案（选型、传输路径、安全、iOS 的坑、里程碑）。动架构前先看，定了新东西补进去。
- `docs/DESIGN.md`：界面规范。
- `docs/APPLE_SERVICES.md`：付费开发者账号能用的苹果服务怎么接（#203），做哪项先看哪项。
- `docs/RICH_MESSAGES.md`、`docs/CALLS.md`：位置、投票、文字格式、语音消息；一对一通话的方案。
- `docs/EXPORT_COMPLIANCE.md`：出口合规（加密）走哪条豁免、为什么、通知邮件。动加密相关的依赖或仓库可见性前先看。
- `docs/SERVER.md`：服务端方案（优先级、运维底座、协议测试、推送 / 举报 / 邀请码等组件怎么做）。动服务器前先看。

## 选型（定了的，别自己换）

| 部分 | 用什么 |
|---|---|
| 聊天、E2EE | Matrix；iOS/Mac 用基于官方 `matrix-org/matrix-rust-components-swift` 的公开分支 `awe0io/matrix-rust-components-swift`（带 macOS 切片，对应 `awe0io/matrix-rust-sdk` 分支 `beam-26.12.07`；2026-12-17 用户定：为加密 `m.reaction` 和加密取消表情回应 `io.awe0.beam.reaction.remove` 自编发布） |
| 服务器 | tuwunel（内置 OIDC、Simplified Sliding Sync、扫码登录），邀请码注册，默认不开联邦 |
| 传文件 | 现在：Matrix 加密附件。以后（附加功能，聊天上架后再说）：自研 Rust 传输引擎（iroh + 分块 AEAD），UniFFI 导出给 Swift，Windows 直接链接；离线中转用 tusd |
| 信令 | 只走 Matrix to-device 加密消息，不写进聊天时间线 |
| 一对一通话 | WebRTC（`stasel/WebRTC` 预编译包，只给 iOS）+ CallKit，转发用自己服务器上的 coturn，见 `docs/CALLS.md` |
| Windows | Tauri 2 |
| 许可 | GPL-3.0。Element X（AGPL）只参考做法，不拷代码 |

## 目录（随里程碑补全）

- `project.yml`：XcodeGen 工程描述，`.xcodeproj` 不进仓库（`xcodegen generate` 生成）。主要目标：
  - `Beam`：iOS 26 应用，bundle id `io.awe0.beam`，链接 `BeamCore`（BeamKit）和 `BeamMatrix`。
  - `BeamMac`：macOS 26 应用，同一个 bundle id、同一份 `App/` 源码，也链接 `BeamCore` 和 `BeamMatrix`（见 `docs/ARCHITECTURE.md`“Mac 端的 Matrix SDK”）。
  - `BeamUITests`：iPhone 上截图用的 UI 测试。
- `App/`：iOS + macOS 共用的 SwiftUI 源码，平台差异用 `#if os(...)`。
  - `BeamApp.swift`：入口；第一次打开先看欢迎页（`WelcomeView`，开源包 GlassIntroKit 用液态玻璃写一个“hello”，写完自己进登录页，没有按钮，放过一次记 `hasSeenWelcome`，做法见 docs/DESIGN.md“欢迎页”），没登录走分步登录（`SignInView`，首屏是能拨动的粒子标志，填写页每一步粒子变成信封、锁这些图形；上浮标签的输入框、验证码格子、规则清单在 `SignInStepViews`，规则的内容在 `Models/SignInRules.swift`，没有显卡时的标志在 `SignInBrandViews`，iOS 输入框是 `Support/SteadyTextField.swift`），登录后进 `MainView`（iOS 底栏两栏（聊天、我），一直完整显示、不随滚动收起；Mac 用 `NavigationSplitView` 侧边栏）。启动和回到前台时后台核对令牌。
  - `Models/`：`AppModel`（当前账号、聊天列表，界面只通过它碰 `MatrixSession` 和 `ChatService`；钥匙串有令牌就先进主界面，服务器说令牌失效才退回登录页；登录后建聊天服务开始同步，回到前台重新开始、退到后台停；退出登录删掉本机聊天库；每个会话没发的字记在 `drafts`，只放内存不落盘，因为聊天库是加密的、UserDefaults 是明文）、`SignInModel`（一次一项，走哪几步按模式和服务器算（`flow`）；登录和注册共用一个入口（用户 2026-12-23 定），填了邮箱由服务器说注册过没有（`decidesByEmail`，靠注册发码接口的 `M_THREEPID_IN_USE`）：登录是邮箱 → 密码，能用验证码重置密码；注册是邮箱 → 验证码 → 密码 → 姓名（必填）→（服务器要时）邀请码，账户 ID 随机给（`assignsID`）；不会用邮箱登录的自建服务器照旧分登录、注册两个按钮，用用户名。注册先不带邀请码调一次，要了再填。默认用 Beam 的服务器 beam.awe0.com、界面上不提服务器，“用自己的服务器”单独一行，选了才多一步填域名（用户 2026-12-16 定的））、`AccountIDs`（自己和别人的账户 ID：显示成什么、填的是谁、改）。
  - `Views/`：欢迎页、聊天 / 我 两页、登录页、会话页（`ConversationView`，2026-12-18 起照 Luma：顶上正中头像 + 名字玻璃胶囊，点了推进聊天详情 `RoomDetailsView`；消息气泡、日期分隔、自己最后一条下面“已读 / 已发送”、悬浮玻璃输入栏；左边相册按钮弹出附件面板发相册原图原视频和“文件”里的文件（iPhone 上相册网格是自己用 PhotoKit 画的 `PhotoGrid`，原文件由 `Support/PhotoLibrary.swift` 的 `PhotoOriginals` 拿；系统内嵌相册半屏 ↔ 全屏会卡，见 docs/DESIGN.md 硬规则 24），照片直接显示在气泡里，点附件下载原文件用快速查看打开；iPhone 上左滑气泡回复（`SwipeToReply`，只认往左横着拖，不抢列表滚动和返回手势））、共用组件（空状态、状态卡片、分隔线）。聊天页的“添加好友”填账户 ID 开加密私聊；“新建群聊”（`NewGroupView.swift`）填群名、一个个加人（当场问服务器核对，只列名字），建加密私有群；群聊详情右上角“邀请成员”用同一套加人组件；别人的邀请在列表里点一下接受或拒绝；已加入的聊天左右滑：已读 / 未读、置顶、静音、删除（`RoomSwipeActions`）。“照片和文件”（`MediaBrowserView`）：SDK 只留附件的时间线（`ChatService.openMedia`），按天分组，右上角菜单筛选 全部 / 照片 / 视频 / 文档；聊天详情里进，“我的设备”没有详情页、点顶上的头像或名字直接进；不单独占底栏一栏（用户 2026-12-25 定）。
  - 位置、投票、文字格式、语音消息（做法见 `docs/RICH_MESSAGES.md`）：入口 `Views/AttachmentActions.swift`；`Views/LocationShareView.swift`（定位 `Support/LocationFinder.swift`）、`Views/PollViews.swift`、`Views/FormattedComposer.swift`（和 `AttributedString` 互换 `Support/RichText.swift`）、`Views/VoiceViews.swift`（`Support/VoiceRecorder.swift` 录、`Support/VoicePlayer.swift` 放，全 App 一次一条）。
  - `Views/RootHeader.swift`：聊天页（一级页面）的顶栏（照 Luma）：保留系统导航栏、拿掉系统标题，左上只放标题（不放头像）。
  - `Views/CardList.swift`：浅灰底白卡片列表的行和卡片（`MeGroup` / `MeRow` / `SettingsRowLabel` 等），“我”页和聊天详情共用；“我”的二级页面用 `MePage` + `MeSection`，和首页一个样（docs/DESIGN.md 硬规则 28）。
  - `Views/PrivacyAndSecurityView.swift`：“隐私和安全”页（分组参考 Telegram 隐私和安全页，图标和“我”首页一样是单色线稿）：集中放已屏蔽的用户、面容 ID / 触控 ID 锁、通行密钥、登录密码、邮箱登录和 Apple 登录。
  - `Views/RecoveryKeyView.swift` / `Views/RecoveryKeyEntry.swift`：纯通行密钥保护与恢复（不再展示、拷贝、导出或手输 48 位恢复密码，Mac / Windows 通过已恢复的 iPhone 扫一扫或设备验证同步；方案见 `docs/PASSKEY_AND_PRIVACY.md`）。
  - `Views/ProfileEditView.swift`：“我 → 编辑资料”（姓名、账户 ID 两行）和改账户 ID 的页（一年一次）。
  - `Views/PersonSheet.swift`：一个人的主页（头像、姓名、账户 ID、开始聊天、拉黑）：群成员、邀请你的人、扫好友二维码都进它。
  - `Views/ScanToSignInView.swift`：“扫一扫”（聊天页“＋”菜单和“我”页都能进）：扫好友的“我的二维码”（`https://beam.awe0.com/u/<账户 ID>` 通用链接或 matrix.to 链接，`MatrixUserID.fromQRCode`）直接开私聊；扫电脑上 Beam 的登录码（以 `MATRIX` 开头）先验证机主再让电脑登录。
  - `Views/MeTopBar.swift`：“我”页顶栏 `MeToolbar`（参考 WhatsApp，放在系统导航栏里，不藏导航栏）：左上搜设置（`SettingsSearchSheet`），右上胶囊里“我的二维码”（`MyQRCodeSheet`，`beam.awe0.com` 账号用 `https://beam.awe0.com/u/<账户 ID>` 通用链接、自托管账号用 matrix.to 链接）和编辑资料。
  - `Support/ContactLink.swift`：系统相机扫好友二维码（`https://beam.awe0.com/u/<账户 ID>` 通用链接）、聊天里点好友链接的接住和确认页（`IncomingContactLinks` / `ContactLinkPrompt`）：锁屏、未登录时先暂存，解锁进入主界面后弹加好友确认，不静默建房间；退出登录清空。
  - `Support/SensitiveMedia.swift`：本机敏感图片 / 视频识别（`SensitiveMedia`、`SensitiveContentAnalysis`）：只在系统“敏感内容警告”开启且签名带能力时对别人发来的图片和视频运行，结果只放内存；判断完前只显示占位，敏感和检查失败分开遮盖，退后台、上锁重新盖上，退出登录清空。
  - `Views/Loading.swift`：全 App 等待的样子（骨架、三个小点、上传下载进度圈、0.3 秒后才出现的 `Delayed`），不用转圈的 `ProgressView()`（docs/DESIGN.md 硬规则 27）。
  - `Support/ThumbnailCache.swift`：气泡和“照片和文件”的小图，所有会话共用的内存缓存，退出登录清空。
  - `Support/AvatarCache.swift`：聊天列表头像（`RoomAvatar`）的内存缓存，退出登录清空；下载和本机存储交给 SDK（`ChatService.avatarThumbnail`）。
  - `Support/OutgoingFiles.swift`：要发的原文件先拷进临时目录，读出类型、大小、宽高、时长（不转码不压缩）。
  - `Support/AppLock.swift`：应用锁（“我”页的“Face ID 锁”）。开着时退到后台就锁，回来自动弹一次 Face ID（不行用锁屏密码）；iPhone 上不在前台就盖住界面，多任务界面看不到聊天；锁屏放在单独的高层级窗口里，盖得住弹着的面板和全屏看图。
  - `Support/Notifications.swift`：通知（`PushNotifications`）：通知权限（第一次进聊天列表时问，“我 → 通知”一行看状态）、点通知等解锁后进会话、前台正在看的会话不弹、角标跟聊天列表未读走。iPhone 签了 App Group 的包（TestFlight / App Store）走远程推送（APNs token + `AppModel.reconcilePush` 注册 pusher，退出先换掉推送记号再限时删）；Mac 走本机同步触发的本地通知，不注册 pusher。
  - `Support/MacAppLifecycle.swift`：Mac 应用代理与同步生命周期（`MacAppDelegate` / `MacAppLifecycle` / `MacWindowVisibilityProbe`）：安装通知代理；窗口切走、最小化、隐藏或全关后留在 Dock 继续同步收本地通知，只在系统休眠和退出时停同步、唤醒自动恢复；跟踪 `NSApp.isActive` 与窗口未最小化供会话页判断是否真在前台；点通知时激活并恢复/重开主窗口。
  - `Support/PasskeyService.swift`：通行密钥（WebAuthn PRF，RP ID `beam.awe0.com`），只在本机算出对称钥匙配合 `BeamCore/PasskeyRecovery.swift` 加解密聊天恢复密码，密文存进账号数据 `io.awe0.beam.passkey_recovery`（写前现读、最多 5 条）。只有签了 Associated Domains 的 iOS 包启用。
  - `Support/AppleSignIn.swift`：苹果登录（只有签了的 iOS 包、只在 Beam 自己的服务器上有）。弹系统的苹果登录拿身份令牌，核对和登录走 `AppModel.confirmWithApple` 等几个方法（网络那层在 BeamCore 的 `AppleAccount.swift`）；登录页的“通过 Apple 继续”、“我 → Apple 登录”（`AppleAccountView`）、用 Apple 确认来设密码和注销都用它。
  - `Support/InAppBrowser.swift`：`.opensWebLinksInApp()`，这一页点到的网页链接在系统的应用内浏览器（SFSafariViewController）里打开；会话页用。Mac 照常用默认浏览器。好友链接两个平台都直接弹这个人的主页。
  - `Support/DayClock.swift`：本地的“今天”，跨午夜、换时区、回到前台时更新；写“今天 / 昨天”的地方把它的 `today` 传给 `RelativeDay`，过了零点跟着重画。
  - `Support/LineArt.swift`：自己画的线稿和动作（`LineClip` 解析 `Resources/TabIcons`、`Resources/EmptyArt` 里的 JSON），底栏图标和空白页大图标（`LineArtView`）共用。
  - `Support/Dust/`：登录首屏和填写页的粒子（Metal）。`DustFigure` 把标志和每一步的图形（`DustForm`）拆成粒子（照 `BrandBody` 描的坐标，换图标要跟着改），`DustSimulation` + `DustShaders.metal` 管物理（两边的结构逐个字段对应，改一边要改另一边，`DustTests` 核对大小），`DustView.swift` 是画布、坐标换算和接手指的那层。样子和省电的约定见 docs/DESIGN.md“登录首屏”。
  - `Support/Theme.swift`：动效参数（snappy / standard / gentle）、页面底色和表面色、状态色。
  - `Support/UITestLaunch.swift`：UI 测试的启动参数（外观、直接登录演示账号），只在 `#if DEBUG` 里。
  - `Views/LaunchSplash.swift`：开屏的接续（iOS）。系统开屏是 `project.yml` 里 `UILaunchScreen` 的纯白 / 纯黑底 + 正中气泡（资源 `LaunchBackground`、`LaunchLogo`，欢迎页的 `WelcomeMark`、登录动效用的 `BrandBody`、`BrandBeam` 两层也由 `scripts/launch-logo.py` 从应用图标抠出，换图标后重跑）；进主界面时画同一帧停 0.5 秒、气泡放大一点淡出，进欢迎页时放大到和欢迎页的标志一样大，直接进登录页时交由 `SignInView` 原位接手、化成粒子上移。
  - `Views/ImageViewer.swift`：iPhone 上点开图片的看图页（不用快速查看），左右滑看同一个聊天里的其他图片，能原样存进相册（实况照片存成实况照片）。
  - `Calls/`：一对一语音、视频通话（只有 iPhone，做法见 `docs/CALLS.md`）：`CallCenter` 把状态机、信令、系统来电界面、WebRTC 接在一起；通话页在单独的窗口里（`CallWindow`），收起来是一颗浮标。聊天里的通话记录和右上角的电话按钮在 `Views/CallRecordViews.swift`。
- `BeamKit/`：Swift Package（iOS 26 / macOS 26），逻辑尽量放这里，方便测试。不依赖 Matrix SDK，在 macOS 上 `swift test --package-path BeamKit`。
  - `BeamCore`：纯 Swift，两个平台都用。
    - 账号：`MatrixAccountClient`（URLSession 直接调 Matrix 接口：`.well-known` 发现、登录、注册（注册令牌 UIAA）、查用户名、whoami、退出，errcode 翻成人话）；`CredentialStore` / `KeychainCredentialStore`（服务器、用户 ID、设备 ID、访问令牌存钥匙串，不存密码）；`MatrixSession` 协议和实现 `RESTMatrixSession`。聊天层拿它存的 `MatrixCredentials` 去 matrix-rust-sdk 的 `restoreSession`。`PlaceholderMatrixSession` 只给 UI 测试的演示账号用。
    - 聊天：`Chat.swift` 里的 `ChatService` / `ChatRoom` 协议、`RoomSummary`、`ChatMessage`、SDK 增量的通用版 `ListDiff`（`Array.apply` 可测）、UI 测试用的 `UnavailableChatService`；`LocalNotificationPlanner`（Mac 本地通知规划器：基线去重、新消息/邀请判定、已读清理、应用锁隐藏内容）。
    - `EmailDraft`：正在填的邮箱还差什么、错在哪、域名是不是打错了（登录填写页边打边看）。
    - `FormattedText`（带格式的字 ⇄ `formatted_body` 的 HTML，自己的小解析器）、`Poll`（票数、点一下选成什么）、`VoiceNote`（波形、时长）。
    - `MessageText`：消息里的网址认成可点链接（只在本机认，不请求网页预览）。
    - `MatrixUserID`（含“添加好友”输入的解析 `contact(fromInput:defaultServer:)`）、服务器地址校验 `HomeserverAddress`、文件大小 `FileSize`、日期分组标题 `RelativeDay`。
  - `Tests/BeamCoreTests`：单元测试（Swift Testing）。账号接口用 URLProtocol 桩，响应格式照本机 tuwunel 实际返回的抄。
- `BeamMatrix/`：连 Matrix 的那一层，单独一个 Swift Package，iOS 和 Mac 都用。`MatrixChatService`（actor）：拿账号层的凭据 `restoreSession`，每个账号 + 设备一份 SQLite 库（Application Support / Caches 下的 `Matrix/<用户>-<设备>`，不进 iCloud 备份），SyncService 同步（第一次问服务器用哪种 Sliding Sync 并记下），RoomListService 出列表，Timeline 出会话；没起名字的会话（私聊、没填群名的群）由 `ChatPeople` 按里面的人拼名字，不用 SDK 算的（写死了英文，还会数错人数），通知扩展也用它；消息编号（`ChatMessage.id`）由 `MessageIDs` 给，退到后台重建时间线后同一条消息还是同一个号，不直接用 SDK 的 `uniqueId`；“我的设备”会话的 ID 记在账号数据 `io.awe0.beam.my_devices`，第一次用时建。依赖公开分支 `awe0io/matrix-rust-components-swift`（模块 `MatrixRustSDK`，静态库，版本钉在它的 `Package.swift` 的 `matrixSDK`）。不要并回 BeamKit：BeamKit 的 `swift test` 不用拉 SDK 的二进制。
- `NotificationService/`：iOS 通知服务扩展（`io.awe0.beam.notification`），推送到了在本机解密再显示（`BeamMatrix` 的 `NotificationDecryptor`，只读开库、多进程锁、不刷新令牌），做法见 `docs/M4.md`。和主程序共用 App Group `group.io.awe0.beam`。推送里的字一律不用（网关不可信）：认不出这次登录的记号（`PushSession`）、解不开、开了应用锁、超时都只显示“新消息”。推送的约定（网关、appID、`default_payload`、显示的字）在 BeamCore 的 `Push.swift`。通知上的发信人头像走通信通知（`Communication.swift`），不捐赠给系统。
- `ShareExtension/`：系统分享菜单里的 Beam（`io.awe0.beam.share`，只有 iPhone），做法见 `docs/APPLE_SERVICES.md` 第 2 项。只把东西原样存进 App Group 的收件箱（BeamCore 的 `ShareInbox`，按登录记号 `ShareSession` 隔开），不开聊天库、不拉起主程序；主程序回到前台、解锁后由 `App/Support/SharedItems.swift` 弹“发给谁”（`ShareTargetSheet`），选好交给会话页照常发。界面上的字在 BeamCore 的 `ShareText`。
- `BeamMacTests/`：App 的单元测试（Swift Testing，挂在 Mac 版上跑，不开模拟器）：退出 / 失效 / 注销的先后、认证误报后重建、会话页关掉时的发送和下载、欢迎页的标志轮廓、登录首屏的粒子。聊天服务、会话、账号接口用 `Support.swift` 里的桩。和 `BeamMatrix/Tests`（下载落盘、扫码审批页、通知扩展和退出抢着来）一起由 `BeamMac` 方案跑，PR 上的“Test macOS”那步就是。
- `BeamUITests/`：UI 测试。`ScreenshotTests` 逐页截图，`scripts/screenshots.sh` 跑它；`SignInWalkthroughTests` 登录注册走查，`scripts/record-signin.sh` 跑它并录屏。
- `Vendor/GlassIntroKit/`：欢迎页用的开源包，收进来改过按钮位置和样子、加了只写 hello 的 `GlassGreeting`（Apache-2.0，改了什么、怎么升级见它的 README）。
- `engine/`：Rust 传输引擎（附加功能，聊天上架以后再说）。
- `desktop/`：Windows 端 Tauri（M7 起）。
- `server/`：tuwunel、tusd、Caddy 的配置和部署脚本；`server/README.md` 写了本机临时 tuwunel 的用法和核实结果。**不要在正式服 beam.awe0.com 上注册测试账号**（第一个注册的成为管理员），协议用本机 tuwunel 核实。
- `server/mailcode/`：邮箱验证码和邮箱登录（Python，`beam-mailcode` 容器）：收 tuwunel 发的验证邮件，换成 6 位验证码经真正的邮件服务器发出去，用户填对了替他完成验证；`login.py` 按邮箱登录、换邮箱（tuwunel 只认用户名）。App 这边是 BeamCore 的 `EmailAccount.swift`、App 的 `EmailCode` 和 `EmailAccountView`。`apple.py` 是苹果登录的服务端，`usernames.py` 是账户 ID 登记（接口都写在文件开头）。发信地址、邮件服务器、密码只写在服务器的 `/opt/beam/mailcode/`，仓库里一律 example.com（用户 2026-12-22 定：代码公开，不带个人信息）。改了在 `server/mailcode` 里跑 `python3 -m unittest` 和 `server/tests/run.sh`。
- `server/monitor/`：外部巡检 `check.sh`（`server-health.yml` 每 15 分钟跑，日志在公开仓库里，只写状态不写服务器报错原文；同一个故障只失败一次，没好之前是绿的，摘要里写“还没好”，所以核对正式服别只看红绿）；改了它跑一下 `test-check.sh`（不联网，造几种备份出错的健康数据核对告警）。`watch-github.sh`（正式服上 ubuntu 用户的定时器 `beam-watch-github.timer` 每 15 分钟跑）反过来盯 GitHub：巡检 20 分钟没跑就触发，定时工作流因仓库不活跃被停就重新启用；改了跑 `test-watch-github.sh`。
- `server/tests/`：服务器协议测试。`run.sh [版本]` 用 `server/deploy/tuwunel.toml` 和 `docker-compose.yml` 里的版本在 Docker 里起一台全新的 tuwunel，`protocol.py` 逐条核对 App 和运维脚本依赖的服务器行为（注册、邀请码、举报格式、管理接口、注销、上传上限、SIGUSR2 备份）。App 新依赖了服务器的什么行为，顺手在这里加一条。升级 tuwunel 先过这套。`test-backup.sh`（不联网）在临时目录里跑 `beam-backup.sh`、`beam-media-cleanup.sh`，造几种出错的情况；改了这两个脚本跑一下。
- `scripts/`：开发和 CI 脚本。
  - `dev-tuwunel.sh`：本机临时 tuwunel（`127.0.0.1:18990`，令牌 `beam-dev-token` 注册，不开联邦，数据每次清空）。只用这个端口和自己的数据目录，别碰本机别的服务。
  - `screenshots.sh`：iPhone 模拟器上跑 UI 测试，导出浅色、深色截图。
  - `record-signin.sh`：iPhone 模拟器上连假服务器 `fake-homeserver.py`（mac 上跑不了 tuwunel，只有登录注册的几个接口，格式照 tuwunel 实际返回的抄），把注册、登录走一遍并录屏。改了登录页的动画、键盘就跑：`gh workflow run screenshots.yml --ref <分支> -f signin=true`。
  - `simulator.sh`：上面两个共用的函数（挑 iPhone 模拟器、编译、启动、导出截图），`source` 进来用。
  - `asc-dev-certs.py`：吊销云端传 TestFlight 时 Xcode 自动建的开发证书（“Created via API”；每轮新 runner 建一张，私钥随 runner 删掉，攒到上限签名就失败，2026-12-18）。`apple.yml` 每轮开头清掉超过 2 小时的、传完吊销这一轮建的；人在 Xcode 里建的证书不碰。
  - `rerun-stranded.sh`：mac 没分到机器的任务自动重跑（`rerun-stranded.yml` 调它）。
  - `call-sounds.py`：合成来电铃声 `ring.caf` 和等待音 `ringback.caf`。
  - `launch-logo.py`：从应用图标抠出开屏标志 `LaunchLogo`、欢迎页标志 `WelcomeMark` 及登录品牌动效的气泡层 `BrandBody`、折射光束层 `BrandBeam`（浅色、深色两套，透明底），换了图标重跑。
  - `l10n.py`：翻译表工具（`sync` 生成中文表、`check [--strict]` 核对、`missing` 列还没翻的）；`l10n-xliff.py`：Mac 上按 `-exportLocalizations` 导出的 key 核对英文表。
- `.github/workflows/`：`apple.yml`（Plan → 编译测试 → 发版、传 TestFlight）、`screenshots.yml`、`pr-size.yml`、`rerun-stranded.yml`、`server-protocol.yml`（运维脚本测试和服务器协议测试：改服务器配置的 PR、每周一用 tuwunel 最新版、手动）、`server-health.yml`（正式服巡检）。

## 构建和测试

- 这台 Linux 跑不了 Xcode 和 Swift。本地能做的：Rust（`engine/`、`desktop/` 的后端）`cargo test`、前端 lint/tsc、起本地 tuwunel 用 `curl` 核实协议。
- Swift 全在 GitHub Actions 的 macOS runner 上跑（`.github/workflows/apple.yml`），做法照 Keel：
  - 先有一个 Linux 上的 Plan 任务决定这一轮干什么，没事干就不占 mac。
  - PR 只在改了 App 编译用得到的路径时才跑（`apple.yml` 顶上的 `paths` 白名单，App 编译新依赖了别处的文件要加进去）；只改服务器、文档、别的工作流的不占 mac。
  - PR 上只占一台 mac：`BeamKit` 的 `swift test`，再用 XcodeGen 生成工程给模拟器编译 iOS 和 macOS。同一分支推了新提交自动取消旧的那轮。
  - **不打预览包**（用户 2026-12-17 定，有 TestFlight 了；原来的合集预览包 `preview-batch` 已删）。要给用户先试的 PR（动效、手感这类截图看不出的）：PR 描述照旧写 `## 要试`（在哪个页面、做什么操作、应该看到什么），在它的分支上传一个 TestFlight 包 `gh workflow run apple.yml --ref <分支> -f testflight=true`，传上去后把 build 号和“要试”清单一起发给用户；用户说行了再合并。几个 PR 要一起试，就叠在一个分支上传一次。别的 PR 合进 main 后马上发版进 TestFlight（见“合并和发版”）。
  - 截图只手动跑：`gh workflow run screenshots.yml --ref <分支>`，用户要看才跑。
  - `pr-size.yml` 按改动行数打 `size/XS`…`size/XL`（用 REST 打标签）。
  - `rerun-stranded.yml`：mac 没分到机器被取消的任务自动重跑。有它在，会话不手动 `gh run rerun`，免得重复排队。
- mac 任务跑在 GitHub 的 Xcode 27 镜像（`runs-on: xcode-27`，macOS 27，`setup-xcode` 选 `latest-stable`），用 iOS 27 SDK 编译（用户 2026-12-18 定：App Store Connect 2027 年 4 月起只收 iOS 27 SDK 编的包，提前换）。原来的 `macos-26` 镜像只有 Xcode 26。

## SwiftUI 踩过的坑

- `.buttonStyle(.plain)` 的按钮只认标签里实际画出来的像素，`.frame` 撑出来的透明部分点不到。图标按钮（尤其套了 `.glassEffect(.interactive())` 的圆按钮）一定给标签加 `.contentShape(...)`，否则玻璃按下会亮、动作却时灵时不灵（2026-12-13 用户录屏查出来的，聊天输入栏的“+”）。

## 正式服

- `https://beam.awe0.com`（tuwunel，在这台 Linux 上，Docker 容器 `beam-tuwunel`）。配置、位置、升级回滚见 `server/deploy/README.md`。
- 动线上服务（改配置、升级、清数据）前先跟用户说清影响和回滚办法。别在正式服上注册测试账号：第一个注册的账号会成为管理员，测试用本机临时 tuwunel。

## 合并和发版

- squash 合并。CI 绿、Codex 意见看过就合（不等它重审）：合并前等它出评论，从推送算起最多等 10 分钟，超时照常合（用户 2026-12-17 定）；动效、手感类等用户点头。合并后删分支。
- 合并就发版（用户 2026-12-17 定，原来攒到每天 21:00）：App 相关的 PR 合进 main 后，合并的会话马上 `gh workflow run apple.yml --ref main` 打免签 IPA、发 Release、传 TestFlight，不等定时。触发前先 `gh run list --workflow apple.yml --branch main` 看一眼：已经有一轮在排队或在跑、而且它的提交包含你合的那个，就不再触发，免得两轮抢同一个版本号。每天日本时间 21:00 的定时那轮只是兜底（main 上 App 代码自上一个正式版以来有改动才发）。
- 版本号 `x.y.z`，每位一位数，在最新正式 Release 上加一，9 往前进位；`VERSION` 是起点。
- 签名和 TestFlight：发版那轮（定时或手动）打完免签 IPA 后，`apple.yml` 的 “Upload to TestFlight” 用 App Store Connect API 钥匙让 Xcode 自动签名（发布证书苹果云端管，runner 上不放证书），传 TestFlight；版本号同 GitHub Release，build 号是 run_number。钥匙在仓库 Secrets（`ASC_KEY_P8`、`ASC_KEY_ID`、`ASC_ISSUER_ID`、`APPLE_TEAM_ID`），本机副本在 `~/.config/appstoreconnect/`。PR 分支上给用户先试：`gh workflow run apple.yml --ref <分支> -f testflight=true`（只传 TestFlight，不发 Release；版本号是下一版的，build 号照样递增）。这一步暂时失败只出警告、不挡发版。推送（`aps-environment`）、App Group、Associated Domains 已经签上；Mac 版以后接。
- Release 一出来就把版本号和下载链接发给用户。
