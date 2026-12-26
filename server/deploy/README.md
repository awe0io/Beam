# 正式服部署（beam.awe0.com）

这里是线上配置的副本。改线上配置时两边一起改：先改这里开 PR，合并后照下面同步到服务器。

## 现状（2026-12-13 部署）

| 部分 | 在哪 |
|---|---|
| 域名 | `beam.awe0.com`，Cloudflare 上一条 A 记录指向 129.225.201.86，**仅 DNS、不走代理**（Cloudflare 免费代理会把上传卡在 100 MB） |
| tuwunel | Docker 容器 `beam-tuwunel`，镜像 `ghcr.io/matrix-construct/tuwunel:v2.1.1`（2026-12-16 从 v2.1.0 升上来），只监听 `127.0.0.1:6167`；compose 在 `/opt/beam/docker-compose.yml` |
| 配置 | `/opt/beam/tuwunel/tuwunel.toml`（本目录 `tuwunel.toml`） |
| 数据 | `/opt/beam/data`（RocksDB） |
| 邮箱验证码 | Docker 容器 `beam-mailcode`（`server/mailcode/`，在服务器上构建），只监听 `127.0.0.1:6168`，反代转 `/_beam/email` 和 `/_beam/email/verify`。做法和上线步骤见下面“邮箱验证码” |
| 注册令牌 | 开了邮箱验证以后不再用 `token_file`，要不要邀请码由 App 里的开关管（见下面“邀请码开关”）。以前：平时用管理员房间发的动态邀请码（见下面“发邀请码”）；`/opt/beam/tuwunel/registration_token` 是固定的保底令牌（只有 root 能读，不进仓库，不外发） |
| 反向代理 | 1Panel 的 OpenResty，`/opt/1panel/www/conf.d/beam.awe0.com.conf`（本目录 `nginx-beam.awe0.com.conf`），日志在 `/opt/1panel/www/sites/beam/log/`，只有 `timing.log`（来源 IP、时间、接口种类、状态码、耗时和收发字节数；路径只记接口种类，不记令牌和设备、聊天、文件的 ID）。2026-12-16 起不再写 `access.log`（它记完整路径，和隐私政策对不上）。`/etc/logrotate.d/beam`（本目录 `logrotate-beam`）每天轮转、留 7 天 |
| 备份 | `beam-backup.timer` 每天日本时间 04:00 跑 `/opt/beam/beam-backup.sh`（本目录同名文件），三步：① 给容器发 SIGUSR2 让 tuwunel 做 RocksDB 增量热备份到 `/opt/beam/backup`，留 7 份，等新的一份出现才算成功；② 媒体（`/opt/beam/data/media`，数据库备份不含它）用硬链接拍快照到 `/opt/beam/media-snapshots/<日期>`，留 7 份，几乎不占空间，防误删；③ 有 `/opt/beam/restic.env`（照 `restic.env.example`）才用 restic 推到 Cloudflare R2 桶 `beam-backup`，留 7 天 + 4 周：推数据库备份、配置和②拍下的当天媒体快照（不推正在写的媒体目录，和数据库备份只差几秒；硬链接同步到固定路径 `/opt/beam/media-snapshots/offsite` 再推，restic 才认得出昨天那份、不用每天重读所有文件），每份带标签 `media-<日期>`。每周日推完清一次旧的（`restic forget --prune`），清之前先 `restic unlock` 删掉没人用的锁，没清成第二天接着清（`/opt/beam/status/offsite-prune-due` 还在就是没清成）。结果写 `/opt/beam/status/backup.json`。①② 和数据同盘，防误删不防坏盘，坏盘靠 ③ |
| 巡检、告警 | `beam-health.timer` 每 5 分钟跑 `/opt/beam/beam-health.sh`，把容器状态、磁盘、媒体量、备份结果写成 `/opt/1panel/www/sites/beam/health/health.json`，反代在 `/_beam/health` 返回（要带令牌，没带 404；令牌在 `/opt/beam/health-token` 和仓库 Secret `BEAM_HEALTH_TOKEN`，nginx 用的在 `/opt/1panel/www/sites/beam/health-token.map`）。GitHub Actions `server-health.yml` 每 15 分钟从外面跑 `server/monitor/check.sh`，有新的一项不对就失败，GitHub 给仓库主人发邮件。同一个故障只报一次：报过、还没好的记在 Actions 缓存里，之后巡检是绿的，摘要里写“还没好”；好了在 issue #212 留一句，再发一封。所以**绿的不等于一切正常**，手动核对看摘要，或在本机跑 `check.sh`（它不记账，有一项不对就失败） |
| 限流 | 反代按来源 IP 限，超了回 429：登录、注册（含 v1 查邀请码）、改密码、注销、删设备（`delete_devices` 和 `DELETE /devices/{id}`）每分钟 10 次、一下子 20 次；上传每分钟 60 个、一下子 300 个（发整个相册够用）；举报每分钟 5 次、一下子 10 次；内置 OIDC（`/_tuwunel/oidc/`，扫码登录会轮询 token）每分钟 30 次、一下子 40 次；同步不限。磁盘到 92% 时 `beam-health.sh` 放一个 `health/uploads-paused`，反代对上传直接回 507（`M_RESOURCE_LIMIT_EXCEEDED`），降到 90% 以下自动恢复；tuwunel 自己在剩余空间不到 1 GiB 时也会拒绝上传（`upload_min_free_space` 默认值），是最后一道。 tuwunel 自带的按账号、按地址密码限流也开着（`ip_source = "x_real_ip"`，管到扫码审批的登录页），改了它要重启容器 |
| 举报 | 用户在 App 里举报，tuwunel 把举报（谁举报、哪条消息、原因和 App 附上的内容、处理命令）发到管理员房间，带 @room 提醒；第一个注册的账号自动在这个房间里。反代另把举报接口记在 `reports.log`（只有时间、方法、状态码），`beam-health.sh` 数最近 7 天成功的举报，外部巡检见到新的就失败一次、发邮件（上次见过的时间存在 Actions 缓存里，同一条只报一次）。举报理由里有被举报消息的原文，`tuwunel.toml` 的 `[global.logging]` 把举报模块调到 warn，不写进容器日志 |
| 推送网关 | Docker 容器 `beam-sygnal`（镜像 `matrixdotorg/sygnal:v0.17.0`，element-hq 官方发布），只监听 `127.0.0.1:5000`，反代把 `POST /_matrix/push/v1/notify` 转过去（只许 POST、请求体 64 KiB、本机 tuwunel 经公网回环过来不限，别的来源每分钟 120 次）。配置 `/opt/beam/sygnal/sygnal.yaml`（本目录 `sygnal.yaml`，`APNS_KEY_ID` 换成真的），APNs 钥匙 `/opt/beam/sygnal/apns-key.p8`（root 600，不进仓库；另一份在管理机 `~/.config/apns/`）。只记 WARNING 以上，不记设备令牌、房间和事件 ID。做法见 docs/M4.md。核实过的几件事（2026-12-17，第二轮审查）：容器里是 root，读得到 root 600 的钥匙；tuwunel 推的是 `https://beam.awe0.com/...`，解析到公网地址，不撞 tuwunel 默认的 `ip_range_denylist`（拦内网和回环），反代看到的来源是本机公网 IP；只带未读数的推送（tuwunel 2.1 起读了消息会发）Sygnal 只发 `{"aps":{"badge":N}}`，不套 `default_payload`、不带 `mutable-content`，通知扩展不跑、不弹字，`push_type: alert` 正是苹果要求的（角标也算 alert 类）。网关公网谁都能调（别的服务器上的 Beam 用户也要用它），没有鉴权：要推到某台手机得先知道它的推送令牌，只认配置里的两个 app ID，按来源 IP 限流；苹果因为假令牌太多限我们的钥匙，是接受的风险 |
| 通话转发 | Docker 容器 `beam-coturn`（2026-12-26 上线，docs/CALLS.md），用主机网络，监听 `10.0.0.34:3478`（UDP / TCP），转发口 49160–49259/UDP，做法见下面“通话转发” |
| 通行密钥与通用链接 | 反代直接返回 `/.well-known/apple-app-site-association`（`webcredentials` + `/u/*` 的 `applinks`，Team ID `DFDM2GAHXQ`），`/u/<用户名>` 返回纯静态落地页 `/opt/1panel/www/sites/beam/web/user.html`（本目录 `user.html`，不查账号是否存在） |
| 容器日志 | json-file，tuwunel 3 个 10 MB、Sygnal 3 个 1 MB 轮转 |
| 证书 | Let's Encrypt，webroot 方式，放在 `/opt/1panel/www/sites/beam/certbot`；`beam-cert-renew.timer` 每天两次检查续期，续完重载 OpenResty |

