#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

echo "=== 灵动岛网速监控 一键编译 ==="
echo "本脚本编译出未签名 IPA，之后用 Windows 上的 Sideloadly 签名安装。"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "正在安装 XcodeGen..."
  if ! command -v brew >/dev/null 2>&1; then
    echo "请先安装 Homebrew，再重新双击本脚本："
    echo '/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
    exit 1
  fi
  brew install xcodegen
fi

xcodegen generate

xcodebuild \
  -project NetSpeedIsland.xcodeproj \
  -scheme NetSpeedIsland \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/derived \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

mkdir -p build/ipa/Payload
cp -R build/derived/Build/Products/Release-iphoneos/NetSpeedIsland.app build/ipa/Payload/
cd build/ipa
zip -qr NetSpeedIsland-unsigned.ipa Payload
cd ../..

echo "完成！未签名 IPA 在："
echo "$(pwd)/build/ipa/NetSpeedIsland-unsigned.ipa"
open build/ipa
