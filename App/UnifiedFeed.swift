// 统一信息流（统一化合并）：Feed 模型与列表容器只保留一套。
// 此前聚合/微博/知乎/X/贴吧五份 FeedModel + 五份列表视图逐字同构
// （缓存优先、刷新、分页去重、错误占位各写一遍），现合并为
// UnifiedFeedModel（数据源以 fetch 闭包注入，聚合多源由状态化
// fetcher 在闭包内维护各平台游标）+ UnifiedFeedListView
// （平台差异只剩标题/空态/页眉/附加动作参数）。
import SwiftUI


/// 任务取消判定一份：切页/刷新顶掉旧请求产生的取消不是失败，
/// 不显「加载失败：已取消」横幅（知乎真机反馈 2026-12-23）。
func isCancellationError(_ error: Error) -> Bool {
  if error is CancellationError { return true }
  if let urlError = error as? URLError, urlError.code == .cancelled { return true }
  let ns = error as NSError
  return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
}

/// 一次拉取的结果：页面 + 各平台错误（单源恒空，聚合多源用）。
struct UnifiedFeedFetchResult {
  var page: UnifiedPage
  var errors: [UnifiedPlatform: String] = [:]
  /// 全失败时为 true：模型保留旧内容不被空结果清屏（聚合语义）。
  var allFailed = false
}

@MainActor
@Observable
final class UnifiedFeedModel {
  private(set) var items: [UnifiedPost] = []
  private(set) var error: String?
  private(set) var errors: [UnifiedPlatform: String] = [:]
  private(set) var isLoading = false
  private(set) var hasLoaded = false
  private(set) var hasMore = true

  private var cursor: String?
  /// 正在展示启动缓存、尚未网络刷新：滑到底先 refresh 而非拿空 cursor 续拉。
  private var isShowingCache = false
  private let cacheName: String?
  private let fallbackCacheName: String?
  private let fetch: (String?) async throws -> UnifiedFeedFetchResult
  /// 聚合混排需要按时间重排去重；单源保持接口顺序只去重追加。
  private let sortsByTime: Bool
  private var seq = 0

  init(
    cacheName: String? = nil,
    fallbackCacheName: String? = nil,
    sortsByTime: Bool = false,
    fetch: @escaping (String?) async throws -> UnifiedFeedFetchResult
  ) {
    self.cacheName = cacheName
    self.fallbackCacheName = fallbackCacheName
    self.sortsByTime = sortsByTime
    self.fetch = fetch
  }

  var canLoadMore: Bool { hasMore }

  func loadIfNeeded() async {
    guard !hasLoaded else { return }
    // 缓存优先（默认）：先展示上次顶部，不自动刷新；
    // 双击 tab/下拉/滑到底才刷。hasMore 先置 true，免得缓存态
    // 误显「没有更多了」，loadMore 会拦截转 refresh。
    if let cacheName {
      let cached = FeedCache.cachedIfCacheFirst(cacheName)
        ?? fallbackCacheName.flatMap { FeedCache.cachedIfCacheFirst($0) }
      if let cached {
        items = cached.unifiedFiltered
        hasMore = true
        hasLoaded = true
        isShowingCache = true
        return
      }
    }
    await refresh()
  }

  func refresh() async {
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false; hasLoaded = true }
    do {
      let result = try await fetch(nil)
      errors = result.errors
      // 全失败且已有内容（缓存或上次结果）时保留展示，不清屏。
      if !(result.allFailed && !items.isEmpty) {
        items = normalize(result.page.items).unifiedFiltered
        cursor = result.page.nextCursor
        hasMore = result.page.hasMore
        error = nil
        if !result.page.items.isEmpty {
          isShowingCache = false
          if let cacheName { FeedCache.save(cacheName, items) }
        }
      }
    } catch {
      if !isCancellationError(error) {
        self.error = error.localizedDescription
      }
    }
  }

  func loadMore() async {
    guard !isLoading, hasMore, hasLoaded else { return }
    // 缓存态没有有效 cursor，滑到底转为刷新拿最新首屏（之后可正常分页）。
    if isShowingCache { await refresh(); return }
    isLoading = true
    defer { isLoading = false }
    do {
      let result = try await fetch(cursor)
      errors.merge(result.errors) { _, new in new }
      var seen = Set(items.map(\.id.key))
      let fresh = result.page.items.filter { seen.insert($0.id.key).inserted }
      items = normalize(items + fresh).unifiedFiltered
      cursor = result.page.nextCursor
      hasMore = result.page.hasMore
      error = nil
    } catch {
      if !isCancellationError(error) {
        self.error = error.localizedDescription
        hasMore = false
      }
    }
  }

  /// 聚合单平台重试：清该平台错误后按有无内容决定续拉或刷新。
  func retry(_ platform: UnifiedPlatform) async {
    errors[platform] = nil
    hasMore = true
    if items.contains(where: { $0.id.platform == platform }) {
      await loadMore()
    } else {
      await refresh()
    }
  }

  private func normalize(_ all: [UnifiedPost]) -> [UnifiedPost] {
    guard sortsByTime else { return all }
    return UnifiedPost.mergedByTime(all, seq: &seq)
  }
}

