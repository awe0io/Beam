#!/usr/bin/env bash
# 从外面巡检正式服 beam.awe0.com（.github/workflows/server-health.yml 每 15 分钟跑；本机也能跑）。
# 有新的一项不对就以非零退出：GitHub 定时任务失败会给仓库主人发邮件，这就是告警。
# 服务器整台挂了，第 1 项就失败，所以不需要另外的“心跳”。
#
#   BEAM_HEALTH_TOKEN=<令牌> server/monitor/check.sh
#
# 阈值：
#   - 证书剩不到 14 天（续期定时任务每天两次，正常时总有 60 天以上）
#   - 健康数据超过 20 分钟没更新（beam-health.timer 每 5 分钟写一次）
#   - 磁盘用了 85% 以上
#   - 健康数据里的数字读不出来（null、字符串、缺了、负数），逐项报“健康数据不可读”，别的项照查
#   - 最近一次备份有一步失败（数据库、媒体、异地），当场报，不等 26 小时
#   - 备份超过 26 小时没成功（每天日本时间 04:00 跑）
#   - 异地备份没配（正式服已经配了 R2，没了就是 restic.env 丢了），或超过 26 小时没成功
#   - 最近一次恢复演练失败（当场报，不等 35 天），或超过 35 天没成功（每月 2 号跑）
#   - 已停用账号的文件：维护令牌没配当场报；最近一次失败、而且 3 小时内没成功过就报（每小时跑，偶尔一次失败不报）；
#     超过 26 小时没清成功也报（隐私政策写“一般一天之内”）
#   - 服务器上盯 GitHub 的定时器（watch-github.sh）超过 1 小时没成功（gh 登录失效、定时器停了）
#   - 通话的转发服务（coturn，3478/UDP）从外面连不上
#   - 通行密钥要的 apple-app-site-association 不是 200 或内容不对
#   - 媒体 24 小时涨了 5 GB 以上（有人刷上传）；磁盘到 92% 服务器自己暂停上传，也报
#   - 有新举报：报一次（发一封邮件），提醒去 Beam 里的管理员房间看。上次见过的最新举报时间记在
#     REPORTS_SEEN_FILE（工作流用 Actions 缓存存它）；没设这个变量（本机跑）只显示、不报。
#     仓库是公开的，日志里只写“有新举报”和时间，不写数量以外的任何内容。
#
# 仓库是公开的，巡检日志谁都能看：备份、演练只写状态和失败在哪一步，不写服务器给的报错原文
# （原文在服务器上 journalctl -u beam-backup / beam-restore-drill）。
#
# 同一个故障只报一次（用户 2026-12-23 定：一次备份清理失败，半小时一封发了 51 封邮件）：
#   - ALERTS_FILE 记着已经报过、还没好的故障，一行一个“键 开始时间”（工作流用 Actions 缓存存它）。
#     报过的只写成警告，不让巡检失败；冒出新的故障才失败。文件丢了就当没报过，再报一次。
#   - 没设 ALERTS_FILE（本机跑）：有一项不对就失败。
#   - 好了的写进 GITHUB_OUTPUT 的 recovered，工作流去 issue 里留一句，发一封“恢复了”。
#   - 键是“哪一项”或“哪一项:哪种坏法”：换了坏法算新故障，再报；同一项还有别的坏法就不算恢复。
#     这次没查成的项（比如健康数据读不到）不算恢复，留着。
#
# 测试：BEAM_HEALTH_FILE=<健康 JSON 文件> 跳过联网的几项，直接核对这份数据
# （server/monitor/test-check.sh 用它跑几种备份出错的情况）。
set -uo pipefail

HOST=${BEAM_HOST:-beam.awe0.com}
TOKEN=${BEAM_HEALTH_TOKEN:-}
ALERTS=${ALERTS_FILE:-}
errors=()
warnings=()
lines=()
known=()    # 报过、还没好的
current=()  # 这次不对的所有键
skipped=()  # 这次没查成的键（“*”是健康数据里的全部）

