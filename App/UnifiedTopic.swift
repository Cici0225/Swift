// 统一话题页 + 本地关注（第二包 A 组）。
//
// 话题页是搜索的统一形态：combined 混排微博/贴吧/知乎（不含 X，
// 与聚合流同一口径），x 只查 X。各源独立 cursor/hasMore/error/
// loading，逐个落结果，单源失败不拖住其余混排，横幅可单独重试。
// 本地关注只存本机 UserDefaults，不同步任何原平台（各平台无
// 关注话题接口，如实标注）；关注页点话题进 combined 页，故 X
// scope 隐藏关注按钮，避免把 X 话题误存进综合关注列表。
import SwiftUI

// MARK: - 路由契约

struct UnifiedTopicRoute: Hashable {
  enum Scope: Hashable { case combined, x }
  let name: String
  let scope: Scope

  init(name: String, scope: Scope = .combined) {
    self.name = Self.normalizedName(name)
    self.scope = scope
  }

  /// 规范化：去掉首尾空白与 #（含全角＃），内部字符原样保留。
  /// "#话题#" / " 话题 " / "##话题##" 都归一为 "话题"。
  static func normalizedName(_ raw: String) -> String {
    var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    while let first = name.first, first == "#" || first == "＃" {
      name.removeFirst()
      name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    while let last = name.last, last == "#" || last == "＃" {
      name.removeLast()
      name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return name
  }
}

// MARK: - 本地关注存储

/// 本地关注话题：只存本机 UserDefaults，不同步微博/贴吧/知乎/X。
/// 顺序为最近关注在前；名称按规范化后比较（拉丁字母不分大小写，
/// 存储保留关注时的写法）。
@MainActor
@Observable
final class LocalTopicStore {
  static let shared = LocalTopicStore()
  private(set) var topics: [String] = []

  private init() { topics = Self.load() }

  private static let key = UnifiedSettings.localFollowedTopicsKey

  private static func load() -> [String] {
    let stored = UserDefaults.standard.stringArray(forKey: key) ?? []
    var seen = Set<String>()
    return stored.compactMap { raw in
      let name = UnifiedTopicRoute.normalizedName(raw)
      guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { return nil }
      return name
    }
  }

  func isFollowing(_ name: String) -> Bool {
    let target = UnifiedTopicRoute.normalizedName(name)
    guard !target.isEmpty else { return false }
    return topics.contains { $0.lowercased() == target.lowercased() }
  }

  /// 切换关注态，返回切换后是否已关注。空名不存、不发通知，返回 false。
  @discardableResult
  func toggle(_ name: String) -> Bool {
    let target = UnifiedTopicRoute.normalizedName(name)
    guard !target.isEmpty else { return false }
    var topics = self.topics
    let nowFollowing: Bool
    if topics.contains(where: { $0.lowercased() == target.lowercased() }) {
      topics.removeAll { $0.lowercased() == target.lowercased() }
      nowFollowing = false
    } else {
      topics.insert(target, at: 0)
      nowFollowing = true
    }
    UserDefaults.standard.set(topics, forKey: Self.key)
    self.topics = topics
    return nowFollowing
  }
}

// MARK: - 话题页模型（多源状态机共用 MultiSourceFeedModel）

extension MultiSourceFeedModel {
  /// 话题页构造：combined 混排微博/贴吧/知乎，x 只查 X。
  static func topic(route: UnifiedTopicRoute) -> MultiSourceFeedModel {
    let platforms: [UnifiedPlatform] =
      route.scope == .combined ? [.weibo, .tieba, .zhihu] : [.x]
    let query = route.name
    return MultiSourceFeedModel(platforms: platforms) { platform, cursor in
      try await UnifiedAdapters.adapter(for: platform)
        .searchPage(query: query, cursor: cursor)
    }
  }
}

// MARK: - 统一话题页

struct UnifiedTopicView: View {
  let route: UnifiedTopicRoute
  let onOpenPost: (UnifiedPost) -> Void

  @State private var model: MultiSourceFeedModel
  @State private var isFollowing: Bool

  init(route: UnifiedTopicRoute, onOpenPost: @escaping (UnifiedPost) -> Void) {
    self.route = route
    self.onOpenPost = onOpenPost
    _model = State(initialValue: MultiSourceFeedModel.topic(route: route))
    _isFollowing = State(initialValue: LocalTopicStore.shared.isFollowing(route.name))
  }

  var body: some View {
    UnifiedPostListView(
      items: model.posts,
      isLoading: model.anyLoading,
      // 首载被取消后无成功无失败也不能空白：发起过且不在
      // 加载即算已尝试，空态兜底（下拉可重试）。
      hasLoaded: model.anySucceeded || model.allFailed
        || (model.hasAttempted && !model.anyLoading),
      hasMore: model.canLoadMore,
      topID: "topic-top", topPadding: 12, bottomPadding: 84,
      emptyTitle: emptyTitle, emptyIcon: "number",
      emptyDescription: emptyDescription,
      showsEmptyState: !model.anyLoading,
      loadMoreByButton: true,
      onOpen: onOpenPost,
      onLoadMore: { Task { await model.loadMore() } },
      onRetryPlatform: { platform in Task { await model.retry(platform) } },
      refresh: { await model.refresh() },
      loadIfNeeded: {
        guard !route.name.isEmpty else { return }
        await model.loadIfNeeded()
      }
    ) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(model.errorPlatforms, id: \.self) { platform in
          errorBanner(platform)
        }
      }
    } errorAccessory: {
      EmptyView()
    }
    // 顶栏布置与贴吧主页一致（2026-12-23）：系统返回 +
    // 左标题 + 右侧胶囊组（关注话题星标 + 更多菜单刷新），
    // 标题走 leading toolbar item 显式左对齐，不再居中。
    .navigationTitle("")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarLeading) {
        Text(route.name.isEmpty ? "话题" : "#\(route.name)")
          .font(.headline.weight(.bold))
          .lineLimit(1)
          .truncationMode(.tail)
          // 标题不被右侧星标+菜单胶囊挤成「#...」（真机图二）。
          .fixedSize(horizontal: true, vertical: false)
          .layoutPriority(1)
      }
      .sharedBackgroundVisibility(.hidden)
      ToolbarItemGroup(placement: .topBarTrailing) {
        if route.scope == .combined, !route.name.isEmpty {
          Button {
            isFollowing = LocalTopicStore.shared.toggle(route.name)
          } label: {
            Image(systemName: isFollowing ? "star.fill" : "star")
          }
          .accessibilityLabel(isFollowing ? "取消本地关注话题" : "本地关注话题")
        }
        Menu {
          Button {
            Task { await model.refresh() }
          } label: {
            Label("刷新", systemImage: "arrow.clockwise")
          }
        } label: {
          Image(systemName: "ellipsis")
        }
        .accessibilityLabel("更多")
      }
    }
    .onChange(of: LocalTopicStore.shared.topics) { _, _ in
      isFollowing = LocalTopicStore.shared.isFollowing(route.name)
    }
    .onAppear {
      // 非结构化 Task 不随 push 转场取消；与列表 .task 双保险，
      // loadIfNeeded 守卫防重复，空白卡死态可重跑。
      guard !route.name.isEmpty else { return }
      Task { await model.loadIfNeeded() }
    }
  }

  private var emptyTitle: String {
    if route.name.isEmpty { return "话题名为空" }
    if model.allFailed { return "暂时加载不了" }
    return "暂无相关内容"
  }

  private var emptyDescription: String {
    if route.name.isEmpty { return "没有可加载的话题。" }
    if model.allFailed {
      return "各平台都加载失败，检查网络或登录状态后点上方横幅重试。"
    }
    return route.scope == .combined
      ? "微博、贴吧、知乎都没有搜到「\(route.name)」相关内容。"
      : "X 没有搜到「\(route.name)」相关内容。"
  }

  private func errorBanner(_ platform: UnifiedPlatform) -> some View {
    InlineErrorBar(
      message: "\(platform.rawValue)加载失败：\(model.states[platform]?.error ?? "")"
    ) {
      Task { await model.retry(platform) }
    }
  }

}
