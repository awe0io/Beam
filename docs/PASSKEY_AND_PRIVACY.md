# 通行密钥取代恢复密码与“隐私和安全”页重做方案

2026-12-22 定稿（Codex 严审已完成，全部 P0 / P1 审查项已并入代码与文档）。

### 审查核实结论与修订
1. **`resetRecoveryKey()` 行为**：只轮换 4S 主密钥并重加密交叉签名与现有备份解密密钥，不重建备份版本，因此在已验证设备上重置通行密钥不会丢失已有备份里的聊天记录；同时旧通行密钥记录立即失效，重置后需立刻用新通行密钥封存并清旧记录。
2. **手机扫码登录电脑（MSC4108）**：`MatrixQRGrant` 依赖手机端已持有交叉签名私钥；手机自己未恢复时不能承诺“继续仅登录”，改为直接拦截并引导先用通行密钥恢复再扫码。
3. **`signOutRisk()` 盲区（必补）**：SDK 在 `recoveryState == .enabled` 时直接返回 `.none`，但去掉恢复密码显示后，如果账号开启了 4S 却还没存通行密钥（或用户移除了全部通行密钥），退出就会丢记录。`AppModel.signOutRisk()` 必须补查服务器上的通行密钥记录，没存或过期一律按 `.noRecovery` 提醒，查不到按 `.unknown` 提醒。
4. **“再添一个通行密钥”的两次系统弹窗**：连续无间隔拉起两个 `ASAuthorizationController` 在 iOS 上容易因动画未收完报 `.notInteractive`。改为明确的两步卡片 Sheet（第 1 步点“验证现有通行密钥”→ 第 2 步点“创建新通行密钥”），每步都是显式用户点击，全程不露明文。
5. **注册后不再静默 `enableRecovery()`**：去掉 `asksIfRecoverySaved` 弹窗，进主界面后引导用户点一下“开启通行密钥”，先建 4S 再立刻拉起通行密钥保存，失败时明文暂留内存供重试（不展示明文）。
6. **“隐私和安全”页视觉**：`PrivacyAndSecurityView` 采用 28pt 圆角 7pt 系统色图标块（照 Telegram 截图与 `docs/DESIGN.md` 视觉基础），`MeView` 首页保持单色线稿图标与常用设置（外观、自动下载）不收进二级页。

## 目标（用户要求）

1. **彻底隐藏 48 位恢复密码**：界面上不再展示、拷贝、导出、扫描或手输恢复密码；以**通行密钥**作为聊天加密备份的载体（底层仍由 Matrix 4S 密钥驱动，由通行密钥 PRF 加密封存进账号数据 `io.awe0.beam.passkey_recovery`，明文只在内存短暂停留、用完即丢）。
2. **Mac / Windows 通过 iOS 扫一扫恢复**：
   - 未登录电脑：继续用手机“扫一扫”登录（MSC4108），手机已恢复时一步完成登录并同步全部历史加密密钥。
   - 已登录但待恢复的电脑：引导“用已登录的手机确认（设备验证）”或重新扫码；未来 Mac 签上正式 `webcredentials:beam.awe0.com` 后，同一 Apple ID 的 Mac 也可直接用通行密钥恢复。
   - 手机扫码登录电脑前，如果手机本身还没恢复历史聊天记录，先明确提醒“先在手机上用通行密钥恢复，电脑才能看到以前的消息”。
3. **参考 Telegram 的“隐私和安全”页整理“我”页**：把已屏蔽的用户、面容 ID 锁、通行密钥、登录密码、邮箱登录、Apple 登录收拢进清晰的“隐私和安全”二级页，行首用统一 28pt 圆角彩色图标块（符合 `docs/DESIGN.md`）。

---

## 一、通行密钥全流程（不再展示/导出 48 位恢复密码）