extension UnifiedPost {
  /// 多源混排一份逻辑：去重 + 时间倒序（无时间沉底按到达序 seq）。
  /// 聚合/话题/搜索共用，不再各写一遍排序。
  static func mergedByTime(_ all: [UnifiedPost], seq: inout Int) -> [UnifiedPost] {
    var seen = Set<String>()
    var deduped = all.filter { seen.insert($0.id.key).inserted }
    for index in deduped.indices where deduped[index].seq == 0 {
      seq += 1
      deduped[index].seq = seq
    }
    return deduped.sorted {
      switch ($0.createdAt, $1.createdAt) {
      case let (a?, b?): return a > b
      case (_?, nil): return true
      case (nil, _?): return false
      case (nil, nil): return $0.seq < $1.seq
      }
    }
  }
}

/// 多源并行状态机一份（聚合/话题共用）：各源独立 cursor/hasMore/
/// error/loading，逐个落结果，单源失败不拖住其余混排，横幅可
/// 单独重试；刷新失败保留该源旧结果，重试成功整源替换。
@MainActor
@Observable
final class MultiSourceFeedModel {
  struct SourceState {
    var cursor: String?
    var hasMore = true
    var isLoading = false
    var error: String?
    var hasSucceeded = false
    var needsReplace = false
    var requestID = 0
  }

  let platforms: [UnifiedPlatform]
  private let fetchPage:
    @Sendable (UnifiedPlatform, String?) async throws -> UnifiedPage
  private(set) var posts: [UnifiedPost] = []
  private(set) var states: [UnifiedPlatform: SourceState] = [:]
  private var hasStarted = false
  private var seq = 0

  init(
    platforms: [UnifiedPlatform],
    fetchPage: @escaping @Sendable (UnifiedPlatform, String?) async throws
      -> UnifiedPage
  ) {
    self.platforms = platforms
    self.fetchPage = fetchPage
    for platform in platforms { states[platform] = SourceState() }
  }

  var anyLoading: Bool { platforms.contains { states[$0]?.isLoading == true } }
  var canLoadMore: Bool { platforms.contains { states[$0]?.hasMore == true } }
  var errorPlatforms: [UnifiedPlatform] {
    platforms.filter { states[$0]?.error != nil }
  }
  var errors: [UnifiedPlatform: String] {
    Dictionary(
      uniqueKeysWithValues: errorPlatforms.compactMap { platform in
        states[platform]?.error.map { (platform, $0) }
      })
  }
  var allFailed: Bool {
    !platforms.isEmpty
      && platforms.allSatisfy {
        states[$0]?.error != nil && states[$0]?.hasSucceeded != true
      }
  }
  var anySucceeded: Bool { platforms.contains { states[$0]?.hasSucceeded == true } }

  func loadIfNeeded() async {
    guard !hasStarted else { return }
    hasStarted = true
    await run(platforms)
  }

  func refresh() async {
    guard !anyLoading else { return }
    hasStarted = true
    for platform in platforms {
      states[platform]?.cursor = nil
      states[platform]?.needsReplace = true
    }
    await run(platforms)
  }

  func loadMore() async {
    let targets = platforms.filter {
      states[$0]?.hasMore == true && states[$0]?.isLoading != true
    }
    guard !targets.isEmpty else { return }
    await run(targets)
  }

  func retry(_ platform: UnifiedPlatform) async {
    guard states[platform]?.isLoading != true else { return }
    await run([platform])
  }

