// 关注用户聚合页（包 E）：「我的」页右上入口，四平台我关注的
// 用户按平台分区独立加载、独立失败/重试，点用户进包 D 统一
// 用户页。微博 ajax/friendships/friends（page 递增）、知乎
// members/{token}/followees（paging.next）、贴吧 followList
// （pn 页码）、X GraphQL Following（Bottom cursor，queryId
// 自愈）。X 需梯子：分区默认折叠不请求，点开才拉，失效只
// 占位本区不拖住其他平台。未登录分区占位提示登录，不冒充
// 空列表；计数能拿到才显（X 无总数只显已加载数）。只读
// 列表，不做批量取关等写操作（取关在用户页内做）。
import SwiftUI

struct FollowingUsersView: View {
  /// 分区顺序与「我的」账号区一致：微博/贴吧/知乎/X。
  private static let order: [UnifiedPlatform] = [.weibo, .tieba, .zhihu, .x]

  private enum Phase: Equatable {
    case idle  // 未开始（X 折叠未点开 / 首拉前）
    case loading
    case loaded
    case notLoggedIn
    case failed(String)
  }

  private struct SectionState {
    var phase: Phase = .idle
    var users: [UnifiedFollowingUser] = []
    var cursor: String?
    var hasMore = false
    var totalCount: Int?
    var loadingMore = false
    /// 已有列表时的刷新/续拉失败（列表保留，错误行内呈现可重试）。
    var inlineError: String?
    /// X 分区折叠态（其余平台恒展开）。
    var expanded = true
  }

  @State private var sections: [UnifiedPlatform: SectionState] =
    Dictionary(
      uniqueKeysWithValues: FollowingUsersView.order.map {
        ($0, SectionState(expanded: $0 != .x))
      })
  @State private var query = ""
  @State private var authorRoute: UnifiedAuthorRoute?
  @State private var started = false

