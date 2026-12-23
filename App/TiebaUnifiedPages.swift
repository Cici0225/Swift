// 贴吧统一页（阶段3归一）：推荐/关注同为统一卡片流，容器与
// 导航栈走统一 PlatformTabView 骨架（壳层装配），本文件只剩
// 数据源配置。关注态语义=关注的吧逐吧聚合（无真接口降级源）。
import SwiftUI
import TiebaModule

struct TiebaFollowingFeedView: View {
  let mode: FeedMode
  var scrollToken = 0
  /// 双态保活时只有当前可见实例响应双击刷新。
  var isActive = true
  let onOpen: (UnifiedPost) -> Void
  @State private var model: UnifiedFeedModel

  init(
    mode: FeedMode, scrollToken: Int = 0, isActive: Bool = true,
    onOpen: @escaping (UnifiedPost) -> Void
  ) {
    self.mode = mode
    self.scrollToken = scrollToken
    self.isActive = isActive
    self.onOpen = onOpen
    let adapter = TiebaUnifiedAdapter()
    _model = State(initialValue: UnifiedFeedModel(
      cacheName: "tieba.\(mode.rawValue)",
      // 单平台推荐页同开 20 条预缓存，切入立刻续拉补齐
      // （2026-12-23 用户定）；关注态不预缓存。
      prefetchEnabled: mode == .recommend,
      prefetchBatchSize: 20,
      fetch: { cursor in
        UnifiedFeedFetchResult(page: mode == .following
          ? try await adapter.followingPage(cursor: cursor)
          : try await adapter.page(cursor: cursor))
      }))
  }

  var body: some View {
    UnifiedFeedListView(
      model: model, topID: "tieba-\(mode.rawValue)-top",
      errorTitle: "贴吧加载失败",
      emptyTitle: mode == .following ? "暂无关注的吧动态" : "暂无内容",
      emptyIcon: "text.bubble",
      emptyDescription: mode == .following
        ? "登录贴吧并关注一些吧后，这里按最后回复混排各吧帖子；下拉刷新轮换起始批。"
        : "下拉刷新试试",
      onOpen: onOpen, scrollToken: scrollToken, isActive: isActive)
  }
}