  private func run(_ targets: [UnifiedPlatform]) async {
    var jobs: [(platform: UnifiedPlatform, cursor: String?, requestID: Int)] = []
    for platform in targets {
      guard var state = states[platform], !state.isLoading else { continue }
      state.isLoading = true
      state.requestID += 1
      states[platform] = state
      jobs.append((platform, state.cursor, state.requestID))
    }
    guard !jobs.isEmpty else { return }
    let fetchPage = self.fetchPage
    await withTaskGroup(
      of: (UnifiedPlatform, Int, Result<UnifiedPage, Error>).self
    ) { group in
      for job in jobs {
        group.addTask {
          do {
            let page = try await fetchPage(job.platform, job.cursor)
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
    platform: UnifiedPlatform, requestID: Int,
    result: Result<UnifiedPage, Error>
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
      var collected = posts
      if replace {
        collected.removeAll { $0.id.platform == platform }
      }
      collected += page.items.unifiedFiltered
      posts = UnifiedPost.mergedByTime(collected, seq: &seq)
    case .failure(let error):
      // 取消不算该源失败，不显横幅、不清旧结果。
      state.error = isCancellationError(error) ? nil : error.localizedDescription
      states[platform] = state
    }
  }
}

/// 聚合多源 fetcher：MultiSourceFeedModel 的薄适配，喂给
/// UnifiedFeedModel（缓存/列表容器共用）；refresh 重置各源，
/// loadMore 只续拉仍有更多页的源，返回全量混排由模型去重排序。
@MainActor
final class AggregateFeedFetcher {
  private let multi: MultiSourceFeedModel

  init(mode: FeedMode) {
    let adapters = UnifiedAdapters.aggregate(mode: mode)
    let byPlatform = Dictionary(
      uniqueKeysWithValues: adapters.map { ($0.platform, $0) })
    multi = MultiSourceFeedModel(
      platforms: adapters.map(\.platform)
    ) { platform, cursor in
      guard let adapter = byPlatform[platform] else {
        throw UnifiedAdapterError.notYetIntegrated(platform)
      }
      return try await adapter.page(cursor: cursor)
    }
  }

  func fetch(cursor: String?) async throws -> UnifiedFeedFetchResult {
    if cursor == nil {
      await multi.refresh()
    } else {
      await multi.loadMore()
    }
    return UnifiedFeedFetchResult(
      page: UnifiedPage(
        items: multi.posts,
        nextCursor: multi.canLoadMore ? "more" : nil,
        hasMore: multi.canLoadMore),
      errors: multi.errors,
      allFailed: multi.allFailed)
  }
}

// MARK: - 统一列表容器

/// 列表渲染核心一份：错误条/卡片流/分页触发/空态/没有更多了。
/// 首页流（UnifiedFeedListView 模型包装）/作者页/话题页/搜索结果/
/// 发现段全部走这里，状态机各自持有、渲染不再各写一遍。
struct UnifiedPostListView<Header: View, ErrorAccessory: View>: View {
  let items: [UnifiedPost]
  var isLoading = false
  var hasLoaded = true
  var hasMore = false
  var error: String? = nil
  var errors: [UnifiedPlatform: String] = [:]
  let topID: String
  var topPadding: CGFloat = 64
  var bottomPadding: CGFloat = 96
  var errorTitle: String?
  var emptyTitle = "暂无内容"
  var emptyIcon = "square.stack.3d.up"
  var emptyDescription = "下拉刷新试试"
  var showsEmptyState = true
  /// 知乎热榜名次序号形态。
  var ranked = false
  /// 分页形态：末行自动触发 / 底部按钮（话题页）。
  var loadMoreByButton = false
  let onOpen: (UnifiedPost) -> Void
  var onLoadMore: () -> Void = {}
  var onRetry: () -> Void = {}
  var onRetryPlatform: (UnifiedPlatform) -> Void = { _ in }
  var refresh: (() async -> Void)? = nil
  var loadIfNeeded: (() async -> Void)? = nil
  var scrollToken = 0
  var isActive = true
  var onTopic: ((String) -> Void)? = nil
  var onMention: ((String) -> Void)? = nil
  @ViewBuilder var header: () -> Header
  @ViewBuilder var errorAccessory: () -> ErrorAccessory

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          Color.clear.frame(height: 0).id(topID)
          header()
          if let errorTitle, let error {
            InlineErrorBar(message: "\(errorTitle)：\(error)", onRetry: onRetry) {
              errorAccessory()
            }
          }
          ForEach(errors.sorted(by: { $0.key.rawValue < $1.key.rawValue }),
                  id: \.key) { platform, message in
            InlineErrorBar(message: "\(platform.rawValue)加载失败：\(message)") {
              onRetryPlatform(platform)
            }
          }
          if ranked {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
              HStack(alignment: .top, spacing: 10) {
                Text("\(index + 1)")
                  .font(.title3.weight(.bold))
                  .foregroundStyle(index < 3 ? .orange : .secondary)
                  .frame(width: 28)
                card(item)
              }
            }
          } else {
            // 非排名流不 enumerated 重建数组，滑动中少一轮分配/重排。
            ForEach(items) { item in
              card(item)
            }
          }
          footer
        }
        .padding(.horizontal, 16)
        .padding(.top, topPadding)
        .padding(.bottom, bottomPadding)
      }
      .background(Color(.systemBackground))
      .refreshable {
        if let refresh { await refresh() }
      }
      .task {
        if let loadIfNeeded { await loadIfNeeded() }
      }
      .onChange(of: scrollToken) { _, _ in
        guard isActive, let refresh else { return }
        withAnimation { proxy.scrollTo(topID, anchor: .top) }
        Task { await refresh() }
      }
    }
  }

  @ViewBuilder
  private var footer: some View {
    if isLoading {
      ProgressView().padding(.vertical, 16)
    } else if showsEmptyState, hasLoaded, items.isEmpty, error == nil {
      ContentUnavailableView(
        emptyTitle, systemImage: emptyIcon,
        description: Text(emptyDescription))
        .padding(.top, 40)
    } else if loadMoreByButton, hasMore, !items.isEmpty {
      Button(action: onLoadMore) {
        Text("加载更多")
          .font(.subheadline.weight(.semibold))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 12)
          .background(Color(.secondarySystemBackground), in: Capsule())
      }
      .buttonStyle(.plain)
      .padding(.vertical, 4)
    } else if hasLoaded, !hasMore, !items.isEmpty {
      Text("没有更多了").font(.footnote).foregroundStyle(.secondary)
        .padding(.vertical, 12)
    }
  }

  private func card(_ item: UnifiedPost) -> some View {
    UnifiedPostCard(
      post: item, onOpen: { onOpen(item) },
      onTopic: onTopic, onMention: onMention)
      .onAppear {
        if !loadMoreByButton, item.id.key == items.last?.id.key {
          onLoadMore()
        }
      }
  }
}

