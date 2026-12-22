# 架构

## 决策记录
- 2026-12-21 换基底：贴吧由 TiebaLite-IOS（Swift+UIKit/Bazel）换为
  TiebaPure-iOS（原生 SwiftUI），构建改 XcodeGen。代价：失去灵动岛
  Live Activity 与手工玻璃动画；Bundle ID 变更，三平台重新登录；
  TiebaPure 发帖等实验功能有百度风控风险，默认不主动使用。
- 2026-12-22 统一架构：以贴吧为基底，把知乎/微博/X 拆到只剩
  登录 + 内容接口 + 账号宿主，壳层统一模型/卡片/详情；
  底栏改路线 A 全原生 TabView（自绘透镜/收缩方案真机否掉后放弃）。

## 组成
| 部分 | 来源 | 许可证 | 位置 | 构建 |
|---|---|---|---|---|
| App 壳（统一模型/统一页/聚合/关注/搜索/我的/设置） | 本仓库自写 | AGPL-3.0 | App/ | XcodeGen |
| 贴吧模块（基底 UI 托管 + 内容接口） | infinityf4p/TiebaPure-iOS @ 5a87225（v1.4.15） | GPL-3.0 | Modules/Tieba | framework TiebaModule |
| 知乎模块（登录/账号宿主 + 内容接口） | LumosBW/zhihu-plus-plus-IOS @ 9cb2c57 | AGPL-3.0 | Modules/Zhihu | framework ZhihuModule |
| 微博/X 模块（登录/账号/发布宿主 + 内容接口） | leonfox28/tidemeld @ bac96d5（仅 ios/ + protocol/） | GPL-3.0 | Modules/Weibo | framework WeiboModule |

整体按 AGPL-3.0 分发（知乎++ 为 AGPL，合并作品从其条款）。
依赖：SwiftProtobuf 1.38.1（TiebaPure 的 protobuf 依赖，Apache-2.0，SPM）。

## 衔接方式
- 壳层统一模型：`UnifiedPost`/评论/消息模型 + 各平台适配器
  （UnifiedAdapters）+ 统一卡片与详情 chrome；聚合、搜索、关注与
  微博/知乎/X 独立页共用同一套列表与详情，详情走导航栈 push。
- 底栏原生 TabView：首页/关注/我的三连体胶囊 + Tab(role:.search)
  搜索独立圆钮，`tabBarMinimizeBehavior(.onScrollDown)` 向下滚收缩、
  lensing 透镜全由系统提供。每页签内各平台变体首次访问后保活显隐，
  贴吧每页签一个固定页根 VC 缓存。顶栏平台切换（聚合/微博/贴吧/知乎/X）
  与右上 + 只在首页显示；详情页收起顶栏与底栏。
- 关注页强制统合（一套界面装四平台）：右上私信胶囊、贴吧关注吧列表 +
  一键签到、关注话题（知乎/微博/X 暂无接口，如实占位）、通知汇总
  （微博通知统一页、贴吧消息托管、知乎/X 无通知接口占位）。
  关注页签角标只反映微博真实未读（贴吧/知乎无未读计数接口）。
- 搜索页强制统合：searchable 挂 TabView，searchScopes 筛选
  全部/微博/贴吧/知乎；X 默认关，用户手动开启「包含 X」并记忆后
  才出现 X scope 与 X 结果。落地页为各平台热榜/发现，贴吧搜索可进模块页。
- 聚合流：微博关注流 + 贴吧动态 + 知乎推荐，**不含 X**；时间倒序混排，
  各源独立分页与失败重试。知乎首页只留推荐单流，热榜/发现进搜索，日报抛弃。
- 「我的」共用页：全部账号信息在上（微博/知乎/X/贴吧，点进各自
  账号管理/登录）；贴吧关注吧与签到已搬关注页。右上角齿轮进统一设置。
- 统一设置：一套设置界面。三家模块设置页的全部设置项已搬进壳层
  统一设置页及原生子页，经 Entry settingsSnapshot/updateSettings
  落回原 store / 原存储键（含「显示被标记为敏感内容的媒体」全局开关），
  不再宿主模块设置页；搬不了的项在对应分区 footer 如实标注。
  各 Entry 的 makeSettingsViewController 已无调用方，待清理删除。
- 模块经公开入口（TiebaEntry/ZhihuEntry/WeiboEntry）提供内容接口与宿主；
  贴吧另托管页签根与帖子/进吧/设置路由。主题跟随系统；
  三平台登录态各自独立存储。
- 模块资源（表情、x-web.json、许可证文本）放 app bundle，模块以 Bundle.main 读取。

## 构建与 CI
XcodeGen 生成工程（project.yml），xcodebuild 无签名构建，scripts/build-ipa.sh 打包 IPA。
现有 workflow 文件无法经连接器修改，过渡期由 scripts/fetch-assets.sh 拉资产后
内嵌构建，根 BUILD.bazel 仅作把预构建 IPA 交给旧流水线的垫片；
干净版 workflow 在 docs/ci/build-ipa.yml（macos-15 + Xcode 26.3），
同步后删除垫片（docs/CLEANUP-2026-12-22.md 批次 2）。

## 二进制资产
PNG 等二进制无法经 Muse GitHub 连接器推送，仓库不含二进制文件；
构建前 scripts/fetch-assets.sh 从上游固定提交拉取（知乎表情 56 个），CI 已自动执行。

## 已知缺口
- 知乎详情正文纯文本、图片集中正文后；问题详情只带第一页回答；
  搜索用户结果不能进主页。微博正文话题/@ 不可点、游客不能搜索。
- 知乎/X 通知、关注话题无内容接口，占位；消息角标只有微博计数。
- 旧 TiebaLite 树与各模块原生 UI 待分批清理（docs/CLEANUP-2026-12-22.md）。
