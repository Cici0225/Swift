// 统一信息流（统一化合并）：Feed 模型与列表容器只保留一套。
// 此前聚合/微博/知乎/X/贴吧五份 FeedModel + 五份列表视图逐字同构
// （缓存优先、刷新、分页去重、错误占位各写一遍），现合并为
// UnifiedFeedModel（数据源以 fetch 闭包注入，聚合多源由状态化
// fetcher 在闭包内维护各平台游标）+ UnifiedFeedListView
// （平台差异只剩标题/空态/页眉/附加动作参数）。
import Foundation
import SwiftUI


/// 任务取消判定一份：切页/刷新顶掉旧请求产生的取消不是失败，
/// 不显「加载失败：已取消」横幅（知乎/微博真机反馈 2026-12-23）。
/// 微博/X 模块把取消包装成自有错误（WeiboError.cancelled，
/// localizedDescription「已取消」），壳层不 import 模块内部类型，
/// 按文案与枚举描述兜底识别，全平台同一口径。
func isCancellationError(_ error: Error) -> Bool {
  if error is CancellationError { return true }
  if let urlError = error as? URLError, urlError.code == .cancelled { return true }
  let ns = error as NSError
  if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
  if error.localizedDescription == "已取消" { return true }
  return String(describing: error) == "cancelled"
}

/// 单源拉取超时（run #110 首页黑屏）：聚合刷新等全部源
/// 落定才上屏，任一源挂住（节流队列/接口无响应）整页
/// 空白。12 秒未回按失败处理、其余源先上屏，迟到结果
/// 丢弃。竞速用 continuation 先到先得，不等不响应取消
/// 的任务真正结束。
struct FeedFetchTimeout: Error, LocalizedError {
  var errorDescription: String? { "加载超时，下拉重试" }
}

func fetchPageWithTimeout<Value>(
  seconds: Double = 12,
  _ operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
  let once = ResumeOnce<Value>()
  return try await withCheckedThrowingContinuation { continuation in
    once.arm(continuation)
    Task {
      do { once.resume(.success(try await operation())) }
      catch { once.resume(.failure(error)) }
    }
    Task {
      try? await Task.sleep(for: .seconds(seconds))
      once.resume(.failure(FeedFetchTimeout()))
    }
  }
}

