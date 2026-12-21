#!/bin/bash
# 创建本地自签名代码签名证书，放在项目内独立的钥匙串 .signing/dev.keychain-db 中，
# 不改动登录钥匙串。签名固定后，重新编译不会让屏幕录制授权失效。
# 删除：rm -rf .signing
set -euo pipefail
cd "$(dirname "$0")/.."

DIR=".signing"
KEYCHAIN="$PWD/$DIR/dev.keychain-db"
KC_PASS="irisnap-dev"   # 仅用于本地开发签名的钥匙串
NAME="Irisnap Local Signing"

if [[ -f "$KEYCHAIN" ]]; then
  echo "已存在：$KEYCHAIN"
  exit 0
fi

mkdir -p "$DIR"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null
# 兼容 OpenSSL 3（需要 -legacy）与 LibreSSL
openssl pkcs12 -export -legacy -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -out "$TMP/cert.p12" -passout pass:p12pass 2>/dev/null \
  || openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
       -out "$TMP/cert.p12" -passout pass:p12pass

security create-keychain -p "$KC_PASS" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN"   # 不自动锁定
security unlock-keychain -p "$KC_PASS" "$KEYCHAIN"
security import "$TMP/cert.p12" -k "$KEYCHAIN" -P p12pass -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KEYCHAIN" >/dev/null

echo "✅ 已创建签名证书「${NAME}」：${KEYCHAIN}"
