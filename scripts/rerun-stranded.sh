#!/usr/bin/env bash
# 重跑一轮工作流里没分到机器的任务。
#
# macOS runner 紧张：任务等大约 15 分钟还没分到机器，GitHub 就放弃并取消它
# （注释里写 "The job was not acquired by Runner of type hosted even after
# multiple attempts"）。这时能做的只有重跑，这个脚本就重跑、等这一次的结果，
# 一直到分到机器为止。下面几种情况不再管：别的原因失败；同一分支上同一工作流
# 有更新的一轮（只跑了 Plan 的空跑不算）；分支已经删了；这一轮已经跑了
# MAX_ATTEMPTS 次（次数由 GitHub 记，每次结束新起的盯梢脚本共用这个额度）。
#
# 默认分支上，被卡的那轮如果已经不是分支最新的提交，就不重跑它：main 改过工作流
# 之后，旧提交上的发布会被 GITHUB_TOKEN 拒绝（HTTP 403）。改成在分支上手动触发
# 一轮，从最新提交（包含被卡那轮的改动）构建、发布，然后盯着新的这一轮。
#
#   GH_TOKEN=... GITHUB_REPOSITORY=owner/repo scripts/rerun-stranded.sh <run id>
set -euo pipefail

repo=${GITHUB_REPOSITORY:?}
run=${1:?run id}
max=${MAX_ATTEMPTS:-6}
default=$(gh api "repos/$repo" --jq .default_branch)

while :; do
    # 这一轮已经结束时立刻返回。
    gh run watch "$run" -R "$repo" --interval 30 >/dev/null 2>&1 || true

    read -r status conclusion attempt workflow branch sha < <(gh api "repos/$repo/actions/runs/$run" \
        --jq '"\(.status) \(.conclusion) \(.run_attempt) \(.workflow_id) \(.head_branch) \(.head_sha)"')
    if [ "$status" != completed ]; then sleep 30; continue; fi
    if [ "$conclusion" = success ]; then echo "run $run: success"; exit 0; fi

    # 合并后分支删了：没东西要为它编了。
    if ! tip=$(gh api "repos/$repo/git/ref/heads/$branch" --jq .object.sha 2>/dev/null); then
        echo "branch $branch is gone: leaving run $run"
        exit 0
    fi
    # 同一分支上同一工作流有更新的一轮，就让它说了算。
    # 不按“最新提交”判断：main 上后来只改文档、CI 的提交不跑编译，会让最后一次 App 改动发不出版。
    # 也不算什么都没干的那轮：PR 上加了别的标签、晚上没东西可发，都只跑了 Plan，其余任务全跳过。
    superseded=
    for newer in $(gh api -X GET "repos/$repo/actions/workflows/$workflow/runs" -f branch="$branch" -F per_page=20 \
        --jq ".workflow_runs[] | select(.id > $run) | .id"); do
        if [ "$(gh api "repos/$repo/actions/runs/$newer/jobs" \
            --jq '[.jobs[] | select(.name != "Plan" and .conclusion != "skipped")] | length')" -gt 0 ]; then
            superseded=$newer
            break
        fi
    done
    if [ -n "$superseded" ]; then
        echo "run $superseded supersedes run $run on $branch: leaving it"
        exit 0
    fi

    stranded=()
    # 注释挂在 check run 上：用任务自带的 check_run_url，不拿任务 id 去拼。
    while read -r check name; do
        [ -n "$check" ] || continue
        if gh api "${check#https://api.github.com/}/annotations" --jq '.[].message' |
            grep -q "not acquired by Runner"; then
            stranded+=("$name")
        fi
    done < <(gh api "repos/$repo/actions/runs/$run/attempts/$attempt/jobs" \
        --jq '.jobs[] | select(.conclusion == "cancelled" or .conclusion == "failure") | "\(.check_run_url) \(.name)"')

    if [ ${#stranded[@]} -eq 0 ]; then
        echo "run $run attempt $attempt: $conclusion, and not for want of a machine"
        exit 0
    fi
    if [ "$attempt" -ge "$max" ]; then
        echo "run $run: no machine after $attempt attempts, giving up"
        exit 1
    fi

    if [ "$branch" = "$default" ] && [ "$tip" != "$sha" ]; then
        echo "run $run attempt $attempt: no machine for ${stranded[*]}, and $branch has moved on: running the workflow on $branch's newest commit"
        since=$(date -u +%Y-%m-%dT%H:%M:%SZ)
        gh workflow run "$workflow" -R "$repo" --ref "$branch"
        new=
        for _ in $(seq 20); do
            sleep 15
            new=$(gh api -X GET "repos/$repo/actions/workflows/$workflow/runs" -f branch="$branch" \
                -f event=workflow_dispatch -f created=">=$since" -F per_page=1 --jq '.workflow_runs[0].id // empty')
            [ -n "$new" ] && break
        done
        if [ -z "$new" ]; then
            echo "the dispatched run on $branch did not show up"
            exit 1
        fi
        echo "following run $new"
        run=$new
        continue
    fi

    echo "run $run attempt $attempt: no machine for ${stranded[*]}, running it again"
    # 手动触发的那一轮自己的盯梢脚本可能已经重跑过了。
    # 重跑一直不被接受时 attempt 不会涨，上限就不起作用：自己数连续被拒的次数，超了就放弃（#71）。
    if gh run rerun "$run" -R "$repo" --failed; then
        refused=0
    else
        refused=$((${refused:-0} + 1))
        echo "rerun of run $run not accepted ($refused in a row); watching it"
        if [ "$refused" -ge "$max" ]; then
            echo "run $run: rerun refused $refused times in a row, giving up"
            exit 1
        fi
    fi
    # 等新的一次出现再盯。
    sleep 20
done
