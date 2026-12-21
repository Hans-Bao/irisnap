#!/bin/bash
# 编译并打包成 build/Irisnap.app
# 签名：设置 CODESIGN_IDENTITY 使用固定证书（推荐，屏幕录制授权不会因重新编译而失效）；
#       未设置时自动使用钥匙串中第一个可用的代码签名证书，都没有则用 ad-hoc 签名。
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Irisnap.app"

swift build -c release
BIN="$(swift build -c release --show-bin-path)/Irisnap"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Irisnap"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

IDENTITY="${CODESIGN_IDENTITY:-}"
KEYCHAIN_ARGS=()
LOCAL_KC="$PWD/.signing/dev.keychain-db"
if [[ -z "$IDENTITY" && -f "$LOCAL_KC" ]]; then
  # scripts/setup-signing.sh 创建的项目内签名证书
  security unlock-keychain -p "irisnap-dev" "$LOCAL_KC"
  IDENTITY="Irisnap Local Signing"
  KEYCHAIN_ARGS=(--keychain "$LOCAL_KC")
fi
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/"/{print $2; exit}')"
fi
if [[ -z "$IDENTITY" ]]; then
  echo "⚠️  未找到代码签名证书，使用 ad-hoc 签名（每次重新编译后需要重新授予屏幕录制权限）"
  echo "    运行 scripts/setup-signing.sh 可创建固定的本地签名证书"
  IDENTITY="-"
fi
codesign --force --sign "$IDENTITY" ${KEYCHAIN_ARGS[@]+"${KEYCHAIN_ARGS[@]}"} "$APP"
echo "✅ 已生成 ${APP}（签名：${IDENTITY}）"
