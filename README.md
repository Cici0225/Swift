# Swift

贴吧 + 知乎 + 微博/X 三合一 iOS 客户端。自用侧载，不上架 App Store。
最低系统 iOS 26，主题跟随系统。全 SwiftUI 统一架构：微博/知乎/X 已拆到
只剩登录与内容接口，首页/搜索/详情由壳层统一模型与统一卡片实现；
贴吧以 TiebaPure 为基底托管。聚合流混排微博、贴吧、知乎（不含 X，
X 需梯子，只保留独立入口，统一搜索里可选开启）。
底栏为系统原生 TabView：首页/关注/我的三连体胶囊 + 搜索独立圆钮，
向下滚动自动收缩（tabBarMinimizeBehavior），透镜与收缩全由系统提供。

图标：纯白底黑色液态玻璃雨燕（占宽约 72% 居中），iOS 26 Icon Composer
格式见 `App/AppIcon.icon`（描摹定稿图的 SVG 矢量近似版）。

## 来源与许可证
本仓库由三个开源项目合并而成，整体按 **AGPL-3.0** 分发（见 LICENSE）：
- 贴吧模块 `Modules/Tieba`：[infinityf4p/TiebaPure-iOS](https://github.com/infinityf4p/TiebaPure-iOS)（GPL-3.0，见 Modules/Tieba/LICENSE）
- 知乎模块 `Modules/Zhihu`：[LumosBW/zhihu-plus-plus-IOS](https://github.com/LumosBW/zhihu-plus-plus-IOS)（AGPL-3.0）
- 微博/X 模块 `Modules/Weibo`：[leonfox28/tidemeld](https://github.com/leonfox28/tidemeld) iOS 部分（GPL-3.0，见 Modules/Weibo/LICENSE）
- 知乎++ 原项目（Android，签名/接口/过滤规则参照移植来源）：[zly2006/zhihu-plus-plus](https://github.com/zly2006/zhihu-plus-plus)（AGPL-3.0）
- 依赖 SwiftProtobuf 1.38.1：[apple/swift-protobuf](https://github.com/apple/swift-protobuf)（Apache-2.0，见 Modules/Tieba/LICENSES/）

旧 TiebaLite 代码树仍在仓库中但未参与构建，不是在用上游。
App 内设置「关于」逐项列明上游与许可证全文。

各原项目版权与许可声明保留在原处。导入基线提交见 docs/ARCHITECTURE.md。
2026-12-21 换基底：贴吧由 TiebaLite（UIKit/Bazel）换为 TiebaPure（SwiftUI），
构建改 XcodeGen，失去灵动岛 Live Activity，贴吧需重新登录。
旧树清理分批清单见 docs/CLEANUP-2026-12-22.md。

## 构建
GitHub Actions 每次 push/PR 在 macOS 镜像构建并产未签名 IPA artifact
（SideStore/AltStore 重签侧载）。本地构建：先 `bash scripts/fetch-assets.sh`
拉取二进制资产，再 `bash scripts/build-ipa.sh`（需 XcodeGen）。
仓库不含二进制文件，原因见 docs/ARCHITECTURE.md。

## 文档
- AGENTS.md 项目宪法（分工、分支、确认关口、禁止事项）
- docs/ARCHITECTURE.md / docs/DESIGN.md / docs/ROADMAP.md
- docs/CLEANUP-2026-12-22.md 收尾清理分批清单

重构阶段0（止血）已推送；run #53 因 macos-15 runner 排队超时被取消，本行用于重新触发构建。

run #54 同样因 macos-15 runner 容量排队被取消，再次重新触发。
<!-- retrigger CI for refactor stage 0: runs 53-56 cancelled while queued for macos-15 runner, no code change -->
