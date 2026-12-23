// 贴吧关注态统一页（包 C：关注的吧逐吧聚合降级源）。
//
// 贴吧推荐态仍是托管首页 personalized（TiebaEntry VC 保活在下），
// 关注态（用户拍板语义=关注的吧、不是关注的人）无真接口，走
// TiebaEntry.followingForumsPage 逐吧聚合，壳层以统一卡片流呈现，
// 点帖进统一详情目的地（贴吧详情宿主 VC，右胶囊进吧、无分享）。
// 跨批排序不严格、每页约 1+5 请求，细节见模块层注释，UI 只留小字。
import SwiftUI
import TiebaModule

/// 贴吧首页双态容器（阶段3归一）：推荐/关注同为统一卡片流
/// 保活显隐，推荐不再托管原生 VC（原生列表与统一卡两套形态
/// 是「贴吧旧 UI」根源）；关注流首次切到才建。
struct TiebaHomeDualView: View {
  let feedMode: FeedMode
  var onFeedModeChange: (FeedMode) -> Void = { _ in }
  /// 关注态详情可见性上报壳层（收顶栏；底栏由目的地自带隐藏）。
  let onDetailVisibilityChanged: (Bool) -> Void
  @State private var visitedFollowing = false

  var body: some View {
    FeedModePager(feedMode: feedMode, onModeChange: onFeedModeChange) { mode in
      if mode == .recommend || visitedFollowing || feedMode == .following {
        TiebaFollowingFeedView(
          mode: mode,
          isActive: feedMode == mode,
          onDetailVisibilityChanged: onDetailVisibilityChanged)
      } else {
        Color.clear
      }
    }
    .onAppear {
      if feedMode == .following { visitedFollowing = true }
    }
    .onChange(of: feedMode) { _, mode in
      if mode == .following { visitedFollowing = true }
    }
  }
}

// MARK: - 关注的吧动态（统一卡片流）

struct TiebaFollowingFeedView: View {
  let mode: FeedMode
  /// 双态保活时只有当前可见实例响应双击刷新。
  var isActive = true
  let onDetailVisibilityChanged: (Bool) -> Void
  @State private var model: UnifiedFeedModel
  @State private var path: [UnifiedPost] = []

  init(
    mode: FeedMode, isActive: Bool = true,
    onDetailVisibilityChanged: @escaping (Bool) -> Void
  ) {
    self.mode = mode
    self.isActive = isActive
    self.onDetailVisibilityChanged = onDetailVisibilityChanged
    let adapter = TiebaUnifiedAdapter()
    _model = State(initialValue: UnifiedFeedModel(
      cacheName: "tieba.\(mode.rawValue)",
      fetch: { cursor in
        UnifiedFeedFetchResult(page: mode == .following
          ? try await adapter.followingPage(cursor: cursor)
          : try await adapter.page(cursor: cursor))
      }))
  }

  var body: some View {
    NavigationStack(path: $path) {
      ScrollViewReader { proxy in
        UnifiedFeedListView(
          model: model, topID: "tieba-\(mode.rawValue)-top",
          errorTitle: "贴吧加载失败",
          emptyTitle: mode == .following ? "暂无关注的吧动态" : "暂无内容",
          emptyIcon: "text.bubble",
          emptyDescription: mode == .following
            ? "登录贴吧并关注一些吧后，这里按最后回复混排各吧帖子；下拉刷新轮换起始批。"
            : "下拉刷新试试",
          onOpen: { path.appendPush($0) })
        // 双击首页 tab（壳层带 target 通知）：滚顶 + 刷新轮换起始批。
        .onReceive(NotificationCenter.default.publisher(for: .shellHomeReselectRefresh)) { note in
          guard isActive else { return }
          let target = note.userInfo?["target"] as? String
          guard target == nil || target == "tiebaFollowing" && mode == .following
          else { return }
          withAnimation { proxy.scrollTo("tieba-\(mode.rawValue)-top", anchor: .top) }
          Task { await model.refresh() }
        }
      }
      .toolbar(.hidden, for: .navigationBar)
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedDetailDestination(
          post: post,
          onOpenRelated: { path.appendPush($0) },
          onClose: { if !path.isEmpty { path.removeLast() } })
      }
    }
    .onChange(of: path) { _, path in
      if isActive { onDetailVisibilityChanged(!path.isEmpty) }
    }
    .onChange(of: isActive) { _, active in
      if active { onDetailVisibilityChanged(!path.isEmpty) }
    }
  }
}
