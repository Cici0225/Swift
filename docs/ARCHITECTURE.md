# 架构

## 换基底决策（2026-12-21，用户拍板）
贴吧模块由 TiebaLite-IOS（Swift+UIKit/Bazel）换为 TiebaPure-iOS（原生 SwiftUI），
实现全 SwiftUI 真统一：统一卡片/底栏/动画复用代码，不再是复用设计语言。
代价：失去灵动岛 Live Activity 与 TiebaLite 手工玻璃动画细节；Bundle ID 变更，
三平台需重新登录；TiebaPure 发帖等实验功能有百度风控风险，默认不主动使用。

## 组成
| 部分 | 来源 | 许可证 | 位置 | 构建 |
|---|---|---|---|---|
| App 壳（顶栏菜单/统一底栏/聚合/共用我的页） | 本仓库自写 | AGPL-3.0 | App/ | XcodeGen |
| 贴吧模块 | infinityf4p/TiebaPure-iOS @ 5a87225（v1.4.15） | GPL-3.0 | Modules/Tieba | framework TiebaModule |
| 知乎模块 | LumosBW/zhihu-plus-plus-IOS @ 9cb2c57 | AGPL-3.0 | Modules/Zhihu | framework ZhihuModule |
| 微博/X 模块 | leonfox28/tidemeld @ bac96d5（仅 ios/ + protocol/） | GPL-3.0 | Modules/Weibo | framework WeiboModule |

整体按 AGPL-3.0 分发（知乎++ 为 AGPL，合并作品从其条款）。
依赖：SwiftProtobuf 1.38.1（TiebaPure 的 protobuf 依赖，Apache-2.0）。

## 衔接方式
- 壳层 SwiftUI：顶栏中央玻璃胶囊菜单五项（聚合/微博/贴吧/知乎/X）；
  底栏悬浮玻璃胶囊四项（首页/关注/我的/搜索）全平台统一，详情页收起。
- 各模块经公开入口（TiebaEntry/ZhihuEntry/WeiboEntry）提供根视图与壳接口
  （切页、账号摘要、聚合分页、热搜），模块自带底栏隐藏、由壳驱动内部页签。
- 「我的」为共用页：账号在上（微博/知乎/X/贴吧），贴吧关注吧列表+一键签到在下，
  右上角齿轮进共用设置（各平台设置入口汇总）。
- 聚合流：微博关注流+贴吧动态+知乎推荐，不含 X；统一卡片模型、时间倒序混排、
  各源独立分页与失败重试，点击进原生详情，卡片只读。
- 知乎：抛弃日报（以后 RSS），热榜+发现精选进搜索，首页推荐单流。
- 主题跟随系统；三平台登录态各自独立存储。
- 模块资源（表情、x-web.json、许可证文本）放 app bundle，模块以 Bundle.main 读取。

## 构建与 CI
XcodeGen 生成工程（project.yml），xcodebuild 无签名构建，scripts/build-ipa.sh 打包 IPA。
现有 workflow 文件无法经连接器修改，过渡期由 scripts/fetch-assets.sh 拉资产后
调用 build-ipa.sh 构建，根 BUILD.bazel 仅作把预构建 IPA 交给旧流水线的垫片；
干净版 workflow 在 docs/ci/build-ipa.yml，同步后删除垫片。

## 二进制资产
PNG 等二进制无法经 Muse GitHub 连接器推送，仓库不含二进制文件；
构建前 scripts/fetch-assets.sh 从上游固定提交拉取（知乎表情 56 个），CI 已自动执行。