服务器设置：只能用注册令牌注册；不开联邦（`/_matrix/federation` 返回 403）；内置 OIDC 开着（新一代客户端登录和扫码登录电脑要用）；上传上限 100 MiB（大文件以后走 tusd）。**第一个注册的账号自动成为服务器管理员。**

## 常用操作

```bash
# 看状态、日志
sudo docker ps --filter name=beam-tuwunel
sudo docker logs --tail 100 beam-tuwunel

# 同步配置后重启
sudo cp server/deploy/tuwunel.toml /opt/beam/tuwunel/tuwunel.toml
cd /opt/beam && sudo docker compose up -d --force-recreate

# 改反向代理后
sudo install -d -m 755 /opt/1panel/www/sites/beam/web
sudo install -m 644 server/deploy/user.html /opt/1panel/www/sites/beam/web/user.html
sudo cp server/deploy/nginx-beam.awe0.com.conf /opt/1panel/www/conf.d/beam.awe0.com.conf
# 先校验，过了才重载（别写成 `openresty -t | tail`，管道会吞掉失败）
sudo docker exec 1Panel-openresty-7LEH openresty -t && sudo docker exec 1Panel-openresty-7LEH openresty -s reload

# 手动备份一次、看备份（失败时 systemctl 会报错）
sudo systemctl start beam-backup.service && sudo journalctl -u beam-backup -n 6 --no-pager
sudo jq . /opt/beam/status/backup.json

# 本机跑一次外部巡检（和 GitHub Actions 上的一样）
BEAM_HEALTH_TOKEN=$(sudo cat /opt/beam/health-token) server/monitor/check.sh

# 推送网关（第一次部署、改了 sygnal.yaml 或换了 APNs 钥匙）
sudo install -d -m 700 /opt/beam/sygnal
sed "s/APNS_KEY_ID/$(cat ~/.config/apns/key-id)/" server/deploy/sygnal.yaml | sudo tee /opt/beam/sygnal/sygnal.yaml >/dev/null
sudo install -m 600 ~/.config/apns/apns-key.p8 /opt/beam/sygnal/apns-key.p8
sudo cp server/deploy/docker-compose.yml /opt/beam/docker-compose.yml
cd /opt/beam && sudo docker compose up -d sygnal && curl -fsS http://127.0.0.1:5000/health
# 端到端试一次（假设备令牌，苹果回 BadDeviceToken，网关回 rejected 就说明钥匙和配置都对）
curl -s https://beam.awe0.com/_matrix/push/v1/notify -H 'Content-Type: application/json' \
  -d '{"notification":{"event_id":"$test","room_id":"!test:beam.awe0.com","counts":{"unread":1},"devices":[{"app_id":"io.awe0.beam.ios","pushkey":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="}]}}'
# 不带 event_id 和 counts 的 Sygnal 什么都不发，回 {"rejected": []}，测不出东西。

# 同步定时任务（证书续期、备份）和日志轮转
sudo install -m 755 server/deploy/beam-backup.sh /opt/beam/beam-backup.sh
sudo install -m 755 server/deploy/beam-health.sh /opt/beam/beam-health.sh
sudo install -m 755 server/deploy/beam-restore-drill.sh /opt/beam/beam-restore-drill.sh
sudo install -m 755 server/deploy/beam-media-cleanup.sh /opt/beam/beam-media-cleanup.sh
sudo cp server/deploy/logrotate-beam /etc/logrotate.d/beam && sudo logrotate -d /etc/logrotate.d/beam
sudo cp server/deploy/beam-*.service server/deploy/beam-*.timer /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now beam-cert-renew.timer beam-backup.timer beam-health.timer beam-restore-drill.timer beam-media-cleanup.timer

# 盯着 GitHub 的定时任务（ubuntu 用户的用户级定时器，用它的 gh 登录，要 workflow 权限；不是 root 的系统单元）
# GitHub 因为仓库 60 天不活跃停掉定时工作流就重新启用；巡检 20 分钟没跑就手动触发（GitHub 的定时经常不触发）
sudo loginctl enable-linger ubuntu   # 不登录也跑用户级定时器（正式服已开）
sudo install -m 755 server/monitor/watch-github.sh /opt/beam/beam-watch-github.sh
mkdir -p ~/.config/systemd/user && cp server/monitor/beam-watch-github.service server/monitor/beam-watch-github.timer ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable --now beam-watch-github.timer
journalctl --user -u beam-watch-github -n 8 --no-pager

# 自检
curl -s https://beam.awe0.com/.well-known/matrix/client
curl -s -o /dev/null -w '%{http_code}\n' https://beam.awe0.com/_matrix/client/versions
```

