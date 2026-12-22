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

extension Notification.Name {
  /// 本地关注话题增删后发出（关注页/话题页据此刷新列表与按钮态）。
  static let localTopicsChanged = Notification.Name("shell.localTopicsChanged")
}

// MARK: - 本地关注存储

/// 本地关注话题：只存本机 UserDefaults，不同步微博/贴吧/知乎/X。
/// 顺序为最近关注在前；名称按规范化后比较（拉丁字母不分大小写，
/// 存储保留关注时的写法）。
enum LocalTopicStore {
  private static let key = "shell.localFollowedTopics.v1"

  static func all() -> [String] {
    let stored = UserDefaults.standard.stringArray(forKey: key) ?? []
    var seen = Set<String>()
    return stored.compactMap { raw in
      let name = UnifiedTopicRoute.normalizedName(raw)
      guard !name.isEmpty, seen.insert(name.lowercased()).inserted else { return nil }
      return name
    }
  }

  static func isFollowing(_ name: String) -> Bool {
    let target = UnifiedTopicRoute.normalizedName(name)
    guard !target.isEmpty else { return false }
    return all().contains { $0.lowercased() == target.lowercased() }
  }

  /// 切换关注态，返回切换后是否已关注。空名不存、不发通知，返回 false。
  @discardableResult
  static func toggle(_ name: String) -> Bool {
    let target = UnifiedTopicRoute.normalizedName(name)
    guard !target.isEmpty else { return false }
    var topics = all()
    let nowFollowing: Bool
    if topics.contains(where: { $0.lowercased() == target.lowercased() }) {
      topics.removeAll { $0.lowercased() == target.lowercased() }
      nowFollowing = false
    } else {
      topics.insert(target, at: 0)
      nowFollowing = true
    }
    UserDefaults.standard.set(topics, forKey: key)
    NotificationCenter.default.post(name: .localTopicsChanged, object: nil)
    return nowFollowing
  }
}

// MARK: - 话题页模型（各源独立状态）

@MainActor
@Observable
private final class UnifiedTopicModel {
  struct SourceState {
    var cursor: String?
    /// 未知时先按 true：首屏失败也可经底部「加载更多」/横幅重试，
    /// 成功后以接口 hasMore 为准；失败不改 hasMore（cursor 未推进）。
    var hasMore = true
    var isLoading = false
    var error: String?
    var hasSucceeded = false
    /// 刷新失败后该源仍展示旧结果，重试成功时须整源替换而非追加。
    var needsReplace = false
    var requestID = 0
  }

  let route: UnifiedTopicRoute
  private(set) var posts: [UnifiedPost] = []
  private(set) var states: [UnifiedPlatform: SourceState] = [:]
  private var hasStarted = false
  private var seq = 0

  init(route: UnifiedTopicRoute) {
    self.route = route
    for platform in platforms { states[platform] = SourceState() }
  }

  var platforms: [UnifiedPlatform] {
    switch route.scope {
    case .combined: return [.weibo, .tieba, .zhihu]
    case .x: return [.x]
    }
  }

  var anyLoading: Bool { platforms.contains { states[$0]?.isLoading == true } }
  var canLoadMore: Bool { platforms.contains { states[$0]?.hasMore == true } }
  var errorPlatforms: [UnifiedPlatform] {
    platforms.filter { states[$0]?.error != nil }
  }
  var allFailed: Bool {
    !platforms.isEmpty
      && platforms.allSatisfy { states[$0]?.error != nil && states[$0]?.hasSucceeded != true }
  }
  var anySucceeded: Bool { platforms.contains { states[$0]?.hasSucceeded == true } }

  func loadIfNeeded() async {
    guard !hasStarted, !route.name.isEmpty else { return }
    hasStarted = true
    await run(platforms)
  }

  /// 下拉刷新：各源从头拉，成功逐个整源替换，失败保留该源旧结果。
  func refresh() async {
    guard !route.name.isEmpty, !anyLoading else { return }
    hasStarted = true
    for platform in platforms {
      states[platform]?.cursor = nil
      states[platform]?.needsReplace = true
    }
    await run(platforms)
  }

