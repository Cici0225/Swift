# Swift

贴吧 + 知乎 + 微博/X 三合一 iOS 客户端。自用侧载，不上架 App Store。
最低系统 iOS 26，主题跟随系统；聚合流混排微博、贴吧、知乎（不含 X）。
全 SwiftUI：顶栏五项平台菜单（聚合/微博/贴吧/知乎/X），底栏全平台统一
（首页/关注/我的/搜索）。

图标：原版雨燕轮廓三色渐变（蓝翼→珊瑚身→青尾，纯白底），
iOS 26 Icon Composer 格式见 `App/AppIcon.icon`（描摹定稿图的 SVG 矢量近似版）。

## 来源与许可证
本仓库由三个开源项目合并而成，整体按 **AGPL-3.0** 分发（见 LICENSE）：
- 贴吧模块 `Modules/Tieba`：[infinityf4p/TiebaPure-iOS](https://github.com/infinityf4p/TiebaPure-iOS)（GPL-3.0，见 Modules/Tieba/LICENSE）
- 知乎模块 `Modules/Zhihu`：[LumosBW/zhihu-plus-plus-IOS](https://github.com/LumosBW/zhihu-plus-plus-IOS)（AGPL-3.0）
- 微博/X 模块 `Modules/Weibo`：[leonfox28/tidemeld](https://github.com/leonfox28/tidemeld) iOS 部分（GPL-3.0，见 Modules/Weibo/LICENSE）

各原项目版权与许可声明保留在原处。导入基线提交见 docs/ARCHITECTURE.md。
2026-12-21 换基底：贴吧由 TiebaLite（UIKit/Bazel）换为 TiebaPure（SwiftUI），
构建改 XcodeGen，失去灵动岛 Live Activity，贴吧需重新登录。

## 构建
GitHub Actions 每次 push/PR 在 macOS 镜像构建并产未签名 IPA artifact
（SideStore/AltStore 重签侧载）。本地构建：先 `bash scripts/fetch-assets.sh`
拉取二进制资产，再 `bash scripts/build-ipa.sh`（需 XcodeGen）。
仓库不含二进制文件，原因见 docs/ARCHITECTURE.md。

## 文档
- AGENTS.md 项目宪法（分工、分支、确认关口、禁止事项）
- docs/ARCHITECTURE.md / docs/DESIGN.md / docs/ROADMAP.md