## 升级和回滚

升级前先过协议测试，再拿正式服的数据演练，最后才动正式服：

1. **协议测试**：`server/tests/run.sh v<新版本>`（本机 docker 要 sudo 就加 `DOCKER="sudo docker"`），或 `gh workflow run server-protocol.yml -f version=v<新版本>`。用的是本目录的 `tuwunel.toml`，逐条核对 App 和运维脚本依赖的行为（见 `server/tests/protocol.py`）。过了再改本目录 `docker-compose.yml` 的版本开 PR，CI 会用新版本再跑一遍。每周一 CI 还会用 tuwunel 最新正式版跑一遍，新版本有不兼容提前发邮件。
2. **拿正式数据演练**：把 `/opt/beam/backup` 的最新备份在断网容器里用旧版 `--restore-backup` 恢复到临时目录，用新版 `--maintenance` 打开（看日志里的 `schema version`、有没有迁移和报错、`users list-users` 的数），再用旧版打开一次确认能回滚。做法照 `beam-restore-drill.sh` 的第 3 步，演练完删目录（里面有账号数据）。
3. **正式升级**：先跑一次 `systemctl start beam-backup.service`（本机 + R2 备份），`docker pull` 新镜像，停容器、把 `/opt/beam/data` 复制一份（`/opt/beam/data.bak-<日期>`），改 `/opt/beam/docker-compose.yml` 的版本，`docker compose up -d`，看日志、`/_matrix/client/versions`、`gh workflow run server-health.yml`。停机就是重启那几秒。
4. **回滚**：`schema version` 没变（演练时看过）就把版本改回去 `docker compose up -d`；变了的话旧版本可能打不开新库，要停容器、把 `data.bak-<日期>` 挪回来再起旧版本（升级之后新写的数据会丢）。
- 旧镜像和 `data.bak-<日期>` 留到新版本稳定一周以后再删，回滚要用。

v2.1.0 → v2.1.1（2026-12-16）：协议测试除一处外全过：注销了的账号登录，2.1.0 回 `M_USER_DEACTIVATED`（App 提示“账号已注销”），2.1.1 和密码不对一样回 `M_FORBIDDEN`（App 提示“密码不对”），只是提示不同。正式数据演练：两个版本都是 schema 17、没有迁移，2.1.1 打开后 2.1.0 还能打开。配置里没用到 2.1.1 改了校验的项（LiveKit、SMTP、OIDC 身份提供方、antispam）。

## 还没做

- R2 桶锁定（防主机失陷后连异地备份一起删），要和 restic 每周的 prune 错开，还没配。
- tusd（大文件离线中转，M6）。

## 异地备份（R2）

2026-12-16 起每天推：桶 `beam-backup`（Cloudflare 账户里，位置 ENAM），restic 仓库，保留 7 天 + 4 周。`/opt/beam/restic.env`（root 600）里的 S3 钥匙是从 Cloudflare API 令牌推导的（访问密钥 ID = 令牌 ID，机密 = 令牌的 SHA-256），令牌本身在 `~ubuntu/.config/cloudflare/api-token`（600，权限：R2 编辑 + awe0.com DNS 编辑）。仓库密码在 `/opt/beam/restic-password`，**用户要另存一份**：服务器整台没了只能靠它解开。

```bash
sudo sh -c 'set -a; . /opt/beam/restic.env; restic snapshots'
# 取回某个文件或整份：restic restore latest --target /tmp/r --include /opt/beam/data/media/<文件>
```

2026-12-16 演练过一次：抽一个媒体文件从 R2 还原，哈希和原文件一致。

