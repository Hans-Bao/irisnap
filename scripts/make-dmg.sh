#!/bin/bash
# 打包安装镜像：Irisnap-<版本>.dmg（拖入 Applications 安装）
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build.sh
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
DMG="Irisnap-${VERSION}.dmg"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

cp -R build/Irisnap.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
cp LICENSE.md "$STAGE/LICENSE.md"

rm -f "$DMG"
hdiutil create -volname "Irisnap" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
echo "✅ 已生成 ${DMG}"
