#!/usr/bin/env bash
# 二进制资产（PNG 图标/启动图/表情）无法经 Muse GitHub 连接器推送，
# CI 构建前从三个上游仓库的固定提交拉取。本地开发同理先跑本脚本。
set -euo pipefail
TIEBA=bc180fc5184a07fad08ce6e9d1c0abfad6a9afdc
ZHIHU=9cb2c5750fca8beb9ab8418558500989ddefb52a
TIDE=bac96d5adcb10f535fa3bc01ccc536a58551c6ac
fetch() { # repo commit path dest
  mkdir -p "$(dirname "$4")"
  curl -fsSL "https://raw.githubusercontent.com/$1/$2/$3" -o "$4"
}
for f in Extensions/TiebaLiveActivity/AppIcon.png TiebaLite/AboutIcon.png \
  TiebaLite/Images.xcassets/AppIcon.appiconset/icon-1024.png \
  TiebaLite/Images.xcassets/AppIcon.appiconset/icon-1024-dark.png \
  TiebaLite/Images.xcassets/AppIcon.appiconset/icon-1024-tinted.png \
  TiebaLite/Images.xcassets/SplashScreenLogo.imageset/image.png \
  TiebaLite/Images.xcassets/SplashScreenLogo.imageset/image@2x.png \
  TiebaLite/Images.xcassets/SplashScreenLogo.imageset/image@3x.png \
  TiebaLite/Images.xcassets/SplashScreenLogo.imageset/image-dark.png \
  TiebaLite/Images.xcassets/SplashScreenLogo.imageset/image-dark@2x.png \
  TiebaLite/Images.xcassets/SplashScreenLogo.imageset/image-dark@3x.png; do
  fetch toamdou/TiebaLite-IOS "$TIEBA" "$f" "$f"
done
fetch LumosBW/zhihu-plus-plus-IOS "$ZHIHU" ZhihuPlusPlus/Assets.xcassets/AppIcon.appiconset/AppIcon.png Modules/Zhihu/ZhihuPlusPlus/Assets.xcassets/AppIcon.appiconset/AppIcon.png
for f in AppIcon.png AppIconDark.png AppIconTinted.png; do
  fetch leonfox28/tidemeld "$TIDE" "ios/Tidemeld/Resources/Assets.xcassets/AppIcon.appiconset/$f" "Modules/Weibo/ios/Tidemeld/Resources/Assets.xcassets/AppIcon.appiconset/$f"
done
echo "assets fetched"