## 恢复演练

`beam-restore-drill.timer` 每月 2 号日本时间 05:00 跑 `/opt/beam/beam-restore-drill.sh`：从 R2 只把最新一份里的数据库备份取回到 `/opt/beam/drill`（先确认磁盘够数据库备份的 2.5 倍）；媒体不落盘，`restic dump` 按 tar 流出来边流边算哈希，按这份的标签 `media-<日期>` 和本机同一天的快照逐个比，一个不能多、一个不能少（以前整份取回要 2.5 倍磁盘，媒体多了演练会一直因为空间不够失败）；再起一个断网（`--network none`）的临时 tuwunel 容器照官方步骤恢复数据库、清一次性密钥、数账号，最后删掉演练目录。结果在 `/opt/beam/status/drill.json`（只有数字），最近一次失败外部巡检当场报，超过 35 天没成功也报。手动跑：`sudo systemctl start beam-restore-drill.service`。

2026-12-16 第一次：取回 84 MiB，媒体 10 个全部一致，数据库从备份 7 恢复、打开正常，35 秒。

## 发邀请码

注册要邀请码，一个人发一个，用完、过期、收回的都会被拒（App 里提示“邀请码不对，或者已经用完、过期了”）。

**别在管理员房间里发 `!admin token ...` 命令**：房间不加密、历史一直留着，`token list` 的回复会把配置文件里的固定码和所有邀请码明文写进去（Codex 审查实测）。用 tuwunel 的管理接口（只有管理员能调，结果不进房间）：

```bash
# 管理员令牌：App 里登录的那个账号的访问令牌（App 的“服务器管理”会直接调这些接口，见下面）
curl -X POST https://beam.awe0.com/_synapse/admin/v1/registration_tokens/new \
  -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" -d "{\"uses_allowed\":1,\"expiry_time\":$(( ($(date +%s) + 7*86400) * 1000 ))}"
curl https://beam.awe0.com/_synapse/admin/v1/registration_tokens -H "Authorization: Bearer $TOKEN"
curl -X DELETE https://beam.awe0.com/_synapse/admin/v1/registration_tokens/<邀请码> -H "Authorization: Bearer $TOKEN"
```

App 的“我 → 服务器管理”会做成按钮（发码、列表、收回，结果只显示在本机），做好以后就不用上面的命令。

配置文件里还有一个固定的（`/opt/beam/tuwunel/registration_token`，`token_file`），撤销不了、不过期，只当保底：别发给别人，泄露了就换掉文件内容再重启容器。

## 邀请码开关

tuwunel 没有这个开关：服务器上只要还有一个能用的邀请码，注册就要填；一个都没有就不要（`src/service/registration_tokens` 的 `is_enabled`，马上生效，不用重启）。App 的“服务器管理 → 注册要邀请码”就靠它：

- **打开**：建一个不限次数、不过期、名字随机的常驻码（`beam-invite-required-…`），App 里不显示。没有它，发出去的码用完、过期了就等于自动放开注册。
- **关掉**：收回所有邀请码，常驻码最后收，中途断了也还是要邀请码。服务器注册不验证邮箱时不让关。
- 配置里不能有 `token` / `token_file`：那种码接口收不回来，开关就关不掉。
- 关着时开始、打开后才填完的注册不用邀请码（tuwunel 记的是开始时的流程），邮箱照样要验证。
- 看现在要什么：`curl -s -XPOST https://beam.awe0.com/_matrix/client/v3/register -H 'Content-Type: application/json' -d '{"username":"b0000000","password":"probe-x-123"}' | jq .flows`（不会真的注册）。

## 邮箱验证码

注册先验证邮箱。tuwunel 自己只会发英文的链接邮件，所以让它把信交给 `beam-mailcode`，换成中英文的 6 位验证码再经真正的邮件服务器发出去；App 把验证码交给 `beam-mailcode`，它替用户向 tuwunel 完成验证。码 10 分钟有效、错 5 次作废，只放内存（重启要重新发）；同一个邮箱每小时 5 封、全站每天 200 封（`BEAM_MAIL_DAILY_LIMIT`），反代按来源 IP 每分钟 6 次。日志不记邮箱和验证码。

服务器上的文件（都不进仓库，发信地址和邮件服务器只写在这里）：`/opt/beam/mailcode/mail.env`（照 `server/mailcode/mail.env.example`，root 600）、`/opt/beam/mailcode/secrets/smtp-password`（只有密码，属主 10001、权限 400）、`/opt/beam/mailcode/src`（`server/mailcode/` 的副本，构建用）。

**旧版 App 不会邮箱这一步，开了以后用旧版不能注册（登录不受影响）：先发新版 App 再开。** 顺序不能乱，前一步核对过再做下一步：

```bash
sudo mkdir -p /opt/beam/mailcode/{src,secrets,data} && sudo chown 10001:10001 /opt/beam/mailcode/{secrets,data} && sudo chmod 700 /opt/beam/mailcode/{secrets,data}
sudo cp server/mailcode/{Dockerfile,requirements.txt,mailcode.py,homeserver.py,login.py,apple.py,usernames.py} /opt/beam/mailcode/src/
# 写好 mail.env、secrets/smtp-password；备份旧的 tuwunel.toml、docker-compose.yml、反代配置
sudo cp server/deploy/docker-compose.yml /opt/beam/docker-compose.yml
cd /opt/beam && sudo docker compose build mailcode && sudo docker compose up -d --no-deps mailcode
curl -s http://127.0.0.1:6168/_beam/email                      # {"code_length": 6, ...}
# 反代：换配置、docker exec 测试、重载（见“常用操作”），再看 https://beam.awe0.com/_beam/email
# App 里建常驻码要先有邮箱验证，所以第一个用接口建（管理员令牌见“发邀请码”），token 自己起：
#   POST /_synapse/admin/v1/registration_tokens/new  {"token":"beam-invite-required-<随机>"}
sudo cp server/deploy/tuwunel.toml /opt/beam/tuwunel/tuwunel.toml && sudo docker compose up -d tuwunel   # 断十几秒
# 看 flows：应该是 m.login.registration_token 和 m.login.email.identity 两步都在
```

