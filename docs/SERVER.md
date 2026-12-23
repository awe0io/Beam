# 服务端方案（2026-12-16 定稿 v1）

Claude 出草案 → Gemini 挑漏、Codex 读 tuwunel / Sygnal / tusd / iroh 源码核实 → Claude 核实取舍。证据链接见 PR 讨论，结论里标了来源。

## 现状判断

- `App/` + `BeamKit/` + `BeamMatrix/` 约 2 万行 Swift；`server/` 约 300 行配置和脚本。55 个提交里动过 `server/` 的 6 个。
- **一半是设计如此**：端到端加密，服务器只见密文，业务逻辑只能在客户端；homeserver 用现成的 tuwunel。服务端代码少不是问题，**不为了平衡去写服务端业务逻辑**。
- **另一半是真欠账**，按风险排：
  1. **备份漏了媒体**（已核实）：`server backup-database` 只备 RocksDB，不含 `/opt/beam/data/media/`（正式服数据目录 103M，备份 4.3M）。坏盘或误删后所有图片、文件 404。备份还和数据同盘，恢复没演练过。
  2. **注销和隐私政策对不上**（Codex 读源码）：`erase=true` 会停用账号、删设备和令牌、擦账号数据、裁剪历史事件，但**不删上传的媒体，也不删服务端的密钥备份**。`docs/PRIVACY.md` 写的是“数据保存到你注销账号为止”。
  3. **没有告警、没有配额**：盘已用 64%（同机还有别的服务），100 MiB 单文件上传不限人不限量；坏了没人知道。
  4. **客户端对服务器行为没有自动化验证**：BeamKit 的接口测试用手写桩，tuwunel 升级和配置改动没有兜底，部署靠手动 `cp`。
  5. **计划里的服务端组件一个没起**：AASA（通行密钥）、Sygnal、tusd、举报处理流程。

## 接下来做什么（2026-12-16 按“聊天优先”重排）

用户定的：互传是附加功能，不和聊天并行。服务端也只先做聊天要的。

性能不用优化：正式服的 `timing.log` 显示除了同步全都在 0.5 秒以内；同步那条 10 秒左右，是客户端挂着等新消息（长轮询），属于正常；tuwunel 占 69 MiB 内存，CPU 基本是 0。

按顺序：
1. **举报能送到人**（上架硬要求）：做完（2026-12-16）。举报发到管理员房间（tuwunel 默认，不另配 `report_room`），新举报由外部巡检发邮件提醒；举报理由不再写进容器日志；App 把太长的举报理由截到 2000 字节（服务器上限，超了整条被拒）。
2. **邀请码按人发、能收回**：做完（2026-12-16）。用 tuwunel 自带的动态令牌，走管理接口 `/_synapse/admin/v1/registration_tokens`（不在不加密的管理员房间里发 `!admin token ...`：`token list` 会把固定令牌明文留在房间历史里），用法写在 `server/deploy/README.md`“发邀请码”；App 的“服务器管理”接着做成按钮。配置文件里的固定令牌留作保底、不外发。
3. **注销真删干净**：做完（2026-12-16）。App 注销前先删服务器上的密钥备份；已停用账号上传的文件由服务器每小时清一遍（`beam-media-cleanup.timer`，2026-12-17 从管理员的 App 挪过来）（tuwunel 停用账号不删这两样，也没有配置项）；隐私政策按实际改了，写清备份最多再留 5 周。
4. **协议测试 + 升级 tuwunel**：做完（2026-12-16）。`server/tests/`（`run.sh` 用正式配置在 Docker 里起 tuwunel，`protocol.py` 逐条核对），CI `server-protocol.yml`；正式服升到 v2.1.1。
5. 运维收尾：部署脚本、R2 桶锁定。
6. **推送**（2026-12-17 开做，方案见 [docs/M4.md](M4.md)，部署见 server/deploy/README.md）（聊天体验最大的缺口：不开 App 就收不到消息）：Sygnal + APNs。用户定的（2026-12-16）：**放到最后做**，付费开发者账号还没开；没有 APNs 钥匙（.p8、Key ID、Team ID）服务器发不出推送，通知扩展和 App Group 也要正式签名才生效，所以服务器和 App 两边都等账号下来一起做。注意 Sygnal 已从 matrix-org（Apache-2.0，已归档）搬到 element-hq，新版本是 AGPL-3.0：原样部署不改代码没问题，改了要公开改动。
7. **通行密钥要的 `apple-app-site-association`**：反代直接返回（2026-12-17，Team ID `DFDM2GAHXQ`）。

