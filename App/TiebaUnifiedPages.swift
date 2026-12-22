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
  /// 关注态详情可见性上报壳层（收顶栏；底栏由目的地自带隐藏）。
  /// 托管 VC 的详情监测只报自身变化，不会覆盖此上报。
  let onDetailVisibilityChanged: (Bool) -> Void
  @State private var visitedFollowing = false

  var body: some View {
    ZStack {
      TiebaFollowingFeedView(
        mode: .recommend,
        isActive: feedMode == .recommend,
        onDetailVisibilityChanged: onDetailVisibilityChanged)
        .opacity(feedMode == .recommend ? 1 : 0)
        .allowsHitTesting(feedMode == .recommend)
        .accessibilityHidden(feedMode != .recommend)
      if visitedFollowing || feedMode == .following {
        TiebaFollowingFeedView(
          mode: .following,
          isActive: feedMode == .following,
          onDetailVisibilityChanged: onDetailVisibilityChanged)
          .opacity(feedMode == .following ? 1 : 0)
          .allowsHitTesting(feedMode == .following)
          .accessibilityHidden(feedMode != .following)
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

private struct HostedTiebaViewController: UIViewControllerRepresentable {
  let viewController: UIViewController
  func makeUIViewController(context: Context) -> UIViewController { viewController }
  func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

// MARK: - 关注的吧动态（统一卡片流）

@MainActor
@Observable
final class TiebaFollowingFeedModel {
  let mode: FeedMode
  init(mode: FeedMode) { self.mode = mode }
  private var cacheName: String { "tieba.\(mode.rawValue)" }
  private(set) var items: [UnifiedPost] = []
  private(set) var error: String?
  private(set) var isLoading = false
  private(set) var hasLoaded = false
  private(set) var hasMore = true
  private var cursor: String?
  private let adapter = TiebaUnifiedAdapter()
  /// 正在展示启动缓存、尚未网络刷新：滑到底先 refresh 而非拿空 cursor 续拉。
  private var isShowingCache = false

  func loadIfNeeded() async {
    guard !hasLoaded else { return }
    // 缓存优先（默认）：先展示上次顶部，不自动刷新；双击 tab/下拉/滑到底才刷。
    if let cached = FeedCache.cachedIfCacheFirst(cacheName) {
      items = cached.unifiedFiltered
      hasLoaded = true
      isShowingCache = true
      return
    }
    await refresh()
  }

  func refresh() async {
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false; hasLoaded = true }
    do {
      // cursor=nil 即刷新：模块层轮换起始批，下拉换一批吧打头。
      let page = try await fetchPage(cursor: nil)
      items = page.items.unifiedFiltered
      cursor = page.nextCursor
      hasMore = page.hasMore
      error = nil
      isShowingCache = false
      FeedCache.save(cacheName, items)
    } catch {
      // 未登录/整批失败如实报错占位，不编造空动态。
      self.error = error.localizedDescription
    }
  }

  private func fetchPage(cursor: String?) async throws -> UnifiedPage {
    mode == .following
      ? try await adapter.followingPage(cursor: cursor)
      : try await adapter.page(cursor: cursor)
  }

  func loadMore() async {
    guard !isLoading, hasMore, hasLoaded else { return }
    // 缓存态没有有效 cursor，滑到底转为刷新拿最新首批。
    if isShowingCache { await refresh(); return }
    isLoading = true
    defer { isLoading = false }
    do {
      let page = try await fetchPage(cursor: cursor)
      var seen = Set(items.map(\.id.key))
      items += page.items.unifiedFiltered.filter { seen.insert($0.id.key).inserted }
      cursor = page.nextCursor
      hasMore = page.hasMore
      error = nil
    } catch {
      self.error = error.localizedDescription
      hasMore = false
    }
  }
}

struct TiebaFollowingFeedView: View {
  let mode: FeedMode
  /// 双态保活时只有当前可见实例响应双击刷新。
  var isActive = true
  let onDetailVisibilityChanged: (Bool) -> Void
  @State private var model: TiebaFollowingFeedModel

  init(
    mode: FeedMode, isActive: Bool = true,
    onDetailVisibilityChanged: @escaping (Bool) -> Void
  ) {
    self.mode = mode
    self.isActive = isActive
    self.onDetailVisibilityChanged = onDetailVisibilityChanged
    _model = State(initialValue: TiebaFollowingFeedModel(mode: mode))
  }
  @State private var path: [UnifiedPost] = []

  var body: some View {
    NavigationStack(path: $path) {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 12) {
            Color.clear.frame(height: 0).id("tieba-\(mode.rawValue)-top")
            if let error = model.error {
              HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                Text("贴吧加载失败：\(error)").font(.footnote).lineLimit(2)
                Spacer()
                Button("重试") { Task { await model.refresh() } }
                  .font(.footnote.weight(.semibold))
              }
              .padding(12)
              .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            ForEach(model.items) { item in
              UnifiedPostCard(post: item, onOpen: { path.appendPush(item) })
                .onAppear {
                  if item.id.key == model.items.last?.id.key {
                    Task { await model.loadMore() }
                  }
                }
            }
            if model.isLoading {
              ProgressView().padding(.vertical, 16)
            } else if model.hasLoaded, model.items.isEmpty, model.error == nil {
              ContentUnavailableView(
                "暂无关注的吧动态", systemImage: "text.bubble",
                description: Text("登录贴吧并关注一些吧后，这里按最后回复混排各吧帖子；下拉刷新轮换起始批。"))
                .padding(.top, 40)
            } else if model.hasLoaded, !model.hasMore, !model.items.isEmpty {
              Text("没有更多了").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
            }
          }
          .padding(.horizontal, 16)
          .padding(.top, 64)
          .padding(.bottom, 96)
        }
        .background(Color(.systemBackground))
        .refreshable { await model.refresh() }
        .task { await model.loadIfNeeded() }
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
      .overlay(alignment: .topTrailing) {
        if !path.isEmpty {
          PathFallbackCloseButton {
            if !path.isEmpty { path.removeLast() }
          }
        }
      }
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