### 1. 注册后首次开启（不再静默开启后卡在 `asksIfRecoverySaved`）
- **原来**：注册进主界面后自动调 `enableRecovery()` 拿到 48 位明文，弹出 `RecoveryKeySheet` 展示 48 位字符串；如果用户杀掉 App，明文丢失，下次弹 `asksIfRecoverySaved`（“上次的恢复密码存好了吗？”）。
- **现在**：
  - 去掉注册后静默调 `enableRecovery()` 与 `asksIfRecoverySaved` 弹窗。
  - 在支持通行密钥的环境（签名 iOS 包，以及未来签名的 Mac 包）：
    - 注册进主界面后，弹出一次简洁的“用通行密钥保护聊天记录”引导页（`PasskeySetupSheet`，可先点“稍后”，之后在聊天页顶部和“隐私和安全 → 通行密钥”里提醒）。
    - 用户点**“开启通行密钥”**：
      1. 若账号尚未开启 4S 备份（`recovery == .disabled`），调用 `chat.enableRecovery()` 拿到内存明文 `key` 和 `secretStorageKeyID`（或者沿用内存里尚未存完的 `unsavedRecoveryKey`）；
      2. 立即拉起系统通行密钥创建（WebAuthn PRF），用 PRF 派生 AES-256-GCM 密钥封存并经 `PasskeyRecoverySync.add` 写回 `io.awe0.beam.passkey_recovery`；
      3. 写回成功后立即清除内存中的 `unsavedRecoveryKey`，显示成功提示并关闭。
    - 如果用户中途取消 Face ID 或写入失败：`unsavedRecoveryKey` 暂留内存（不展示明文），提示“还没保存通行密钥，再试一次”；若用户直接关掉 App，下一次点“开启通行密钥”时发现 `recovery == .enabled` 但服务器没有有效通行密钥记录（`.none` / `.outdated`），先二次确认再调用 `resetRecoveryKey()` 轮换 4S 密钥（重新封存已有交叉签名和备份解密密钥，不新建备份版本）并立即用通行密钥封存。
  - 在不支持通行密钥的环境（免签包、暂未签名的 Mac）：
    - 同样**不展示/导出 48 位恢复密码**；说明当前版本不支持通行密钥，需在 App Store / TestFlight 正式版 iPhone 上开启通行密钥，再通过“扫一扫”同步到这台设备。

### 2. 已开启后“再添一把通行密钥”（无需手输 48 位恢复密码！）
- 原来 `SavePasskeyRecoverySheet` 要求用户重新手输 48 位恢复密码才能再加一把通行密钥。
- **现在**：
  - 用户点“再添一个通行密钥”（最多 5 把，例如同时存到 iCloud 钥匙串 + 1Password / 硬件钥匙）：
  - 第 1 步：调用现有已保存的通行密钥（`PasskeyService.assert` + `PasskeyRecovery.open`）在内存中解出 4S 明文密钥；
  - 第 2 步：立即调用 `PasskeyService.create` 创建新通行密钥并封存写回 `io.awe0.beam.passkey_recovery`；
  - 第 3 步：立刻丢弃内存明文。
  - 全程不暴露任何 48 位字符串！

### 3. 新设备恢复（`needsRecoveryKey` / 设备验证）
- **iPhone（支持通行密钥）**：
  - 优先检查服务器上的 `io.awe0.beam.passkey_recovery`：
    - 有可用记录：主按钮**“用通行密钥恢复”**（面容 ID 一扫，在内存中解开后调用 `chat.recover(recoveryKey:)`，全程不露明文）。
    - 同时如有另一台已登录设备：给出“用另一台设备验证”入口（比对表情）。
  - 彻底移除 48 位恢复密码输入框、`importFile()`、扫纸质码按钮和 `RecoveryKeyExport` 导出功能。
- **Mac / Windows（或免签包 / 无通行密钥设备）**：
  - 未登录时：登录页保留“用手机扫一扫登录”（MSC4108）作为首选推荐，明确说明“手机已恢复聊天记录时，扫码登录会一并同步全部历史聊天”。
  - 已用邮箱密码登录但 `deviceVerification == .unverified` / `recovery == .needsRecoveryKey`：
    - 有已登录的其他设备（如 iPhone）：直接引导**“用已登录的手机确认”**（发起设备验证，在手机上接受并比对表情，手机直接把加密密钥同步给电脑）。
    - 如果这台电脑没有其他已登录设备可验证且本机不支持通行密钥：提示先在 iPhone 上登录并用通行密钥恢复后再用手机扫码/验证，或者提供“重置加密备份”兜底（旧消息将无法查看）。