回滚：放回旧的 `tuwunel.toml` 和 `docker-compose.yml`，`sudo docker compose up -d tuwunel`，再看一眼 flows 里有 `m.login.registration_token`。注册过的账号不受影响。升级 tuwunel 先跑 `server/tests/run.sh`：它的邮件格式、验证页文案变了，验证码就发不出来或验不过。

## 邮箱登录

邮箱用来登录和找回密码，用户名只用来找人。tuwunel 的 `/login` 只认用户名，所以由 `beam-mailcode` 的 `login.py` 查出邮箱是谁的，再拿用户给的密码去 tuwunel 登录；接口写在那个文件开头。`mail.env` 里没有 `BEAM_LOOKUP_TOKEN_FILE` 就没有邮箱登录，App 照旧填用户名。

- **查邮箱的令牌** `/opt/beam/mailcode/secrets/lookup-token`（属主 10001、权限 400）：维护账号 `@beam-ops` 的一个单独设备，由 `beam-ops-account.sh` 写。tuwunel 的令牌分不了权限，它是完整的管理员令牌，和 `apple.env` 里的密钥一样要紧；不进备份。怀疑泄漏就重跑那个脚本，旧的马上失效，不用重启。令牌失效时 App 报“连不上服务器”，不会说成密码不对；外部巡检会报。
- **忘了密码**：标准 Matrix 接口（`/account/password/email/requestToken`，再带着验证过的邮箱调 `/account/password`），验证码邮件和注册的一样由 `beam-mailcode` 发。默认不退出别的设备，App 里能选。
- **换邮箱**只能走 `/_beam/email/change`：要登录密码和新邮箱的验证码，绑上新的再解绑旧的。反代把 tuwunel 自己的 `/account/3pid/add`、`delete` 挡掉：`delete` 只要访问令牌，偷到令牌的人能把别人登录用的邮箱解绑。
- 自己注销会解绑邮箱，这个邮箱能重新注册；管理员停用的不会，重新注册、登录、重置密码都不行。
- 给没有邮箱的账号补一个（测试账号、审核用的演示账号），先查有没有人用，再绑；`threepids` 是整份替换：

  ```bash
  # H 是放着 “Authorization: Bearer <管理员令牌>” 的 600 文件，别把令牌写在命令行里
  curl -s -H @"$H" http://127.0.0.1:6167/_synapse/admin/v1/threepid/email/users/<邮箱>        # 要是 M_NOT_FOUND
  curl -s -H @"$H" -XPUT http://127.0.0.1:6167/_synapse/admin/v2/users/@<用户名>:beam.awe0.com \
    -d '{"threepids":[{"medium":"email","address":"<邮箱>"}]}'
  ```

## 苹果登录

可选，`beam-mailcode` 里的 `apple.py`，接口和 errcode 写在那个文件开头。没有 `/opt/beam/mailcode/apple.env` 就没有苹果登录：接口回 404，App 不显示按钮。自建的服务器一般用不上（App 要用你自己的付费开发者账号签名）。

- **怎么登录**：App 弹系统的苹果登录 → 身份令牌交给 `beam-mailcode` 核对 → 绑过的，它签一张一分钟的通行证（JWT）自己去 tuwunel 登录，把登录结果给 App；没绑过的，它照 tuwunel 的注册流程代办（邀请码照要，邮箱由苹果担保、不发信），密码是谁也不知道的随机数。通行证不出服务器。
- **绑定存在** `/opt/beam/mailcode/data/apple.db`（苹果给的用户标识 ↔ 用户名），进异地备份。丢了的话，没设过密码的苹果用户登不回来，只能帮他重置密码。
- **密钥**：`apple.env` 里的 `TUWUNEL_JWT__KEY` 能登录任何人的账号，和管理员令牌一样要紧；`secrets/apple-key.p8` 是开发者后台建的 Sign in with Apple 密钥，注销账号时撤销苹果那边的授权用。两样都不进备份、不进仓库，丢了重新生成就行。
- **打开**（tuwunel 断十几秒）：照 `server/mailcode/apple.env.example` 写好 `apple.env`（root 600）和 `secrets/apple-key.p8`（10001、400），`sudo docker compose up -d tuwunel mailcode`，看 `https://beam.awe0.com/_beam/apple` 回 200。
- **关掉 / 怀疑通行证密钥泄漏**：删掉 `apple.env`（或换一个 KEY）再 `sudo docker compose up -d tuwunel mailcode`，旧的马上失效。已经登录的设备不受影响，要看有没有不认识的设备。

## 账户 ID

注册时 App 随机起一个（`b` 加 7 位数字），进去后一年能改一次，别人用它找人。改的不是 Matrix ID（那个建好就不能改），是 `beam-mailcode` 的 `usernames.py` 里的一份登记；规矩见 `docs/ACCOUNT_ID.md`，接口写在那个文件开头（代码里叫 username）。`mail.env` 里没有 `BEAM_USERNAMES_DATABASE` 就没有这套，App 照旧注册时自己起、不能改。

