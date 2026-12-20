#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "缺少 XcodeGen。请先执行：brew install xcodegen"
  exit 1
fi

xcodegen generate
echo "已生成 NetSpeedIsland.xcodeproj"
echo "下一步：用 Xcode 打开它，给 NetSpeedIsland target 选择你的 Apple ID（Personal Team 即可），连接 iPhone 后 Run。"