  var body: some View {
    VStack(spacing: 0) {
      ShellTopBarSearchField(
        placeholder: "搜索已加载的关注用户", text: $query)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
      List {
        ForEach(Self.order, id: \.self) { platform in
          Section {
            sectionContent(platform)
          } header: {
            sectionHeader(platform)
          }
        }
      }
      .listStyle(.insetGrouped)
    }
    .background(Color(.systemBackground))
    .navigationTitle("关注用户")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .tabBar)
    .navigationDestination(item: $authorRoute) { route in
      UnifiedAuthorDestinationView(route: route)
    }
    .task {
      guard !started else { return }
      started = true
      await loadInitial()
    }
    .refreshable { await refreshAll() }
  }

  // MARK: 分区形态

  private func sectionHeader(_ platform: UnifiedPlatform) -> some View {
    let state = sections[platform] ?? SectionState()
    return HStack(spacing: 6) {
      Text(platform.rawValue)
        .font(.headline)
        .foregroundStyle(.primary)
        .textCase(nil)
      if let count = countText(state) {
        Text(count)
          .font(.caption)
          .foregroundStyle(.secondary)
          .textCase(nil)
      }
      Spacer()
      if state.phase == .loaded || isFailed(state.phase)
        || state.phase == .notLoggedIn
      {
        Button {
          Task { await load(platform, reset: true) }
        } label: {
          Image(systemName: "arrow.clockwise")
            .font(.caption.weight(.semibold))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("刷新\(platform.rawValue)关注用户")
      }
      if platform == .x {
        Button {
          toggleX()
        } label: {
          Image(systemName: state.expanded ? "chevron.up" : "chevron.down")
            .font(.caption.weight(.semibold))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(state.expanded ? "收起 X 分区" : "展开 X 分区")
      }
    }
  }

  private func countText(_ state: SectionState) -> String? {
    if let total = state.totalCount {
      return "\(total) 人"
    }
    if state.phase == .loaded {
      return "已加载 \(state.users.count) 人"
    }
    return nil
  }

  private func isFailed(_ phase: Phase) -> Bool {
    if case .failed = phase { return true }
    return false
  }

  @ViewBuilder
  private func sectionContent(_ platform: UnifiedPlatform) -> some View {
    let state = sections[platform] ?? SectionState()
    if platform == .x, !state.expanded {
      Button {
        toggleX()
      } label: {
        Label("点开加载 X 关注用户（需梯子）", systemImage: "chevron.down.circle")
          .foregroundStyle(.primary)
      }
    } else {
      switch state.phase {
      case .idle, .loading:
        HStack(spacing: 8) {
          ProgressView()
          Text("加载中…").font(.subheadline).foregroundStyle(.secondary)
        }
      case .notLoggedIn:
        VStack(alignment: .leading, spacing: 4) {
          Label(
            "未登录\(platform.rawValue)，登录后可看关注用户",
            systemImage: "person.crop.circle")
            .font(.subheadline)
          Text("在「我的」账号区添加账号后，下拉刷新本页。")
            .font(.caption).foregroundStyle(.secondary)
        }
      case .failed(let message):
        InlineErrorBar(message: message) {
          Task { await load(platform, reset: true) }
        }
      case .loaded:
        loadedContent(platform, state: state)
      }
    }
  }

  @ViewBuilder
  private func loadedContent(
    _ platform: UnifiedPlatform, state: SectionState
  ) -> some View {
    let visible = filtered(state.users)
    if state.users.isEmpty {
      Text("暂无关注用户")
        .font(.subheadline).foregroundStyle(.secondary)
    } else if visible.isEmpty {
      Text("已加载的用户中无匹配「\(query)」")
        .font(.subheadline).foregroundStyle(.secondary)
    } else {
      ForEach(visible) { user in
        Button {
          authorRoute = user.route
        } label: {
          UnifiedUserRow(user: user)
        }
        .buttonStyle(.plain)
        .onAppear {
          // 滑到本区最后一行自动续拉（搜索过滤时不自动，
          // 避免过滤视图下误触；底部「加载更多」仍可手动拉）。
          if query.isEmpty, user.id == visible.last?.id {
            Task { await loadMore(platform) }
          }
        }
      }
    }
    if let inlineError = state.inlineError {
      InlineErrorBar(message: inlineError) {
        Task {
          if state.hasMore, state.cursor != nil {
            await loadMore(platform)
          } else {
            await load(platform, reset: true)
          }
        }
      }
    } else if state.loadingMore {
      ProgressView().frame(maxWidth: .infinity)
    } else if state.hasMore {
      Button {
        Task { await loadMore(platform) }
      } label: {
        Text("加载更多").font(.subheadline.weight(.semibold))
          .frame(maxWidth: .infinity)
      }
    } else if !state.users.isEmpty {
      Text("没有更多了")
        .font(.caption).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
    }
  }

  private func filtered(_ users: [UnifiedFollowingUser]) -> [UnifiedFollowingUser] {
    let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !keyword.isEmpty else { return users }
    return users.filter {
      $0.name.localizedCaseInsensitiveContains(keyword)
        || ($0.subtitle?.localizedCaseInsensitiveContains(keyword) ?? false)
    }
  }

  // MARK: 加载（分区独立，互不阻塞）

  /// 首拉：微博/贴吧/知乎并发独立加载；X 折叠不请求。
  @MainActor
  private func loadInitial() async {
    await withTaskGroup(of: Void.self) { group in
      for platform in Self.order where platform != .x {
        group.addTask { await load(platform, reset: true) }
      }
    }
  }

  /// 下拉刷新：三平台重拉第一页；X 仅在已展开时重拉，
  /// 折叠态保持零请求。
  @MainActor
  private func refreshAll() async {
    await withTaskGroup(of: Void.self) { group in
      for platform in Self.order {
        if platform == .x, sections[.x]?.expanded != true { continue }
        group.addTask { await load(platform, reset: true) }
      }
    }
  }

  private func toggleX() {
    let expanded = sections[.x]?.expanded != true
    update(.x) { $0.expanded = expanded }
    if expanded, sections[.x]?.phase == .idle {
      Task { await load(.x, reset: true) }
    }
  }

  @MainActor
  private func load(_ platform: UnifiedPlatform, reset: Bool) async {
    let current = sections[platform] ?? SectionState()
    guard current.phase != .loading, !current.loadingMore else { return }
    if reset, current.users.isEmpty {
      update(platform) { $0.phase = .loading }
    }
    do {
      let page = try await fetchPage(platform, cursor: nil)
      update(platform) { state in
        state.users = deduped(page.users)
        state.cursor = page.nextCursor
        state.hasMore = page.hasMore && page.nextCursor != nil
        state.totalCount = page.totalCount
        state.phase = .loaded
        state.inlineError = nil
      }
    } catch UnifiedFollowingError.notLoggedIn {
      update(platform) { state in
        state.phase = .notLoggedIn
        state.users = []
        state.cursor = nil
        state.hasMore = false
        state.totalCount = nil
        state.inlineError = nil
      }
    } catch {
      update(platform) { state in
        if state.users.isEmpty {
          state.phase = .failed(error.localizedDescription)
        } else {
          // 刷新失败保留旧列表，错误行内呈现，不冒充空列表。
          state.phase = .loaded
          state.inlineError = error.localizedDescription
        }
      }
    }
  }

  @MainActor
  private func loadMore(_ platform: UnifiedPlatform) async {
    let current = sections[platform] ?? SectionState()
    guard current.phase == .loaded, current.hasMore, !current.loadingMore,
      let cursor = current.cursor
    else { return }
    update(platform) { $0.loadingMore = true }
    do {
      let page = try await fetchPage(platform, cursor: cursor)
      update(platform) { state in
        let before = state.users.count
        state.users = deduped(state.users + page.users)
        state.cursor = page.nextCursor
        // 空页/全重复（微博分页语义未验的兜底）即停，不无限续拉；
        // cursor 未推进同样停。
        state.hasMore = page.hasMore && page.nextCursor != nil
          && page.nextCursor != cursor && state.users.count > before
        if let total = page.totalCount { state.totalCount = total }
        state.loadingMore = false
        state.inlineError = nil
      }
    } catch UnifiedFollowingError.notLoggedIn {
      update(platform) { state in
        state.loadingMore = false
        state.phase = .notLoggedIn
        state.users = []
        state.cursor = nil
        state.hasMore = false
        state.totalCount = nil
      }
    } catch {
      update(platform) { state in
        state.loadingMore = false
        state.inlineError = error.localizedDescription
      }
    }
  }

  private func fetchPage(
    _ platform: UnifiedPlatform, cursor: String?
  ) async throws -> UnifiedFollowingUsersPage {
    try await UnifiedAdapters.adapter(for: platform)
      .followingUsersPage(cursor: cursor)
  }

  private func deduped(
    _ users: [UnifiedFollowingUser]
  ) -> [UnifiedFollowingUser] {
    var seen: Set<String> = []
    return users.filter { seen.insert($0.id).inserted }
  }

  private func update(
    _ platform: UnifiedPlatform, _ mutate: (inout SectionState) -> Void
  ) {
    var state = sections[platform] ?? SectionState()
    mutate(&state)
    sections[platform] = state
  }
}


/// 统一用户行形态：头像/昵称+认证/副标题/平台徽标
/// （关注用户聚合页与用户页关系列表共用一份）。
struct UnifiedUserRow: View {
  let user: UnifiedFollowingUser
  var body: some View {
  HStack(spacing: 12) {
    AvatarView(url: user.avatarURL, size: 44)
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        Text(user.name).font(.subheadline.weight(.semibold)).lineLimit(1)
        if user.isVerified {
          Image(systemName: "checkmark.seal.fill")
            .font(.caption).foregroundStyle(.blue)
        }
      }
      if let subtitle = user.subtitle, !subtitle.isEmpty {
        Text(subtitle).font(.caption).foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    Spacer(minLength: 8)
    PlatformBadge(platform: user.platform)
    Image(systemName: "chevron.right")
      .font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
  }
  .contentShape(Rectangle())
  }
}

/// 用户页计数点开的关系列表（关注者/关注了，四平台同形态）：
/// 分页续拉、失败保留已加载可重试、点行进统一用户页。
struct AuthorRelationshipsView: View {
  let route: UnifiedAuthorRoute
  let kind: UnifiedRelationshipKind
  let authorName: String

  @State private var users: [UnifiedFollowingUser] = []
  @State private var cursor: String?
  @State private var hasMore = false
  @State private var totalCount: Int?
  @State private var phase: Phase = .loading
  @State private var loadingMore = false
  @State private var inlineError: String?
  @State private var authorRoute: UnifiedAuthorRoute?

  private enum Phase: Equatable {
    case loading, loaded, notLoggedIn, failed(String)
  }

  var body: some View {
    List {
      switch phase {
      case .loading:
        HStack(spacing: 8) {
          ProgressView()
          Text("加载中…").foregroundStyle(.secondary)
        }
      case .notLoggedIn:
        Text("未登录\(route.platform.rawValue)，登录后可看\(kind.title)")
          .font(.subheadline).foregroundStyle(.secondary)
      case .failed(let message):
        InlineErrorBar(message: message) {
          Task { await load(reset: true) }
        }
      case .loaded:
        if users.isEmpty {
          Text(kind == .followers ? "暂无关注者" : "暂无关注的用户")
            .font(.subheadline).foregroundStyle(.secondary)
        }
        ForEach(users) { user in
          Button {
            authorRoute = user.route
          } label: {
            UnifiedUserRow(user: user)
          }
          .buttonStyle(.plain)
          .onAppear {
            if user.id == users.last?.id { Task { await loadMore() } }
          }
        }
        if let inlineError {
          InlineErrorBar(message: inlineError) {
            Task { await loadMore() }
          }
        } else if loadingMore {
          ProgressView().frame(maxWidth: .infinity)
        } else if hasMore {
          Button {
            Task { await loadMore() }
          } label: {
            Text("加载更多").font(.subheadline.weight(.semibold))
              .frame(maxWidth: .infinity)
          }
        } else if !users.isEmpty {
          Text("没有更多了").font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
        }
      }
    }
    .listStyle(.plain)
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .tabBar)
    .navigationDestination(item: $authorRoute) { route in
      UnifiedAuthorDestinationView(route: route)
    }
    .task { await load(reset: true) }
    .refreshable { await load(reset: true) }
  }

  private var title: String {
    if let totalCount {
      return "\(kind.title) \(UnifiedPostCard.format(totalCount))"
    }
    return kind.title
  }

  @MainActor
  private func load(reset: Bool) async {
    if users.isEmpty { phase = .loading }
    do {
      let page = try await fetch(cursor: nil)
      users = deduped(page.users)
      cursor = page.nextCursor
      hasMore = page.hasMore && page.nextCursor != nil
      totalCount = page.totalCount
      phase = .loaded
      inlineError = nil
    } catch UnifiedFollowingError.notLoggedIn {
      phase = .notLoggedIn
      users = []
    } catch {
      if users.isEmpty {
        phase = .failed(error.localizedDescription)
      } else {
        phase = .loaded
        inlineError = error.localizedDescription
      }
    }
  }

  @MainActor
  private func loadMore() async {
    guard phase == .loaded, hasMore, !loadingMore, let cursor else { return }
    loadingMore = true
    defer { loadingMore = false }
    do {
      let page = try await fetch(cursor: cursor)
      let before = users.count
      users = deduped(users + page.users)
      self.cursor = page.nextCursor
      hasMore = page.hasMore && page.nextCursor != nil
        && page.nextCursor != cursor && users.count > before
      if let total = page.totalCount { totalCount = total }
      inlineError = nil
    } catch UnifiedFollowingError.notLoggedIn {
      phase = .notLoggedIn
      users = []
    } catch {
      inlineError = error.localizedDescription
    }
  }

  private func fetch(cursor: String?) async throws -> UnifiedFollowingUsersPage {
    let authorID = route.authorID
    switch route.platform {
    case .weibo:
      return try await WeiboUnifiedAdapter().relationshipsPage(
        authorID: authorID, kind: kind, cursor: cursor)
    case .zhihu:
      return try await ZhihuUnifiedAdapter().relationshipsPage(
        authorID: authorID, kind: kind, cursor: cursor)
    case .tieba:
      return try await TiebaUnifiedAdapter().relationshipsPage(
        authorID: authorID, kind: kind, cursor: cursor)
    case .x:
      return try await XUnifiedAdapter().relationshipsPage(
        authorID: authorID, kind: kind, owner: route.owner, cursor: cursor)
    }
  }

  private func deduped(
    _ users: [UnifiedFollowingUser]
  ) -> [UnifiedFollowingUser] {
    var seen: Set<String> = []
    return users.filter { seen.insert($0.id).inserted }
  }
}
