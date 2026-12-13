# Beam

端到端加密的聊天 App，同时是手机↔电脑的原画质文件互传工具。iOS / macOS 原生 SwiftUI（液态玻璃），Windows 用 Tauri。Claude Code、Codex、Antigravity 都读这份。

## 产品定位

- **能和别人聊**：账号、好友私聊、群聊，基于 Matrix 协议，消息和文件全部端到端加密，服务器只见密文。
- **也是互传工具**：聊天列表顶部固定“我的设备”，自己的手机、Mac、Windows 电脑之间互传。
- **不压缩**：任何时候发的都是原文件（HEIC、ProRes、RAW、Live Photo 原样），不提供“压缩”选项。
- **局域网优先，外网走中转**：双方在线时同一网络直连，不同网络打洞，再不行走中转；对方离线时先把密文存到服务器。
- 中文优先。界面先读 `docs/DESIGN.md`，它优先于全局的 `~/.claude/skills/ui-design/SKILL.md`，两者冲突先指出来。
- 最低 iOS 26 / macOS 26，液态玻璃直接用，不做低版本退回。

## 先看

- `docs/ARCHITECTURE.md`：整体方案（选型、传输路径、安全、iOS 的坑、里程碑）。动架构前先看，定了新东西补进去。
- `docs/DESIGN.md`：界面规范。

## 选型（定了的，别自己换）

| 部分 | 用什么 |
|---|---|
| 聊天、E2EE | Matrix；iOS/Mac 用官方预编译的 `matrix-rust-components-swift`，不自己重包 matrix-sdk |
| 服务器 | tuwunel（内置 OIDC、Simplified Sliding Sync、扫码登录），邀请码注册，默认不开联邦 |
| 传文件 | 自研 Rust 传输引擎（iroh + 分块 AEAD），UniFFI 导出给 Swift，Windows 直接链接；离线中转用 tusd |
| 信令 | 只走 Matrix to-device 加密消息，不写进聊天时间线 |
| Windows | Tauri 2 |
| 许可 | GPL-3.0。Element X（AGPL）只参考做法，不拷代码 |

## 目录（随里程碑补全）

- `App/`：iOS + macOS 应用（SwiftUI 多平台）。工程由 `project.yml` 用 XcodeGen 生成，`.xcodeproj` 不进仓库。
- `BeamKit/`：Swift Package，逻辑尽量放这里，方便测试。
- `engine/`：Rust 传输引擎（M3 起）。
- `desktop/`：Windows 端 Tauri（M4 起）。
- `server/`：tuwunel、tusd、Caddy 的配置和部署脚本。
- `scripts/`：开发和 CI 脚本。

## 构建和测试

- 这台 Linux 跑不了 Xcode 和 Swift。本地能做的：Rust（`engine/`、`desktop/` 的后端）`cargo test`、前端 lint/tsc、起本地 tuwunel 用 `curl` 核实协议。
- Swift 全在 GitHub Actions 的 macOS runner 上跑（`.github/workflows/apple.yml`），做法照 Keel：
  - 先有一个 Linux 上的 Plan 任务决定这一轮干什么，没事干就不占 mac。
  - PR 上只占一台 mac：`BeamKit` 的 `swift test`，再用 XcodeGen 生成工程给模拟器编译 iOS 和 macOS。同一分支推了新提交自动取消旧的那轮。
  - 预览包：PR 加标签 `🚀 预览包`，另打一个免签 IPA，发成预发布 `pr-<编号>`（不占版本号），链接贴在 PR 评论里；再推就换新的，PR 关掉时 `preview-cleanup.yml` 删掉。动效、手感改动先发预览包给用户试，用户说行了再合并。
  - 截图只手动跑：`gh workflow run screenshots.yml --ref <分支>`，改界面的 PR 合并前跑一次。
  - `pr-size.yml` 按改动行数打 `size/XS`…`size/XL`（用 REST 打标签）。
  - `rerun-stranded.yml`：mac 没分到机器被取消的任务自动重跑。
- mac 任务跑在 `macos-26` 镜像。

## 正式服

- `https://beam.awe0.com`（tuwunel，在这台 Linux 上，Docker 容器 `beam-tuwunel`）。配置、位置、升级回滚见 `server/deploy/README.md`。
- 动线上服务（改配置、升级、清数据）前先跟用户说清影响和回滚办法。别在正式服上注册测试账号：第一个注册的账号会成为管理员，测试用本机临时 tuwunel。

## 合并和发版

- squash 合并。CI 绿、Codex 审查意见处理完就合；动效、手感类等用户点头。合并后删分支。
- 攒着发版：每天日本时间 21:00 跑一轮，main 上 App 相关代码自上一个正式版以来有改动才打免签 IPA、发 Release；要马上出版就 `gh workflow run apple.yml --ref main`。
- 版本号 `x.y.z`，每位一位数，在最新正式 Release 上加一，9 往前进位；`VERSION` 是起点。预览包不算。
- 签名：用户没有付费开发者账号，但有一张证书（第三方分发证书）。先发免签 IPA；之后把证书和描述文件放进仓库 Secrets 做正式签名。推送（APNs）能不能用取决于那张证书的描述文件带不带 `aps-environment`，接入前先核实。
- Release 一出来就把版本号和下载链接发给用户。
