#!/bin/bash
# Xcode Cloud 拉下代码后第一个跑的脚本（苹果规定放在工程旁边的 ci_scripts/ 里，名字不能改）。
# 做三件事：定版本号、用 XcodeGen 生成工程（.xcodeproj 不进仓库）、解析 Swift 包（生成 Package.resolved）。
# 做法见 docs/XCODE_CLOUD.md。
set -euo pipefail

cd "${CI_PRIMARY_REPOSITORY_PATH:-$(dirname "$0")/..}"

# 版本号 x.y.z，每位一位数（AGENTS.md“合并和发版”）。
# - 发版：GitHub 上的 apple.yml 发完 Release 打的标签 vX.Y.Z 触发，就用这个号，和 GitHub Release 同一版、同一提交。
# - 分支试用包：在最新正式版上加一（和 apple.yml 的算法一样），VERSION 改得更大时用 VERSION。
start=$(tr -d '[:space:]' < VERSION)
tag_pattern='^v([0-9]+\.[0-9]\.[0-9])$'
if [[ "${CI_TAG:-}" =~ $tag_pattern ]]; then
  version=${BASH_REMATCH[1]}
else
  # 公开仓库，不用令牌；最新正式版（不含预发布、草稿）。查不到就停：版本号错了 TestFlight 里分不清是哪一版。
  latest=$(curl -fsS --retry 3 https://api.github.com/repos/awe0io/Beam/releases/latest \
    | sed -n 's/^ *"tag_name": *"v\([0-9][0-9]*\.[0-9]\.[0-9]\)".*/\1/p')
  if [[ -z "$latest" ]]; then
    echo "error: 查不到最新正式版的版本号" >&2
    exit 1
  fi
  IFS=. read -r a b c <<< "$latest"
  n=$((a * 100 + b * 10 + c + 1))
  version="$((n / 100)).$((n / 10 % 10)).$((n % 10))"
  version=$(printf '%s\n%s\n' "$start" "$version" | sort -V | tail -n 1)
fi
# build 号不用管：Xcode Cloud 自己按它的构建号写 CFBundleVersion（起点在 App Store Connect 的 Xcode Cloud 设置里）。
sed -i '' -E "s/^( *MARKETING_VERSION: ).*/\1\"$version\"/" project.yml
grep -q "MARKETING_VERSION: \"$version\"" project.yml || { echo "error: 没改上 project.yml 的版本号" >&2; exit 1; }
echo "版本号 $version（标签：${CI_TAG:-无}，分支：${CI_BRANCH:-无}，Xcode Cloud 构建号 ${CI_BUILD_NUMBER:-?}）"

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate

# Xcode Cloud 编译时不自己解析 Swift 包，要有 Package.resolved；工程是现生成的，这里先解析一次把它写出来。
xcodebuild -resolvePackageDependencies -project Beam.xcodeproj -scheme Beam
