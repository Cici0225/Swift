# Swift

贴吧 + 知乎 + 微博/X 三合一 iOS 客户端。自用侧载，不上架 App Store。
最低系统 iOS 26，主题跟随系统；聚合流混排微博、贴吧、知乎（不含 X）。

图标定稿：原版雨燕轮廓三色渐变（蓝翼→珊瑚身→青尾，纯白底，液态玻璃质感），见 `assets/icon-final.webp`
（M2 矢量重绘并做 Icon Composer 分层）。

## 来源与许可证
本仓库由三个开源项目合并而成，整体按 **AGPL-3.0** 分发（见 LICENSE）：
- 壳与贴吧：[toamdou/TiebaLite-IOS](https://github.com/toamdou/TiebaLite-IOS)（GPL-3.0，见 LICENSE-TiebaLite-GPL-3.0）
- 知乎模块 `Modules/Zhihu`：[LumosBW/zhihu-plus-plus-IOS](https://github.com/LumosBW/zhihu-plus-plus-IOS)（AGPL-3.0）
- 微博/X 模块 `Modules/Weibo`：[leonfox28/tidemeld](https://github.com/leonfox28/tidemeld) iOS 部分（GPL-3.0，见 Modules/Weibo/LICENSE）

各原项目版权与许可声明保留在原处。导入基线提交见 docs/ARCHITECTURE.md。

## 构建
GitHub Actions 每次 push/PR 在 macOS 镜像用 Bazel 构建并产未签名 IPA artifact（SideStore/AltStore 重签侧载）。
本地构建前先运行 `bash scripts/fetch-assets.sh` 拉取二进制图标资产（仓库不含二进制文件，原因见 docs/ARCHITECTURE.md）。

## 文档
- AGENTS.md 项目宪法（分工、分支、确认关口、禁止事项）
- docs/ARCHITECTURE.md / docs/DESIGN.md / docs/ROADMAP.md
