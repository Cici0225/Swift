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
# 知乎评论表情 PNG（56 个，清单来自 emoji_mapping.json）
for f in emoji_1114210829515607060.png emoji_1114210829515607061.png emoji_1114210829515607062.png emoji_1114210829515607063.png emoji_1114210829515607064.png emoji_1114210829515607065.png emoji_1114210829515608064.png emoji_1114210858015776768.png emoji_1114210858015776769.png emoji_1114210882334343168.png emoji_1114210935216230400.png emoji_1114210960411426816.png emoji_1114210982725201920.png emoji_1114211010638270464.png emoji_1114211037045587968.png emoji_1114211070893678592.png emoji_1114211103915278336.png emoji_1114211128653230080.png emoji_1114211186345885696.png emoji_1114211231329869824.png emoji_1114211261969276928.png emoji_1114211280118018048.png emoji_1114211302700273664.png emoji_1114211322635726848.png emoji_1114211356022464512.png emoji_1114211381561458688.png emoji_1114211405984907264.png emoji_1114211436292960256.png emoji_1114211464109469696.png emoji_1114211498737704960.png emoji_1114211517079498752.png emoji_1114211542618566656.png emoji_1114211564047147008.png emoji_1114211589208944640.png emoji_1114211610281054208.png emoji_1114211636726140928.png emoji_1114211660885327872.png emoji_1114211683261878272.png emoji_1114211701112889344.png emoji_1114211730712031232.png emoji_1114211752270876672.png emoji_1114211774655778816.png emoji_1114211774655778817.png emoji_1114211774655778818.png emoji_1114211774655778819.png emoji_1114211774655778820.png emoji_1114211774655778821.png emoji_1114211794016788480.png emoji_1114211823741685760.png emoji_1114211823741685761.png emoji_1114211823741685762.png emoji_1114211823741685763.png emoji_1114211849712869376.png emoji_1114211873297432576.png emoji_1114211893329457152.png emoji_1114211893329457153.png; do
  fetch LumosBW/zhihu-plus-plus-IOS "$ZHIHU" "ZhihuPlusPlus/Resources/Emojis/$f" "Modules/Zhihu/ZhihuPlusPlus/Resources/Emojis/$f"
done
echo "assets fetched"
