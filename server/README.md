# 服务器

Beam 的服务器端：Matrix 服务器 tuwunel（账号、聊天、端到端加密消息的中转），反向代理用正式服机器上 1Panel 的 OpenResty（原计划 Caddy）。线上部署见 `deploy/README.md`，服务端整体方案见 `docs/SERVER.md`。

## 本机临时 tuwunel（开发用）

`scripts/dev-tuwunel.sh` 在本机起一个用完即扔的 tuwunel，核实协议行为、以后跑集成测试都用它。

```sh
scripts/dev-tuwunel.sh start    # 第一次会下载二进制；每次 start 清空数据
scripts/dev-tuwunel.sh status
scripts/dev-tuwunel.sh stop
```

| 项 | 值 |
|---|---|
| 版本 | 和正式服同一个（读 `server/deploy/docker-compose.yml` 的镜像版本；`BEAM_TUWUNEL_VERSION` 可改） |
| 地址 | `http://127.0.0.1:18990`，只监听本机回环（`BEAM_TUWUNEL_PORT` 可改） |
| server_name | `beam.test`，用户 ID 形如 `@lin:beam.test` |
| 注册 | 只能用令牌注册，令牌 `beam-dev-token`（`BEAM_TUWUNEL_TOKEN` 可改） |
| 联邦 | 关 |
| 数据、日志 | `~/.cache/beam-tuwunel/`（`BEAM_TUWUNEL_DIR` 可改） |

- 二进制来自官方 GitHub Release：`https://github.com/matrix-construct/tuwunel/releases/download/<版本>/<版本>-release-default-<架构>-linux-gnu-tuwunel.zst`，架构是 `x86_64-v1` 或 `aarch64-v8`。脚本按同一个 Release 里的 `SHA256SUMS` 校验，再用 `zstd` 解压。官方只发 Linux 版本（另有 deb、rpm、Docker 镜像），没有 macOS，所以 GitHub Actions 的 mac 上暂不起它。
- 配置是脚本生成的 `~/.cache/beam-tuwunel/tuwunel.toml`，用 `TUWUNEL_CONFIG` 指过去。v2 起配置分节写：`[global.http.listen]` 的 `address`、`port`，`[global.registration]` 的 `enable`、`token`，`[global.federation]` 的 `enable`。
- 端口已被别的进程占着时脚本直接退出，不去动它。本机可能跑着别的服务，别改成常用端口。

### 用 curl 核实

```sh
B=http://127.0.0.1:18990
curl -s $B/_matrix/client/versions

# 注册走 UIA 两步：先拿 session，再带令牌提交
S=$(curl -s -X POST $B/_matrix/client/v3/register -H 'Content-Type: application/json' \
  -d '{"username":"m0test","password":"m0-test-pass-123"}' | python3 -c 'import json,sys;print(json.load(sys.stdin)["session"])')
curl -s -X POST $B/_matrix/client/v3/register -H 'Content-Type: application/json' \
  -d "{\"username\":\"m0test\",\"password\":\"m0-test-pass-123\",\"auth\":{\"type\":\"m.login.registration_token\",\"token\":\"beam-dev-token\",\"session\":\"$S\"}}"
```

2026-12-13 在 Linux aarch64 上核实过（v2.1.0）：

- `/_matrix/client/versions` 列到 `v1.19`，`unstable_features` 里有 `org.matrix.simplified_msc3575`（Simplified Sliding Sync）和 `org.matrix.msc4108`（扫码登录）。
- 注册第一步返回 `flows: [{"stages":["m.login.registration_token"]}]`，只有令牌一种；令牌错了是 `M_FORBIDDEN Invalid registration token.`，对了返回 `@m0test:beam.test` 和 access token。
- 密码登录、`/account/whoami` 正常。
- `/_matrix/federation/v1/version` 返回 403 `Federation is disabled.`。

2026-12-16 核实动态邀请码（v2.1.0，在管理员房间里发 `!admin token ...`）：

- `token issue --once --max-age 7d` 回一串 16 位字母数字；用一次以后 `v1/register/m.login.registration_token/validity` 变成 `{"valid":false}`，再注册是 `M_FORBIDDEN Invalid registration token.`。
- `token revoke <令牌>`、过了 `--max-age` 的，都和用完的一样被拒。
- `token list` 列出配置文件里的令牌（标 `Token defined in config file`，撤销不了）和动态令牌的已用次数、上限。
- 配置文件里的令牌（`token_file`）和动态令牌同时有效。
- `token list` 的回复把配置文件里的固定令牌也明文列出来，管理员房间不加密、历史一直留着，所以平时不在房间里发这些命令，改用管理接口 `/_synapse/admin/v1/registration_tokens`（`new` / 列表 / `DELETE`，只有管理员能调；非管理员 403）。列表接口同样返回固定令牌，它和“无限次、不过期”的动态令牌字段一样，分不出来。

## 线上部署

已部署在 beam.awe0.com，见 `deploy/README.md`。
