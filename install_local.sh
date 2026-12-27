#!/bin/bash
# 本机装机 + Widget 空卡修复流程。
# 背景：ditto 覆盖装机后，旧 chrono stub 缓存不会随新包刷新，chronod 报
# "Bundle version did not match / bundleStubNotSupported"，桌面 Widget 退化为空黑卡。
# 必须按顺序：杀进程 → 拷贝新包 → 清 chrono 缓存 → 重登记 LaunchServices → 重启 chronod。
# 用法： ./install_local.sh [新 Radio.app 路径]
#   默认取 build/dd-rel/Build/Products/Release/Radio.app
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="少年先生的电台"
BUNDLE_ID="com.youngmister.radio"
WIDGET_BUNDLE_ID="com.youngmister.radio.widget"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"

SRC_APP="${1:-build/dd-rel/Build/Products/Release/Radio.app}"
DST_APP="/Applications/${APP_NAME}.app"

echo "▸ 退出主 App 与 appex 进程"
osascript -e "quit app \"${APP_NAME}\"" 2>/dev/null || true
pkill -9 -f "${BUNDLE_ID}" 2>/dev/null || true
pkill -9 -f "${WIDGET_BUNDLE_ID}" 2>/dev/null || true
sleep 1

echo "▸ 拷贝新包到 /Applications"
[ -d "$SRC_APP" ] || { echo "找不到新包：$SRC_APP"; exit 1; }
ditto "$SRC_APP" "$DST_APP"

echo "▸ 清空 Widget chrono 旧缓存（placeholders / timelines / snapshots）"
CHRONO_BASE="${HOME}/Library/Containers/${WIDGET_BUNDLE_ID}/Data/SystemData/com.apple.chrono"
for kind in placeholders timelines snapshots; do
  rm -rf "${CHRONO_BASE}/${kind}/RadioWidget" 2>/dev/null || true
done

echo "▸ 重登记主 App 与 Widget 扩展"
"$LSREGISTER" -f -R -trusted "$DST_APP"
"$LSREGISTER" -f -R -trusted "${DST_APP}/Contents/PlugIns/RadioWidget.appex"

echo "▸ 重启 chronod（系统会自动拉起）"
killall -9 chronod 2>/dev/null || true
sleep 1

echo "▸ 启动主 App 触发快照写入与时间线刷新"
open "$DST_APP"
sleep 1

echo "▸ 核验版本"
plutil -extract CFBundleShortVersionString raw "$DST_APP/Contents/Info.plist"
plutil -extract CFBundleVersion raw "$DST_APP/Contents/Info.plist"
echo "装机完成。"