- **登记存在** `/opt/beam/mailcode/data/usernames.db`，进异地备份（推的是在线备份出来的 `usernames.db.bak`）。丢了的话，改过的人都退回随机的那个，别人按新的找不到。
- **打开**：拷 `src/`、`mail.env` 加那一行、重建 `mailcode`、换反代配置。`https://beam.awe0.com/_beam/email` 里有 `"usernames": true` 就开着。tuwunel 不动，不断线；正在等的邮箱验证码要重新发（只放内存）。
- **关掉**：有人改过以后别关，关了 App 会显示、分享旧的。出了问题修好再上；`usernames.db` 别删。
- **只许随机的注册**（新版 App 都换上以后做）：`tuwunel.toml` 的 `[global.registration]` 里加 `forbidden_usernames`，见 `docs/ACCOUNT_ID.md`“上线顺序”。旧版 App 从那以后不能注册。
- 帮人重置密码、找账号：填现在的账户 ID 或者完整的 Matrix ID 都行。

## 通话转发

两个人不在同一个网络、直连不上时，声音和画面经 `beam-coturn` 转发（只看得到密文）。App 登录后问 tuwunel 要一天内有效的临时账号（`[global.turn]`），coturn 按同一把密钥核对。

```bash
# 第一次部署，或者换密钥（重跑这一段再 docker restart beam-coturn；tuwunel 每次现读，不用重启）
sudo mkdir -p /opt/beam/coturn
sudo sh -c 'umask 077; head -c 48 /dev/urandom | base64 | tr -d "/+=\n" > /opt/beam/tuwunel/turn-secret
sed -e "/^#.*@SECRET@/d;s/@PUBLIC_IP@/129.225.201.86/;s/@PRIVATE_IP@/10.0.0.34/;s/@SECRET@/$(cat /opt/beam/tuwunel/turn-secret)/" server/deploy/turnserver.conf > /opt/beam/coturn/turnserver.conf
chown 65534:65534 /opt/beam/coturn/turnserver.conf'
sudo cp server/deploy/docker-compose.yml /opt/beam/docker-compose.yml
cd /opt/beam && sudo docker compose up -d coturn
```

- **端口**：甲骨文云的安全列表和本机 iptables（存在 `/etc/iptables/rules.v4`）都要放行 3478 UDP / TCP、49160–49259 UDP。
- **iptables 里还有一条出站规则别删**：`-A OUTPUT -d 10.0.0.34/32 -p udp -m owner --uid-owner 65534 -m udp ! --dport 49160:49259 -j REJECT`。coturn 会自动把 `external-ip` 里的内网地址放进允许名单，`denied-peer-ip` 拦不住；没有这条，登录过的用户能经它往这台机器上只给本机用的 UDP 服务发包。留着转发段是因为两边都走转发时，包就是从本机绕回来的。
- **别用 `iptables-save` 整个覆盖 `rules.v4`**：会把 Docker 和 fail2ban 临时加的规则也存进去。活的规则和文件里各加一次。
- **日志**：不留（里面有账号和 IP）。排查时把 compose 里的 `driver: none` 临时改成 `json-file`，查完改回来。
- **巡检**：`server/monitor/check.sh` 从外面发 STUN 请求，不回就报。
- **关掉 / 回滚**：放回 `/opt/beam/rollback-20261226` 里的 `tuwunel.toml` 和 `docker-compose.yml`，`sudo docker rm -f beam-coturn && sudo docker restart beam-tuwunel`（断一两秒），再去掉放行的端口。聊天不受影响，直连得上的通话照常。

## 帮人重置密码

先让他在登录页点“忘了密码”，用邮箱自己重置。邮箱收不到了才由管理员来：在 App 的“我 → 服务器管理 → 管理”里填他的用户名，选“已登录的设备不动”或“让他所有设备退出”（怀疑被盗时）。新密码在本机随机生成（16 位，去掉 0 o 1 l i），调 `POST /_synapse/admin/v1/reset_password/{userId}` 设上，只显示在这台设备上，拷贝或分享给他。别在管理房间里发 `!admin users reset-password`：新密码会明文留在房间历史里。

## 处理举报

收到“有新举报”的巡检邮件（或管理员房间里的 @room 提醒），24 小时内处理（用户协议的承诺）。用管理员账号打开 Beam 的“我 → 服务器管理”，每条举报是一张卡片：

- 写着发消息的人（被举报的人）、举报人、原因。原因和 App 附上的消息内容是举报人填的，服务器核实不了（加密消息服务器看不到）。
- **删掉这条**：只在服务器确认那条确实是举报里那个人发的消息、还没删时出现。App 在管理房间里替你发 `!admin users redact-event`（tuwunel 没有删单条的管理接口），然后等服务器确认删掉了。
- **锁定账号**：马上登出、登不进来，账号和聊天记录都留着，随时解锁（`PUT /_matrix/client/v1/admin/lock`）。一般先用这个。
- **停用账号**（卡片上的“…”里）：不能恢复，清掉密码、设备、资料，退出所有聊天（`POST /_synapse/admin/v1/deactivate`）。
- 对自己、服务器机器人、别的管理员、别的服务器的账号不出账号按钮。

卡片右上角显示处理结果（消息已删掉、已锁定、账号已停用），都是问服务器的。停用的账号上传过的文件不用手动删，见下面“注销和已停用账号的文件”。

**处置记录**：在 App 里每办成一件事（删消息、锁定、解锁、停用、重置密码、发 / 收回邀请码），App 往管理房间发一行“处置记录：锁定了 @xx:beam.awe0.com”，时间就是消息时间，只写动作和对象，不写举报内容、邀请码、新密码。管理房间几台设备同步、随备份留着，以后查“谁在什么时候被怎么处理了”翻这个房间。

