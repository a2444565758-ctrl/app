#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

TEAM_ID="${1:-YOUR_TEAM_ID}"
if [ "$TEAM_ID" = "YOUR_TEAM_ID" ]; then
  echo "用法：./archive_and_export.sh 你的TEAM_ID"
  echo "TEAM_ID 可在 developer.apple.com/account → Membership 查看"
  exit 1
fi

mkdir -p build/ipa

cat > build/ExportOptions.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>development</string>
  <key>teamID</key>
  <string>${TEAM_ID}</string>
  <key>uploadSymbols</key>
  <false/>
  <key>compileBitcode</key>
  <false/>
</dict>
</plist>
EOF

DEVELOPMENT_TEAM="${TEAM_ID}" xcodebuild -project NetSpeedIsland.xcodeproj \
  -scheme NetSpeedIsland \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/NetSpeedIsland.xcarchive \
  -allowProvisioningUpdates \
  archive

DEVELOPMENT_TEAM="${TEAM_ID}" xcodebuild -exportArchive \
  -archivePath build/NetSpeedIsland.xcarchive \
  -exportOptionsPlist build/ExportOptions.plist \
  -exportPath build/ipa \
  -allowProvisioningUpdates

echo "IPA 已导出到 build/ipa/NetSpeedIsland.ipa"