final class ResumeOnce<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Value, Error>?
  private var resumed = false
  func arm(_ continuation: CheckedContinuation<Value, Error>) {
    lock.lock(); self.continuation = continuation; lock.unlock()
  }
  func resume(_ result: Result<Value, Error>) {
    lock.lock()
    guard !resumed, let continuation else { lock.unlock(); return }
    resumed = true
    self.continuation = nil
    lock.unlock()
    continuation.resume(with: result)
  }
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
  /// 聚合关注按时间重排去重；聚合推荐已由多源层交错混排
  /// （保留各平台内部推荐序），此处不再按时间打散；单源同理。
  private let sortsByTime: Bool
  private var seq = 0
  /// 请求代次：下拉刷新抢占在途 loadMore/旧刷新，旧结果丢弃。
  /// 此前 refresh 见 isLoading 直接 return，用户下拉等于没刷
  /// （2026-12-23 真机：微博已取消且确实没刷新）。
  private var generation = 0
  /// 推荐流预缓存（2026-12-23 用户定，关注流按时间线不
  /// 提前缓存）：提前存一批推荐（含评论预取），刷新/滑到
  /// 底先整批秒开本地存的，随即后台再缓存下一批。
  /// prefetched 为未展示的下一批，同步落盘（FeedCache
  /// prefetch 键），冷启动也可秒开。批次容量：聚合 50 条
  /// （三平台混排，单平台份额才够刷一阵，2026-12-23 用户
  /// 提升）、单平台推荐页 20 条（此前只有聚合有预缓存，
  /// 切到知乎等单平台页刷几条就到底且不自动续拉）。
  private let prefetchEnabled: Bool
  private let prefetchBatchSize: Int
  private var prefetched: [UnifiedPost] = []
  private var prefetchTask: Task<Void, Never>?
  /// 预取批次号：刷新/分页抢占后旧预取结果丢弃，不回填。
  private var prefetchSeq = 0
  /// 推荐源分页已耗尽（微博 hottimeline 假游标截断、知乎
  /// isEnd、贴吧空页后三源 hasMore 全假）：推荐流没有「到
  /// 底」一说，耗尽后下一批改拉新鲜一批（cursor=nil 整源
  /// 刷新后去重追加），hasMore 对 UI 保持 true，不显「没有
  /// 更多了」（2026-12-23 真机：推荐刷到底停住不自动加载）。
  private var sourceExhausted = false
  /// 连续自动分页无新条目次数（全重复/全被过滤/失败）：
  /// 达上限暂停自动触发、页脚改手动按钮，防页脚 onAppear
  /// 与末行触发在原地循环打接口；手动点按清零重试。
  private var emptyLoadMoreStreak = 0

  init(
    cacheName: String? = nil,
    fallbackCacheName: String? = nil,
    sortsByTime: Bool = false,
    prefetchEnabled: Bool = false,
    prefetchBatchSize: Int = 30,
    fetch: @escaping (String?) async throws -> UnifiedFeedFetchResult
  ) {
    self.cacheName = cacheName
    self.fallbackCacheName = fallbackCacheName
    self.sortsByTime = sortsByTime
    self.prefetchEnabled = prefetchEnabled
    self.prefetchBatchSize = prefetchBatchSize
    self.fetch = fetch
  }

  var canLoadMore: Bool { hasMore }
  /// 页脚自动触发是否可用：连续无新条目达上限后停自动、
  /// 页脚显手动「加载更多」，避免原地循环请求。
  var canAutoLoadMore: Bool { hasMore && emptyLoadMoreStreak < 3 }
  /// 首屏落盘容量：聚合随批次升到 50，单平台保持 30。
  private var cacheLimit: Int { max(30, prefetchBatchSize) }

  /// 切入单平台推荐页时立刻补齐（2026-12-23 用户定）：
  /// 聚合混排里单平台份额少（如知乎只有约 5 条），切过去
  /// 刷几条就到底。可见条数不足 20 时先触发底部续拉
  /// （loadMore 整批接上/网络分页，缓存态转刷新拿首屏），
  /// 续拉落定后 loadMore/refresh 已随即后台预存下一批
  /// 20 条；条数已够则只确保下一批预存已排上。聚合页
  /// 首屏通常已 ≥20，不会被误触发整批接上。
  func activate() async {
    guard prefetchEnabled, hasLoaded, !isLoading else { return }
    var attempts = 0
    while items.count < 20, attempts < 3, canAutoLoadMore {
      attempts += 1
      let before = items.count
      await loadMore()
      // 无进展（失败/全重复/限次）不原地循环打接口。
      if items.count == before { break }
    }
    if items.count >= 20 {
      schedulePrefetch(fresh: false)
    }
  }

  private var loadTask: Task<Void, Never>?

  func loadIfNeeded() async {
    guard !hasLoaded else { return }
    // 列表容器与包装层各挂一份 .task 并发首载：只跑一份，
    // 另一份等它落定，避免双 refresh 代次互顶整页空白。
    if let loadTask { await loadTask.value; return }
    let task = Task { await self.loadFirst() }
    loadTask = task
    await task.value
    loadTask = nil
  }

  private func loadFirst() async {
    guard !hasLoaded else { return }
    // 缓存优先（默认）：先展示上次顶部，不自动刷新；
    // 双击 tab/下拉/滑到底才刷。hasMore 先置 true，免得缓存态
    // 误显「没有更多了」，loadMore 会拦截转 refresh。
    if let cacheName {
      let cached = FeedCache.cachedIfCacheFirst(cacheName)
        ?? fallbackCacheName.flatMap { FeedCache.cachedIfCacheFirst($0) }
      if let cached, !cached.unifiedFiltered.isEmpty {
        items = cached.unifiedFiltered
        hasMore = true
        hasLoaded = true
        isShowingCache = true
        // 预存批次先从盘上恢复（与首屏去重）；没有则后台
        // 预存一批新的，刷新/滑到底即可秒开。
        restorePrefetched()
        CommentPrefetchCache.shared.prefetch(posts: items)
        schedulePrefetch(fresh: true)
        return
      }
    }
    // 首屏缓存缺失/解码失败时，盘上预存批次就是种子：
    // 先整批上屏再后台补仓，绝不空着等网络（#129 首页
    // 刷不出来：缓存键换新后首屏无缓存，预存批次却只在
    // 缓存命中路径恢复，网络一慢整页空白）。
    restorePrefetched()
    if !prefetched.isEmpty {
      items = prefetched
      prefetched = []
      if let cacheName {
        FeedCache.clearPrefetch(cacheName)
        FeedCache.save(cacheName, items, limit: cacheLimit)
      }
      hasMore = true
      hasLoaded = true
      isShowingCache = true
      CommentPrefetchCache.shared.prefetch(posts: items)
      schedulePrefetch(fresh: true)
      return
    }
    await refresh()
    // 首载被转场/分页取消时 hasLoaded 仍假、列表纯空白：
    // 脱离已取消上下文补拉一次（话题页同族修法）。
    if !hasLoaded {
      await Task { await self.refresh() }.value
    }
  }

  func refresh() async {
    // 预缓存秒开：本地存的整批直接换上，不等网络；随即
    // 后台预存下一批（fresh 拉最新一批存着，不打断阅读，
    // 下次刷新/滑到底再整批换上）。无预存才走网络刷新。
    if prefetchEnabled, !prefetched.isEmpty {
      generation += 1
      items = prefetched.unifiedFiltered
      prefetched = []
      if let cacheName {
        FeedCache.clearPrefetch(cacheName)
        FeedCache.save(cacheName, items, limit: cacheLimit)
      }
      errors = [:]
      error = nil
      isLoading = false
      hasLoaded = true
      hasMore = true
      sourceExhausted = false
      emptyLoadMoreStreak = 0
      isShowingCache = false
      invalidatePrefetch()
      schedulePrefetch(fresh: true)
      return
    }
    invalidatePrefetch()
    generation += 1
    let gen = generation
    isLoading = true
    defer { if gen == generation { isLoading = false; hasLoaded = true } }
    do {
      // 外层超时只作兜底，必须大于多源截止（10 秒）与单源
      // 降级重试（知乎 home 失败再拉发现流两段请求）：此前
      // 外层与单源同为 12 秒竞速，任一源慢/重试时外层先
      // 抛超时，已成功源的结果也整批丢弃，首页刷不出来
      // （#129 真机）。多源层自己到点先上屏（见 run 截止）。
      let result = try await fetchPageWithTimeout(seconds: 25) {
        try await self.fetch(nil)
      }
      guard gen == generation else { return }
      errors = result.errors
      // 全失败/空结果且已有内容（缓存或上次结果）时保留
      // 展示，不清屏。
      if !((result.allFailed || result.page.items.isEmpty) && !items.isEmpty) {
        items = normalize(result.page.items).unifiedFiltered
        cursor = result.page.nextCursor
        sourceExhausted = !result.page.hasMore
        // 推荐流耗尽不等于到底：下一批拉新鲜一批，UI 恒有更多。
        hasMore = result.page.hasMore || prefetchEnabled
        emptyLoadMoreStreak = 0
        error = nil
        if !result.page.items.isEmpty {
          isShowingCache = false
          if let cacheName { FeedCache.save(cacheName, items, limit: cacheLimit) }
        }
      }
      // 首屏热评预取 + 后台预存下一批（补齐到批次容量）。
      if gen == generation {
        CommentPrefetchCache.shared.prefetch(posts: items)
        schedulePrefetch(fresh: false)
      }
    } catch {
      guard gen == generation else { return }
      if !isCancellationError(error) {
        self.error = error.localizedDescription
      }
    }
  }

  func loadMore(manual: Bool = false) async {
    if manual { emptyLoadMoreStreak = 0 }
    guard !isLoading, hasMore, hasLoaded, canAutoLoadMore else { return }
    // 滑到底秒开预存批次：整批直接接上，随即后台再缓存
    // 下一批。预取在途时先等它落定（多半已完成），
    // 拿到批次同样秒开，拿不到再走网络分页。
    if prefetchEnabled {
      if prefetched.isEmpty, let task = prefetchTask {
        // 等待期间置 isLoading 防末行 onAppear 重复触发分页。
        // 等待限时 6 秒：预取挂住时不能把分页一起拖死，
        // 超时落到下方网络分页（invalidatePrefetch 作废它）。
        isLoading = true
        _ = try? await fetchPageWithTimeout(seconds: 6) { await task.value }
        isLoading = false
      }
      if !prefetched.isEmpty {
        var seen = Set(items.map(\.id.key))
        let batch = prefetched.filter { seen.insert($0.id.key).inserted }
        prefetched = []
        if let cacheName { FeedCache.clearPrefetch(cacheName) }
        // 预存批次全与已展示重复时不原地返回（末行已出现过、
        // onAppear 不会再触发，用户就卡在底部）：落到下方
        // 网络分页继续拉下一批。
        if !batch.isEmpty {
          items = normalize(items + batch).unifiedFiltered
          isShowingCache = false
          error = nil
          emptyLoadMoreStreak = 0
          invalidatePrefetch()
          schedulePrefetch(fresh: false)
          return
        }
        emptyLoadMoreStreak += 1
        guard canAutoLoadMore else { return }
      }
    }
    // 缓存态没有有效 cursor，滑到底转为刷新拿最新首屏（之后可正常分页）。
    if isShowingCache { await refresh(); return }
    invalidatePrefetch()
    generation += 1
    let gen = generation
    isLoading = true
    defer { if gen == generation { isLoading = false } }
    do {
      // 推荐源耗尽后 cursor 已无意义：拉新鲜一批去重追加，
      // 而不是停在「没有更多了」。
      let result = try await fetchPageWithTimeout(seconds: 25) {
        try await self.fetch(self.sourceExhausted ? nil : self.cursor)
      }
      guard gen == generation else { return }
      errors.merge(result.errors) { _, new in new }
      var seen = Set(items.map(\.id.key))
      let fresh = result.page.items.filter { seen.insert($0.id.key).inserted }
      items = normalize(items + fresh).unifiedFiltered
      cursor = result.page.nextCursor
      sourceExhausted = !result.page.hasMore
      hasMore = result.page.hasMore || prefetchEnabled
      // 整批全重复/全过滤：记一次空批，页脚自动触发靠它
      // 限次（见 canAutoLoadMore），不无限循环打接口。
      emptyLoadMoreStreak = fresh.isEmpty ? emptyLoadMoreStreak + 1 : 0
      error = nil
      if gen == generation { schedulePrefetch(fresh: false) }
    } catch {
      guard gen == generation else { return }
      if !isCancellationError(error) {
        self.error = error.localizedDescription
        // 推荐流一次失败不判到底：保留 hasMore，空批计数
        // 限次自动重试，之后页脚手动按钮可再试。
        if prefetchEnabled {
          emptyLoadMoreStreak += 1
        } else {
          hasMore = false
        }
      }
    }
  }

  // MARK: 推荐流预缓存（仅 prefetchEnabled，关注流不走）

  /// 从盘上恢复预存批次（冷启动）：与当前展示去重后留存，
  /// 评论预取一并补上（盘上评论缓存命中则零请求）。
  private func restorePrefetched() {
    guard prefetchEnabled, let cacheName, prefetched.isEmpty else { return }
    let seen = Set(items.map(\.id.key))
    prefetched = FeedCache.loadPrefetch(cacheName)
      .filter { !seen.contains($0.id.key) }
      .unifiedFiltered
    if !prefetched.isEmpty {
      CommentPrefetchCache.shared.prefetch(posts: prefetched)
    }
  }

  /// 作废在途预取：批次号前进 + 取消任务，旧结果不回填，
  /// 也免得消费预存后补仓被未清的 task 守卫挡住。
  private func invalidatePrefetch() {
    prefetchSeq += 1
    prefetchTask?.cancel()
    prefetchTask = nil
  }

  /// 后台预存下一批（聚合 50/单平台 20）：fresh=true 拉最新一批
  /// （刷新消费预存后补仓），false 续拉下一页（滑到底
  /// 消费后补仓）。只存未展示的新条目并落盘，同时预取
  /// 这批的评论；失败/全重复则不留批次，下次走网络，
  /// 不循环重试。预取不置 isLoading，不打扰阅读。
  private func schedulePrefetch(fresh: Bool) {
    guard prefetchEnabled, prefetched.isEmpty, prefetchTask == nil,
      !items.isEmpty
    else { return }
    // 源分页耗尽后补仓改拉新鲜一批，底部永远有下一批可接。
    let effectiveFresh = fresh || sourceExhausted
    prefetchSeq += 1
    let seq = prefetchSeq
    var nextCursor = effectiveFresh ? nil : cursor
    prefetchTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if seq == self.prefetchSeq { self.prefetchTask = nil }
      }
      // 一页常不足批次容量（知乎一页约 10 条、聚合三源
      // 各一页混排也未必满 50）：续拉补齐到 prefetchBatchSize
      // 为止，最多 4 页，防接口异常时无限深翻。超出容量
      // 的部分截掉（推荐候选丢几条不可见，聚合的还会从
      // 多源队列在下批再现），落盘容量可预期。
      var batch: [UnifiedPost] = []
      var batchSeen = Set<String>()
      for _ in 0..<4 {
        let cursorForFetch = nextCursor
        guard seq == self.prefetchSeq,
          let result = try? await fetchPageWithTimeout(seconds: 15) {
            try await self.fetch(cursorForFetch)
          },
          seq == self.prefetchSeq, !result.allFailed
        else { break }
        let seen = Set(self.items.map(\.id.key))
        let freshItems = result.page.items.filter {
          !seen.contains($0.id.key) && batchSeen.insert($0.id.key).inserted
        }
        batch += freshItems
        // 即使整批全重复也要更新耗尽状态，否则下次补仓仍按
        // 旧 cursor 续拉、永远拉不到新鲜一批。
        self.cursor = result.page.nextCursor
        self.sourceExhausted = !result.page.hasMore
        // 此前这里直接 hasMore = page.hasMore：预取页恰好耗尽
        // 三源时 hasMore 变假，loadMore 守卫在消费预存批次前
        // 就 return，刷到底显「没有更多了」且预存永远接不上
        // （2026-12-23 真机根因）。推荐流 UI 恒有更多。
        self.hasMore = true
        nextCursor = result.page.nextCursor
        if batch.count >= self.prefetchBatchSize { break }
        // 源已耗尽或游标不再前进：再拉也是同一批，停。
        // 下次补仓走新鲜一批（sourceExhausted 已置位）。
        if !result.page.hasMore || nextCursor == nil { break }
        if freshItems.isEmpty, result.page.items.isEmpty { break }
      }
      batch = Array(batch.unifiedFiltered.prefix(self.prefetchBatchSize))
      guard seq == self.prefetchSeq, !batch.isEmpty else { return }
      self.prefetched = batch
      if let cacheName = self.cacheName {
        FeedCache.savePrefetch(cacheName, batch, limit: batch.count)
      }
      CommentPrefetchCache.shared.prefetch(posts: batch)
    }
  }

  /// 聚合单平台重试：清该平台错误后按有无内容决定续拉或刷新。
  func retry(_ platform: UnifiedPlatform) async {
    errors[platform] = nil
    hasMore = true
    if items.contains(where: { $0.id.platform == platform }) {
      await loadMore(manual: true)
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

  /// 推荐交错混排（2026-12-23 用户定）：不按时间线，各平台
  /// 队列轮流各取一条，平台内部保持接口的画像/推荐顺序。
  /// 知乎算法流的老回答因此不再被时间排序沉底或整段暴露，
  /// 也不用再靠新鲜度过滤；长时间刷不会连着只看一个平台。
  static func interleaved(
    _ queues: [[UnifiedPost]]
  ) -> [UnifiedPost] {
    var seen = Set<String>()
    var result: [UnifiedPost] = []
    result.reserveCapacity(queues.reduce(0) { $0 + $1.count })
    var index = 0
    while queues.contains(where: { index < $0.count }) {
      for queue in queues where index < queue.count {
        let post = queue[index]
        if seen.insert(post.id.key).inserted { result.append(post) }
      }
      index += 1
    }
    return result
  }
}

/// 多源并行状态机一份（聚合/话题共用）：各源独立 cursor/hasMore/
/// error/loading，逐个落结果，单源失败不拖住其余混排，横幅可
/// 单独重试；刷新失败保留该源旧结果，重试成功整源替换。
@MainActor
@Observable
final class MultiSourceFeedModel {
  /// 混排口径：关注/话题按时间线；聚合推荐交错混排保留
  /// 各平台内部推荐序（2026-12-23 用户定）。
  enum MergeStyle {
    case timeline
    case interleaved
  }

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
  private let mergeStyle: MergeStyle
  private let fetchPage:
    @Sendable (UnifiedPlatform, String?) async throws -> UnifiedPage
  private(set) var posts: [UnifiedPost] = []
  /// 各源原始队列（接口顺序）：交错混排与刷新整源替换都靠它，
  /// 不能只存混排后的扁平列表再反推平台内部顺序。
  private var sourcePosts: [UnifiedPlatform: [UnifiedPost]] = [:]
  private(set) var states: [UnifiedPlatform: SourceState] = [:]
  private var hasStarted = false
  private var seq = 0

  init(
    platforms: [UnifiedPlatform],
    mergeStyle: MergeStyle = .timeline,
    fetchPage: @escaping @Sendable (UnifiedPlatform, String?) async throws
      -> UnifiedPage
  ) {
    self.platforms = platforms
    self.mergeStyle = mergeStyle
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
  /// 是否已发起过首载（话题页空态判定：发起过且不在加载、
  /// 又无结果时必须显空态/重试，不能整页空白）。
  var hasAttempted: Bool { hasStarted }

  func loadIfNeeded() async {
    // 首载被转场取消时各源 error=nil（取消不算失败）、
    // hasSucceeded=false、isLoading=false，旧守卫 hasStarted
    // 一次性卡死，话题页整页空白无空态无重试（2026-12-23
    // 知乎问题页点话题 tag 真机）。空白卡死态允许重跑。
    if hasStarted, anyLoading || anySucceeded || allFailed { return }
    hasStarted = true
    await run(platforms)
    // 本次拉取整体被取消（push 转场/视图任务取消）且仍空白：
    // 脱离已取消上下文补拉一次，保证话题页正常显示内容。
    if !anySucceeded, !allFailed, !anyLoading {
      await Task { await run(platforms, force: true) }.value
    }
  }

  func refresh() async {
    // 不因在途请求直接 return：下拉刷新抢占，旧请求结果按
    // requestID 丢弃。此前 guard anyLoading 让下拉等于没刷，
    // 只剩旧请求的「已取消」横幅（2026-12-23 真机）。
    hasStarted = true
    for platform in platforms {
      states[platform]?.cursor = nil
      states[platform]?.needsReplace = true
      states[platform]?.error = nil
    }
    await run(platforms, force: true)
  }

  func loadMore() async {
    let targets = platforms.filter {
      states[$0]?.hasMore == true && states[$0]?.isLoading != true
    }
    guard !targets.isEmpty else { return }
    await run(targets)
  }

  func retry(_ platform: UnifiedPlatform) async {
    states[platform]?.error = nil
    await run([platform], force: true)
  }

  private func run(_ targets: [UnifiedPlatform], force: Bool = false) async {
    var jobs: [(platform: UnifiedPlatform, cursor: String?, requestID: Int)] = []
    for platform in targets {
      guard var state = states[platform], force || !state.isLoading else { continue }
      state.isLoading = true
      state.requestID += 1
      states[platform] = state
      jobs.append((platform, state.cursor, state.requestID))
    }
    guard !jobs.isEmpty else { return }
    let fetchPage = self.fetchPage
    await withTaskGroup(
      of: (UnifiedPlatform?, Int, Result<UnifiedPage, Error>).self
    ) { group in
      // 多源截止 10 秒先上屏（#129 首页刷不出来根因）：
      // 此前等全部源落定，知乎聚合首拉失败重试两段请求、
      // 微博节流队列任一源超过外层 12 秒，整批结果被超时
      // 丢弃，已成功的源也刷不出来。到点取消未回的源
      // （其内层超时随取消立即落定为「加载超时」横幅，
      // 可单独重试），已到结果照常混排上屏。
      group.addTask {
        try? await Task.sleep(for: .seconds(10))
        return (nil, 0, .failure(FeedFetchTimeout()))
      }
      for job in jobs {
        group.addTask {
          do {
            let page = try await fetchPageWithTimeout { try await fetchPage(job.platform, job.cursor) }
            return (job.platform, job.requestID, .success(page))
          } catch {
            // 取消后必须真正完成这一次拉取：微博节流队列里
            // 任务被取消（切页/顶掉）会抛 cancelled，此前就此
            // 结束、内容没刷新。脱离已取消的任务上下文重试一次。
            guard isCancellationError(error) else {
              return (job.platform, job.requestID, .failure(error))
            }
            do {
              let page = try await fetchPageWithTimeout {
                try await Task.detached {
                  try await fetchPage(job.platform, job.cursor)
                }.value
              }
              return (job.platform, job.requestID, .success(page))
            } catch {
              return (job.platform, job.requestID, .failure(error))
            }
          }
        }
      }
      var remaining = jobs.count
      for await (platform, requestID, result) in group {
        guard let platform else {
          // 截止到点：取消未回的源，排空其落定结果后返回，
          // 不再等慢源。被取消源的内层超时立即以超时失败
          // 落定（apply 记横幅），迟到真结果被 requestID
          // 与已落定状态丢弃。
          group.cancelAll()
          continue
        }
        apply(platform: platform, requestID: requestID, result: result)
        remaining -= 1
        // 全部源已落定：取消截止任务，不空等满 10 秒。
        if remaining == 0 { group.cancelAll() }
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
      let incoming = page.items.unifiedFiltered
      if replace {
        sourcePosts[platform] = incoming
      } else {
        var queue = sourcePosts[platform] ?? []
        var seen = Set(queue.map(\.id.key))
        queue += incoming.filter { seen.insert($0.id.key).inserted }
        sourcePosts[platform] = queue
      }
      rebuildPosts()
    case .failure(let error):
      // 取消不算该源失败，不显横幅、不清旧结果。
      state.error = isCancellationError(error) ? nil : error.localizedDescription
      states[platform] = state
    }
  }

  private func rebuildPosts() {
    let queues = platforms.map { sourcePosts[$0] ?? [] }
    switch mergeStyle {
    case .timeline:
      posts = UnifiedPost.mergedByTime(queues.flatMap { $0 }, seq: &seq)
    case .interleaved:
      posts = UnifiedPost.interleaved(queues)
    }
  }
}

/// 聚合多源 fetcher：MultiSourceFeedModel 的薄适配，喂给
/// UnifiedFeedModel（缓存/列表容器共用）；refresh 重置各源，
/// loadMore 只续拉仍有更多页的源，返回全量混排由模型去重混排。
@MainActor
final class AggregateFeedFetcher {
  private let multi: MultiSourceFeedModel

  init(mode: FeedMode) {
    let adapters = UnifiedAdapters.aggregate(mode: mode)
    let byPlatform = Dictionary(
      uniqueKeysWithValues: adapters.map { ($0.platform, $0) })
    multi = MultiSourceFeedModel(
      platforms: adapters.map(\.platform),
      // 推荐交错混排（保留各平台画像/推荐序），关注保持时间线。
      mergeStyle: mode == .recommend ? .interleaved : .timeline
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
  /// 自动分页是否可用（模型连续空批限次后为 false，页脚
  /// 改手动按钮）；默认可用，非模型列表不受影响。
  var autoLoadMoreEnabled = true
  let onOpen: (UnifiedPost) -> Void
  var onLoadMore: () -> Void = {}
  /// 页脚手动「加载更多」（自动限次后重试）；nil 时同 onLoadMore。
  var onLoadMoreManual: (() -> Void)? = nil
  var onRetry: () -> Void = {}
  var onRetryPlatform: (UnifiedPlatform) -> Void = { _ in }
  var refresh: (() async -> Void)? = nil
  var loadIfNeeded: (() async -> Void)? = nil
  var scrollToken = 0
  /// 递增即滚到页头下方内容起点（用户页点「帖子」计数）。
  var contentScrollToken = 0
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
          Color.clear.frame(height: 0).id("\(topID)-content")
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
        .padding(.bottom, bottomPadding)
      }
      // 顶栏占位走 safeAreaInset 而非内容内 padding：内 padding
      // 时系统刷新圈落在滚动区最顶、被玻璃顶栏盖住，看起来
      // 「下拉刷新无动画」（2026-12-23 run #86 知乎反馈）。
      // inset 后刷新圈出现在顶栏下方，内容仍可滚到玻璃下。
      .safeAreaInset(edge: .top, spacing: 0) {
        Color.clear.frame(height: topPadding).allowsHitTesting(false)
      }
      .background(Color(.systemBackground))
      // 内容延伸到玻璃底栏之下（2026-12-23 run #86：底栏收缩后
      // 控件条下留白底，信息流在 safe area 上沿被截断）。
      // bottomPadding 96 已保证末条不被底栏遮住。
      .ignoresSafeArea(.container, edges: .bottom)
      .refreshable {
        guard let refresh else { return }
        // 刷新太快（缓存/守卫直接返回）时刷新圈一闪而过等于
        // 没动画：最短展示 0.6 秒，系统动画完整走一遍。
        let start = ContinuousClock.now
        // 脱离 refreshable 的任务取消：系统取消刷新任务（切页/
        // 双态分页）不应连带取消网络拉取，否则下拉没刷成。
        await Task { await refresh() }.value
        let elapsed = start.duration(to: .now)
        if elapsed < .milliseconds(600) {
          try? await Task.sleep(for: .milliseconds(600) - elapsed)
        }
      }
      .task {
        if let loadIfNeeded { await loadIfNeeded() }
      }
      .onChange(of: scrollToken) { _, _ in
        guard isActive, let refresh else { return }
        withAnimation { proxy.scrollTo(topID, anchor: .top) }
        Task { await refresh() }
      }
      .onChange(of: contentScrollToken) { _, _ in
        withAnimation { proxy.scrollTo("\(topID)-content", anchor: .top) }
      }
    }
  }

  @ViewBuilder
  private var footer: some View {
    if isLoading || !hasLoaded {
      // 未加载完成绝不纯空白（run #101/#110 首页黑屏）：
      // 空列表时转圈+文案居中显眼，不只一个小圈。
      if items.isEmpty {
        VStack(spacing: 12) {
          ProgressView()
          Text("正在加载…").font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
      } else {
        ProgressView().padding(.vertical, 16)
      }
    } else if showsEmptyState, hasLoaded, items.isEmpty {
      // 空+失败也必须显空态与重试，绝不纯黑空白。
      VStack(spacing: 12) {
        ContentUnavailableView(
          emptyTitle, systemImage: emptyIcon,
          description: Text(error ?? emptyDescription))
        Button("重试") { onRetry() }
          .buttonStyle(.glassProminent)
      }
      .padding(.top, 40)
    } else if hasMore, !items.isEmpty, loadMoreByButton || !autoLoadMoreEnabled {
      // 话题页按钮形态，或自动分页连续空批限次后手动重试。
      Button(action: { (onLoadMoreManual ?? onLoadMore)() }) {
        Text("加载更多")
          .font(.subheadline.weight(.semibold))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 12)
          .background(Color(.secondarySystemBackground), in: Capsule())
      }
      .buttonStyle(.plain)
      .padding(.vertical, 4)
    } else if hasMore, hasLoaded, !items.isEmpty {
      // 页脚兜底触发：此前只有末行 onAppear 一个触发点，
      // 末行已出现过（空批/预存全重复/快速滑到底）就再也
      // 不触发，卡在底部（2026-12-23 推荐真机）。页脚一
      // 露头就续拉；新批接上后页脚被推离屏幕自然停。
      ProgressView().padding(.vertical, 16)
        .onAppear { onLoadMore() }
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
        // 倒数 5 条内就提前触发续拉（此前只认末行，快速
        // 滑到底时下一批还没开始拉、底部干等甚至不触发）；
        // 模型 isLoading 守卫防重复，页脚另有兜底触发。
        if !loadMoreByButton, autoLoadMoreEnabled,
          items.suffix(5).contains(where: { $0.id.key == item.id.key })
        {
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
      ranked: ranked, autoLoadMoreEnabled: model.canAutoLoadMore,
      onOpen: onOpen,
      onLoadMore: { Task { await model.loadMore() } },
      onLoadMoreManual: { Task { await model.loadMore(manual: true) } },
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
    // 切入可见时立刻补齐+预存下一批（单平台推荐页份额
    // 少易到底）；首帧已可见走 task，之后切平台/双态走
    // isActive 变化。关注流 prefetchEnabled=false，activate
    // 直接返回，不提前缓存。
    .task {
      await model.loadIfNeeded()
      if isActive { await model.activate() }
    }
    .onChange(of: isActive) { _, active in
      if active { Task { await model.activate() } }
    }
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
