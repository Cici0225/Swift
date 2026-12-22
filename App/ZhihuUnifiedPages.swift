// 知乎统一页（统一架构第 2 步：知乎拆）。
//
// 首页推荐单流 / 搜索（热榜+发现精选+搜索）/ 详情 / 评论全部走
// 统一模型 + 统一卡片（贴吧 UI），知乎模块只提供内容接口 DTO。
// 消息页保持通知接口缺席占位；账号页仍用模块账号宿主（登录/收藏）。
import SwiftUI
import ZhihuModule

@MainActor
@Observable
final class ZhihuUnifiedModel {
  /// 路线 A 原生 TabView：每页签独立导航栈。
  var paths: [ShellTab: [UnifiedPost]] = [:]
  var scrollTokens: [ShellTab: Int] = [:]
  /// 首页双态已访问集合（包 B）：首次切到才建实例，之后保活显隐。
  var visitedHomeModes: Set<FeedMode> = [.recommend]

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
}

/// 知乎每页签根（原生 TabView 的一个页签内容）。
struct ZhihuUnifiedTabView: View {
  let controller: ZhihuShellController
  let model: ZhihuUnifiedModel
  let tab: ShellTab
  /// 当前平台+页签是否激活（隐藏变体不报详情状态）。
  var isActive = true
  /// 首页双态（包 B）：推荐 = .home 面，关注 = .following moments 面。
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
                ZhihuFeedListView(
                  surface: mode == .recommend ? .home : .following,
                  scrollToken: model.scrollTokens[.home] ?? 0,
                  isActive: mode == feedMode
                ) { post in model.paths[.home, default: []].appendPush(post) }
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
          ContentUnavailableView {
            Label("消息", systemImage: "bell.slash")
          } description: {
            Text("知乎暂无通知接口，关注的人的新动态暂时无法在这里显示。")
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.top, 52)
        case .search:
          ZhihuSearchUnifiedView(controller: controller) { post in
            model.paths[.search, default: []].appendPush(post)
          }
        case .mine:
          CachedHostedViewController(make: { ZhihuEntry.makeAccountViewController() })
            .padding(.top, 52)
        }
      }
      .background(Color(.systemBackground))
      .toolbar(.hidden, for: .navigationBar)
      .overlay(alignment: .topTrailing) {
        if !(model.paths[tab] ?? []).isEmpty {
          PathFallbackCloseButton {
            if !(model.paths[tab] ?? []).isEmpty {
              model.paths[tab]?.removeLast()
            }
          }
        }
      }
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedZhihuDetailView(post: post) { related in
          model.paths[tab, default: []].appendPush(related)
        }
        .toolbar(.hidden, for: .tabBar)
        .id(post.pushID ?? post.id.key)
      }
    }
    .onAppear {
      if isActive {
        controller.onDetailVisibilityChanged?(!(model.paths[tab] ?? []).isEmpty)
      }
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

// MARK: - 统一 feed 列表（首页 / 发现 / 热榜共用）

@MainActor
@Observable
final class ZhihuFeedModel {
  private(set) var items: [UnifiedPost] = []
  private(set) var error: String?
  private(set) var isLoading = false
  private(set) var hasLoaded = false
  private(set) var hasMore = true
  private var cursor: String?
  private let surface: ZhihuFeedSurface
  private let adapter = ZhihuUnifiedAdapter()
  /// 正在展示启动缓存、尚未网络刷新：滑到底先 refresh 而非拿空 cursor 续拉。
  private var isShowingCache = false
  /// 首页双态走启动缓存且各自分键；热榜/发现照常刷新、不读写缓存。
  private var cacheFeedName: String? {
    switch surface {
    case .home: return "zhihu.home"
    case .following: return "zhihu.following"
    case .discover, .hot: return nil
    }
  }

  init(surface: ZhihuFeedSurface) { self.surface = surface }

  func loadIfNeeded() async {
    guard !hasLoaded else { return }
    // 缓存优先（默认）：先展示上次顶部，不自动刷新；双击 tab/下拉/滑到底才刷。
    if let cacheFeedName, let cached = FeedCache.cachedIfCacheFirst(cacheFeedName) {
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
      let page = try await adapter.feedPage(surface: surface, cursor: nil)
      items = page.items.unifiedFiltered
      cursor = page.nextCursor
      hasMore = page.hasMore
      error = nil
      isShowingCache = false
      if let cacheFeedName { FeedCache.save(cacheFeedName, items) }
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
      let page = try await adapter.feedPage(surface: surface, cursor: cursor)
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

struct ZhihuFeedListView: View {
  let surface: ZhihuFeedSurface
  var scrollToken = 0
  var topPadding: CGFloat = 64
  /// 双态保活时只有当前可见实例响应双击刷新。
  var isActive = true
  let onOpen: (UnifiedPost) -> Void
  @State private var model: ZhihuFeedModel
  @State private var showingVerification = false

  init(
    surface: ZhihuFeedSurface, scrollToken: Int = 0, topPadding: CGFloat = 64,
    isActive: Bool = true,
    onOpen: @escaping (UnifiedPost) -> Void
  ) {
    self.surface = surface
    self.scrollToken = scrollToken
    self.topPadding = topPadding
    self.isActive = isActive
    self.onOpen = onOpen
    _model = State(initialValue: ZhihuFeedModel(surface: surface))
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 12) {
          Color.clear.frame(height: 0).id("zhihu-feed-top")
          if let error = model.error {
            HStack(spacing: 8) {
              Image(systemName: "exclamationmark.triangle")
              Text("知乎加载失败：\(error)").font(.footnote).lineLimit(2)
              Spacer()
              if ZhihuEntry.pendingVerificationURL != nil {
                Button("去验证") { showingVerification = true }
                  .font(.footnote.weight(.semibold))
              }
              Button("重试") { Task { await model.refresh() } }
                .font(.footnote.weight(.semibold))
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
          }
          ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
            if surface == .hot {
              HStack(alignment: .top, spacing: 10) {
                Text("\(index + 1)")
                  .font(.title3.weight(.bold))
                  .foregroundStyle(index < 3 ? .orange : .secondary)
                  .frame(width: 28)
                UnifiedPostCard(post: item, onOpen: { onOpen(item) })
                  .onAppear {
                    if item.id.key == model.items.last?.id.key {
                      Task { await model.loadMore() }
                    }
                  }
              }
            } else {
              UnifiedPostCard(post: item, onOpen: { onOpen(item) })
                .onAppear {
                  if item.id.key == model.items.last?.id.key {
                    Task { await model.loadMore() }
                  }
                }
            }
          }
          if model.isLoading {
            ProgressView().padding(.vertical, 16)
          } else if model.hasLoaded, model.items.isEmpty, model.error == nil {
            ContentUnavailableView(
              "暂无内容", systemImage: "questionmark.bubble",
              description: Text(surface == .following
                ? "关注的人暂无新动态，下拉刷新试试（关注流需登录知乎）"
                : "下拉刷新试试"))
              .padding(.top, 40)
          } else if model.hasLoaded, !model.hasMore, !model.items.isEmpty {
            Text("没有更多了").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, topPadding)
        .padding(.bottom, 96)
      }
            .refreshable { await model.refresh() }
      .task { await model.loadIfNeeded() }
      .onChange(of: scrollToken) { _, _ in
        // 双击首页 tab：滚顶 + 刷新（双态保活只有当前可见实例响应）。
        guard isActive else { return }
        withAnimation { proxy.scrollTo("zhihu-feed-top", anchor: .top) }
        if surface == .home || surface == .following {
          Task { await model.refresh() }
        }
      }
      .sheet(isPresented: $showingVerification, onDismiss: {
        Task { await model.refresh() }
      }) {
        if let controller = ZhihuEntry.makeVerificationViewController() {
          HostedShellViewController(viewController: controller).ignoresSafeArea()
        }
      }
    }
  }
}

// MARK: - 搜索（热榜 / 发现精选 / 搜索三段）

struct ZhihuSearchUnifiedView: View {
  let controller: ZhihuShellController
  let onOpen: (UnifiedPost) -> Void

  private enum Segment: String, CaseIterable, Hashable {
    case hot = "热榜"
    case discover = "发现"
    case search = "搜索"
  }

  @State private var segment: Segment = .hot
  @State private var visited: Set<Segment> = [.hot]
  @State private var query = ""
  @State private var submitted = ""
  @State private var hotWords: [String] = []
  @State private var results: [UnifiedPost] = []
  @State private var people: [ZhihuPersonSummary] = []
  @State private var searchError: String?
  @State private var searching = false
  @State private var searchCursor: String?
  @State private var searchHasMore = false
  @State private var authorRoute: UnifiedAuthorRoute?
  @AppStorage("zhihu.searchHistory") private var historyRaw = ""

  private var history: [String] { historyRaw.split(separator: "\n").map(String.init) }

  var body: some View {
    VStack(spacing: 0) {
      Picker("知乎搜索", selection: $segment) {
        ForEach(Segment.allCases, id: \.self) { segment in
          Text(segment.rawValue).tag(segment)
        }
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, 16)
      .padding(.top, 60)
      .padding(.bottom, 8)

      ZStack {
        if visited.contains(.hot) {
          ZhihuFeedListView(surface: .hot, topPadding: 8, onOpen: onOpen)
            .opacity(segment == .hot ? 1 : 0)
            .allowsHitTesting(segment == .hot)
        }
        if visited.contains(.discover) {
          ZhihuFeedListView(surface: .discover, topPadding: 8, onOpen: onOpen)
            .opacity(segment == .discover ? 1 : 0)
            .allowsHitTesting(segment == .discover)
        }
        if visited.contains(.search) {
          searchContent
            .opacity(segment == .search ? 1 : 0)
            .allowsHitTesting(segment == .search)
        }
      }
    }
    .navigationDestination(item: $authorRoute) { route in
      UnifiedAuthorDestinationView(route: route)
    }
    .onChange(of: segment) { _, newValue in visited.insert(newValue) }
    .onAppear { consumePendingQuery() }
    .onChange(of: controller.pendingSearchQuery) { _, _ in consumePendingQuery() }
    .task {
      if hotWords.isEmpty {
        hotWords = (try? await ZhihuEntry.hotSearchWords()) ?? []
      }
    }
  }

  private func consumePendingQuery() {
    guard let pending = controller.pendingSearchQuery, !pending.isEmpty else { return }
    controller.pendingSearchQuery = nil
    segment = .search
    visited.insert(.search)
    search(pending)
  }

  private var searchContent: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索知乎内容", text: $query)
          .submitLabel(.search)
          .onSubmit { search(query) }
        if !query.isEmpty {
          Button {
            query = ""
            submitted = ""
            results = []
            people = []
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
            if !hotWords.isEmpty {
              Text("知乎热搜").font(.headline).padding(.top, 8)
              ForEach(Array(hotWords.enumerated()), id: \.offset) { index, word in
                Button { search(word) } label: {
                  HStack(spacing: 12) {
                    Text("\(index + 1)")
                      .font(.subheadline.weight(.semibold))
                      .foregroundStyle(index < 3 ? .orange : .secondary)
                      .frame(width: 24, alignment: .trailing)
                    Text(word).foregroundStyle(.primary).lineLimit(1)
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
            ForEach(people) { person in
              Button {
                authorRoute = UnifiedAuthorRoute(
                  platform: .zhihu, authorID: person.profileKey ?? person.id,
                  name: person.name, handle: person.headline.isEmpty ? nil : person.headline,
                  avatarURL: person.avatarURL)
              } label: {
              HStack(spacing: 12) {
                CachedRemoteImage(url: person.avatarURL) { image in
                  image.resizable().scaledToFill()
                } placeholder: {
                  Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
                }
                .frame(width: 44, height: 44)
                .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                  Text(person.name).font(.headline).lineLimit(1)
                  if !person.headline.isEmpty {
                    Text(person.headline).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                  }
                }
                Spacer()
                Text("用户").font(.caption2).foregroundStyle(.secondary)
              }
              .padding(12)
              .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
              }
              .buttonStyle(.plain)
            }
            ForEach(results) { item in
              UnifiedPostCard(post: item, onOpen: { onOpen(item) })
                .onAppear {
                  if item.id.key == results.last?.id.key, searchHasMore {
                    Task { await loadMoreSearch() }
                  }
                }
            }
            if searching {
              ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
            } else if results.isEmpty, people.isEmpty, searchError == nil {
              ContentUnavailableView(
                "没有找到相关内容", systemImage: "magnifyingglass")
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
      let page = try await ZhihuUnifiedAdapter().searchPage(query: submitted, cursor: cursor)
      if cursor == nil {
        results = page.items
        people = page.people
      } else {
        var seen = Set(results.map(\.id.key))
        results += page.items.filter { seen.insert($0.id.key).inserted }
        people += page.people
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

// MARK: - 统一详情（回答 / 文章 / 想法 / 问题）

struct UnifiedZhihuDetailView: View {
  let post: UnifiedPost
  var onClose: (() -> Void)?
  /// 全屏 cover 根详情无栈可 pop 时补自绘关闭钮；push 详情
  /// 用系统 back button 保 pop 手势（见 UnifiedDetailChrome）。
  var showsCustomBack = false
  let onOpenRelated: (UnifiedPost) -> Void

  @State private var detail: UnifiedPost?
  @State private var related: [UnifiedPost] = []
  @State private var raw: ZhihuDetailItem?
  @State private var loadError: String?
  @State private var voteState = 0
  @State private var voteupCount = 0
  @State private var actionError: String?
  @State private var comments: [UnifiedComment] = []
  @State private var commentsCursor: String?
  @State private var commentsHasMore = false
  @State private var commentsLoaded = false
  @State private var commentsError: String?
  @State private var composerText = ""
  @State private var replyTarget: UnifiedComment?
  @State private var showingComposer = false
  @State private var collected = false
  @State private var showingFavorites = false
  @State private var expandedChildren: Set<String> = []
  @State private var topicRoute: UnifiedTopicRoute?
  @State private var authorRoute: UnifiedAuthorRoute?
  @Environment(\.dismiss) private var dismiss

  private var fontSize: Double { ZhihuEntry.settingsSnapshot().fontSize }

  /// 右胶囊：真话题（问题详情 topics）优先；回答无话题时显示问题
  /// 标题、点进问题详情（不冒充话题）；文章/想法无话题无问题则不显示。
  private var rightCapsuleTitle: String? {
    if let topic = raw?.topics.first, !topic.isEmpty { return topic }
    if raw?.questionID != nil {
      let title = (detail ?? post).title
      return title?.isEmpty == false ? title : nil
    }
    return nil
  }

  var body: some View {
    ScrollViewReader { proxy in
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if let detail {
          if let title = detail.title, !title.isEmpty {
            Text(title).font(.title3.weight(.bold))
          }
          ForEach(Array(paragraphs(detail.body.plainText).enumerated()), id: \.offset) { _, paragraph in
            UnifiedRichTextView(
              parsing: paragraph,
              onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
              onMention: { authorRoute = .mention(platform: .zhihu, name: $0) })
              .font(.system(size: fontSize))
              .lineSpacing(6)
              .textSelection(.enabled)
          }
          ForEach(detail.media) { media in
            CachedRemoteImage(url: media.displayURL) { image in
              image.resizable().scaledToFit()
            } placeholder: {
              Color(.tertiarySystemFill).aspectRatio(16.0 / 9.0, contentMode: .fit)
            }
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12))
          }
          countsBar(detail)
          if !related.isEmpty {
            Text("全部回答").font(.headline).padding(.top, 8)
            ForEach(related) { item in
              UnifiedPostCard(
                post: item, onOpen: { onOpenRelated(item) },
                onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
                onMention: { authorRoute = .mention(platform: .zhihu, name: $0) })
            }
          }
          commentsSection.id("comments")
        } else if let loadError {
          ContentUnavailableView {
            Label("加载失败", systemImage: "exclamationmark.triangle")
          } description: {
            Text(loadError)
          } actions: {
            Button("重试") { Task { await load() } }
          }
          .padding(.top, 80)
        } else {
          // 先用列表卡片数据占位，详情到达后替换正文。
          UnifiedPostCard(post: post)
          ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 12)
      .padding(.bottom, 40)
    }
    .background(Color(.systemBackground))
    .unifiedDetailTopBar(
      author: (detail ?? post).author, platformLabel: "知乎",
      rightTitle: rightCapsuleTitle,
      rightTopics: raw?.topics ?? [],
      showsCustomBack: showsCustomBack,
      onBack: { if let onClose { onClose() } else { dismiss() } },
      onAuthor: { openAuthor() },
        onRight: { name in
          if raw?.topics.contains(name) == true {
            topicRoute = UnifiedTopicRoute(name: name, scope: .combined)
          } else if let questionID = raw?.questionID {
            // 问题标题不是话题：点进问题详情（相关回答在该页）。
            onOpenRelated(UnifiedPost(
              id: UnifiedPostID(platform: .zhihu, rawID: "question:\(questionID)"),
              author: (detail ?? post).author,
              title: (detail ?? post).title,
              body: RichText(plain: "")))
          }
        })
    .safeAreaInset(edge: .bottom) {
      UnifiedDetailBottomBar(
        commentCount: detail?.counts.comments ?? comments.count,
        likeCount: voteupCount, liked: voteState == 1,
        commentEnabled: raw?.isLoggedIn == true,
        onComment: { replyTarget = nil; showingComposer = true },
        onLike: { Task { await setVote(voteState == 1 ? 0 : 1) } },
        onShowComments: { withAnimation { proxy.scrollTo("comments", anchor: .top) } },
        collected: collected,
        onCollect: {
          if raw?.isLoggedIn == true {
            showingFavorites = true
          } else {
            actionError = "登录知乎后可收藏"
          }
        })
    }
    }
    .task { await load() }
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
            replyTarget.map { "回复 \($0.author.name)" } ?? "友善评论，理性发言",
            text: $composerText, axis: .vertical)
            .lineLimit(6...12)
        }
        .navigationTitle(replyTarget == nil ? "写评论" : "回复")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { showingComposer = false }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("发送") { Task { await sendComment() } }
              .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
    .sheet(isPresented: $showingFavorites) {
      ZhihuFavoritesSheet(postID: post.id.rawID) { isCollected in
        collected = isCollected
      }
      .presentationDetents([.medium, .large])
    }
  }

  private func openAuthor() {
    let author = (detail ?? post).author
    if !author.id.isEmpty, author.id != "0" {
      authorRoute = UnifiedAuthorRoute(platform: .zhihu, author: author)
    } else if !author.name.isEmpty, author.name != "知乎用户" {
      authorRoute = .mention(platform: .zhihu, name: author.name)
    } else {
      actionError = "该作者为匿名用户，没有可打开的主页"
    }
  }

  private func paragraphs(_ text: String) -> [String] {
    text.components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  private func detailHeader(_ detail: UnifiedPost) -> some View {
    HStack(spacing: 10) {
      CachedRemoteImage(url: detail.author.avatarURL) { image in
        image.resizable().scaledToFill()
      } placeholder: {
        Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
      }
      .frame(width: 40, height: 40)
      .clipShape(Circle())
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 4) {
          Text(detail.author.name).font(.subheadline.weight(.semibold)).lineLimit(1)
          if let badge = detail.author.badgeText, !badge.isEmpty {
            Text(badge).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        HStack(spacing: 6) {
          if let date = detail.createdAt { Text(date, style: .relative) }
          if let handle = detail.author.handle, !handle.isEmpty {
            Text(handle).lineLimit(1)
          }
          if let kind = detail.kindLabel { Text(kind) }
        }
        .font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      Text("知乎")
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Color.cyan.opacity(0.14), in: Capsule())
        .foregroundStyle(.cyan)
    }
  }

  private func countsBar(_ detail: UnifiedPost) -> some View {
    HStack(spacing: 20) {
      if detail.counts.upvotes != nil {
        Button {
          Task { await setVote(voteState == 1 ? 0 : 1) }
        } label: {
          Label(
            UnifiedPostCard.format(voteupCount),
            systemImage: voteState == 1 ? "arrowtriangle.up.fill" : "arrowtriangle.up")
        }
        .foregroundStyle(voteState == 1 ? Color.accentColor : .primary)
        Button {
          Task { await setVote(voteState == -1 ? 0 : -1) }
        } label: {
          Image(systemName: voteState == -1 ? "arrowtriangle.down.fill" : "arrowtriangle.down")
        }
        .foregroundStyle(voteState == -1 ? Color.accentColor : .primary)
      }
      if let answers = detail.counts.answers {
        Label(UnifiedPostCard.format(answers), systemImage: "text.bubble")
      }
      if let followers = detail.counts.followers {
        Label(UnifiedPostCard.format(followers), systemImage: "person.2")
      }
      Spacer()
      Text("评论按热度").font(.caption)
    }
    .font(.subheadline)
    .foregroundStyle(.secondary)
    .padding(.vertical, 4)
  }

  // MARK: 评论区

  private var commentsSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Divider()
      Text("评论").font(.headline)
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
          isLoggedIn: raw?.isLoggedIn == true,
          expanded: expandedChildren.contains(comment.id.rawID),
          onLike: { target in Task { await toggleCommentLike(target) } },
          onReply: { target in
            replyTarget = target
            showingComposer = true
          },
          onExpand: { target in Task { await expandChildren(target) } },
          onAuthor: { target in
            if !target.author.id.isEmpty, target.author.id != "0" {
              authorRoute = UnifiedAuthorRoute(platform: .zhihu, author: target.author)
            } else {
              actionError = "该作者为匿名用户，没有可打开的主页"
            }
          },
          onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
          onMention: { authorRoute = .mention(platform: .zhihu, name: $0) })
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
  }

  // MARK: 动作

  private func load() async {
    guard detail == nil else { return }
    do {
      let result = try await ZhihuUnifiedAdapter().detail(id: post.id.rawID)
      detail = result.post
      collected = result.post.viewerState.isCollected
      related = result.related
      raw = result.raw
      voteState = result.post.viewerState.vote
      voteupCount = result.post.counts.upvotes ?? 0
      loadError = nil
      await loadComments(reset: true)
    } catch {
      loadError = error.localizedDescription
    }
  }

  private func loadComments(reset: Bool) async {
    do {
      let page = try await ZhihuUnifiedAdapter().commentsPage(
        id: post.id.rawID, cursor: reset ? nil : commentsCursor)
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
      let children = try await ZhihuUnifiedAdapter().childComments(commentID: comment.id.rawID)
      if let index = comments.firstIndex(where: { $0.id == comment.id }) {
        comments[index].children = children.map(UnifiedCommentBox.init)
      }
    } catch {
      actionError = error.localizedDescription
    }
  }

  private func setVote(_ state: Int) async {
    guard raw?.isLoggedIn == true else {
      actionError = "请先登录"
      return
    }
    let previousState = voteState
    let previousCount = voteupCount
    voteState = state
    voteupCount += (state == 1 ? 1 : 0) - (previousState == 1 ? 1 : 0)
    do {
      if let count = try await ZhihuEntry.vote(id: post.id.rawID, state: state) {
        voteupCount = count
      }
    } catch {
      voteState = previousState
      voteupCount = previousCount
      actionError = error.localizedDescription
    }
  }

  private func toggleCommentLike(_ comment: UnifiedComment) async {
    guard raw?.isLoggedIn == true else {
      actionError = "请先登录"
      return
    }
    let liked = !comment.isLiked
    updateComment(comment.id) {
      $0.isLiked = liked
      $0.likeCount = max(0, ($0.likeCount ?? 0) + (liked ? 1 : -1))
    }
    do {
      try await ZhihuEntry.likeComment(commentID: comment.id.rawID, like: liked)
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

  private func sendComment() async {
    let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    do {
      if let created = try await ZhihuEntry.postComment(
        id: post.id.rawID, text: text, replyToCommentID: replyTarget?.id.rawID)
      {
        let unified = ZhihuUnifiedAdapter.comment(from: created)
        if let replyTarget,
          let index = comments.firstIndex(where: { $0.id == replyTarget.id })
        {
          comments[index].children.append(UnifiedCommentBox(unified))
        } else {
          comments.insert(unified, at: 0)
        }
      }
      composerText = ""
      replyTarget = nil
      showingComposer = false
    } catch {
      actionError = error.localizedDescription
    }
  }
}

/// 聚合页打开知乎详情：独立导航栈宿主，关闭返回聚合原位置；
/// 与知乎独立页同一统一详情，转场与贴吧/微博聚合详情一致（全屏 cover）。
struct ZhihuAggregateDetailCover: View {
  let post: UnifiedPost
  let onClose: @MainActor () -> Void
  @State private var path: [UnifiedPost] = []

  var body: some View {
    NavigationStack(path: $path) {
      UnifiedZhihuDetailView(post: post, onClose: onClose, showsCustomBack: true) { related in
        path.appendPush(related)
      }
      .edgeSwipeBack(enabled: path.isEmpty) { onClose() }
      .navigationDestination(for: UnifiedPost.self) { related in
        UnifiedZhihuDetailView(post: related) { next in
          path.appendPush(next)
        }
      }
    }
  }
}

// MARK: - 统一评论行（楼中楼递归）

struct UnifiedCommentRow: View {
  let comment: UnifiedComment
  let isChild: Bool
  let isLoggedIn: Bool
  let expanded: Bool
  let onLike: (UnifiedComment) -> Void
  let onReply: (UnifiedComment) -> Void
  let onExpand: (UnifiedComment) -> Void
  /// 点评论作者头像/名字进主页；正文话题/@可点（第二包 C 组）。
  var onAuthor: ((UnifiedComment) -> Void)? = nil
  var onTopic: ((String) -> Void)? = nil
  var onMention: ((String) -> Void)? = nil

  var body: some View {
  VStack(alignment: .leading, spacing: 6) {
    HStack(spacing: 8) {
      Button { onAuthor?(comment) } label: {
        CachedRemoteImage(url: comment.author.avatarURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
        }
        .frame(width: isChild ? 24 : 30, height: isChild ? 24 : 30)
        .clipShape(Circle())
      }
      .buttonStyle(.plain)
      .disabled(onAuthor == nil)
      .accessibilityLabel("\(comment.author.name)主页")
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 4) {
          Button { onAuthor?(comment) } label: {
            Text(comment.author.name).font(.subheadline.weight(.semibold)).lineLimit(1)
          }
          .buttonStyle(.plain)
          .disabled(onAuthor == nil)
          .foregroundStyle(.primary)
          if let tag = comment.author.handle, !tag.isEmpty {
            Text(tag).font(.caption2).foregroundStyle(.secondary)
          }
          if let replyTo = comment.replyToAuthorName, !replyTo.isEmpty {
            Text("回复 \(replyTo)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        if let date = comment.createdAt {
          Text(date, style: .relative).font(.caption2).foregroundStyle(.secondary)
        }
      }
      Spacer()
      Button {
        onLike(comment)
      } label: {
        Label(
          UnifiedPostCard.format(comment.likeCount ?? 0),
          systemImage: comment.isLiked ? "heart.fill" : "heart")
          .font(.caption)
      }
      .foregroundStyle(comment.isLiked ? .red : .secondary)
    }
    if !comment.body.isEmpty {
      UnifiedRichTextView(rich: comment.body, onTopic: onTopic, onMention: onMention)
        .font(.body).textSelection(.enabled)
    }
    ForEach(comment.media) { media in
      CachedRemoteImage(url: media.displayURL) { image in
        image.resizable().scaledToFit()
      } placeholder: {
        Color(.tertiarySystemFill).frame(height: 120)
      }
      .frame(maxWidth: 220, alignment: .leading)
      .clipShape(RoundedRectangle(cornerRadius: 10))
    }
    HStack(spacing: 16) {
      if isLoggedIn {
        Button("回复") { onReply(comment) }
          .font(.caption)
      }
      if !isChild, comment.childCount > comment.children.count,
        !expanded
      {
        Button("展开 \(comment.childCount) 条回复") {
          onExpand(comment)
        }
        .font(.caption)
      }
    }
    if !comment.children.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(comment.children.map(\.comment)) { child in
          UnifiedCommentRow(
              comment: child, isChild: true, isLoggedIn: isLoggedIn,
              expanded: true, onLike: onLike, onReply: onReply, onExpand: onExpand,
              onAuthor: onAuthor, onTopic: onTopic, onMention: onMention)
        }
      }
      .padding(.leading, 18)
      .padding(.vertical, 8)
      .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }
  }
  .padding(.vertical, 4)
}
}

/// 知乎收藏夹面板（第 7 步：收藏星接真接口）。
/// 点收藏夹行切换收藏/取消；可新建收藏夹（私密）。
struct ZhihuFavoritesSheet: View {
  let postID: String
  let onChange: (Bool) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var folders: [ZhihuFavoriteFolder] = []
  @State private var loaded = false
  @State private var error: String?
  @State private var newTitle = ""
  @State private var busyFolderID: String?

  var body: some View {
    NavigationStack {
      List {
        if let error {
          Text(error).font(.footnote).foregroundStyle(.secondary)
        }
        if loaded, folders.isEmpty, error == nil {
          Text("暂无收藏夹，在下方新建一个").font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(folders) { folder in
          Button { Task { await toggle(folder) } } label: {
            HStack(spacing: 12) {
              Image(systemName: folder.isFavorited ? "star.fill" : "star")
                .foregroundStyle(folder.isFavorited ? .orange : .secondary)
              VStack(alignment: .leading, spacing: 2) {
                Text(folder.title).foregroundStyle(.primary)
                Text("\(folder.itemCount) 条 · \(folder.isPublic ? "公开" : "私密")")
                  .font(.footnote).foregroundStyle(.secondary)
              }
              Spacer()
              if busyFolderID == folder.id { ProgressView() }
            }
          }
          .disabled(busyFolderID != nil)
        }
        Section("新建收藏夹") {
          HStack {
            TextField("名称", text: $newTitle)
            Button("创建") { Task { await create() } }
              .disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
          }
        }
      }
      .navigationTitle("收藏到")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
        }
      }
      .task { await reload() }
    }
  }

  private func reload() async {
    do {
      folders = try await ZhihuEntry.favoriteFolders(id: postID)
      error = nil
      onChange(folders.contains(where: \.isFavorited))
    } catch {
      self.error = error.localizedDescription
    }
    loaded = true
  }

  private func toggle(_ folder: ZhihuFavoriteFolder) async {
    busyFolderID = folder.id
    defer { busyFolderID = nil }
    do {
      try await ZhihuEntry.setFavorite(
        id: postID, folderID: folder.id, add: !folder.isFavorited)
      await reload()
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func create() async {
    do {
      try await ZhihuEntry.createFavoriteFolder(
        title: newTitle.trimmingCharacters(in: .whitespaces))
      newTitle = ""
      await reload()
    } catch {
      self.error = error.localizedDescription
    }
  }
}
