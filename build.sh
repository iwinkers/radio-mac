#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="少年先生的电台"
BUNDLE="build/${APP_NAME}.app"
BIN="Radio"
SIGN_ID="30FC6DFCC58644A646F2E9AD35B6B099C8B80A11"

rm -rf build
mkdir -p "${BUNDLE}/Contents/MacOS" "${BUNDLE}/Contents/Resources"

echo "▸ 编译 Swift 源码"
swiftc -O -parse-as-library \
  -target arm64-apple-macosx15.0 \
  -o "${BUNDLE}/Contents/MacOS/${BIN}" \
  Sources/*.swift

echo "▸ 编译图标（Icon Composer 文档，浅色/深色两套外观）"
DEV="/Applications/Xcode.app/Contents/Developer"
CAROUT="build/caricon"
rm -rf "${CAROUT}" && mkdir -p "${CAROUT}" && touch "${CAROUT}/p.plist"
"$DEV/usr/bin/actool" "$(pwd)/AppIcon.icon" --compile "$(pwd)/${CAROUT}" \
  --output-format human-readable-text --notices --warnings --errors \
  --output-partial-info-plist "$(pwd)/${CAROUT}/p.plist" \
  --app-icon AppIcon --include-all-app-icons \
  --enable-on-demand-resources NO --development-region zh \
  --target-device mac --minimum-deployment-target 15.0 --platform macosx

cp "${CAROUT}/Assets.car" "${BUNDLE}/Contents/Resources/Assets.car"
[ -f "${CAROUT}/AppIcon.icns" ] && cp "${CAROUT}/AppIcon.icns" "${BUNDLE}/Contents/Resources/AppIcon.icns"
cp AppIcon.icon/Assets/icon-light.png "${BUNDLE}/Contents/Resources/AppIconLight.png"
cp AppIcon.icon/Assets/icon-dark.png "${BUNDLE}/Contents/Resources/AppIconDark.png"
cp Info.plist "${BUNDLE}/Contents/Info.plist"

echo "▸ 编译桌面 Widget 扩展"
WX="${BUNDLE}/Contents/PlugIns/RadioWidget.appex"
mkdir -p "${WX}/Contents/MacOS" "${WX}/Contents/Resources"
swiftc -O -parse-as-library \
  -target arm64-apple-macosx15.0 \
  -o "${WX}/Contents/MacOS/RadioWidget" \
  Widget/RadioWidget.swift Widget/WidgetData.swift \
  Sources/Models.swift Sources/PlaybackStore.swift
cp Widget/Info.plist "${WX}/Contents/Info.plist"

echo "▸ 生成 PkgInfo"
printf 'APPL????' > "${BUNDLE}/Contents/PkgInfo"

echo "▸ 签名（开发者证书：先 Widget 扩展，再主 App）"
WX="${BUNDLE}/Contents/PlugIns/RadioWidget.appex"
codesign --force --sign "${SIGN_ID}" --options runtime \
  --entitlements Entitlements/Widget.entitlements --timestamp=none "${WX}"
codesign --force --sign "${SIGN_ID}" --options runtime \
  --entitlements Entitlements/App.entitlements --timestamp=none "${BUNDLE}"

echo "▸ 校验"
codesign --verify --deep --strict "${BUNDLE}" && echo "签名 OK"
/usr/bin/plutil -lint "${BUNDLE}/Contents/Info.plist"
du -sh "${BUNDLE}"
echo "构建完成：${BUNDLE}"