- **手机端扫码登录电脑前的检查（`ScanToSignInView`）**：
  - 手机扫到电脑登录码（`MATRIX...`）时，如果手机自身尚未验证或待恢复（`app.deviceVerification == .unverified` 或 `app.recovery == .needsRecoveryKey`），直接拦截并提示先恢复这台手机（提供“去恢复”按钮，走通行密钥或设备验证，完成后自动回到扫码）；因为 MSC4108 授权依赖手机持有交叉签名私钥，不提供无效的“继续仅登录”。

### 4. 通行密钥丢失 / 失效时的处理
- **本机已登录且已验证**（已有历史聊天密钥）：
  - 在“隐私和安全 → 通行密钥”里点**“重置通行密钥”**（二次确认）：调用 `resetRecoveryKey()` 轮换 4S 密钥（重加密已有交叉签名与备份解密密钥，不新建备份版本），并用新通行密钥封存，旧通行密钥记录清除；只要本机已有完整秘密与有效备份，已有历史备份继续保留。
- **新设备未验证、通行密钥已删且无其他已登录设备**：
  - 提供**“重置加密备份”**（醒目红色二次确认，说清以前的消息将永久无法找回）：走 `resetIdentity()`（会删除旧备份），支持通行密钥的平台随后开启新备份并引导通行密钥封存；不支持通行密钥的平台（免签包 / Mac）只重置身份、不生成待存密钥，避免卡死。
- **移除已保存的通行密钥**：
  - 允许在已开启页移除服务器上已保存的全部通行密钥记录（明确提醒：移除后若无通行密钥，换机只能靠其他已登录设备同步）；单把移除留待后续需要时再加。

---

## 二、“我”页与“隐私和安全”页重组（参考 Telegram 截图）

严格遵守 `docs/DESIGN.md`：浅灰底 `#F6F7F8`（深色 `#000000`）+ 白卡片 `#FFFFFF`（深色 `#1C1C1E`）+ 28pt 圆角 7pt 系统色图标块 + 行尾状态红/蓝/绿。

### 1. “我”页首页（精简）
- 顶部灵动岛头像 + 姓名 + `@用户名` + 顶栏（搜设置 / 二维码 / 编辑）保持不变。
- **分组 1**：`设置头像 / 更换头像`（iOS）。
- **分组 2（核心）**：
  - `隐私和安全`（系统蓝/绿圆角图标 `lock.shield.fill`，行尾仅在需要处理时显示红/蓝状态，如“通行密钥未开启”或“待恢复”；都正常时只显示 `>`）→ `MeRoute.privacyAndSecurity`
  - `已登录的设备`（`laptopcomputer.and.iphone`）→ `MeRoute.devices`
  - `扫一扫`（iOS，`qrcode.viewfinder`）
- **分组 3（常规）**：`通知`、`外观`、`自动下载文件`、`附件缓存`。
- **分组 4（其他）**：`服务器管理`（管理员）、`高级`（已读回执、隐私政策、用户协议、开源致谢）、`退出登录`、`注销账号`。

### 2. 新增 `PrivacyAndSecurityView`（“隐私和安全”）
照 Telegram 截图上半部分的分组与彩色圆角图标块：
- **分组 1（安全与保护）**：
  1. `已屏蔽的用户`（红底白图标 `nosign`，行尾显示人数或“无”，点进 `BlockedUsersView` — 从“高级”移上来）
  2. `面容 ID 锁` / `触控 ID 锁` / `锁屏密码锁`（绿底白图标 `faceid` / `touchid` / `lock.fill`，直接开关；Mac 开启后紧跟“自动锁定”菜单）
  3. `通行密钥`（靛蓝底白图标 `key.fill`，行尾显示状态：已开启（绿）/ 未开启（红）/ 待恢复（蓝）/ 正在核对，点进 `PasskeyRecoveryView`）
  4. `登录密码`（橙底白图标 `lock.fill`，点进 `ChangePasswordView`）
  5. （仅旧版未加密本机库）`本机数据加密`（灰底白图标 `lock.slash.fill`，行尾蓝字“未加密”）