  /// 底部加载更多：只续拉仍 hasMore 且未在加载的源。
  func loadMore() async {
    let targets = platforms.filter {
      states[$0]?.hasMore == true && states[$0]?.isLoading != true
    }
    guard !targets.isEmpty else { return }
    await run(targets)
  }

  /// 横幅重试单个源（用其当前 cursor；刷新失败的源走整源替换）。
  func retry(_ platform: UnifiedPlatform) async {
    guard states[platform]?.isLoading != true else { return }
    await run([platform])
  }

  private func run(_ targets: [UnifiedPlatform]) async {
    // 先在主 actor 上登记 loading 与请求代次，再并行发请求；
    // 结果逐个到达逐个落入混排，慢源不拖住快源。
    var jobs: [(platform: UnifiedPlatform, cursor: String?, requestID: Int)] = []
    for platform in targets {
      guard var state = states[platform], !state.isLoading else { continue }
      state.isLoading = true
      state.requestID += 1
      states[platform] = state
      jobs.append((platform, state.cursor, state.requestID))
    }
    guard !jobs.isEmpty else { return }
    let query = route.name
    await withTaskGroup(
      of: (UnifiedPlatform, Int, Result<UnifiedPage, Error>).self
    ) { group in
      for job in jobs {
        group.addTask {
          do {
            let page = try await Self.fetch(
              platform: job.platform, query: query, cursor: job.cursor)
            return (job.platform, job.requestID, .success(page))
          } catch {
            return (job.platform, job.requestID, .failure(error))
          }
        }
      }
      for await (platform, requestID, result) in group {
        apply(platform: platform, requestID: requestID, result: result)
      }
    }
  }

  private func apply(
    platform: UnifiedPlatform, requestID: Int, result: Result<UnifiedPage, Error>
  ) {
    guard var state = states[platform], state.requestID == requestID else { return }
    state.isLoading = false
    switch result {
    case .success(let page):
      state.cursor = page.nextCursor
      state.hasMore = page.hasMore
      state.error = nil
      state.hasSucceeded = true
      let replace = state.needsReplace
      state.needsReplace = false
      states[platform] = state
      merge(page.items, replacing: replace ? platform : nil)
    case .failure(let error):
      // 失败不动 cursor/hasMore/needsReplace：横幅重试从同一位置续。
      state.error = error.localizedDescription
      states[platform] = state
    }
  }

  private func merge(_ newItems: [UnifiedPost], replacing platform: UnifiedPlatform?) {
    var collected = posts
    if let platform {
      collected.removeAll { $0.id.platform == platform }
    }
    collected += newItems
    var seen = Set<String>()
    var deduped = collected.filter { seen.insert($0.id.key).inserted }
    for index in deduped.indices where deduped[index].seq == 0 {
      seq += 1
      deduped[index].seq = seq
    }
    posts = deduped.sorted {
      switch ($0.createdAt, $1.createdAt) {
      case let (a?, b?): return a > b
      case (_?, nil): return true
      case (nil, _?): return false
      case (nil, nil): return $0.seq < $1.seq
      }
    }
  }

  private nonisolated static func fetch(
    platform: UnifiedPlatform, query: String, cursor: String?
  ) async throws -> UnifiedPage {
    switch platform {
    case .weibo:
      return try await WeiboUnifiedAdapter().searchPage(query: query, cursor: cursor)
    case .tieba:
      return try await TiebaUnifiedAdapter().searchPage(query: query, cursor: cursor)
    case .zhihu:
      // 知乎 searchPage 返回 (items, people, nextCursor, hasMore) 元组；
      // 话题页只混排内容，用户结果不进卡片流。
      let page = try await ZhihuUnifiedAdapter().searchPage(query: query, cursor: cursor)
      return UnifiedPage(items: page.items, nextCursor: page.nextCursor, hasMore: page.hasMore)
    case .x:
      return try await XUnifiedAdapter().searchPage(query: query, cursor: cursor)
    }
  }
}

// MARK: - 统一话题页

struct UnifiedTopicView: View {
  let route: UnifiedTopicRoute
  let onOpenPost: (UnifiedPost) -> Void

  @State private var model: UnifiedTopicModel
  @State private var isFollowing: Bool

