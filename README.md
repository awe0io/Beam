# Beam

端到端加密的聊天 App。iPhone 和 Mac 原生 SwiftUI（iOS 26 / macOS 26，系统液态玻璃），基于 Matrix 协议，消息和文件全部端到端加密，服务器只见密文。聊天列表顶部固定“我的设备”，自己的手机和电脑之间发原文件，不压缩。

An end-to-end encrypted chat app for iPhone and Mac, built on Matrix. Messages and files are encrypted on your device; the server only sees ciphertext. "My Devices" lets you send original-quality files between your own phone and computer. Available in Chinese and English.

## 现在能做什么

- **聊天**：好友私聊、加密私有群；发相册原图原视频（实况照片、HEIC、ProRes 原样）和任意文件（单个 100 MiB 以内）；左滑回复、改自己发的字、表情回应、草稿、网址点开；聊天列表搜索、真实头像；群里改群名、邀请成员。
- **我的设备**：自己的设备之间互传原文件，剪贴板里的图片一键发，主屏长按图标直达。
- **照片和文件**：每个聊天的附件按天分组，筛选照片、视频、文档。
- **账号和设备**：邀请码注册，默认用 Beam 的服务器，也能填自己的；扫码登录电脑；设备验证、已登录的设备列表；改密码；App 内注销账号。
- **加密和找回**：聊天恢复密码（能用相机扫），可以用通行密钥加密保存，换设备刷一次 Face ID 就找回以前的消息；对方换了加密身份先确认再发。
- **隐私**：Face ID 应用锁（Mac 上锁住所有窗口）；举报、拉黑；可以只发私有已读回执。
- **通知**：iPhone 远程推送只带事件 ID，通知扩展在本机解密再显示，服务器和推送网关看不到内容；Mac 在后台同步、本机发通知。
- **服务器管理**：管理员在 App 里发、收回邀请码，处理举报，帮人重置密码。
- 中文、英文两种语言。

## 进度

- 测试中：GitHub Releases 有免签 IPA（[最新版](https://github.com/awe0io/Beam/releases/latest)），同一版也传 TestFlight 内部测试。
- 下一步是 iOS 1.0 上架 App Store（全球，中国大陆除外），然后是 Mac 完善和 Windows（Tauri）。大文件局域网直连等上架以后再做。
- 里程碑和整体方案见 [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 文档

| 文档 | 内容 |
|---|---|
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | 选型、安全、iOS 的坑、里程碑 |
| [docs/DESIGN.md](docs/DESIGN.md) | 界面规范 |
| [docs/M2.md](docs/M2.md)、[docs/M4.md](docs/M4.md) | 扫码登录和设备验证；推送和通行密钥 |
| [docs/SERVER.md](docs/SERVER.md)、[server/](server/) | 服务端方案、部署、协议测试、巡检 |
| [docs/PRIVACY.md](docs/PRIVACY.md)、[docs/TERMS.md](docs/TERMS.md) | 隐私政策、用户协议（中英） |
| [docs/EXPORT_COMPLIANCE.md](docs/EXPORT_COMPLIANCE.md) | 出口合规（加密） |
| [AGENTS.md](AGENTS.md) | 开发约定：目录结构、构建测试、合并和发版 |

## 构建

工程用 XcodeGen 生成（`xcodegen generate`），聊天层依赖官方的 [matrix-rust-components-swift](https://github.com/matrix-org/matrix-rust-components-swift)。编译、测试、打包都在 GitHub Actions 的 macOS 上跑，见 `.github/workflows/apple.yml`；逻辑层单测：`swift test --package-path BeamKit`。服务器是 [tuwunel](https://github.com/matrix-construct/tuwunel)，可以自己部署（见 [server/](server/)）。

## 许可

GPL-3.0。用到的第三方代码见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。“我”页头像吸进灵动岛的效果来自 Innei 的 [Yohaku](https://github.com/Innei/Yohaku)（照 Telegram 做的），页面结构来自 Konstantin Stolyarenko 的 [Dynamic-Island-SwiftUI-Demo](https://github.com/stolyarenkoks/Dynamic-Island-SwiftUI-Demo)（MIT）。