不做（附加功能，聊天上架以后再说）：tusd 离线中转、iroh 中转、`.well-known` 下发中转地址。

## A. 运维底座（马上做，M3 前完成）

进度（2026-12-16）：1 做完（数据库 + 媒体本机快照，每天用 restic 推 R2；桶锁定还没配）；2 做完（每月从 R2 整份取回，断网容器里恢复）；3 做完；4 做完（上传、举报、OIDC 限流，磁盘 92% 暂停上传，媒体 24 小时增量报警；tuwunel 2.1.0 配置里没有按用户配额（生成的示例配置里核实过），先靠报警 + 管理命令；tuwunel 自己在剩余空间少于 1 GiB 时也会拒绝上传（`upload_min_free_space`），是最后一道）；5 去掉了 `access.log`。剩 6 部署脚本。


1. **备份补全**（用户 2026-12-16 定：放 Cloudflare R2）：每天用 restic（本机已装）把 RocksDB 热备份目录 + `media/` + 配置（不含注册令牌明文）推到 R2。restic 自带加密、去重和增量，只传新增的部分；仓库密码在服务器上只给 root 读，另存一份在用户的密码管理器（服务器整机没了也能解开）。保留 7 天 + 4 周；R2 桶开锁定规则防主机失陷后被删。`beam-backup.sh` 的 120 秒超时改成随库大小放宽，记录每次体积和耗时。
   - 体积（2026-12-16 实测）：数据库 24M（压缩后的热备份 4.3M）、媒体 78M（10 个文件，测试三天的量）。媒体占大头，增长随用户上传（单个最大 100 MiB）；去重后异地占用约等于“媒体总量 + 几份数据库”。R2 每月 10 GB 免费存储、不收出口流量费，早期免费。媒体大多是客户端加密过的密文。
2. **恢复演练**：照官方步骤 `tuwunel --restore-backup --maintenance --execute "users clear-one-time-keys" --execute "server shutdown"`（末尾的 shutdown 不能少，否则进程留在维护模式不退出，演练脚本卡住）（恢复后必须清一次性密钥，否则会重发已被用掉的钥匙）。每月在临时目录自动演练一次，先检查剩余空间够库的 2.5 倍再跑，跑完做冒烟检查。写进 `server/deploy/README.md`。
3. **告警走带外，发邮件**（用户 2026-12-16 定：邮件或 WhatsApp 都行，先用邮件）：不能靠自家 Matrix 机器人（服务器挂了它也发不出）。用 GitHub Actions 定时任务（每 15 分钟）从外面探：`/_matrix/client/versions` 通不通、证书还剩几天、带令牌的健康接口（反代上一个只回 JSON 的地址：上次备份时间、磁盘占用、媒体总量，令牌放仓库 Secrets）。任何一项不对任务就失败，GitHub 给用户发失败邮件。不用另开账号、不用自己配发信；服务器整机挂了探活本身就失败，等于自带 dead man's switch。以后要 WhatsApp 再加。
   - GitHub 的定时靠不住（2026-12-17 查到：写的每 15 分钟，前一天只真正触发了两次；公开仓库 60 天不活跃还会被整个停用）。正式服上的用户级定时器 `beam-watch-github.timer`（`server/monitor/watch-github.sh`）反过来盯 GitHub：巡检 20 分钟没跑就手动触发，定时工作流因不活跃被停用就用官方接口重新启用（不造空提交）。互相兜底：服务器挂了它也停，那时还剩 GitHub 自己稀疏的定时，迟早会跑、失败、发邮件。真正独立的第三方拨测（UptimeRobot 之类）要用户另开账号，暂不做。
