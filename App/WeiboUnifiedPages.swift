// 微博统一页（统一架构第 4 步：微博拆）。
//
// 首页关注流 / 搜索（热搜+发现）/ 消息通知 / 详情 / 评论全部走
// 统一模型 + 统一卡片（贴吧 UI），微博模块只提供内容接口 DTO 与
// 登录/账号/发布宿主。X 独立页本步不动（仍走模块 RootView）。
// 用户纯看不发言但评论/收藏可用（第二包 C 组）：评论可写可发可回复
// （模块 postComment 真接口，用户点击触发）；微博无收藏真接口，
// 收藏走本地收藏夹持久化并标注「本地收藏」。话题进 combined 话题页，
// 作者进统一作者主页（by uid / @提及 by screenName）。
import AVKit
import SwiftUI
import WeiboModule

@MainActor
@Observable
final class WeiboUnifiedModel {
  /// 路线 A 原生 TabView：每页签独立导航栈；登录/发布 sheet
  /// 由壳层统一呈现（避免多页签根重复呈现）。
  var paths: [ShellTab: [UnifiedPost]] = [:]
  var scrollTokens: [ShellTab: Int] = [:]
  /// 首页双态已访问集合（包 C）：首次切到才建实例，之后保活显隐
  /// （与知乎/X 双态同构；包 B 微博单实例+标注的做法退役）。
  var visitedHomeModes: Set<FeedMode> = [.recommend]
  var showingLogin = false
  var showingCompose = false

  func pathBinding(_ tab: ShellTab) -> Binding<[UnifiedPost]> {
    Binding(get: { self.paths[tab] ?? [] }, set: { self.paths[tab] = $0 })
  }

  func reselect(tab: ShellTab) {
    if (paths[tab] ?? []).isEmpty {
      scrollTokens[tab, default: 0] += 1
    } else {
      paths[tab] = []
    }
  }

  /// 右上 + 发微博：壳层经此唤起（未登录改登录）。
  func requestCompose() {
    if WeiboEntry.isWeiboLoggedIn {
      showingCompose = true
    } else {
      showingLogin = true
    }
  }
}

/// 微博每页签根（原生 TabView 的一个页签内容）。
struct WeiboUnifiedTabView: View {
  let controller: WeiboShellController
  let model: WeiboUnifiedModel
  let tab: ShellTab
  /// 当前平台+页签是否激活（隐藏变体不报详情状态）。
  var isActive = true
  /// 首页双态（包 B/C）：关注 = friendstimeline 真流；推荐 =
  /// hottimeline 热门/发现降级流（页内标注来源）。
  var feedMode: FeedMode = .recommend

  var body: some View {
    NavigationStack(path: model.pathBinding(tab)) {
      Group {
        switch tab {
        case .home:
          ZStack {
            ForEach(FeedMode.allCases, id: \.self) { mode in
              // 当前态恒建（在其他平台切的双态切过来也要有实例）。
              if model.visitedHomeModes.contains(mode) || mode == feedMode {
                WeiboFeedListView(
                  mode: mode,
                  scrollToken: model.scrollTokens[.home] ?? 0,
                  isActive: mode == feedMode
                ) { post in
                  model.paths[.home, default: []].append(post)
                }
                .opacity(mode == feedMode ? 1 : 0)
                .allowsHitTesting(mode == feedMode)
                .accessibilityHidden(mode != feedMode)
              }
            }
          }
          .onAppear { model.visitedHomeModes.insert(feedMode) }
          .onChange(of: feedMode) { _, mode in
            model.visitedHomeModes.insert(mode)
          }
        case .following:
          WeiboNoticesView(onLogin: { model.showingLogin = true }) { post in
            model.paths[.following, default: []].append(post)
          }
        case .search:
          WeiboSearchUnifiedView(controller: controller) { post in
            model.paths[.search, default: []].append(post)
          }
        case .mine:
          if WeiboEntry.isWeiboLoggedIn {
            CachedHostedViewController(make: { WeiboEntry.makeAccountsViewController() })
              .padding(.top, 52)
          } else {
            ContentUnavailableView {
              Label("未登录微博", systemImage: "person.crop.circle.badge.questionmark")
            } description: {
              Text("登录后可看关注流与消息。")
            } actions: {
              Button("登录微博") { model.showingLogin = true }
                .buttonStyle(.glassProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 52)
          }
        }
      }
      .background(Color(.systemBackground))
      .toolbar(.hidden, for: .navigationBar)
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedWeiboDetailView(post: post) { related in
          model.paths[tab, default: []].append(related)
        }
        .toolbar(.hidden, for: .tabBar)
      }
    }
    .onAppear {
      if isActive {
        controller.onDetailVisibilityChanged?(!(model.paths[tab] ?? []).isEmpty)
      }
      WeiboEntry.refreshUnread()
    }
    .onChange(of: model.paths[tab] ?? []) { _, path in
      if isActive { controller.onDetailVisibilityChanged?(!path.isEmpty) }
    }
    .onChange(of: isActive) { _, active in
      if active {
        controller.onDetailVisibilityChanged?(!(model.paths[tab] ?? []).isEmpty)
      }
    }
  }
}