  init(route: UnifiedTopicRoute, onOpenPost: @escaping (UnifiedPost) -> Void) {
    self.route = route
    self.onOpenPost = onOpenPost
    _model = State(initialValue: UnifiedTopicModel(route: route))
    _isFollowing = State(initialValue: LocalTopicStore.isFollowing(route.name))
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        header
        ForEach(model.errorPlatforms, id: \.self) { platform in
          errorBanner(platform)
        }
        ForEach(model.posts) { post in
          Button { onOpenPost(post) } label: { UnifiedPostCard(post: post) }
            .buttonStyle(.plain)
        }
        footer
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .padding(.bottom, 84)
    }
    .background(Color(.systemBackground))
    .navigationTitle(route.name.isEmpty ? "话题" : "#\(route.name)")
    .navigationBarTitleDisplayMode(.inline)
    .task { await model.loadIfNeeded() }
    .refreshable { await model.refresh() }
    .onReceive(NotificationCenter.default.publisher(for: .localTopicsChanged)) { _ in
      isFollowing = LocalTopicStore.isFollowing(route.name)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(route.name.isEmpty ? "话题" : "#\(route.name)")
        .font(.title2.weight(.bold))
        .lineLimit(2)
      Text(
        route.scope == .combined
          ? "微博 · 贴吧 · 知乎混排（不含 X）"
          : "仅 X 内容（需梯子）")
        .font(.footnote)
        .foregroundStyle(.secondary)
      if route.scope == .combined, !route.name.isEmpty {
        HStack(spacing: 10) {
          Button {
            isFollowing = LocalTopicStore.toggle(route.name)
          } label: {
            Label(
              isFollowing ? "已关注" : "关注话题",
              systemImage: isFollowing ? "checkmark" : "plus")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(isFollowing ? Color.accentColor : Color.primary)
              .padding(.horizontal, 14)
              .frame(height: 38)
              .glassEffect(.regular.interactive(), in: .capsule)
          }
          .accessibilityLabel(isFollowing ? "取消本地关注话题" : "本地关注话题")
          Text("仅保存在本机，不同步原平台")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      } else if route.scope == .x {
        // X scope 隐藏关注按钮：本地关注列表点进的是综合话题页，
        // 在此存关注会让用户误以为关注的是 X 话题。
        Text("本地关注请从综合话题页添加")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 4)
  }

  private func errorBanner(_ platform: UnifiedPlatform) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle")
      Text("\(platform.rawValue)加载失败：\(model.states[platform]?.error ?? "")")
        .font(.footnote)
        .lineLimit(2)
      Spacer()
      Button("重试") { Task { await model.retry(platform) } }
        .font(.footnote.weight(.semibold))
        .disabled(model.states[platform]?.isLoading == true)
    }
    .padding(12)
    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
  }

  @ViewBuilder
  private var footer: some View {
    if route.name.isEmpty {
      ContentUnavailableView(
        "话题名为空", systemImage: "number",
        description: Text("没有可加载的话题。"))
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    } else if model.posts.isEmpty,
      model.anyLoading || (!model.anySucceeded && model.errorPlatforms.isEmpty)
    {
      VStack(spacing: 10) {
        ProgressView()
        Text("正在加载 #\(route.name)…")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 40)
    } else if model.posts.isEmpty, model.allFailed {
      ContentUnavailableView(
        "暂时加载不了", systemImage: "exclamationmark.triangle",
        description: Text("各平台都加载失败，检查网络或登录状态后点上方横幅重试。"))
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    } else if model.posts.isEmpty, model.anySucceeded {
      ContentUnavailableView(
        "暂无相关内容", systemImage: "number",
        description: Text(
          route.scope == .combined
            ? "微博、贴吧、知乎都没有搜到「\(route.name)」相关内容。"
            : "X 没有搜到「\(route.name)」相关内容。"))
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    } else if model.anyLoading {
      ProgressView()
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    } else if model.canLoadMore {
      Button {
        Task { await model.loadMore() }
      } label: {
        Text("加载更多")
          .font(.subheadline.weight(.semibold))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 12)
          .background(Color(.secondarySystemBackground), in: Capsule())
      }
      .buttonStyle(.plain)
      .padding(.vertical, 4)
    } else if !model.posts.isEmpty {
      Text("没有更多了")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
  }
}
