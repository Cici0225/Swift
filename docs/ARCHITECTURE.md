# 架构

## 组成
| 部分 | 来源 | 许可证 | 位置 | 构建 |
|---|---|---|---|---|
| 壳 + 贴吧 | toamdou/TiebaLite-IOS @ bc180fc | GPL-3.0 | 仓库根（Sources/、TiebaLite/、Extensions/） | Bazel，现有 Actions 流水线 |
| 知乎模块 | LumosBW/zhihu-plus-plus-IOS @ 9cb2c57 | AGPL-3.0 | Modules/Zhihu | M0 暂不接入构建，M1 起 Bazel swift_library |
| 微博/X 模块 | leonfox28/tidemeld @ bac96d5（仅 ios/ + protocol/） | GPL-3.0 | Modules/Weibo | M0 暂不接入构建，M1 起 Bazel swift_library |

整体按 AGPL-3.0 分发（知乎++ 为 AGPL，合并作品从其条款）。

## 衔接方式（M1）
- 拆掉知乎++/Tidemeld 各自 SwiftUI TabView 根视图，保留页面级视图，UIHostingController 嵌入壳导航栈。
- 底栏始终是贴吧悬浮液态玻璃胶囊，页签随平台切换；顶栏平台菜单五项：聚合/微博/贴吧/知乎/X。
- 主题跟随系统，壳下发 colorScheme；模块名消歧同名类型，资源按模块打包。
- 贴吧灵动岛 Live Activity 扩展保留。
- 登录态/账号/设置先独立；聚合流（微博+贴吧+知乎，不含 X）统一卡片模型、时间倒序混排、各源独立分页与失败重试，点击进原生详情，卡片只读。

## 二进制资产
PNG 图标/启动图无法经 Muse GitHub 连接器推送，仓库不含二进制文件；
构建前运行 scripts/fetch-assets.sh 从上游固定提交拉取（CI 已自动执行）。
知乎表情 PNG（56 个）M1 接入构建时再补入脚本清单。