// MARK: - 首页关注流

@MainActor
@Observable
final class WeiboFeedModel {
  /// 双态数据源（包 C）：推荐 = hottimeline 热门/发现降级流
  /// （假游标截断、刷新换一批）；关注 = friendstimeline。
  let mode: FeedMode
  private(set) var items: [UnifiedPost] = []
  private(set) var error: String?
  private(set) var isLoading = false
  private(set) var hasLoaded = false
  private(set) var hasMore = true
  private var cursor: String?
  private let adapter = WeiboUnifiedAdapter()
  /// 正在展示启动缓存、尚未网络刷新：滑到底先 refresh 而非拿空 cursor 续拉。
  private var isShowingCache = false

  init(mode: FeedMode) { self.mode = mode }

  /// 双态各自缓存键；关注沿用旧键 weibo.home（双态前即关注流），
  /// 推荐新键 weibo.recommend（旧缓存是关注流内容，不可冒充推荐）。
  private var cacheName: String { mode == .recommend ? "weibo.recommend" : "weibo.home" }

  private func fetchPage(cursor: String?) async throws -> UnifiedPage {
    if mode == .recommend {
      return try await adapter.recommendPage(cursor: cursor)
    }
    return try await adapter.homePage(cursor: cursor)
  }

  func loadIfNeeded() async {
    guard !hasLoaded else { return }
    // 缓存优先（默认）：先展示上次顶部，不自动刷新；双击 tab/下拉/滑到底才刷。
    if let cached = FeedCache.cachedIfCacheFirst(cacheName) {
      items = cached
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
      let page = try await fetchPage(cursor: nil)
      items = page.items
      cursor = page.nextCursor
      hasMore = page.hasMore
      error = nil
      isShowingCache = false
      FeedCache.save(cacheName, items)
    } catch {
      self.error = error.localizedDescription
    }
  }

  func loadMore() async {
    guard !isLoading, hasMore, hasLoaded else { return }
    // 缓存态没有有效 cursor，滑到底转为刷新拿最新首屏（之后可正常分页）。
    if isShowingCache { await refresh(); return }
    isLoading = true
    defer { isLoading = false }
    do {
      let page = try await fetchPage(cursor: cursor)
      var seen = Set(items.map(\.id.key))
      items += page.items.filter { seen.insert($0.id.key).inserted }
      cursor = page.nextCursor
      hasMore = page.hasMore
      error = nil
    } catch {
      self.error = error.localizedDescription
      hasMore = false
    }
  }
}

struct WeiboFeedListView: View {
  let mode: FeedMode
  var scrollToken = 0
  /// 双态保活时只有当前可见实例响应双击刷新。
  var isActive = true
  let onOpen: (UnifiedPost) -> Void
  @State private var model: WeiboFeedModel

  init(
    mode: FeedMode, scrollToken: Int = 0, isActive: Bool = true,
    onOpen: @escaping (UnifiedPost) -> Void
  ) {
    self.mode = mode
    self.scrollToken = scrollToken
    self.isActive = isActive
    self.onOpen = onOpen
    _model = State(initialValue: WeiboFeedModel(mode: mode))
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 12) {
          Color.clear.frame(height: 0).id("weibo-feed-top")
          if mode == .recommend {
            // 降级语义如实标注：推荐态实为热门/发现流，分页
            // 不可靠时滑到底即止，下拉刷新换一批。
            HStack(spacing: 8) {
              Image(systemName: "info.circle")
              Text("微博为热门/发现流").font(.footnote)
              Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
          }
          if let error = model.error {
            HStack(spacing: 8) {
              Image(systemName: "exclamationmark.triangle")
              Text("微博加载失败：\(error)").font(.footnote).lineLimit(2)
              Spacer()
              Button("重试") { Task { await model.refresh() } }
                .font(.footnote.weight(.semibold))
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
          }
          ForEach(model.items) { item in
            Button { onOpen(item) } label: { UnifiedPostCard(post: item) }
              .buttonStyle(.plain)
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
              "暂无内容", systemImage: "eye",
              description: Text("下拉刷新试试"))
              .padding(.top, 40)
          } else if model.hasLoaded, !model.hasMore, !model.items.isEmpty {
            Text("没有更多了").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 64)
        .padding(.bottom, 96)
      }
            .refreshable {
        await model.refresh()
        WeiboEntry.refreshUnread()
      }
      .task { await model.loadIfNeeded() }
      .onChange(of: scrollToken) { _, _ in
        // 双击首页 tab：滚顶 + 刷新（双态保活只有当前可见实例响应）。
        guard isActive else { return }
        withAnimation { proxy.scrollTo("weibo-feed-top", anchor: .top) }
        Task {
          await model.refresh()
          WeiboEntry.refreshUnread()
        }
      }
    }
  }
}

// MARK: - 搜索（热搜 / 发现 / 搜索三段）

struct WeiboSearchUnifiedView: View {
  let controller: WeiboShellController
  let onOpen: (UnifiedPost) -> Void

  private enum Segment: String, CaseIterable, Hashable {
    case hot = "热搜"
    case discover = "发现"
    case search = "搜索"
  }