- **分组 2（账号登录）**：
  1. `邮箱登录`（蓝底白图标 `at` / `envelope.fill`，行尾显示已绑定邮箱或蓝字“未绑定”，点进 `EmailAccountView`；仅当 `app.boundEmail != nil`）
  2. `Apple 登录`（深灰底白图标 `apple.logo`，行尾显示“已关联”绿 / “未关联”灰，点进 `AppleAccountView`；仅当 `showsApple`）
  - 分组脚注：“登录和找回密码使用以上方式，其他用户看不到。”
- **设置搜索同步**：`SettingsSearchSheet` 中将“已屏蔽的用户”“面容 ID 锁”“通行密钥”“登录密码”“邮箱登录”“Apple 登录”的父页面更新为“隐私和安全”，搜索旧词“恢复密码 / 备份 / 拉黑”依然能命中。

---

## 三、待用户选定的“轻量备用恢复方式”（后续单独 PR，本次先不强塞）

如果通行密钥丢失/换 Apple ID 且没有其他已登录设备，供用户选择的 3 种轻量备用方案：
1. **多把通行密钥（本次已原生支持）**：最多存 5 把，用户可再存一把到 1Password / 另一台设备 / 硬件钥匙，零记忆、零信任。
2. **可选“自定义恢复口令”**（类似 WhatsApp 加密备份密码）：自设 8 位以上好记密码/短语，本机强 KDF（Argon2id/PBKDF2）加密 4S 密钥存进 `io.awe0.beam.passphrase_recovery`，纯零信任、跨 Apple ID 和 Windows/Mac 通用。
3. **可选“6 位数字恢复 PIN”**（类似 Signal PIN）：最轻松最好记，但必须经 `beam-mailcode` 服务端做严格限次保管（如错 5 次自动销毁密文），不能纯离线做（否则 6 位数字可秒破），会略微放宽“纯服务端零信任”。

---

## 四、请 Codex 重点核实的问题

1. **SDK `resetRecoveryKey()` 行为**：对照 `BeamMatrix` 与上游 `matrix-rust-sdk` 核实，一台已经解密现有房间的设备调用 `resetRecoveryKey()` 时，是否会把已有的房间密钥重新备份到新密钥版本里（确认“重置通行密钥不丢已有聊天记录”是否成立）？
2. **再添一把通行密钥（用旧通行密钥解开再用新通行密钥封存）**：`PasskeyService.assert` → `PasskeyRecovery.open` → `PasskeyService.create` → `PasskeyRecovery.seal` → `PasskeyRecoverySync.add` 这条链路上，两次系统通行密钥弹窗之间是否存在 4S 密钥被别设备轮换、或者 `ASAuthorizationController` 连续拉起失败的坑？
3. **注册后不再静默 `enableRecovery()`**：对新账号首次建房间、同步、跨设备验证（`autoEnableCrossSigning`）、以及现有 `AppModel` / `SessionLifecycleTests` 有哪些连锁影响？
4. **退出登录风险提示（`signOutRisk`）**：如果用户开了 4S 但还没保存通行密钥（或者移除了全部通行密钥），`signOutRisk()` 要如何检测并拦住提醒？
5. **电脑扫码登录（MSC4108）与手机未恢复状态**：核实 `MatrixQRGrant` 在手机端尚未恢复 4S 时扫码登录电脑的实际表现，以及手机端提前拦截提醒的准确条件。
6. **移除 48 位恢复密码 UI 后**：有没有遗漏的入口（例如 `VerificationViews`、`ChatsView`、`MeView`、`RecoveryKeyFile`、`BeamCoreTests`、`BeamMacTests`）或会导致死锁（例如免签包/测试环境无法验证设备）的场景？