alerted_since() { # 键：以前报过就打印开始时间
    [ -n "$ALERTS" ] && [ -f "$ALERTS" ] && awk -v k="$1" '$1 == k {print $2; found = 1; exit} END {exit !found}' "$ALERTS"
}
fail() { # 键 说明
    local since
    current+=("$1")
    if since=$(alerted_since "$1"); then
        known+=("$2（$since 起，已经报过）"); echo "::warning::还没好：$2（$since 起，已经报过）"
    else
        errors+=("$2"); echo "::error::$2"
    fi
}
# 只报这一次、没有“好了”一说的（新举报）。
fail_once() { errors+=("$1"); echo "::error::$1"; }
warn() { warnings+=("$1"); echo "::warning::$1"; }
ok() { lines+=("$1"); echo "OK  $1"; }

alert_name() { # 键的前半截 → 恢复通知里怎么叫它
    case "$1" in
        matrix-api) echo "Matrix 接口" ;; cert) echo "证书" ;; aasa) echo "apple-app-site-association" ;;
        health) echo "健康数据" ;; unreadable-*) echo "健康数据里的 ${1#unreadable-}" ;;
        tuwunel) echo "tuwunel 容器" ;; sygnal) echo "推送网关" ;; mailcode) echo "邮箱验证码服务" ;;
        turn) echo "通话转发服务" ;; disk) echo "磁盘空间" ;; media-growth) echo "媒体增长" ;; uploads-paused) echo "暂停上传" ;;
        drill) echo "恢复演练" ;; media-cleanup) echo "清理已停用账号的文件" ;; watch-github) echo "盯 GitHub 的定时器" ;;
        backup) echo "备份" ;; offsite-config) echo "异地备份配置" ;; *) echo "$1" ;;
    esac
}

age_seconds() { # ISO 时间离现在多少秒；空或解析不了给一个很大的数
    local t
    # 空串 date 会当成今天零点，必须先挡掉。
    case "$1" in ""|null) echo 999999999; return ;; esac
    t=$(date -u -d "$1" +%s 2>/dev/null) || { echo 999999999; return; }
    echo $(( $(date -u +%s) - t ))
}

# 健康数据里的一个整数：不是数字、不是整数、小于 0（第 2 个参数给 signed 的可以小于 0）、大得离谱，都返回非 0、什么也不打印。
# 直接拿 jq 的结果去比大小不行：null 会让 [ ] 报错后走进“正常”那一支，或者让 $(( )) 中断整个脚本（#189）。
health_int() { # jq 路径 [signed]
    jq -er --arg signed "${2:-}" "($1)"' as $v
        | if ($v | type) == "number" and $v == ($v | floor) and $v <= 1e15
             and ($v >= 0 or ($signed == "signed" and $v >= -1e15))
          then ($v | floor | tostring) else empty end' 2>/dev/null <<<"$health"
}
# 只说哪一项坏了，不写原值（仓库公开）。
unreadable() {
    # 数字读不出来，靠它判断的那项就没查成。
    case "$1" in disk.used_pct) skipped+=(disk) ;; media.growth_24h) skipped+=(media-growth) ;; esac
    fail "unreadable-$1" "健康数据不可读：$1 不是正常的数字（看服务器上 beam-health.sh 写的 health.json）"
}

HEALTH_FILE=${BEAM_HEALTH_FILE:-}

if [ -z "$HEALTH_FILE" ]; then
# 1. Matrix 接口通不通（重试 3 次，防偶尔抖一下）
code=000
for i in 1 2 3; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "https://$HOST/_matrix/client/versions") || true
    [ "$code" = 200 ] && break
    sleep 10
done
if [ "$code" = 200 ]; then ok "Matrix 接口正常"; else fail matrix-api "Matrix 接口不通：https://$HOST/_matrix/client/versions 返回 $code（连试 3 次）"; fi