4. **防爆盘、补限流**：反代给 `/media/*/upload`、`/report`、OIDC 授权接口加按 IP 限流；每天用 tuwunel 的媒体统计接口（`/_synapse/admin/v1/statistics/users/media`）看谁占得多，超阈值报警；容器加 `mem_limit` / `cpus`。
5. **日志对齐隐私政策**：`access.log` 现在用 `main` 格式记完整路径（带房间、事件 ID），改成和 `timing.log` 一样只记接口种类，或者不记 `access.log`。隐私政策补一句：举报原因会进服务器日志（Codex：tuwunel 用 `info!` 记）。
6. **部署脚本化**：`server/deploy/deploy.sh` 分两种：
   - 改配置 / 反代：比对 → 校验（`openresty -t`）→ 同步 → 重启 → 探活 → 失败自动回滚。
   - 升 tuwunel 镜像：先停容器冷备 `/opt/beam/data`，再升；跨版本可能有不可逆的库迁移，回滚只能靠冷备，不能只换回旧镜像。

## B. 服务端测试（分两步）

1. **HTTP 协议测试**（做完，2026-12-16；升级步骤见 `server/deploy/README.md`“升级和回滚”）：`server/tests/`，GitHub Actions 的 ubuntu runner 用 Docker 起和正式服同版本的 tuwunel，脚本覆盖注册令牌 UIAA、登录、OIDC 发现、动态邀请码、举报送达、上传上限、注销后哪些数据还在。本机也能跑。tuwunel 升级先过这套。
2. **E2EE 用例以后做**：等 `engine/`（Rust）建起来，再用 matrix-sdk 写双账号、多设备、to-device、密钥恢复的用例（matrix-rust-sdk 自己的 CI 就是这么跑的，用的是 Synapse，换成 tuwunel 要逐条验证）。
- BeamKit 的手写桩**保留**（能覆盖超时、畸形响应），不改成录下来的响应；服务端测试只负责盯 tuwunel 本身的行为。

## C. 服务端组件（按里程碑；顺序以上面“接下来做什么”为准）