extension UnifiedPostListView where Header == EmptyView, ErrorAccessory == EmptyView {
  init(
    items: [UnifiedPost], isLoading: Bool = false, hasLoaded: Bool = true,
    hasMore: Bool = false, error: String? = nil,
    errors: [UnifiedPlatform: String] = [:],
    topID: String, topPadding: CGFloat = 64, bottomPadding: CGFloat = 96,
    errorTitle: String? = nil, emptyTitle: String = "暂无内容",
    emptyIcon: String = "square.stack.3d.up",
    emptyDescription: String = "下拉刷新试试",
    showsEmptyState: Bool = true, ranked: Bool = false,
    loadMoreByButton: Bool = false,
    onOpen: @escaping (UnifiedPost) -> Void,
    onLoadMore: @escaping () -> Void = {},
    onRetry: @escaping () -> Void = {},
    onRetryPlatform: @escaping (UnifiedPlatform) -> Void = { _ in },
    refresh: (() async -> Void)? = nil,
    loadIfNeeded: (() async -> Void)? = nil,
    scrollToken: Int = 0, isActive: Bool = true,
    onTopic: ((String) -> Void)? = nil,
    onMention: ((String) -> Void)? = nil
  ) {
    self.items = items
    self.isLoading = isLoading
    self.hasLoaded = hasLoaded
    self.hasMore = hasMore
    self.error = error
    self.errors = errors
    self.topID = topID
    self.topPadding = topPadding
    self.bottomPadding = bottomPadding
    self.errorTitle = errorTitle
    self.emptyTitle = emptyTitle
    self.emptyIcon = emptyIcon
    self.emptyDescription = emptyDescription
    self.showsEmptyState = showsEmptyState
    self.ranked = ranked
    self.loadMoreByButton = loadMoreByButton
    self.onOpen = onOpen
    self.onLoadMore = onLoadMore
    self.onRetry = onRetry
    self.onRetryPlatform = onRetryPlatform
    self.refresh = refresh
    self.loadIfNeeded = loadIfNeeded
    self.scrollToken = scrollToken
    self.isActive = isActive
    self.onTopic = onTopic
    self.onMention = onMention
    self.header = { EmptyView() }
    self.errorAccessory = { EmptyView() }
  }
}

/// 首页流列表：UnifiedFeedModel 的薄包装，渲染走统一核心。
struct UnifiedFeedListView<Header: View, ErrorAccessory: View>: View {
  let model: UnifiedFeedModel
  let topID: String
  var topPadding: CGFloat = 64
  var errorTitle: String?
  var emptyTitle = "暂无内容"
  var emptyIcon = "square.stack.3d.up"
  var emptyDescription = "下拉刷新试试"
  var ranked = false
  let onOpen: (UnifiedPost) -> Void
  var onRefreshExtra: (() -> Void)?
  var scrollToken = 0
  var isActive = true
  var onTopic: ((String) -> Void)? = nil
  var onMention: ((String) -> Void)? = nil
  @ViewBuilder var header: () -> Header
  @ViewBuilder var errorAccessory: () -> ErrorAccessory

