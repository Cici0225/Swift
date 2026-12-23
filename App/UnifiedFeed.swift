// 统一信息流（统一化合并）：Feed 模型与列表容器只保留一套。
// 此前聚合/微博/知乎/X/贴吧五份 FeedModel + 五份列表视图逐字同构
// （缓存优先、刷新、分页去重、错误占位各写一遍），现合并为
// UnifiedFeedModel（数据源以 fetch 闭包注入，聚合多源由状态化
// fetcher 在闭包内维护各平台游标）+ UnifiedFeedListView
// （平台差异只剩标题/空态/页眉/附加动作参数）。
import SwiftUI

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
    cacheName: String?,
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
      let result = try await fetch(cursor)
      errors.merge(result.errors) { _, new in new }
      var seen = Set(items.map(\.id.key))
      let fresh = result.page.items.filter { seen.insert($0.id.key).inserted }
      items = normalize(items + fresh).unifiedFiltered
      cursor = result.page.nextCursor
      hasMore = result.page.hasMore
      error = nil
    } catch {
      self.error = error.localizedDescription
      hasMore = false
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

/// 聚合多源 fetcher：状态化维护各平台游标/hasMore，闭包喂给
/// UnifiedFeedModel；refresh（cursor=nil）重置游标并行拉首屏，
/// loadMore 只拉仍有更多页的平台。排序去重由模型 sortsByTime 做。
@MainActor
final class AggregateFeedFetcher {
  private let adapters: [any UnifiedPlatformAdapter]
  private var cursors: [UnifiedPlatform: String?] = [:]
  private var hasMore: [UnifiedPlatform: Bool] = [:]

  init(mode: FeedMode) {
    adapters = UnifiedAdapters.aggregate(mode: mode)
  }

  func fetch(cursor: String?) async throws -> UnifiedFeedFetchResult {
    let isRefresh = cursor == nil
    if isRefresh {
      cursors = [:]
      hasMore = [:]
    }
    let targets = adapters.filter { isRefresh || hasMore[$0.platform] == true }
    var collected: [UnifiedPost] = []
    var newErrors: [UnifiedPlatform: String] = [:]
    let savedCursors = cursors
    await withTaskGroup(
      of: (UnifiedPlatform, Result<UnifiedPage, Error>).self
    ) { group in
      for adapter in targets {
        let pageCursor = isRefresh ? nil : (savedCursors[adapter.platform] ?? nil)
        group.addTask {
          do { return (adapter.platform, .success(try await adapter.page(cursor: pageCursor))) }
          catch { return (adapter.platform, .failure(error)) }
        }
      }
      for await (platform, result) in group {
        switch result {
        case .success(let page):
          collected += page.items
          cursors[platform] = page.nextCursor
          hasMore[platform] = page.hasMore
        case .failure(let error):
          newErrors[platform] = error.localizedDescription
          hasMore[platform] = false
        }
      }
    }
    let anyMore = adapters.contains { hasMore[$0.platform] == true }
    return UnifiedFeedFetchResult(
      page: UnifiedPage(
        items: collected,
        // 游标只作 refresh/loadMore 区分标记，真实游标在本类内维护。
        nextCursor: anyMore ? "more" : nil,
        hasMore: anyMore),
      errors: newErrors,
      allFailed: collected.isEmpty && !newErrors.isEmpty)
  }
}

// MARK: - 统一列表容器

/// 五份列表视图合并：错误条/卡片流/分页触发/空态/没有更多了
/// 一套实现，平台差异走参数（页眉、错误标题、空态、附加按钮）。
struct UnifiedFeedListView<Header: View, ErrorAccessory: View>: View {
  let model: UnifiedFeedModel
  let topID: String
  var topPadding: CGFloat = 64
  /// 错误条标题前缀，如「微博加载失败」；聚合多源错误走 errors 字典。
  var errorTitle: String?
  var emptyTitle = "暂无内容"
  var emptyIcon = "square.stack.3d.up"
  var emptyDescription = "下拉刷新试试"
  /// 知乎热榜名次序号形态。
  var ranked = false
  let onOpen: (UnifiedPost) -> Void
  var onRefreshExtra: (() -> Void)?
  @ViewBuilder var header: () -> Header
  @ViewBuilder var errorAccessory: () -> ErrorAccessory

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        Color.clear.frame(height: 0).id(topID)
        header()
        if let errorTitle, let error = model.error {
          errorBar(title: errorTitle, message: error)
        }
        ForEach(model.errors.sorted(by: { $0.key.rawValue < $1.key.rawValue }),
                id: \.key) { platform, message in
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text("\(platform.rawValue)加载失败：\(message)")
              .font(.footnote).lineLimit(2)
            Spacer()
            Button("重试") { Task { await model.retry(platform) } }
              .font(.footnote.weight(.semibold))
          }
          .padding(12)
          .background(Color(.secondarySystemBackground),
                      in: RoundedRectangle(cornerRadius: 12))
        }
        ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
          if ranked {
            HStack(alignment: .top, spacing: 10) {
              Text("\(index + 1)")
                .font(.title3.weight(.bold))
                .foregroundStyle(index < 3 ? .orange : .secondary)
                .frame(width: 28)
              card(item)
            }
          } else {
            card(item)
          }
        }
        if model.isLoading {
          ProgressView().padding(.vertical, 16)
        } else if model.hasLoaded, model.items.isEmpty, model.error == nil {
          ContentUnavailableView(
            emptyTitle, systemImage: emptyIcon,
            description: Text(emptyDescription))
            .padding(.top, 40)
        } else if model.hasLoaded, !model.hasMore, !model.items.isEmpty {
          Text("没有更多了").font(.footnote).foregroundStyle(.secondary)
            .padding(.vertical, 12)
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, topPadding)
      .padding(.bottom, 96)
    }
    .background(Color(.systemBackground))
    .refreshable {
      await model.refresh()
      onRefreshExtra?()
    }
    .task { await model.loadIfNeeded() }
  }

  private func card(_ item: UnifiedPost) -> some View {
    UnifiedPostCard(post: item, onOpen: { onOpen(item) })
      .onAppear {
        if item.id.key == model.items.last?.id.key {
          Task { await model.loadMore() }
        }
      }
  }

  private func errorBar(title: String, message: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle")
      Text("\(title)：\(message)").font(.footnote).lineLimit(2)
      Spacer()
      errorAccessory()
      Button("重试") { Task { await model.refresh() } }
        .font(.footnote.weight(.semibold))
    }
    .padding(12)
    .background(Color(.secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 12))
  }
}

extension UnifiedFeedListView where Header == EmptyView, ErrorAccessory == EmptyView {
  init(
    model: UnifiedFeedModel, topID: String, topPadding: CGFloat = 64,
    errorTitle: String?, emptyTitle: String = "暂无内容",
    emptyIcon: String = "square.stack.3d.up",
    emptyDescription: String = "下拉刷新试试", ranked: Bool = false,
    onOpen: @escaping (UnifiedPost) -> Void,
    onRefreshExtra: (() -> Void)? = nil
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