  @State private var segment: Segment = .hot
  @State private var hotItems: [WeiboHotItemDTO] = []
  @State private var hotError: String?
  @State private var query = ""
  @State private var submitted = ""
  @State private var results: [UnifiedPost] = []
  @State private var searchError: String?
  @State private var searching = false
  @State private var searchCursor: String?
  @State private var searchHasMore = false
  @AppStorage("weibo.searchHistory") private var historyRaw = ""

  private var history: [String] { historyRaw.split(separator: "\n").map(String.init) }

  var body: some View {
    VStack(spacing: 0) {
      Picker("微博搜索", selection: $segment) {
        ForEach(Segment.allCases, id: \.self) { segment in
          Text(segment.rawValue).tag(segment)
        }
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, 16)
      .padding(.top, 60)
      .padding(.bottom, 8)

      switch segment {
      case .hot: hotList(pinnedOnly: false)
      case .discover: hotList(pinnedOnly: true)
      case .search: searchContent
      }
    }
    .onAppear { consumePendingQuery() }
    .onChange(of: controller.pendingSearchQuery) { _, _ in consumePendingQuery() }
    .task { await loadHot() }
  }

  private func loadHot() async {
    do {
      hotItems = try await WeiboEntry.hotSearchItems()
      hotError = nil
    } catch {
      hotError = error.localizedDescription
    }
  }

  private func consumePendingQuery() {
    guard let pending = controller.pendingSearchQuery, !pending.isEmpty else { return }
    controller.pendingSearchQuery = nil
    segment = .search
    search(pending)
  }

  /// 热搜段为完整榜单；发现段为置顶条目 + 热度靠前条目（微博无独立
  /// 发现接口，不编造内容，只换呈现重点）。
  private func hotList(pinnedOnly: Bool) -> some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        if let hotError {
          HStack(spacing: 8) {
            Text("热搜加载失败：\(hotError)").font(.footnote).lineLimit(2)
            Spacer()
            Button("重试") { Task { await loadHot() } }
              .font(.footnote.weight(.semibold))
          }
          .padding(12)
        }
        let shown = pinnedOnly
          ? hotItems.filter { $0.isPinned || ($0.rank ?? 99) <= 10 }
          : hotItems
        ForEach(shown) { item in
          Button { search(item.query) } label: {
            HStack(spacing: 12) {
              Text(item.isPinned ? "顶" : "\(item.rank ?? 0)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(
                  item.isPinned ? .red : (item.rank ?? 99) <= 3 ? .orange : .secondary)
                .frame(width: 28)
              Text(item.word).foregroundStyle(.primary).lineLimit(1)
              if let badge = item.badge, !badge.isEmpty {
                Text(badge)
                  .font(.caption2.weight(.semibold))
                  .padding(.horizontal, 5).padding(.vertical, 2)
                  .background(Color.orange.opacity(0.14), in: Capsule())
                  .foregroundStyle(.orange)
              }
              Spacer()
              if let heat = item.heat {
                Text(UnifiedPostCard.format(Int(heat)))
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          Divider()
        }
        if hotItems.isEmpty, hotError == nil {
          ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 96)
    }
        .refreshable { await loadHot() }
  }

  private var searchContent: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索微博", text: $query)
          .submitLabel(.search)
          .onSubmit { search(query) }
        if !query.isEmpty {
          Button {
            query = ""
            submitted = ""
            results = []
          } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
          }
        }
      }
      .padding(10)
      .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
      .padding(.horizontal, 16)
      .padding(.bottom, 8)

      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if submitted.isEmpty {
            if !history.isEmpty {
              HStack {
                Text("搜索历史").font(.headline)
                Spacer()
                Button("清除") { historyRaw = "" }.font(.footnote)
              }
              ForEach(history, id: \.self) { word in
                Button(word) { search(word) }
                  .foregroundStyle(.primary)
              }
            }
            if !hotItems.isEmpty {
              Text("微博热搜").font(.headline).padding(.top, 8)
              ForEach(hotItems.filter { !$0.isPinned }.prefix(10)) { item in
                Button { search(item.query) } label: {
                  HStack(spacing: 12) {
                    Text("\(item.rank ?? 0)")
                      .font(.subheadline.weight(.semibold))
                      .foregroundStyle((item.rank ?? 99) <= 3 ? .orange : .secondary)
                      .frame(width: 24, alignment: .trailing)
                    Text(item.word).foregroundStyle(.primary).lineLimit(1)
                    Spacer()
                  }
                }
              }
            }
          } else {
            if let searchError {
              HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                Text("搜索失败：\(searchError)").font(.footnote).lineLimit(2)
                Spacer()
                Button("重试") { search(submitted) }.font(.footnote.weight(.semibold))
              }
              .padding(12)
              .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            ForEach(results) { item in
              Button { onOpen(item) } label: { UnifiedPostCard(post: item) }
                .buttonStyle(.plain)
                .onAppear {
                  if item.id.key == results.last?.id.key, searchHasMore {
                    Task { await loadMoreSearch() }
                  }
                }
            }
            if searching {
              ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
            } else if results.isEmpty, searchError == nil {
              ContentUnavailableView("没有找到相关微博", systemImage: "magnifyingglass")
                .padding(.top, 40)
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 96)
      }
          }
  }

  private func search(_ raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    segment = .search
    query = trimmed
    submitted = trimmed
    historyRaw = ([trimmed] + history.filter { $0 != trimmed }).prefix(20).joined(separator: "\n")
    Task { await runSearch(cursor: nil) }
  }

  private func loadMoreSearch() async {
    guard !searching, searchHasMore else { return }
    await runSearch(cursor: searchCursor)
  }

  private func runSearch(cursor: String?) async {
    searching = true
    defer { searching = false }
    do {
      let page = try await WeiboUnifiedAdapter().searchPage(query: submitted, cursor: cursor)
      if cursor == nil {
        results = page.items
      } else {
        var seen = Set(results.map(\.id.key))
        results += page.items.filter { seen.insert($0.id.key).inserted }
      }
      searchCursor = page.nextCursor
      searchHasMore = page.hasMore
      searchError = nil
    } catch {
      searchError = error.localizedDescription
      searchHasMore = false
    }
  }
}