| 里程碑 | 做什么 | 要点 |
|---|---|---|
| M3 | `apple-app-site-association` | tuwunel 不提供，由 OpenResty 静态返回 `application/json`，不跳转、不限流 |
| 已做 | 动态邀请码 | 不自己写：`!admin token issue --max-uses N --max-age 7d`，能列出、能撤销。配置文件里的令牌留一个当保底（撤销不了，妥善保管）。TestFlight 和审核员各发一个。管理员账号先于演示账号建好 |
| 已做 | 注销真删干净 | 客户端注销前先核对密码、确认不是唯一的管理员，再删光服务端密钥备份（`DELETE /room_keys/version/{v}`），最后注销。已停用账号的文件：服务器每小时跑 `beam-media-cleanup.sh`，用维护账号 `@beam-ops` 的令牌列已停用账号、逐个删（`DELETE /_synapse/admin/v1/users/{id}/media`）。原先放在管理员的 App 里，管理员不开 App 就一直不删（#118）；令牌只有 root 能读，能读它的人本来就能读数据库，不多给权限。`PRIVACY.md` 已按实际改，见 `server/deploy/README.md`“注销和已停用账号的文件” |
| M4 | Sygnal + APNs | `.p8` 认证（钥匙放进离线钥匙清单），pusher 用 `format: event_id_only`。隐私政策写清推送仍带房间 ID 和未读数 |
| 已做 | 举报处理 | 举报发到管理员房间（tuwunel 默认；第一个注册的账号自动在里面，带 @room 提醒），不另配 `report_room`（建专门的房间要用管理员账号，收益不大）；App 的“服务器管理”里每条举报是一张卡片，按钮“删掉这条”“锁定账号”“停用账号”（锁定可恢复，是默认；对象和事件都先问管理接口核对，详见 `server/deploy/README.md`“处理举报”）。**不做持 admin 令牌的常驻机器人**（攻击面大，转发举报文本还可能被拿来注入 `!admin` 命令）。新举报用 A3 的带外渠道提醒（反代单独记 `reports.log`，只有时间和状态码；`beam-health.sh` 数成功的，`check.sh` 见到新的就失败一次发邮件），保证 24 小时内处理（`TERMS.md` 的承诺）。处置记录：App 每办成一件事往管理房间发一行“处置记录：锁定了 @xx”（时间、动作、对象，不含内容）|
| 以后 | tusd 离线中转（附加功能） | 客户端用 Matrix OpenID token 换短期上传票据，不把 access token 交给 tusd；`pre-create` 钩子校验票据、预占配额；**下载也要鉴权**；过期清理自己写定时任务；中转文件**不进备份** |
| 以后 | iroh 中转（附加功能） | 先用 iroh 官方公共中继；连通率或速度不行再自建（iroh-relay v1.7 支持 HTTP 鉴权，按 Endpoint ID 绑定 Matrix 账号放行） |
| 已写，待上线 | 注册验证邮箱（`server/mailcode/`） | 用户 2026-12-22 定：邮箱 6 位验证码注册，后面再填邀请码，邀请码能关。tuwunel 只会发英文链接邮件，不改它：让它把信交给本机的 `beam-mailcode`，换成 6 位码发出去，用户填对了由它代点链接。邮箱必需时 tuwunel 自己就拦注册，验证码服务挂了只是注册不了，不会放开。邀请码开关不另写服务：tuwunel 只要还有一个能用的码就要填，开关 = 建 / 收常驻码。做法、上线顺序、回滚见 `server/deploy/README.md`“邀请码开关”“邮箱验证码” |
| 已写，待上线 | 苹果登录（`server/mailcode/apple.py`） | 用户 2026-12-22 定。和验证码服务同一个容器：核对苹果的身份令牌，用 `[global.jwt]` 替用户登录 tuwunel，JWT 只在服务端签和用。注册照样走邀请码，邮箱由苹果担保、不用收验证码；注销时撤销苹果那边的授权。没有 `apple.env` 就没有苹果登录，App 不显示按钮。做法、上线、回滚见 `server/deploy/README.md`“苹果登录” |
| 已写，待上线 | 邮箱登录、找回密码、换邮箱（`server/mailcode/login.py`） | 用户 2026-12-22 定：邮箱登录，账户 ID 只用来找人（`docs/ACCOUNT_ID.md`）。tuwunel 的 `/login` 只认用户名，由 `beam-mailcode` 拿维护账号的令牌查邮箱是谁的，再用用户的密码登录；密码只经手。找回密码是标准接口。换邮箱要密码加验证码，tuwunel 自己的解绑接口（只要令牌）在反代挡掉。内置 OIDC 网页（扫码登录电脑审批）仍认用户名，由 App 填，用户看不到。做法见 `server/deploy/README.md`“邮箱登录”，老账号清空见“全部清空重来” |
| 以后 | `.well-known` 自定义键（附加功能） | 到真要下发 tusd、中转地址时再加，由 OpenResty 静态返回（tuwunel 的 `.well-known` 不能加自定义键）。上传上限不放这里，客户端已经用标准接口 `getMaxMediaUploadSize()` 拿。**不做功能开关**，现在没有灰度需求 |

## 什么时候从单机往外拆

- 先拆大文件流量，不拆 tuwunel：磁盘持续超过 70% 或带宽吃紧时，tusd 后端换对象存储（如 Cloudflare R2，不收出口流量费），配月度预算告警和每账号总量上限。
- tuwunel 单机在早期用户量下够用；真到要拆时再评估。

## 不放在这份文档里的

- 客户端减重（平台无关的逻辑以后放 Rust `engine/`，Windows 共用）属于客户端架构，见 `docs/ARCHITECTURE.md` 的 M6、M7。

## 三家怎么分（照全局分工）

| 谁 | 这件事里干什么 |
|---|---|
| Claude | 出方案、写全部代码（备份和部署脚本、协议测试、配置）；动正式服前跟用户说清影响和回滚 |
| Codex（审查主力，用户 2026-12-16 定） | 每个服务端组件上线前严审：对照上游源码核实行为、挑硬伤（这次核实了备份不含媒体、注销不删媒体和密钥备份、动态邀请码、`.well-known`）；PR 自动审；里程碑验收对照这份清单逐条核 |
| Gemini（Antigravity，补充） | 和 Codex 并行，发散找两边都没想到的：威胁建模、运维盲区（这次挑出告警自相矛盾、备份钥匙、机器人权限、隐私日志） |

## 用户定了的（2026-12-16）

1. 告警发邮件（WhatsApp 也行，以后要再加）。
2. 异地备份放 Cloudflare R2（已开始每天推）。
