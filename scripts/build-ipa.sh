#!/usr/bin/env bash
# XcodeGen + xcodebuild 构建未签名真机 IPA -> build/prebuilt.ipa
# 供 SideStore / AltStore 重签侧载；不需要 Apple 账号或任何 secret。
#
# 前置：先跑 scripts/fetch-assets.sh 拉知乎表情 PNG（本脚本只警告不拉取，
# 避免与 fetch-assets.sh 互相递归调用）。
# 环境变量：CONFIGURATION=Release|Debug（默认 Release）。
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$PWD"
CONFIGURATION="${CONFIGURATION:-Release}"
DERIVED_DATA=build/DerivedData
PRODUCTS="$DERIVED_DATA/Build/Products/${CONFIGURATION}-iphoneos"
APP_PATH="$PRODUCTS/Swift.app"
IPA_PATH=build/prebuilt.ipa

echo "== toolchain =="
xcodebuild -version
swift --version || true

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen not found, installing via brew..."
  brew install xcodegen
fi
xcodegen --version

emoji_count=$(ls Modules/Zhihu/ZhihuPlusPlus/Resources/Emojis/*.png 2>/dev/null | wc -l | tr -d ' ')
if [ "$emoji_count" != "56" ]; then
  echo "::warning::知乎表情 PNG 为 $emoji_count/56，请先跑 scripts/fetch-assets.sh（缺失时评论表情不显示）"
fi
if [ ! -d App/AppIcon.icon ]; then
  echo "::error::App/AppIcon.icon 不存在（应由集成者从 TiebaLite/AppIcon.icon 移入）" >&2
  exit 1
fi

echo "== xcodegen generate =="
xcodegen generate --spec project.yml

echo "== xcodebuild ($CONFIGURATION, unsigned) =="
mkdir -p build
set +e
xcodebuild \
  -project Swift.xcodeproj \
  -scheme Swift \
  -configuration "$CONFIGURATION" \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY= \
  build 2>&1 | tee build/xcodebuild.log
build_status=${PIPESTATUS[0]}
set -e
if [ "$build_status" -ne 0 ]; then
  # 把 error 行打成 annotation，公开 API 也能看到失败原因。
  grep -m 20 -E "error:|BUILD FAILED" build/xcodebuild.log | while IFS= read -r line; do
    echo "::error::${line:0:500}"
  done
  exit "$build_status"
fi

if [ ! -d "$APP_PATH" ]; then
  echo "::error::构建产物不存在: $APP_PATH" >&2
  ls -la "$PRODUCTS" || true
  exit 1
fi

echo "== package $IPA_PATH =="
# GENERATE_INFOPLIST_FILE 生成的 Info.plist 可能不含 MinimumOSVersion，
# workflow 的 Package IPA 步用 PlistBuddy 读它做自检，缺失会 exit 1。
# 打包前补齐（与 deploymentTarget 一致）。
if ! /usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP_PATH/Info.plist" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c 'Add :MinimumOSVersion string 26.0' "$APP_PATH/Info.plist"
  echo "added MinimumOSVersion=26.0 to Info.plist"
fi
echo "MinimumOSVersion: $(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$APP_PATH/Info.plist" 2>/dev/null || echo unknown)"
echo "BundleIdentifier: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Info.plist" 2>/dev/null || echo unknown)"
ls "$APP_PATH/Frameworks" 2>/dev/null || echo "(no Frameworks dir)"

staging=$(mktemp -d)
trap 'rm -rf "$staging"' EXIT
mkdir -p "$staging/Payload" build
cp -R "$APP_PATH" "$staging/Payload/Swift.app"
# 对实际入包的副本再补一次并校验（run #22 补写未进包）。
chmod -R u+w "$staging/Payload/Swift.app"
if ! /usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$staging/Payload/Swift.app/Info.plist" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c 'Add :MinimumOSVersion string 26.0' "$staging/Payload/Swift.app/Info.plist"
fi
echo "staging MinimumOSVersion: $(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "$staging/Payload/Swift.app/Info.plist")"
rm -f "$IPA_PATH"
# 用 zip 打包（ditto --sequesterRsrc 曾导致入包 Info.plist 与 staging 不一致，run #22/#23）。
(cd "$staging" && zip -qry "$ROOT/$IPA_PATH" Payload)

echo "built: $IPA_PATH ($(wc -c <"$IPA_PATH" | tr -d ' ') bytes)"
unzip -l "$IPA_PATH" | head -30 || true

# 自检：复刻 workflow Package IPA 步的校验，失败原因打成 annotation。
verify_dir=$(mktemp -d)
unzip -q "$IPA_PATH" -d "$verify_dir"
ls -la "$verify_dir/Payload" || true
for key in MinimumOSVersion CFBundleIdentifier; do
  if ! value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$verify_dir/Payload/Swift.app/Info.plist" 2>&1); then
    echo "::error::Package self-check failed: PlistBuddy $key: $value"
    /usr/libexec/PlistBuddy -c 'Print' "$verify_dir/Payload/Swift.app/Info.plist" 2>&1 | head -40 | while IFS= read -r line; do echo "::error::plist: $line"; done || true
    exit 1
  fi
  echo "self-check $key=$value"
done
rm -rf "$verify_dir"