// MARK: - 消息通知（四类）

struct WeiboNoticesView: View {
  var topPadding: CGFloat = 60
  let onLogin: () -> Void
  let onOpen: (UnifiedPost) -> Void

  @State private var kind: WeiboNoticeKindDTO = .comments
  @State private var items: [UnifiedNotice] = []
  @State private var posts: [String: UnifiedPost] = [:]
  @State private var cursor: String?
  @State private var hasMore = false
  @State private var loading = false
  @State private var loadedKinds: Set<WeiboNoticeKindDTO> = []
  @State private var error: String?

  var body: some View {
    VStack(spacing: 0) {
      Picker("消息", selection: $kind) {
        ForEach(WeiboNoticeKindDTO.allCases, id: \.self) { kind in
          Text(kind.label).tag(kind)
        }
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, 16)
      .padding(.top, 60)
      .padding(.bottom, 8)

      if !WeiboEntry.isWeiboLoggedIn {
        ContentUnavailableView {
          Label("未登录微博", systemImage: "bell.slash")
        } description: {
          Text("登录后可查看评论、@ 与赞。")
        } actions: {
          Button("登录微博") { onLogin() }
            .buttonStyle(.glassProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 84)
      } else {
        ScrollView {
          LazyVStack(spacing: 12) {
            if let error {
              HStack(spacing: 8) {
                Text("消息加载失败：\(error)").font(.footnote).lineLimit(2)
                Spacer()
                Button("重试") { Task { await load(reset: true) } }
                  .font(.footnote.weight(.semibold))
              }
              .padding(12)
              .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
            ForEach(items) { notice in
              Button {
                if let post = posts[notice.id.rawID] { onOpen(post) }
              } label: {
                noticeRow(notice)
              }
              .buttonStyle(.plain)
              .disabled(posts[notice.id.rawID] == nil)
              .onAppear {
                if notice.id.key == items.last?.id.key, hasMore {
                  Task { await load(reset: false) }
                }
              }
            }
            if loading {
              ProgressView().padding(.vertical, 16)
            } else if loadedKinds.contains(kind), items.isEmpty, error == nil {
              ContentUnavailableView("暂无\(kind.label)", systemImage: "bell")
                .padding(.top, 40)
            }
          }
          .padding(.horizontal, 16)
          .padding(.bottom, 96)
        }
                .refreshable { await load(reset: true) }
      }
    }
    .task(id: kind) {
      if !loadedKinds.contains(kind) { await load(reset: true) }
    }
  }

  private func noticeRow(_ notice: UnifiedNotice) -> some View {
    HStack(alignment: .top, spacing: 10) {
      AsyncImage(url: notice.actor?.avatarURL) { image in
        image.resizable().scaledToFill()
      } placeholder: {
        Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
      }
      .frame(width: 36, height: 36)
      .clipShape(Circle())
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(notice.actor?.name ?? "")
            .font(.subheadline.weight(.semibold)).lineLimit(1)
          if let date = notice.createdAt {
            Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Text(kind.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.orange.opacity(0.14), in: Capsule())
            .foregroundStyle(.orange)
        }
        Text(notice.summary)
          .font(.subheadline)
          .foregroundStyle(.primary.opacity(0.88))
          .lineLimit(3)
          .multilineTextAlignment(.leading)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
  }

  private func load(reset: Bool) async {
    guard !loading, WeiboEntry.isWeiboLoggedIn else { return }
    loading = true
    defer { loading = false }
    let currentKind = kind
    do {
      let page = try await WeiboUnifiedAdapter().noticesPage(
        kind: currentKind, cursor: reset ? nil : cursor)
      guard currentKind == kind else { return }
      if reset {
        items = page.items
        posts = page.posts
      } else {
        var seen = Set(items.map(\.id.key))
        items += page.items.filter { seen.insert($0.id.key).inserted }
        posts.merge(page.posts) { _, new in new }
      }
      cursor = page.nextCursor
      hasMore = page.hasMore
      loadedKinds.insert(currentKind)
      error = nil
    } catch {
      self.error = error.localizedDescription
      hasMore = false
    }
  }
}

// MARK: - 统一详情（正文 / 转发链 / 图片视频 / 评论）

struct UnifiedWeiboDetailView: View {
  let post: UnifiedPost
  var onClose: (() -> Void)?
  /// 全屏 cover 根详情无栈可 pop 时补自绘关闭钮；push 详情
  /// 用系统 back button 保 pop 手势（见 UnifiedDetailChrome）。
  var showsCustomBack = false
  let onOpenRelated: (UnifiedPost) -> Void

  @State private var detail: UnifiedPost?
  @State private var loadError: String?
  @State private var liked = false
  @State private var likeCount = 0
  @State private var actionError: String?
  @State private var comments: [UnifiedComment] = []
  @State private var commentsCursor: String?
  @State private var commentsHasMore = false
  @State private var commentsLoaded = false
  @State private var commentsError: String?
  @State private var hotOrder = true
  @State private var expandedChildren: Set<String> = []
  @State private var playingVideo: URL?
  @State private var topicRoute: UnifiedTopicRoute?
  @State private var authorRoute: UnifiedAuthorRoute?
  @State private var composerText = ""
  @State private var replyTarget: UnifiedComment?
  @State private var showingComposer = false
  @State private var sendingComment = false
  @State private var postedCommentDelta = 0
  @State private var localCollected = false
  @Environment(\.dismiss) private var dismiss

  private var shown: UnifiedPost { detail ?? post }

  var body: some View {
    ScrollViewReader { proxy in
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if !shown.body.isEmpty {
          UnifiedRichTextView(
            rich: shown.body,
            onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
            onMention: {
              authorRoute = .mention(platform: .weibo, name: $0, owner: shown.routeOwner)
            })
            .font(.body)
            .lineSpacing(5)
            .textSelection(.enabled)
        }
        mediaSection(shown.media)
        if let quoted = shown.quoted?.post {
          quotedSection(quoted)
        }
        countsBar(shown)
        if detail == nil, loadError == nil {
          ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
        }
        if let loadError {
          HStack(spacing: 8) {
            Text("详情加载失败：\(loadError)").font(.footnote).lineLimit(2)
            Spacer()
            Button("重试") { Task { await load() } }
              .font(.footnote.weight(.semibold))
          }
          .padding(12)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        commentsSection.id("comments")
      }
      .padding(.horizontal, 16)
      .padding(.top, 12)
      .padding(.bottom, 40)
    }
    .background(Color(.systemBackground))
    .unifiedDetailTopBar(
      author: shown.author, platformLabel: "微博",
      rightTitle: shown.topics.first,
      rightTopics: shown.topics,
      showsCustomBack: showsCustomBack,
      onBack: { if let onClose { onClose() } else { dismiss() } },
      onAuthor: { authorRoute = UnifiedAuthorRoute(post: shown) },
      onRight: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) })
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 2) {
        UnifiedDetailBottomBar(
          commentCount: (shown.counts.comments ?? comments.count) + postedCommentDelta,
          likeCount: likeCount, liked: liked,
          commentEnabled: true,  // 未登录点按走守卫报错，不静默禁用
          onComment: {
            if WeiboEntry.isWeiboLoggedIn {
              replyTarget = nil
              showingComposer = true
            } else {
              actionError = "登录微博后可评论"
            }
          },
          onLike: { Task { await toggleLike() } },
          onShowComments: { withAnimation { proxy.scrollTo("comments", anchor: .top) } },
          collected: localCollected,
          onCollect: { localCollected = LocalCollectionStore.toggle(shown) })
        Text(localCollected ? "已加入本地收藏（微博无收藏接口，仅存本机）" : "收藏为本地收藏（微博无收藏接口）")
          .font(.caption2).foregroundStyle(.secondary)
      }
    }
    }
    .task { await load() }
    .onAppear { localCollected = LocalCollectionStore.isCollected(post) }
    .navigationDestination(item: $topicRoute) { route in
      UnifiedTopicDestinationView(route: route)
    }
    .navigationDestination(item: $authorRoute) { route in
      UnifiedAuthorDestinationView(route: route)
    }
    .alert("操作失败", isPresented: Binding(
      get: { actionError != nil }, set: { if !$0 { actionError = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: {
      Text(actionError ?? "")
    }
    .sheet(isPresented: $showingComposer) {
      NavigationStack {
        Form {
          TextField(
            replyTarget.map { "回复 @\($0.author.name)" } ?? "写评论…",
            text: $composerText, axis: .vertical)
            .lineLimit(6...12)
        }
        .navigationTitle(replyTarget == nil ? "写评论" : "回复评论")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { showingComposer = false }
              .disabled(sendingComment)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(sendingComment ? "发送中…" : "发送") {
              Task { await sendComment() }
            }
            .disabled(
              sendingComment
                || composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
    .fullScreenCover(item: Binding(
      get: { playingVideo.map { IdentifiedURL(url: $0) } },
      set: { playingVideo = $0?.url }
    )) { item in
      VideoPlayer(player: AVPlayer(url: item.url))
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
          Button("关闭") { playingVideo = nil }
            .padding()
            .buttonStyle(.glass)
        }
    }
  }

  private struct IdentifiedURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
  }

  private func detailHeader(_ post: UnifiedPost) -> some View {
    HStack(spacing: 10) {
      AsyncImage(url: post.author.avatarURL) { image in
        image.resizable().scaledToFill()
      } placeholder: {
        Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
      }
      .frame(width: 40, height: 40)
      .clipShape(Circle())
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 4) {
          Text(post.author.name).font(.subheadline.weight(.semibold)).lineLimit(1)
          if post.author.isVerified {
            Image(systemName: "checkmark.seal.fill").font(.caption).foregroundStyle(.blue)
          }
        }
        HStack(spacing: 6) {
          if let date = post.createdAt { Text(date, style: .relative) }
          if let handle = post.author.handle, !handle.isEmpty {
            Text(handle).lineLimit(1)
          }
        }
        .font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      Text("微博")
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color.orange.opacity(0.14), in: Capsule())
        .foregroundStyle(.orange)
    }
  }

  @ViewBuilder
  private func mediaSection(_ media: [UnifiedMedia]) -> some View {
    let shownMedia = Array(media.prefix(9))
    if shownMedia.count == 1 {
      mediaItem(shownMedia[0], aspect: shownMedia[0].aspectRatio ?? 16.0 / 9.0)
    } else if !shownMedia.isEmpty {
      let columns = shownMedia.count == 2 || shownMedia.count == 4 ? 2 : 3
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns),
        spacing: 4
      ) {
        ForEach(Array(shownMedia.enumerated()), id: \.offset) { _, item in
          mediaItem(item, aspect: 1)
        }
      }
    }
  }

  private func mediaItem(_ media: UnifiedMedia, aspect: Double) -> some View {
    Color.clear
      .aspectRatio(min(max(aspect, 0.5), 2.0), contentMode: .fit)
      .frame(maxWidth: .infinity)
      .overlay {
        AsyncImage(url: media.displayURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Color(.tertiarySystemFill)
        }
        if media.kind == .video {
          Image(systemName: "play.circle.fill")
            .font(.largeTitle).foregroundStyle(.white.opacity(0.92))
            .shadow(radius: 4)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .clipped()
      .contentShape(Rectangle())
      .onTapGesture {
        if media.kind == .video { playingVideo = media.url }
      }
  }

  private func quotedSection(_ quoted: UnifiedPost) -> some View {
    Button { onOpenRelated(quoted) } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          Text("@\(quoted.author.name)")
            .font(.subheadline.weight(.semibold)).lineLimit(1)
          if let date = quoted.createdAt {
            Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        if !quoted.body.isEmpty {
          Text(quoted.body.plainText)
            .font(.subheadline)
            .foregroundStyle(.primary.opacity(0.88))
            .multilineTextAlignment(.leading)
        }
        mediaSection(quoted.media)
        if let nested = quoted.quoted?.post {
          Text("转发 @\(nested.author.name)：\(nested.body.plainText)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
        }
        HStack(spacing: 16) {
          if let value = quoted.counts.reposts {
            Label(UnifiedPostCard.format(value), systemImage: "arrow.2.squarepath")
          }
          if let value = quoted.counts.comments {
            Label(UnifiedPostCard.format(value), systemImage: "bubble.right")
          }
          if let value = quoted.counts.likes {
            Label(UnifiedPostCard.format(value), systemImage: "heart")
          }
        }
        .font(.caption).foregroundStyle(.secondary)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
    .buttonStyle(.plain)
  }

  private func countsBar(_ post: UnifiedPost) -> some View {
    HStack(spacing: 22) {
      if let value = post.counts.reposts {
        Label(UnifiedPostCard.format(value), systemImage: "arrow.2.squarepath")
      }
      if let date = post.createdAt {
        Text(date, style: .relative)
      }
      Spacer()
    }
    .font(.subheadline)
    .foregroundStyle(.secondary)
    .padding(.vertical, 4)
  }

  // MARK: 评论区

  private var commentsSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Divider()
      HStack {
        Text("评论").font(.headline)
        Spacer()
        Picker("排序", selection: $hotOrder) {
          Text("按热度").tag(true)
          Text("按时间").tag(false)
        }
        .pickerStyle(.segmented)
        .frame(width: 160)
      }
      if let commentsError {
        HStack(spacing: 8) {
          Text("评论加载失败：\(commentsError)").font(.footnote).lineLimit(2)
          Spacer()
          Button("重试") { Task { await loadComments(reset: true) } }
            .font(.footnote.weight(.semibold))
        }
      }
      ForEach(comments) { comment in
        UnifiedCommentRow(
          comment: comment, isChild: false,
          isLoggedIn: WeiboEntry.isWeiboLoggedIn,
          expanded: expandedChildren.contains(comment.id.rawID),
          onLike: { target in Task { await toggleCommentLike(target) } },
          onReply: { target in
            replyTarget = target
            showingComposer = true
          },
          onExpand: { target in Task { await expandChildren(target) } },
          onAuthor: { target in
            authorRoute = UnifiedAuthorRoute(
              platform: .weibo, author: target.author, owner: shown.routeOwner)
          },
          onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
          onMention: {
            authorRoute = .mention(platform: .weibo, name: $0, owner: shown.routeOwner)
          })
      }
      if commentsLoaded, comments.isEmpty, commentsError == nil {
        Text("还没有评论").font(.footnote).foregroundStyle(.secondary)
      }
      if commentsHasMore {
        Button("加载更多评论") { Task { await loadComments(reset: false) } }
          .font(.footnote.weight(.semibold))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
      }
    }
    .onChange(of: hotOrder) { _, _ in
      Task { await loadComments(reset: true) }
    }
  }

  // MARK: 动作

  private func load() async {
    guard detail == nil else { return }
    liked = post.viewerState.isLiked
    likeCount = post.counts.likes ?? 0
    do {
      let result = try await WeiboUnifiedAdapter().detail(
        id: post.id.rawID, owner: post.routeOwner)
      detail = result
      liked = result.viewerState.isLiked
      likeCount = result.counts.likes ?? likeCount
      loadError = nil
      await loadComments(reset: true)
    } catch {
      loadError = error.localizedDescription
      await loadComments(reset: true)
    }
  }

  private func loadComments(reset: Bool) async {
    do {
      let page = try await WeiboUnifiedAdapter().commentsPage(
        statusID: post.id.rawID, authorID: shown.author.id,
        cursor: reset ? nil : commentsCursor, hot: hotOrder)
      if reset {
        comments = page.items
      } else {
        var seen = Set(comments.map(\.id.key))
        comments += page.items.filter { seen.insert($0.id.key).inserted }
      }
      commentsCursor = page.nextCursor
      commentsHasMore = page.hasMore
      commentsLoaded = true
      commentsError = nil
    } catch {
      commentsLoaded = true
      commentsError = error.localizedDescription
    }
  }

  private func expandChildren(_ comment: UnifiedComment) async {
    expandedChildren.insert(comment.id.rawID)
    do {
      let page = try await WeiboUnifiedAdapter().commentRepliesPage(
        commentID: comment.id.rawID, authorID: shown.author.id, cursor: nil)
      if let index = comments.firstIndex(where: { $0.id == comment.id }) {
        comments[index].children = page.items.map(UnifiedCommentBox.init)
      }
    } catch {
      actionError = error.localizedDescription
    }
  }

  /// 发评论 / 回复（用户点击发送触发；失败如实报错且保留输入）。
  private func sendComment() async {
    let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !sendingComment else { return }
    guard WeiboEntry.isWeiboLoggedIn else {
      actionError = "登录微博后可评论"
      return
    }
    sendingComment = true
    defer { sendingComment = false }
    do {
      let created = try await WeiboUnifiedAdapter().postComment(
        statusID: post.id.rawID, text: text,
        replyToCommentID: replyTarget?.id.rawID)
      postedCommentDelta += 1
      if let created {
        if let replyTarget,
          let index = comments.firstIndex(where: { $0.id == replyTarget.id })
        {
          comments[index].children.append(UnifiedCommentBox(created))
          comments[index].childCount += 1
          expandedChildren.insert(replyTarget.id.rawID)
        } else if replyTarget == nil {
          comments.insert(created, at: 0)
        } else {
          // 回复的是楼中楼子评论：父级不在顶层列表时刷新评论区回读。
          await loadComments(reset: true)
        }
      } else {
        // 接口成功但未回显新评论：刷新回读，不编造本地条目。
        await loadComments(reset: true)
      }
      composerText = ""
      replyTarget = nil
      showingComposer = false
    } catch {
      actionError = error.localizedDescription
    }
  }

  private func toggleLike() async {
    guard WeiboEntry.isWeiboLoggedIn else {
      actionError = "请先登录"
      return
    }
    let next = !liked
    liked = next
    likeCount = max(0, likeCount + (next ? 1 : -1))
    do {
      try await WeiboEntry.likeStatus(id: post.id.rawID, liked: next)
    } catch {
      liked = !next
      likeCount = max(0, likeCount + (next ? -1 : 1))
      actionError = error.localizedDescription
    }
  }

  private func toggleCommentLike(_ comment: UnifiedComment) async {
    guard WeiboEntry.isWeiboLoggedIn else {
      actionError = "请先登录"
      return
    }
    let next = !comment.isLiked
    updateComment(comment.id) {
      $0.isLiked = next
      $0.likeCount = max(0, ($0.likeCount ?? 0) + (next ? 1 : -1))
    }
    do {
      try await WeiboEntry.likeComment(id: comment.id.rawID, liked: next)
    } catch {
      updateComment(comment.id) {
        $0.isLiked = comment.isLiked
        $0.likeCount = comment.likeCount
      }
      actionError = error.localizedDescription
    }
  }

  private func updateComment(_ id: UnifiedPostID, _ mutate: (inout UnifiedComment) -> Void) {
    for index in comments.indices {
      if comments[index].id == id {
        mutate(&comments[index])
        return
      }
      for childIndex in comments[index].children.indices
      where comments[index].children[childIndex].comment.id == id {
        var child = comments[index].children[childIndex].comment
        mutate(&child)
        comments[index].children[childIndex] = UnifiedCommentBox(child)
        return
      }
    }
  }
}

/// 聚合页打开微博详情：独立导航栈宿主，关闭返回聚合原位置；
/// 与微博独立页同一统一详情（全屏 cover + 左边缘右滑返回）。
struct WeiboAggregateDetailCover: View {
  let post: UnifiedPost
  let onClose: @MainActor () -> Void
  @State private var path: [UnifiedPost] = []

  var body: some View {
    NavigationStack(path: $path) {
      UnifiedWeiboDetailView(post: post, onClose: onClose, showsCustomBack: true) { related in
        path.append(related)
      }
      .edgeSwipeBack(enabled: path.isEmpty) { onClose() }
      .navigationDestination(for: UnifiedPost.self) { related in
        UnifiedWeiboDetailView(post: related) { next in
          path.append(next)
        }
      }
    }
  }
}

// MARK: - 左边缘右滑返回（全屏 cover 无系统返回手势时补）
//
// 跟手拖动整页右移，松手过阈值（位移 > 90 或预测落点 > 160）关闭，
// 否则弹回。只认左边缘 28pt 内起手且横向占优，避免抢纵向滚动。
//
// 稳健性（2026-12-22 修复包1）：旧实现用 @State tracking/offset +
// onEnded 复位。手势被系统 interactive pop / 纵向滚动取消时
// onEnded 不回调，tracking 恒 true、offset 残留在半拖位置：页面
// 长期错位透叠，之后每次拖动绕过起手门控、offset 跳变，用久失效。
// 现改 @GestureState：手势结束/取消/视图消失时系统自动复位到
// 初值，offset 不可能残留；enabled 中途关闭也在 updating 里清零。
//
// 使用边界：只应用于无系统返回手势的呈现——fullScreenCover 根
// 详情，以及聚合贴吧详情（外层藏栏 + 内层自带栈，系统 pop 已
// 失效）。微博/知乎/X push 详情不藏导航栏、只用系统 pop，
// 不要再叠本手势：两者同时跟手会双重位移透叠。注意 iOS 26
// 藏导航栏本身就会杀掉系统 pop（旧注释「藏栏不影响」已证伪，
// 见 UnifiedDetailChrome 包 A 说明）。

struct EdgeSwipeBackModifier: ViewModifier {
  var enabled = true
  let onClose: @MainActor () -> Void

  /// 跟手状态。@GestureState 在手势结束、被取消或视图消失时
  /// 由系统自动复位，不依赖 onEnded 是否回调。
  private struct DragState: Equatable {
    var tracking = false
    var offset: CGFloat = 0
  }

  @GestureState private var drag = DragState()
  /// 已判定关闭、正在滑出动画中（与跟手 offset 分开，避免
  /// 手势复位把滑出动画打回 0）。
  @State private var closing = false
  @State private var closeTask: Task<Void, Never>?

  private var offset: CGFloat { closing ? 420 : drag.offset }

  func body(content: Content) -> some View {
    content
      .offset(x: offset)
      .shadow(color: .black.opacity(offset > 0 ? 0.18 : 0), radius: 16, x: -4)
      // 弹回动画：只在跟手 offset 回到 0（松手未过阈值/手势取消）
      // 时生效；拖动过程中该 Bool 不变，不给跟手加动画滞后。
      .animation(.spring(duration: 0.3, bounce: 0.15), value: drag.offset == 0)
      .animation(.easeOut(duration: 0.22), value: closing)
      .simultaneousGesture(
        DragGesture(minimumDistance: 12)
          .updating($drag) { value, state, _ in
            guard enabled, !closing else {
              state = DragState()
              return
            }
            if !state.tracking {
              guard value.startLocation.x < 28,
                abs(value.translation.width) > abs(value.translation.height)
              else { return }
              state.tracking = true
            }
            state.offset = max(0, value.translation.width)
          }
          .onEnded { value in
            // @GestureState 在 onEnded 时可能已复位，门控按最终
            // value 重新判定，不读 drag。
            guard enabled, !closing,
              value.startLocation.x < 28,
              value.translation.width > 90
                || value.predictedEndTranslation.width > 160
            else { return }
            closing = true
            closeTask?.cancel()
            closeTask = Task { @MainActor in
              try? await Task.sleep(for: .milliseconds(200))
              guard !Task.isCancelled else { return }
              onClose()
              // onClose 未真正关闭（或视图被保活复用）时也要复位，
              // 不能把 420 的 offset 留给下一页。
              closing = false
            }
          })
      .onChange(of: enabled) { _, isEnabled in
        if !isEnabled { reset() }
      }
      .onDisappear { reset() }
  }

  /// 取消待执行的关闭并清掉滑出状态；跟手 offset 由
  /// @GestureState 自动复位，无需在此处理。
  private func reset() {
    closeTask?.cancel()
    closeTask = nil
    closing = false
  }
}

extension View {
  func edgeSwipeBack(enabled: Bool = true, onClose: @escaping @MainActor () -> Void) -> some View {
    modifier(EdgeSwipeBackModifier(enabled: enabled, onClose: onClose))
  }
}
