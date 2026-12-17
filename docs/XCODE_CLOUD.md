# TestFlight 包用 Xcode Cloud 打

用户 2026-12-17 定的。GitHub 的 mac 常排队，TestFlight 包就交给苹果的 Xcode Cloud（付费开发者账号每月含 25 小时，用不完不累积）。签名和上传都由苹果做，不用在 GitHub 放钥匙。

GitHub Actions 照旧管 PR 编译测试、免签 IPA、GitHub Release（`apple.yml`）。两边分工：

| 做什么 | 在哪 |
|---|---|
| PR 编译、单测、模拟器编译 | GitHub（`apple.yml`） |
| 每天发版：免签 IPA、GitHub Release、打标签 `vX.Y.Z` | GitHub（`apple.yml`） |
| 发版的 TestFlight 包 | Xcode Cloud 工作流“发版”：看到新标签 `v*` 就签名、传 TestFlight（能提交审核） |
| PR 分支给用户先试 | Xcode Cloud 工作流“分支试用”：`scripts/xcode-cloud.py build <分支>`（只给内部测试） |
| 备用（Xcode Cloud 用不了时） | GitHub：`gh workflow run apple.yml --ref <分支> -f testflight=true` |

## 怎么接上的

- **工程**：`.xcodeproj` 不进仓库。`ci_scripts/ci_post_clone.sh`（苹果规定的位置和名字，放在工程旁边）在拉下代码后装 XcodeGen、生成 `Beam.xcodeproj`，再 `xcodebuild -resolvePackageDependencies` 写出 `Package.resolved`。Xcode Cloud 编译时自己不解析 Swift 包。
- **版本号**：同一个脚本改 `project.yml` 的 `MARKETING_VERSION`。标签触发的用标签里的号，和 GitHub Release 同一版、同一提交；分支上的在最新正式版上加一（和 `apple.yml` 同一算法）。
- **build 号**：Xcode Cloud 自己写（它的构建号）。起点在 App Store Connect → Xcode Cloud → 设置里，调到 1000，比 GitHub 以前传的（run_number，几百）大。
- **Xcode 版本**：钉在和 GitHub 上编译测试同一版（`scripts/xcode-cloud.py` 的 `XCODE`，现在是 Xcode 26.6）。GitHub 那边升级了，改这里再跑一次 `setup`。
- **工作流**由 `scripts/xcode-cloud.py setup` 用 App Store Connect API 建，配置都在脚本里，不在网页上手改。名字“发版”“分支试用”是脚本认它们的依据。

## 命令

```sh
scripts/xcode-cloud.py status          # 工作流、最近 10 次构建
scripts/xcode-cloud.py setup           # 建或改两个工作流（--dry-run 只打印）
scripts/xcode-cloud.py build <分支>    # 分支试用包
scripts/xcode-cloud.py run <构建 ID>   # 一次构建的结果和报错
```

用本机 `~/.config/appstoreconnect/` 的 API 钥匙（要 PyJWT、cryptography）。

## 开通（用户做一次）

1. App Store Connect → App → Beam: Encrypted Chat → Xcode Cloud → 开始使用。
2. 授权 GitHub：把苹果的 Xcode Cloud GitHub App 装到 `awe0io/Beam`（只给这个仓库）。
3. 问工程时填 `Beam.xcodeproj`、scheme `Beam`。开通时自动建的默认工作流可以删掉。
4. Xcode Cloud → 设置 → 构建号：下一个构建号填 1000。

之后 Claude 跑 `setup` 建工作流，在分支上试一次 `build`。

## 用量

一次签名打包大约 20 到 30 分钟。每天最多一版，加上分支试用包，25 小时够用。用量在 App Store Connect → Xcode Cloud → 用量。
