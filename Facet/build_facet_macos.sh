#!/bin/bash
# 在 macOS/Codemagic 上编改过的 Facet（内置 darksword）
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ARCH="${ARCH:-arm64e}"
LDID="${LDID:-$(command -v ldid)}"
cd "$HERE"

command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate --spec project.yml

xcodebuild -project Facet.xcodeproj -scheme Facet -configuration Release \
  -sdk iphoneos -arch "$ARCH" -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  build

APP="build/Build/Products/Release-iphoneos/Facet.app"
[ -d "$APP" ] || { echo "构建产物不存在：$APP"; exit 1; }

mkdir -p "$APP/Frameworks"
cp Sources/Darksword/lib/libxpf.dylib Sources/Darksword/lib/libgrabkernel2.dylib "$APP/Frameworks/"

if [ -n "${LDID:-}" ]; then
  "$LDID" -S "$APP/Facet"
  for d in "$APP/Frameworks/"*.dylib; do "$LDID" -S "$d"; done
  echo "签名完成"
fi

rm -rf pkg && mkdir -p pkg/Payload
cp -a "$APP" pkg/Payload/
(cd pkg && zip -qry ../Facet-dsw.ipa Payload)
ls -la Facet-dsw.ipa