  var body: some View {
    UnifiedPostListView(
      items: model.items, isLoading: model.isLoading,
      hasLoaded: model.hasLoaded, hasMore: model.hasMore,
      error: model.error, errors: model.errors,
      topID: topID, topPadding: topPadding,
      errorTitle: errorTitle, emptyTitle: emptyTitle,
      emptyIcon: emptyIcon, emptyDescription: emptyDescription,
      ranked: ranked, onOpen: onOpen,
      onLoadMore: { Task { await model.loadMore() } },
      onRetry: { Task { await model.refresh() } },
      onRetryPlatform: { platform in Task { await model.retry(platform) } },
      refresh: {
        await model.refresh()
        onRefreshExtra?()
      },
      loadIfNeeded: { await model.loadIfNeeded() },
      scrollToken: scrollToken, isActive: isActive,
      onTopic: onTopic, onMention: onMention,
      header: header, errorAccessory: errorAccessory)
  }
}

extension UnifiedFeedListView where Header == EmptyView, ErrorAccessory == EmptyView {
  init(
    model: UnifiedFeedModel, topID: String, topPadding: CGFloat = 64,
    errorTitle: String?, emptyTitle: String = "暂无内容",
    emptyIcon: String = "square.stack.3d.up",
    emptyDescription: String = "下拉刷新试试", ranked: Bool = false,
    onOpen: @escaping (UnifiedPost) -> Void,
    onRefreshExtra: (() -> Void)? = nil,
    scrollToken: Int = 0, isActive: Bool = true,
    onTopic: ((String) -> Void)? = nil,
    onMention: ((String) -> Void)? = nil
  ) {
    self.model = model
    self.topID = topID
    self.topPadding = topPadding
    self.errorTitle = errorTitle
    self.emptyTitle = emptyTitle
    self.emptyIcon = emptyIcon
    self.emptyDescription = emptyDescription
    self.ranked = ranked
    self.onOpen = onOpen
    self.onRefreshExtra = onRefreshExtra
    self.scrollToken = scrollToken
    self.isActive = isActive
    self.onTopic = onTopic
    self.onMention = onMention
    self.header = { EmptyView() }
    self.errorAccessory = { EmptyView() }
  }
}

// MARK: - 双态分页容器（原生 page TabView 跟手滑动）

/// 推荐/关注双态容器（统一化合并）：此前聚合/微博/知乎/X/贴吧
/// 五处 ZStack 显隐 + FeedModeSwipeProbe 松手判定横滑（不跟手），
/// 现统一为原生 TabView page 样式：页面随手指移动、松手吸附，
/// 分段 Picker 选中块随 selection 同步。首次切到的态才建实例
/// （visited 门控在 content 内），之后保活。
struct FeedModePager<Content: View>: View {
  let feedMode: FeedMode
  let onModeChange: (FeedMode) -> Void
  @ViewBuilder let content: (FeedMode) -> Content
  @State private var selection: FeedMode

  init(
    feedMode: FeedMode,
    onModeChange: @escaping (FeedMode) -> Void,
    @ViewBuilder content: @escaping (FeedMode) -> Content
  ) {
    self.feedMode = feedMode
    self.onModeChange = onModeChange
    self.content = content
    _selection = State(initialValue: feedMode)
  }

  var body: some View {
    TabView(selection: $selection) {
      ForEach(FeedMode.allCases, id: \.self) { mode in
        content(mode)
          .tag(mode)
      }
    }
    .tabViewStyle(.page(indexDisplayMode: .never))
    .onChange(of: selection) { _, mode in
      if mode != feedMode { onModeChange(mode) }
    }
    .onChange(of: feedMode) { _, mode in
      if mode != selection {
        withAnimation { selection = mode }
      }
    }
  }
}

extension View {
  /// 保活显隐三件套（2026-12-23 统一）：隐藏变体保留状态与
  /// 滚动位置，只关可见性/触摸/无障碍。不要改条件渲染（丢状态），
  /// 不要用 .hidden()（布局与滚动探针注册行为不同）。
  func keepAliveVisible(_ visible: Bool) -> some View {
    opacity(visible ? 1 : 0)
      .allowsHitTesting(visible)
      .accessibilityHidden(!visible)
  }
}
