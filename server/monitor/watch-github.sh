#!/usr/bin/env bash
# 在正式服这台机器上盯着 GitHub 的定时工作流（ubuntu 用户的 systemd 定时器 beam-watch-github.timer 每 15 分钟跑）。
#
# 为什么：正式服巡检、举报提醒（server-health.yml，每 15 分钟）、每天发版（apple.yml）都靠 GitHub 的
# schedule。公开仓库 60 天没有活动，GitHub 会把定时工作流停掉（state = disabled_inactivity），
# 之后服务器出事也不会再有告警邮件。巡检从外面看服务器，这个从服务器看巡检，互相兜底。
#
# 做什么：
#   - 定时工作流被 GitHub 因为不活跃停掉 → 用官方接口重新启用（用户自己手动停的不动）。
#     不造空提交、不刷活跃度，只是替用户点一下“Enable workflow”。
#   - 巡检超过 BEAM_HEALTH_MAX_AGE 秒（默认 20 分钟）没跑 → 手动触发一次。GitHub 的定时只是尽力而为：
#     写的每 15 分钟，2026-12-16 到 17 日一整天只真正触发了两次。所以巡检的节奏实际靠这里；
#     服务器整台挂了这里也停，那时还剩 GitHub 自己的定时（稀疏，但迟早会跑、失败、发邮件）。
# 哪一步失败就以非零退出（journalctl --user -u beam-watch-github 看）。
# 全部成功才把时间写进 BEAM_WATCH_STATUS（默认 ~/.local/state/beam/watch-github-last-ok）：
# beam-health.sh 把它放进健康数据，外部巡检（check.sh）超过 1 小时没更新就报警。
# 以前 gh 令牌过期、定时器停了只写本地日志，这一路兜底自己坏了没人知道（第二轮审查）。
#
# 用本机 gh 的登录（要 workflow 权限）。测试：server/monitor/test-watch-github.sh（假 gh，不联网）。
set -uo pipefail

REPO=${BEAM_REPO:-awe0io/Beam}
WORKFLOWS=${BEAM_SCHEDULED_WORKFLOWS:-server-health.yml apple.yml server-protocol.yml}
HEALTH=${BEAM_HEALTH_WORKFLOW:-server-health.yml}
MAX_AGE=${BEAM_HEALTH_MAX_AGE:-1200}
STAMP=${BEAM_WATCH_STATUS:-$HOME/.local/state/beam/watch-github-last-ok}
status=0

for wf in $WORKFLOWS; do
    if ! state=$(gh api "repos/$REPO/actions/workflows/$wf" --jq .state); then
        echo "查不到 $wf 的状态"; status=1; continue
    fi
    case $state in
        active) echo "OK  $wf 启用中" ;;
        disabled_inactivity)
            if gh api -X PUT "repos/$REPO/actions/workflows/$wf/enable" >/dev/null; then
                echo "重新启用 $wf（GitHub 因为仓库不活跃停掉了）"
            else
                echo "重新启用 $wf 失败"; status=1
            fi ;;
        *) echo "跳过 $wf：$state（不是因为不活跃停的，不动）" ;;
    esac
done

if ! last=$(gh api "repos/$REPO/actions/workflows/$HEALTH/runs?per_page=1" --jq '.workflow_runs[0].created_at // ""'); then
    echo "查不到 $HEALTH 最近一次运行"; exit 1
fi
if [ -n "$last" ] && last_epoch=$(date -d "$last" +%s 2>/dev/null); then
    age=$(( $(date +%s) - last_epoch ))
else
    age=$(( MAX_AGE + 1 ))
fi
if [ "$age" -gt "$MAX_AGE" ]; then
    if gh api -X POST "repos/$REPO/actions/workflows/$HEALTH/dispatches" -f ref=main >/dev/null; then
        echo "巡检 ${age} 秒没跑了，手动触发一次"
    else
        echo "巡检 ${age} 秒没跑了，手动触发失败"; status=1
    fi
else
    echo "OK  巡检 ${age} 秒前跑过"
fi
if [ "$status" = 0 ]; then
    mkdir -p "$(dirname "$STAMP")" && date -u +%Y-%m-%dT%H:%M:%SZ > "$STAMP.tmp" && mv "$STAMP.tmp" "$STAMP" ||
        { echo "写不了 $STAMP"; status=1; }
fi
exit $status