举报内容只在管理员房间里，容器日志不记（`tuwunel.toml` 的 `[global.logging]`），`reports.log` 只记时间和状态码。

## 注销和已停用账号的文件

tuwunel 2.1.0 停用账号（自己注销用的 `erase: true` 也一样）会删设备、令牌、资料、账号数据，退出所有聊天，但**不删上传的文件，也不删服务器上的密钥备份**（读源码 `src/service/deactivate` 和本机实测核实，2026-12-16），也没有这项配置。所以：

- **密钥备份**：用户在 App 里注销时，App 先核对密码、确认不是唯一的管理员，再删光他的所有备份版本（`DELETE /_matrix/client/v3/room_keys/version/{v}`），最后才注销。管理员停用别人时删不了他的备份（没有管理接口），备份本来就用他的恢复密码加密，服务器解不开。有人发邮件要求删号，先请他自己在 App 里注销（这样备份会删）；他登不进了才由管理员停用，隐私政策写明了这种情况备份会留下。
- **文件**：`beam-media-cleanup.timer` 每小时跑 `/opt/beam/beam-media-cleanup.sh`（本目录同名文件）：列出所有已停用账号（`GET /_synapse/admin/v3/users?deactivated=true`，去掉机器人 `@conduit` 和维护账号），逐个删他上传的文件（`DELETE /_synapse/admin/v1/users/{userId}/media`，一次 100 个，删到删不出来）。一个账号失败不影响别的，下一轮再试。结果在 `/opt/beam/status/media-cleanup.json`（只有数字），外部巡检看最近一次成功是否在 26 小时内（隐私政策写“一般一天之内”）。2026-12-17 以前是管理员的 App 打开时顺手清，管理员不开 App 就一直不删。
- **维护账号 `@beam-ops`**：脚本用它的令牌调管理接口，令牌在 `/opt/beam/ops-token`（root 600），密码建完就扔了。tuwunel 认管理员看的是在不在管理员房间，所以它会一直在管理员房间里（能看到举报，和令牌一样只有 root 碰得到）。它不进别的聊天，别人搜不到；App 注销时不把它算作“还有别的管理员”。能读这个令牌的人本来就能读数据库和备份，放在这台机器上不多给权限；举报不交给常驻机器人处理的理由（转发举报文本可能被拿来注入 `!admin` 命令）在这里不适用，脚本不读任何用户写的内容。
  建法：`sudo server/deploy/beam-ops-account.sh`（不用重启）。它建账号、设成管理员，写好 `/opt/beam/ops-token` 和邮箱登录用的 `lookup-token`，再把密码换成谁也不知道的；再跑一次就是换令牌。
- 整台服务器从备份恢复后，已停用账号的文件会回来，下一轮清理会再删一遍；本机快照 7 天、R2 最多 5 周后自然过期。

## 谁在占空间

外部巡检看媒体 24 小时增量，超过 5 GB 报警。查是谁：在管理员账号的管理房间里发

```
!admin users list-users
!admin media delete-all-from-user <用户名>     # 确认是滥用后再删
!admin users deactivate @<用户名>:beam.awe0.com
```

按用户统计媒体占用要用管理员令牌调 `GET /_synapse/admin/v1/statistics/users/media?order_by=media_length&dir=b`（Synapse 兼容接口）。

## 从备份恢复

数据库和媒体要来自同一天：数据库用 tuwunel 自带的恢复（`--restore-backup`，恢复最新一份），媒体用同一次备份拍的快照。下面第 3、4 步就是每月恢复演练在断网容器里做的那几步（演练不碰正式服的 `/opt/beam/data`）。

1. **停服、留现场**：`cd /opt/beam && sudo docker compose down`，`sudo mv /opt/beam/data /opt/beam/data.broken-<日期>`（恢复错了还能挪回来）。
2. **备份从哪来**：
   - 机器还在、只是库坏了或误删：直接用本机的 `/opt/beam/backup`（数据库，留 7 份）和 `/opt/beam/media-snapshots/<日期>`（媒体，选和最新一份数据库备份同一天的）。
   - 整台没了：新机器上装 Docker、restic，照 `restic.env.example` 写 `/opt/beam/restic.env`，仓库密码用用户另存的那份写进 `/opt/beam/restic-password`，然后 `sudo sh -c 'set -a; . /opt/beam/restic.env; restic restore latest --target /'`，会取回 `/opt/beam/backup`、`/opt/beam/media-snapshots/offsite`（媒体）、`/opt/beam/tuwunel`、`/opt/beam/sygnal`（推送网关配置和 APNs 钥匙，2026-12-17 起备份）、`/opt/beam/docker-compose.yml`。2026-12-17 以前的备份里没有 `sygnal`：照上面“常用操作”的推送网关那几行，用管理机 `~/.config/apns/` 的钥匙重建。
   不在备份里、要重新弄的：
   - 验证码服务的发信密码：在邮件服务器上给发信账号重设一个，写进 `/opt/beam/mailcode/secrets/smtp-password`（属主 10001、权限 400），再 `docker compose build mailcode`。
   - 注册令牌（还在用 `token_file` 时才要）：`head -c 24 /dev/urandom | base64 | sudo tee /opt/beam/tuwunel/registration_token >/dev/null && sudo chmod 600 /opt/beam/tuwunel/registration_token`。
   - 巡检令牌：新生成一个，写进 `/opt/beam/health-token`、`/opt/1panel/www/sites/beam/health-token.map`（格式见反代配置里 `$beam_health_ok` 那段），再 `gh secret set BEAM_HEALTH_TOKEN`。
   - 维护账号令牌 `/opt/beam/ops-token`：数据库恢复后 `@beam-ops` 还在，验证码服务的 `secrets` 目录建好后跑 `sudo server/deploy/beam-ops-account.sh`，两个令牌一起重写。
   - 验证码服务的数据库（苹果账号的绑定、账户 ID）：备份里是 `/opt/beam/mailcode/data/*.db.bak`，去掉 `.bak` 再改属主：`cd /opt/beam/mailcode/data && for f in *.db.bak; do sudo mv "$f" "${f%.bak}"; done; sudo chown 10001:10001 *.db`。要和数据库备份同一天的：配错了，账户 ID 会指到不存在的账号。2026-12-23 以前的备份里直接就是 `apple.db`。
   - 反代配置、systemd 定时任务（含 ubuntu 用户的 `beam-watch-github.timer`，要先 `gh auth login`，令牌要 workflow 权限）从仓库按上面“常用操作”装，证书重新签。
