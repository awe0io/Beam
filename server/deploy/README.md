# 正式服部署（beam.awe0.com）

这里是线上配置的副本。改线上配置时两边一起改：先改这里开 PR，合并后照下面同步到服务器。

## 现状（2026-12-13 部署）

| 部分 | 在哪 |
|---|---|
| 域名 | `beam.awe0.com`，Cloudflare 上一条 A 记录指向 129.225.201.86，**仅 DNS、不走代理**（Cloudflare 免费代理会把上传卡在 100 MB） |
| tuwunel | Docker 容器 `beam-tuwunel`，镜像 `ghcr.io/matrix-construct/tuwunel:v2.1.0`，只监听 `127.0.0.1:6167`；compose 在 `/opt/beam/docker-compose.yml` |
| 配置 | `/opt/beam/tuwunel/tuwunel.toml`（本目录 `tuwunel.toml`） |
| 数据 | `/opt/beam/data`（RocksDB） |
| 注册令牌 | `/opt/beam/tuwunel/registration_token`（只有 root 能读，不进仓库） |
| 反向代理 | 1Panel 的 OpenResty，`/opt/1panel/www/conf.d/beam.awe0.com.conf`（本目录 `nginx-beam.awe0.com.conf`），日志在 `/opt/1panel/www/sites/beam/log/`（`timing.log` 每个请求的耗时和收发字节数，查上传下载慢用；路径只记接口种类，不记令牌和设备、聊天、文件的 ID）。`/etc/logrotate.d/beam`（本目录 `logrotate-beam`）每天轮转、留 7 天 |
| 数据库备份 | `/opt/beam/backup`（容器里 `/var/lib/tuwunel-backup`），RocksDB 增量热备份，留最近 7 份；`beam-backup.timer` 每天日本时间 04:00 跑 `/opt/beam/beam-backup.sh`（本目录同名文件）：给容器发 SIGUSR2，tuwunel 收到就执行 `server backup-database`（`admin_signal_execute`），脚本等新的一份出现，120 秒内没出现就让服务失败。和数据同一块盘，防库坏、误删，不防整盘坏 |
| 限流 | 反向代理对登录、注册（含 v1 查邀请码）、改密码按 IP 每分钟 10 次、可一下子 20 次，超了回 429；扫码登录和同步不限。tuwunel 自带的按账号、按地址密码限流也开着（`ip_source = "x_real_ip"`，管到扫码审批的登录页），改了它要重启容器 |
| 容器日志 | json-file，3 个 10 MB 轮转 |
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
sudo cp server/deploy/nginx-beam.awe0.com.conf /opt/1panel/www/conf.d/beam.awe0.com.conf
sudo docker exec 1Panel-openresty-7LEH openresty -t && sudo docker exec 1Panel-openresty-7LEH openresty -s reload

# 手动备份一次、看备份（失败时 systemctl 会报错）
sudo systemctl start beam-backup.service && sudo journalctl -u beam-backup -n 3 --no-pager

# 同步定时任务（证书续期、备份）和日志轮转
sudo install -m 755 server/deploy/beam-backup.sh /opt/beam/beam-backup.sh
sudo cp server/deploy/logrotate-beam /etc/logrotate.d/beam && sudo logrotate -d /etc/logrotate.d/beam
sudo cp server/deploy/beam-*.service server/deploy/beam-*.timer /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now beam-cert-renew.timer beam-backup.timer

# 自检
curl -s https://beam.awe0.com/.well-known/matrix/client
curl -s -o /dev/null -w '%{http_code}\n' https://beam.awe0.com/_matrix/client/versions
```

## 升级和回滚

- 升级：改 `docker-compose.yml` 里的镜像版本，先停容器、把 `/opt/beam/data` 整个复制一份（`/opt/beam/data.bak-<日期>`），再 `docker compose up -d`。不行就把版本改回去、用备份的数据目录起回来。
- 旧镜像不要 `docker image prune` 掉，回滚要用。

## 还没做

- 备份拷到别的机器（现在和数据同一块盘）。
- 磁盘快满的告警（还没有通知渠道）。
- tusd（大文件离线中转，M6）。
- Sygnal 推送网关（M4）。

## 从备份恢复

停容器，把 `/opt/beam/data` 挪开留着，用 RocksDB 的备份恢复工具（或临时起一个 tuwunel 指向备份目录导出）恢复到 `/opt/beam/data`，再 `docker compose up -d`。恢复步骤还没实际演练过，第一次用前先在本机临时 tuwunel 上试。