# 2. 证书
end=$(echo | openssl s_client -servername "$HOST" -connect "$HOST:443" 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
if [ -z "$end" ]; then
    fail cert:unreadable "读不到 $HOST 的证书"
else
    days=$(( ($(date -u -d "$end" +%s) - $(date -u +%s)) / 86400 ))
    if [ "$days" -lt 14 ]; then fail cert:expiring "证书还剩 $days 天就过期（$end），自动续期可能坏了"; else ok "证书还剩 $days 天"; fi
fi

# 2a. 通话的转发服务（coturn）：从外面发一个 STUN 请求，回了才说明容器在、云上和本机的端口都开着。
# UDP 会丢包，试 3 次。只看 3478 通不通，不登录、不占转发口。
stun() {
    python3 - "$HOST" <<'PY'
import os, socket, struct, sys
request = struct.pack("!HHI", 1, 0, 0x2112A442) + os.urandom(12)
with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
    sock.settimeout(5)
    sock.sendto(request, (sys.argv[1], 3478))
    reply = sock.recv(1500)
sys.exit(0 if reply[:2] == b"\x01\x01" and reply[4:20] == request[4:20] else 1)
PY
}
turn=false
for i in 1 2 3; do stun 2>/dev/null && turn=true && break; sleep 3; done
if $turn; then ok "通话转发服务正常"; else fail turn "通话转发服务（coturn）没有响应：$HOST 的 3478/UDP（连试 3 次），不在同一个网络的两个人会打不通"; fi

# 2b. 通行密钥：iPhone 按 apple-app-site-association 认 beam.awe0.com 和 Beam 的关系，坏了就存不了、用不了通行密钥。
aasa=$(curl -sf --max-time 15 "https://$HOST/.well-known/apple-app-site-association") || aasa=""
if jq -e '.webcredentials.apps | index("DFDM2GAHXQ.io.awe0.beam")' >/dev/null 2>&1 <<<"$aasa"; then
    ok "apple-app-site-association 正常"
else
    fail aasa "https://$HOST/.well-known/apple-app-site-association 打不开或内容不对，通行密钥会用不了"
fi

else
    skipped+=(matrix-api cert aasa)
fi

# 3. 服务器自己报的状态
if [ -n "$HEALTH_FILE" ]; then
    health=$(cat "$HEALTH_FILE")
elif [ -n "$TOKEN" ]; then
    health=$(curl -sf --max-time 15 -H "Authorization: Bearer $TOKEN" "https://$HOST/_beam/health") || health=""
fi
if [ -z "$HEALTH_FILE" ] && [ -z "$TOKEN" ]; then
    skipped+=("*")
    fail health:token "没有 BEAM_HEALTH_TOKEN，看不到备份和磁盘状态（仓库 Secrets 里配）"
else
    if [ -z "$health" ]; then
        skipped+=("*")
        fail health:unreachable "读不到健康状态 https://$HOST/_beam/health（令牌不对，或反代配置丢了）"
    elif ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$health"; then
        skipped+=("*")
        fail health:format "健康数据不可读：不是 JSON 对象"
    else
        gen_age=$(age_seconds "$(jq -r '.generated' <<<"$health")")
        if [ "$gen_age" -gt 1200 ]; then fail health:stale "健康状态 $((gen_age / 60)) 分钟没更新（beam-health.timer 停了？）"; else ok "健康状态 $((gen_age / 60)) 分钟前更新"; fi

        if [ "$(jq -r '.tuwunel_running' <<<"$health")" = true ]; then ok "tuwunel 容器在跑"; else fail tuwunel "tuwunel 容器没在跑"; fi
        # 推送网关：旧版 beam-health.sh 没有这一项（null）就不查。
        case "$(jq -r '.sygnal_ok' <<<"$health")" in
            true) ok "推送网关在跑" ;;
            false) fail sygnal "推送网关（beam-sygnal）没响应，收不到推送" ;;
        esac
        # 邮箱验证码服务：没装或旧版 beam-health.sh（null）就不查。
        case "$(jq -r '.mailcode_ok' <<<"$health")" in
            true) ok "邮箱验证码服务在跑" ;;
            false) fail mailcode "邮箱验证码服务（beam-mailcode）没响应，或者查邮箱的令牌失效了：注册收不到验证码、邮箱登录不了" ;;
        esac

        # 两项各查各的：剩余空间读不出来，也不耽误按百分比报警。
        if avail=$(health_int .disk.avail_bytes); then
            avail_text="还剩 $((avail / 1073741824)) GB"
        else
            unreadable disk.avail_bytes
            avail_text="剩余空间不明"
        fi
        if ! disk=$(health_int .disk.used_pct) || [ "$disk" -gt 100 ]; then
            unreadable disk.used_pct
        elif [ "$disk" -ge 85 ]; then
            fail disk "磁盘用了 ${disk}%（${avail_text}）"
        else
            ok "磁盘用了 ${disk}%（${avail_text}）"
        fi

        if media_bytes=$(health_int .media.bytes); then media_text="媒体 $((media_bytes / 1048576)) MB"; else unreadable media.bytes; media_text="媒体大小不明"; fi
        if media_files=$(health_int .media.files); then media_text="$media_text，$media_files 个文件"; else unreadable media.files; fi
        # growth_24h 是 null 表示刚开始记、还没攒够 24 小时（beam-health.sh），正常；字段没了不正常。删了文件会是负数，也正常。
        if jq -e '.media | has("growth_24h") and .growth_24h == null' >/dev/null 2>&1 <<<"$health"; then
            ok "${media_text}（24 小时增量还没攒够数据）"
        elif ! growth=$(health_int .media.growth_24h signed); then
            unreadable media.growth_24h
        elif [ "$growth" -gt 5368709120 ]; then
            fail media-growth "媒体 24 小时涨了 $((growth / 1048576)) MB（超过 5 GB），可能有人在刷上传；用 tuwunel 管理命令查谁占的（server/deploy/README.md）"
        else
            ok "${media_text}，24 小时涨了 $((growth / 1048576)) MB"
        fi

        if [ "$(jq -r '.uploads_paused' <<<"$health")" = true ]; then
            fail uploads-paused "磁盘到了 92%，服务器已经暂停上传（降到 90% 以下自动恢复）"
        fi

        r_7d=$(health_int .reports.count_7d) || { unreadable reports.count_7d; r_7d="?"; }
        if ! r_last=$(health_int .reports.last_epoch); then
            unreadable reports.last_epoch
        elif [ -z "${REPORTS_SEEN_FILE:-}" ]; then
            ok "最近 7 天 ${r_7d} 条举报"
        else
            r_seen=$(cat "$REPORTS_SEEN_FILE" 2>/dev/null || echo 0)
            case "$r_seen" in ''|*[!0-9]*) r_seen=0 ;; esac
            if [ "$r_last" -gt "$r_seen" ]; then
                fail_once "有新举报（最近一条 $(date -u -d "@$r_last" '+%F %T') UTC）：打开 Beam 里的管理员房间（Admin Room）看内容，按里面给的命令处理"
                mkdir -p "$(dirname "$REPORTS_SEEN_FILE")"
                echo "$r_last" > "$REPORTS_SEEN_FILE"
                [ -n "${GITHUB_OUTPUT:-}" ] && echo "reports_seen=$r_last" >> "$GITHUB_OUTPUT"
            else
                ok "没有新举报（最近 7 天 ${r_7d} 条）"
            fi
        fi

        # 只取状态这类固定的词，不取报错原文（仓库公开）。
        offsite_configured=$(jq -r '.backup.offsite_configured' <<<"$health")
        run_db=$(jq -r '.backup.last_run.db.status // "无"' <<<"$health")
        run_media=$(jq -r '.backup.last_run.media.status // "无"' <<<"$health")
        run_offsite=$(jq -r '.backup.last_run.offsite.status // "无"' <<<"$health")
        run_offsite_step=$(jq -r '.backup.last_run.offsite.error // ""' <<<"$health")
        case "$run_offsite_step" in ""|repository|backup|prune|mailcode) ;; *) run_offsite_step=unknown ;; esac
        run_summary="数据库 $run_db，媒体 $run_media，异地 $run_offsite${run_offsite_step:+（失败在 $run_offsite_step）}"

        # 演练要从异地备份取回：没配异地时演练不会跑（下面异地那条已经报错），这里不重复报。
        if [ "$offsite_configured" = true ]; then
            d_age=$(age_seconds "$(jq -r '.drill.last_ok' <<<"$health")")
            d_status=$(jq -r '.drill.last_run.status // "没跑过"' <<<"$health")
            d_step=$(jq -r '.drill.last_run.failed_step // "-"' <<<"$health" | tr -dc 'a-z_-')
            if [ "$d_age" -gt 3024000 ]; then
                fail drill:overdue "恢复演练超过 35 天没成功（上次：$d_status，失败在 $d_step；原因看服务器上 journalctl -u beam-restore-drill）"
            elif [ "$d_status" != ok ] && [ "$d_status" != 没跑过 ]; then
                # 上个月成功过也要报：不然这次失败要等 35 天才有人知道（#118）。
                fail "drill:$d_step" "最近一次恢复演练失败（失败在 $d_step；原因看服务器上 journalctl -u beam-restore-drill）"
            else
                ok "恢复演练 $((d_age / 86400)) 天前成功"
            fi
        else
            skipped+=(drill backup)
        fi

        # 已停用账号的文件。没有这一项是服务器上的 beam-health.sh 还是旧的，只提醒不报错。
        if [ "$(jq -r '.media_cleanup // "null"' <<<"$health")" = null ]; then
            warn "健康数据里没有“清理已停用账号的文件”，服务器上的 beam-health.sh 还没更新"
        else
            c_age=$(age_seconds "$(jq -r '.media_cleanup.last_ok' <<<"$health")")
            c_status=$(jq -r '.media_cleanup.last_run.status // "没跑过"' <<<"$health")
            case "$c_status" in ok|failed|not_configured|没跑过) ;; *) c_status=unknown ;; esac
            # 以前一律等 26 小时才报：令牌丢了、接口一直失败要一天多才知道（第二轮审查）。
            if [ "$c_status" = not_configured ]; then
                fail media-cleanup:token "清理已停用账号文件的维护令牌没配（/opt/beam/ops-token），文件不会被删；建法见 server/deploy/README.md"
            elif [ "$c_status" != ok ] && [ "$c_status" != 没跑过 ] && [ "$c_age" -gt 10800 ]; then
                fail media-cleanup:failing "清理已停用账号的文件连续失败超过 3 小时（上次：$c_status；原因看服务器上 journalctl -u beam-media-cleanup）"
            elif [ "$c_age" -gt 93600 ]; then
                # 一直失败的那种 3 小时就报过了，这里不当成新故障。
                fail "media-cleanup:$([ "$c_status" = 没跑过 ] || [ "$c_status" = ok ] && echo overdue || echo failing)" "已停用账号的文件超过 26 小时没清成功（上次：$c_status；原因看服务器上 journalctl -u beam-media-cleanup）"
            else
                ok "已停用账号的文件 $((c_age / 3600)) 小时前清过"
            fi
        fi

        # 盯 GitHub 的定时器。没有这一项是服务器上的 beam-health.sh 还是旧的，只提醒不报错。
        if [ "$(jq -r '.watch_github // "null"' <<<"$health")" = null ]; then
            warn "健康数据里没有“盯 GitHub 的定时器”，服务器上的 beam-health.sh 还没更新"
        else
            w_age=$(age_seconds "$(jq -r '.watch_github.last_ok' <<<"$health")")
            if [ "$w_age" -gt 3600 ]; then
                fail watch-github "服务器上盯 GitHub 的定时器超过 1 小时没成功（gh 登录失效或定时器停了；看 journalctl --user -u beam-watch-github）"
            else
                ok "盯 GitHub 的定时器 $((w_age / 60)) 分钟前成功"
            fi
        fi

        # 最近一次有一步失败就当场报：上次成功还在 26 小时内也报，不然要等一天才知道。
        # 异地没配（not_configured）由下面那条报。
        # 失败的样子（哪几步）写进键里：换了一步失败要再报；一直没好、拖过 26 小时还是同一个故障，不再报。
        b_key="" o_key=""
        if [ "$run_db" = ok ] && [ "$run_media" = ok ] && [ "$run_offsite" = failed ] && [ "$run_offsite_step" = prune ]; then
            fail backup:prune "备份已经推上去了，但清理旧的异地备份失败（原因看服务器上 journalctl -u beam-backup；第二天会接着清）"
        elif [ "$run_db" = failed ] || [ "$run_media" = failed ] || [ "$run_offsite" = failed ]; then
            b_key="backup:$(tr -dc 'a-z_-' <<<"$run_db-$run_media-$run_offsite-$run_offsite_step")" o_key=$b_key
            fail "$b_key" "最近一次备份失败：$run_summary（原因看服务器上 journalctl -u beam-backup）"
        fi

        b_age=$(age_seconds "$(jq -r '.backup.last_ok' <<<"$health")")
        if [ "$b_age" -gt 93600 ]; then
            fail "${b_key:-backup:overdue}" "备份超过 26 小时没成功（上次成功：$(jq -r '.backup.last_ok // "从没有"' <<<"$health")；上次运行：$run_summary）"
        else
            ok "备份 $((b_age / 3600)) 小时前成功"
        fi

        # 正式服 2026-12-16 起配了 R2：现在说没配，就是 restic.env 丢了，备份脚本会悄悄跳过异地。
        if [ "$offsite_configured" = true ]; then
            o_age=$(age_seconds "$(jq -r '.backup.offsite_last_ok' <<<"$health")")
            if [ "$o_age" -gt 93600 ]; then
                fail "${o_key:-backup:offsite-overdue}" "异地备份超过 26 小时没成功（上次运行：$run_summary）"
            else
                ok "异地备份 $((o_age / 3600)) 小时前成功"
            fi
        else
            fail offsite-config "异地备份没配（服务器上没有 /opt/beam/restic.env），坏盘会丢数据；恢复办法见 server/deploy/README.md“异地备份（R2）”"
        fi
    fi