3. **恢复数据库、清一次性密钥**（清掉是因为备份之后已经被领走的一次性密钥会被再发一遍，用它加密的消息对方解不开，见 tuwunel 文档 `docs/backups.md`）：

   ```bash
   sudo mkdir -p /opt/beam/data
   sudo docker run --rm --network none --name beam-restore \
     -e TUWUNEL_CONFIG=/etc/tuwunel/tuwunel.toml \
     -v /opt/beam/tuwunel:/etc/tuwunel:ro -v /opt/beam/data:/var/lib/tuwunel -v /opt/beam/backup:/var/lib/tuwunel-backup \
     "$(awk '$1 == "image:" && $2 ~ /\/tuwunel:/ {print $2; exit}' /opt/beam/docker-compose.yml)" \
     --restore-backup --maintenance --execute "users clear-one-time-keys" --execute "users list-users" --execute "server shutdown"
   ```

   日志里要看到 `Restored database backup`、`Opened database` 和账号数。
4. **放回媒体**（在第 3 步之后：恢复会改数据库目录里的文件）：`sudo cp -a /opt/beam/media-snapshots/<日期或 offsite>/. /opt/beam/data/media/`。
5. **起服、核对**：`sudo docker compose up -d`，`curl -s https://beam.awe0.com/_matrix/client/versions`，用 App 登录看聊天和图片，`gh workflow run server-health.yml`。确认没问题一周后再删 `data.broken-<日期>`。

恢复以后：备份之后发的消息、传的文件、新注册的账号都没了；已停用账号的文件会回来，等下一次清理再删掉。

## 全部清空重来

2026-12-22 用户定：换成邮箱登录时，老账号（只有他自己和测试的）全部删掉，不迁移。新版 App 先发出去，再照下面做；全程公网关着，几分钟。旧数据成套挪开不删，用户试过没问题再删。

**旧的苹果绑定和账户 ID（`mailcode/data` 里的 `apple.db`、`usernames.db`）绝不能带进新库**：它们记的是 Matrix ID，新库里同名的是另一个人，旧的那个 Apple 账号能直接登进去，旧的账户 ID 会找到别人。

```bash
OLD=/opt/beam/old-$(date +%F); sudo mkdir -m 700 "$OLD"                                     # 不在备份范围里
sudo touch /opt/1panel/www/sites/beam/health/maintenance                                   # 1. 公网一律 503：认这个文件的是新的反代配置，先换它、测试、重载（见“常用操作”），看到 503 再往下
sudo systemctl stop beam-backup.timer beam-media-cleanup.timer beam-restore-drill.timer     # 2. 停定时任务（下面 3 个服务也别在跑）
cd /opt/beam && sudo docker compose stop tuwunel mailcode
sudo mv data backup media-snapshots status ops-token "$OLD"/                                # 3. 成套挪开（data.bak-* 那些旧副本也是）
sudo mv mailcode/data "$OLD"/mailcode-data                                                  #    从来没装过 mailcode 就没有这个
sudo mkdir -p data backup media-snapshots status mailcode/data && sudo chown 10001:10001 mailcode/data && sudo chmod 700 mailcode/data
# 4. 换 docker-compose.yml、tuwunel.toml、beam-*.sh、mailcode/src（旧的先留一份在 "$OLD"/config）；mail.env 加 BEAM_LOOKUP_TOKEN_FILE；apple.env 换一个新的 TUWUNEL_JWT__KEY
sudo docker compose build mailcode && sudo docker compose up -d tuwunel mailcode            # 5. 空库；两个容器都重启过，内存里的会话也没了
sudo server/deploy/beam-ops-account.sh                                                      # 6. 维护账号先占住“第一个注册的是管理员”
# 7. 用 ops-token 建常驻邀请码（见“邀请码开关”）和给用户的邀请码；看 flows 里两步都在，/_beam/email 有 "login": true，health 是 200
sudo rm /opt/1panel/www/sites/beam/health/maintenance                                       # 8. 开放
sudo systemctl start beam-backup.service && sudo systemctl start beam-restore-drill.service # 9. 马上备份、演练一次，再恢复定时任务
sudo systemctl start beam-backup.timer beam-media-cleanup.timer beam-restore-drill.timer beam-health.service
gh workflow run server-health.yml
```

之后用户在 App 里用邮箱注册，再设成管理员：`PUT /_synapse/admin/v2/users/@<用户名>:beam.awe0.com {"admin": true}`（`ops-token`）。测试账号、审核用的演示账号同一个接口建，带上 `password` 和 `threepids`。

回滚（开放以后没人注册过才行，注册了的会丢）：再放上 `maintenance`，停两个容器，把新的几个目录挪走、`$OLD` 里的挪回来，放回旧的配置和 `apple.env`，起服。异地备份里旧的那几份会按保留规则自然过期；要马上清，用 restic `forget` 指定快照。
