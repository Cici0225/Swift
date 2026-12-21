#!/usr/bin/env bash
# 二进制资产无法经 Muse GitHub 连接器推送，CI 构建前从上游固定提交拉取。
# 新基底（全 SwiftUI + XcodeGen）下只剩知乎评论表情 56 个 PNG：
# App 图标用仓内 App/AppIcon.icon（SVG 矢量），贴吧/微博无 PNG 需求。
#
# 用法：
#   bash scripts/fetch-assets.sh            # 拉资产后顺带构建 build/prebuilt.ipa
#   SKIP_BUILD=1 bash scripts/fetch-assets.sh  # 只拉资产（干净版 workflow 用）
#
# 过渡期现有 workflow 依次跑本脚本 -> bazel build //:AppStripped，
# 根 BUILD.bazel 的 genrule 把 build/prebuilt.ipa 复制为 AppStripped.ipa，
# 所以默认（SKIP_BUILD 未设）必须在本脚本内完成 XcodeGen 构建。
set -euo pipefail
cd "$(dirname "$0")/.."

ZHIHU=9cb2c5750fca8beb9ab8418558500989ddefb52a
EMOJI_DIR=Modules/Zhihu/ZhihuPlusPlus/Resources/Emojis
mkdir -p "$EMOJI_DIR"

# 知乎评论表情 PNG（56 个，清单来自 emoji_mapping.json，沿用旧脚本）。
for f in \
  emoji_1114210829515607060.png emoji_1114210829515607061.png emoji_1114210829515607062.png \
  emoji_1114210829515607063.png emoji_1114210829515607064.png emoji_1114210829515607065.png \
  emoji_1114210829515608064.png emoji_1114210858015776768.png emoji_1114210858015776769.png \
  emoji_1114210882334343168.png emoji_1114210935216230400.png emoji_1114210960411426816.png \
  emoji_1114210982725201920.png emoji_1114211010638270464.png emoji_1114211037045587968.png \
  emoji_1114211070893678592.png emoji_1114211103915278336.png emoji_1114211128653230080.png \
  emoji_1114211186345885696.png emoji_1114211231329869824.png emoji_1114211261969276928.png \
  emoji_1114211280118018048.png emoji_1114211302700273664.png emoji_1114211322635726848.png \
  emoji_1114211356022464512.png emoji_1114211381561458688.png emoji_1114211405984907264.png \
  emoji_1114211436292960256.png emoji_1114211464109469696.png emoji_1114211498737704960.png \
  emoji_1114211517079498752.png emoji_1114211542618566656.png emoji_1114211564047147008.png \
  emoji_1114211589208944640.png emoji_1114211610281054208.png emoji_1114211636726140928.png \
  emoji_1114211660885327872.png emoji_1114211683261878272.png emoji_1114211701112889344.png \
  emoji_1114211730712031232.png emoji_1114211752270876672.png emoji_1114211774655778816.png \
  emoji_1114211774655778817.png emoji_1114211774655778818.png emoji_1114211774655778819.png \
  emoji_1114211774655778820.png emoji_1114211774655778821.png emoji_1114211794016788480.png \
  emoji_1114211823741685760.png emoji_1114211823741685761.png emoji_1114211823741685762.png \
  emoji_1114211823741685763.png emoji_1114211849712869376.png emoji_1114211873297432576.png \
  emoji_1114211893329457152.png emoji_1114211893329457153.png; do
  curl -fsSL --retry 3 \
    "https://raw.githubusercontent.com/LumosBW/zhihu-plus-plus-IOS/$ZHIHU/ZhihuPlusPlus/Resources/Emojis/$f" \
    -o "$EMOJI_DIR/$f"
done

count=$(ls "$EMOJI_DIR"/*.png | wc -l | tr -d ' ')
echo "assets fetched: $count emoji PNGs in $EMOJI_DIR"
if [ "$count" != "56" ]; then
  echo "::error::表情 PNG 应为 56 个，实际 $count 个" >&2
  exit 1
fi

if [ "${SKIP_BUILD:-0}" = "1" ]; then
  echo "SKIP_BUILD=1: 跳过构建（由调用方跑 scripts/build-ipa.sh）"
else
  bash scripts/build-ipa.sh
fi