fi

# 对一遍以前报过的：好了的记下来，没好和没查成的留着，再加上这次新的。
recovered=()
if [ -n "$ALERTS" ]; then
    has() { local want=$1 x; shift; for x in "$@"; do [ "$x" = "$want" ] && return 0; done; return 1; }
    old=$(cat "$ALERTS" 2>/dev/null) || old=""
    new=""
    while read -r key since; do
        [ -n "$key" ] || continue
        if has "$key" "${current[@]}"; then
            new+="$key $since"$'\n'
        elif has "${key%%:*}" "${current[@]%%:*}"; then
            : # 同一项换了一种坏法：下面按新故障记
        elif has "${key%%:*}" "${skipped[@]}" || { has "*" "${skipped[@]}" && ! has "${key%%:*}" matrix-api cert aasa; }; then
            new+="$key $since"$'\n'
        else
            recovered+=("$(alert_name "${key%%:*}")（$since 起）")
        fi
    done <<<"$old"
    for key in "${current[@]}"; do
        awk -v k="$key" '$1 == k {found = 1} END {exit !found}' <<<"$new" || new+="$key $(date -u +%Y-%m-%dT%H:%M:%SZ)"$'\n'
    done
    for x in "${recovered[@]}"; do echo "恢复了：$x"; done
    if [ "${new%$'\n'}" != "$old" ]; then
        mkdir -p "$(dirname "$ALERTS")"
        printf '%s' "$new" > "$ALERTS"
        [ -n "${GITHUB_OUTPUT:-}" ] && echo "alerts_changed=true" >> "$GITHUB_OUTPUT"
    fi
    if [ "${#recovered[@]}" -gt 0 ] && [ -n "${GITHUB_OUTPUT:-}" ]; then
        { echo "recovered<<BEAM_EOF"; printf -- '- %s\n' "${recovered[@]}"; echo BEAM_EOF; } >> "$GITHUB_OUTPUT"
    fi
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
        echo "## 正式服巡检 $(date -u '+%F %T') UTC"
        for e in "${errors[@]}"; do echo "- ❌ $e"; done
        for k in "${known[@]}"; do echo "- 🔁 还没好：$k"; done
        for w in "${warnings[@]}"; do echo "- ⚠️ $w"; done
        for x in "${recovered[@]}"; do echo "- 💚 恢复了：$x"; done
        for l in "${lines[@]}"; do echo "- ✅ $l"; done
    } >> "$GITHUB_STEP_SUMMARY"
fi

[ "${#errors[@]}" -eq 0 ]
