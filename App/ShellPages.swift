// 壳层共用页面：聚合混排流 / 聚合消息 / 聚合搜索 / 共用「我的」。
// 自旧壳 TiebaLite/ShellPages.swift 复制，适配新贴吧模块：
// import TiebaNative -> TiebaModule、TiebaShellBridge -> TiebaEntry、
// accountSummary() 改为 async；一键签到经 onSignAll 回调走
// TiebaEntry.startSignAll()（无 presenter 参数）。
// 注：TiebaSearchView 保留备用——当前底栏「搜索」在贴吧平台直接切
// TiebaShellController.selected = .search（贴吧模块自带搜索页），
// 聚合搜索点贴吧热词走 TiebaEntry.openSearch(keyword:)。
import SwiftUI
import TiebaModule
import UniformTypeIdentifiers
import UIKit
import WeiboModule
import ZhihuModule

// MARK: - 平台枚举（壳层导航用；内容模型见 UnifiedModel.swift）

enum ShellPlatform: String, CaseIterable {
  case aggregate = "聚合"
  case weibo = "微博"
  case tieba = "贴吧"
  case zhihu = "知乎"
  case x = "X"

  var icon: String {
    switch self {
    case .aggregate: return "square.stack.3d.up"
    case .weibo: return "eye"
    case .tieba: return "text.bubble"
    case .zhihu: return "questionmark.bubble"
    case .x: return "xmark"
    }
  }

  var tint: Color {
    switch self {
    case .aggregate: return .accentColor
    case .weibo: return .orange
    case .tieba: return .blue
    case .zhihu: return .cyan
    case .x: return .primary
    }
  }

  /// 顶栏胶囊 / 展开条目的双态标签：聚合推荐/聚合关注、
  /// 微博推荐/关注、贴吧推荐/关注、知乎推荐/关注、X 推荐/关注。
  func feedLabel(_ mode: FeedMode) -> String {
    self == .x ? "X \(mode.label)" : rawValue + mode.label
  }
}

// MARK: - 聚合混排流

@MainActor
@Observable
final class AggregateFeedModel {
  /// 双态各自一个实例保活（包 B/C）：推荐 = 贴吧 personalized +
  /// 知乎 recommend + 微博 hottimeline 热门/发现（降级）；
  /// 关注 = 微博 friendstimeline + 知乎 moments + 贴吧关注的吧
  /// 逐吧聚合（降级）。聚合不含 X。
  let mode: FeedMode
  private(set) var items: [UnifiedPost] = []
  private(set) var errors: [UnifiedPlatform: String] = [:]
  private(set) var isLoading = false
  private(set) var hasLoaded = false

  private var cursors: [UnifiedPlatform: String?] = [:]
  private var hasMore: [UnifiedPlatform: Bool] = [:]
  /// 正在展示启动缓存、尚未网络刷新：滑到底先 refresh 而非拿空 cursor 续拉。
  private var isShowingCache = false
  private var seq = 0
  private let adapters: [any UnifiedPlatformAdapter]

  init(mode: FeedMode) {
    self.mode = mode
    adapters = UnifiedAdapters.aggregate(mode: mode)
  }

  /// 双态各自的启动缓存键，沿用缓存首屏语义。
  private var cacheName: String { "aggregate.\(mode.rawValue)" }

  // 阶段0：降级来源说明横幅已删（说明文案不占屏），
  // 数据源语义见 UnifiedAdapters 注释。

  var canLoadMore: Bool { adapters.contains { hasMore[$0.platform] == true } }

  func loadIfNeeded() async {
    guard !hasLoaded else { return }
    // 缓存优先（默认）：先展示上次混排顶部，不自动刷新；
    // 双击首页 tab（通知）/下拉/滑到底才刷。hasMore 先全置 true，
    // 免得缓存态误显「没有更多了」，loadMore 会拦截转 refresh。
    // 推荐态兼容旧键 aggregate.home（双态前的混排即推荐构成）。
    let cached = FeedCache.cachedIfCacheFirst(cacheName)
      ?? (mode == .recommend ? FeedCache.cachedIfCacheFirst("aggregate.home") : nil)
    if let cached {
      items = cached.unifiedFiltered
      hasMore = Dictionary(uniqueKeysWithValues: adapters.map { ($0.platform, true) })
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
    var collected: [UnifiedPost] = []
    var newErrors: [UnifiedPlatform: String] = [:]
    await withTaskGroup(
      of: (UnifiedPlatform, Result<UnifiedPage, Error>).self
    ) { group in
      for adapter in adapters {
        group.addTask {
          do { return (adapter.platform, .success(try await adapter.page(cursor: nil))) }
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
    errors = newErrors
    // 全平台失败且已有内容（缓存或上次结果）时保留展示，不被空结果清屏。
    if !(collected.isEmpty && !newErrors.isEmpty && !items.isEmpty) {
      items = merged(collected).unifiedFiltered
    }
    // 至少一家成功才算刷新成功：退出缓存态并写缓存（部分失败时缓存
    // 与当前展示一致地缺该平台）；全失败则保留旧缓存展示、不覆盖。
    if !collected.isEmpty {
      isShowingCache = false
      FeedCache.save(cacheName, items)
    }
  }

  func loadMore() async {
    guard !isLoading, canLoadMore else { return }
    // 缓存态没有有效 cursor，滑到底转为刷新拿最新首屏（之后可正常分页）。
    if isShowingCache { await refresh(); return }
    isLoading = true
    defer { isLoading = false }
    var collected = items
    await withTaskGroup(
      of: (UnifiedPlatform, Result<UnifiedPage, Error>).self
    ) { group in
      for adapter in adapters where hasMore[adapter.platform] == true {
        let cursor = cursors[adapter.platform] ?? nil
        group.addTask {
          do { return (adapter.platform, .success(try await adapter.page(cursor: cursor))) }
          catch { return (adapter.platform, .failure(error)) }
        }
      }
      for await (platform, result) in group {
        switch result {
        case .success(let page):
          collected += page.items
          cursors[platform] = page.nextCursor
          hasMore[platform] = page.hasMore
          errors[platform] = nil
        case .failure(let error):
          errors[platform] = error.localizedDescription
          hasMore[platform] = false
        }
      }
    }
    items = merged(collected).unifiedFiltered
  }

  func retry(_ platform: UnifiedPlatform) async {
    errors[platform] = nil
    hasMore[platform] = true
    if items.contains(where: { $0.id.platform == platform }) {
      await loadMore()
    } else {
      await refresh()
    }
  }

  private func merged(_ all: [UnifiedPost]) -> [UnifiedPost] {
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

struct AggregateFeedView: View {
  let mode: FeedMode
  /// 当前双态是否可见（隐藏保活实例不响应双击刷新通知）。
  var isActive = true
  let onOpen: (UnifiedPost) -> Void
  @State private var model: AggregateFeedModel
  @State private var showingZhihuVerification = false

  init(mode: FeedMode, isActive: Bool = true, onOpen: @escaping (UnifiedPost) -> Void) {
    self.mode = mode
    self.isActive = isActive
    self.onOpen = onOpen
    _model = State(initialValue: AggregateFeedModel(mode: mode))
  }

  var body: some View {
    ScrollViewReader { proxy in
    ScrollView {
      LazyVStack(spacing: 12) {
        Color.clear.frame(height: 0).id("aggregate-feed-top")
        ForEach(Array(model.errors.keys), id: \.self) { source in
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text("\(source.rawValue)加载失败：\(model.errors[source] ?? "")")
              .font(.footnote)
              .lineLimit(2)
            Spacer()
            if source == .zhihu, ZhihuEntry.pendingVerificationURL != nil {
              Button("去验证") { showingZhihuVerification = true }
                .font(.footnote.weight(.semibold))
            }
            Button("重试") { Task { await model.retry(source) } }
              .font(.footnote.weight(.semibold))
          }
          .padding(12)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }

        ForEach(model.items) { item in
          UnifiedPostCard(post: item, onOpen: { onOpen(item) })
            .onAppear {
              if item.id.key == model.items.last?.id.key {
                Task { await model.loadMore() }
              }
            }
        }

        if model.isLoading {
          ProgressView().padding(.vertical, 16)
        } else if model.hasLoaded, model.items.isEmpty {
          ContentUnavailableView(
            "暂无聚合内容", systemImage: "square.stack.3d.up",
            description: Text(mode == .following
              ? "登录微博、贴吧、知乎后，这里会混排关注流（知乎关注流与贴吧关注的吧需登录）"
              : "登录微博、贴吧、知乎后，这里会混排三平台信息流"))
            .padding(.top, 60)
        } else if model.hasLoaded, !model.canLoadMore, !model.items.isEmpty {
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
    // 双击首页 tab（壳层发通知，聚合页无 scrollToken）：滚顶 + 刷新。
    // 双态保活两实例都收到通知，只有当前可见态响应。
    .onReceive(NotificationCenter.default.publisher(for: .shellHomeReselectRefresh)) { note in
      // 带 target 的是贴吧关注态双击刷新，聚合不响应。
      guard isActive, note.userInfo?["target"] == nil else { return }
      withAnimation { proxy.scrollTo("aggregate-feed-top", anchor: .top) }
      Task { await model.refresh() }
    }
    }
    .sheet(isPresented: $showingZhihuVerification, onDismiss: {
      Task { await model.retry(.zhihu) }
    }) {
      if let controller = ZhihuEntry.makeVerificationViewController() {
        HostedShellViewController(viewController: controller)
          .ignoresSafeArea()
      }
    }
  }
}

/// 壳层内嵌模块 VC 的通用宿主（聚合详情/设置/验证共用）。
struct HostedShellViewController: UIViewControllerRepresentable {
  let viewController: UIViewController
  func makeUIViewController(context: Context) -> UIViewController { viewController }
  func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

// MARK: - 聚合消息（通知汇总入口）

struct AggregateFollowingView: View {
  let onOpen: (ShellPlatform) -> Void

  var body: some View {
    List {
      Section("消息") {
        row(.weibo, subtitle: "微博通知")
        row(.tieba, subtitle: "贴吧消息")
        HStack(spacing: 12) {
          icon(.zhihu)
          VStack(alignment: .leading, spacing: 2) {
            Text("知乎")
            Text("知乎++ 暂无通知接口").font(.footnote).foregroundStyle(.secondary)
          }
        }
      }
    }
    .safeAreaInset(edge: .top) { Color.clear.frame(height: 52) }
  }

  private func row(_ platform: ShellPlatform, subtitle: String) -> some View {
    Button { onOpen(platform) } label: {
      HStack(spacing: 12) {
        icon(platform)
        VStack(alignment: .leading, spacing: 2) {
          Text(platform.rawValue).foregroundStyle(.primary)
          Text(subtitle).font(.footnote).foregroundStyle(.secondary)
        }
        Spacer()
        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
      }
    }
  }

  private func icon(_ platform: ShellPlatform) -> some View {
    Image(systemName: platform.icon)
      .frame(width: 32, height: 32)
      .background(platform.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
      .foregroundStyle(platform.tint)
  }
}

// MARK: - 搜索（聚合汇总 / 贴吧搜索）

struct AggregateSearchView: View {
  let onOpenWeiboSearch: (String) -> Void
  let onOpenTiebaSearch: (String) -> Void
  let onOpenZhihuSearch: (String) -> Void
  @State private var weiboHot: [String] = []
  @State private var tiebaHot: [String] = []
  @State private var zhihuHot: [String] = []

  var body: some View {
    List {
      Section("微博热搜") {
        if weiboHot.isEmpty { Text("加载中…").foregroundStyle(.secondary) }
        ForEach(Array(weiboHot.prefix(10).enumerated()), id: \.offset) { index, word in
          Button { onOpenWeiboSearch(word) } label: { hotRow(index + 1, word) }
        }
      }
      Section("贴吧热门") {
        if tiebaHot.isEmpty { Text("加载中…").foregroundStyle(.secondary) }
        ForEach(Array(tiebaHot.prefix(10).enumerated()), id: \.offset) { index, word in
          Button { onOpenTiebaSearch(word) } label: { hotRow(index + 1, word) }
        }
      }
      Section("知乎热搜") {
        if zhihuHot.isEmpty { Text("加载中…").foregroundStyle(.secondary) }
        ForEach(Array(zhihuHot.prefix(10).enumerated()), id: \.offset) { index, word in
          Button { onOpenZhihuSearch(word) } label: { hotRow(index + 1, word) }
        }
      }
    }
    .safeAreaInset(edge: .top) { Color.clear.frame(height: 52) }
    .task {
      async let weibo = try? WeiboEntry.hotSearchWords()
      async let tieba = try? TiebaEntry.hotThreadTitles()
      async let zhihu = try? ZhihuEntry.hotSearchWords()
      weiboHot = await weibo ?? []
      tiebaHot = await tieba ?? []
      zhihuHot = await zhihu ?? []
    }
  }

  private func hotRow(_ rank: Int, _ word: String) -> some View {
    HStack(spacing: 12) {
      Text("\(rank)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        .frame(width: 22, alignment: .trailing)
      Text(word).foregroundStyle(.primary).lineLimit(1)
      Spacer()
    }
  }
}

struct TiebaSearchView: View {
  let onSearch: (String) -> Void
  @State private var query = ""
  @State private var hot: [String] = []

  var body: some View {
    List {
      Section {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("搜吧、搜帖、搜人", text: $query)
            .submitLabel(.search)
            .onSubmit { submit(query) }
          if !query.isEmpty {
            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
              .foregroundStyle(.secondary)
          }
        }
      }
      Section("热门") {
        if hot.isEmpty { Text("加载中…").foregroundStyle(.secondary) }
        ForEach(Array(hot.enumerated()), id: \.offset) { index, word in
          Button { submit(word) } label: {
            HStack(spacing: 12) {
              Text("\(index + 1)").font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
              Text(word).foregroundStyle(.primary).lineLimit(1)
              Spacer()
            }
          }
        }
      }
    }
    .safeAreaInset(edge: .top) { Color.clear.frame(height: 52) }
    .task { hot = (try? await TiebaEntry.hotThreadTitles()) ?? [] }
  }

  private func submit(_ keyword: String) {
    let trimmed = keyword.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return }
    onSearch(trimmed)
  }
}

// MARK: - 共用「我的」页
//
// 顶栏三段式（包 D）：左粗体「我的」/ 中搜索设置项（输入过滤
// 设置项）/ 右「关注用户」入口（包 E 四平台关注列表聚合页）。
// 账号区（微博/贴吧/知乎/X 顺序，用户 2026-12-22 17:26 定）
// 在上：点账号进各自统一用户页（本人主页），左滑删除移除该
// 账号登录态（二次确认），昵称下不冗余显示平台名（右侧徽标
// 保留），四账号下「添加账号」弹平台选择直达网页登录。
// 全部设置按功能模块分区内嵌在下（包 F）。

struct ShellAccountRow: Identifiable, Equatable {
  let platform: ShellPlatform
  var name: String?
  var avatarURL: URL?
  var isLoggedIn: Bool
  var detail: String?
  /// 本人统一用户页路由（已登录才有）。
  var authorRoute: UnifiedAuthorRoute?
  /// 微博/X 账号移除标识（"weibo:<uid>" / "x:<uid>"）。
  var managedID: String?
  var id: String { platform.rawValue }
}

/// 添加账号 / 未登录点账号行的登录宿主平台。
private enum ShellLoginPlatform: String, Identifiable {
  case weibo, tieba, zhihu, x
  var id: String { rawValue }
  var label: String {
    switch self {
    case .weibo: return "微博"
    case .tieba: return "贴吧"
    case .zhihu: return "知乎"
    case .x: return "X"
    }
  }
}


/// 我的页账号摘要模型（阶段0止血第14项）：旧 reload 全串行
/// await（贴吧→知乎网络→微博资料→X 资料）最后一次性赋值，
/// 首次进「我的」账号区空白数秒。现：缓存摘要先上屏，
/// 本地摘要（微博/X 同步）立即赋值，贴吧/知乎摘要与微博/X
/// 资料补全并行异步、各自完成即更新对应行，不堵赋值。
@MainActor
@Observable
final class MyAccountsModel {
  /// 单例 store（统一化）：我的页两处实例共用一份摘要，
  /// 身份 churn 不再重建模型/重拉网络（闪烁根源之一）。
  static let shared = MyAccountsModel()
  private(set) var rows: [ShellAccountRow]
  private var generation = 0
  private var lastLoadedAt: Date?
  private var isReloading = false

  /// 进页面只在过期（5 分钟）或从未加载时刷新；下拉/登录/
  /// 移除走 force。避免每次切页签全量 reload 逐行闪。
  func loadIfNeeded() async {
    if let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < 300 {
      return
    }
    await reload()
  }

  init() {
    rows = Self.cachedRows() ?? Self.placeholderRows()
  }

  func reload() async {
    guard !isReloading else { return }
    isReloading = true
    defer {
      isReloading = false
      lastLoadedAt = Date()
    }
    generation += 1
    let gen = generation
    // 本地摘要立即上屏：微博/X 同步读本机账号，贴吧/知乎先
    // 沿用缓存行（无缓存为占位行），不等任何网络。
    let weibo = WeiboEntry.accountSummary(feed: "weibo")
    let x = WeiboEntry.accountSummary(feed: "x")
    let cachedTieba = rows.first { $0.platform == .tieba }
    let cachedZhihu = rows.first { $0.platform == .zhihu }
    // 头像/昵称先沿用缓存补全结果，避免刷新时闪回占位图标。
    let cachedWeibo = rows.first { $0.platform == .weibo }
    let cachedX = rows.first { $0.platform == .x }
    let firstFrame: [ShellAccountRow] = [
      Self.weiboRow(
        weibo,
        name: weibo.isLoggedIn ? (cachedWeibo?.name ?? weibo.name) : weibo.name,
        avatarURL: weibo.isLoggedIn ? cachedWeibo?.avatarURL : nil,
        detail: weibo.isLoggedIn ? cachedWeibo?.detail : nil),
      cachedTieba ?? Self.placeholderRow(.tieba),
      cachedZhihu ?? Self.placeholderRow(.zhihu),
      Self.xRow(
        x,
        name: x.isLoggedIn ? (cachedX?.name ?? x.name) : x.name,
        avatarURL: x.isLoggedIn ? cachedX?.avatarURL : nil,
        detail: x.isLoggedIn ? (cachedX?.detail ?? x.detail) : x.detail),
    ]
    if rows != firstFrame { rows = firstFrame }

    // 异步补资料并行：谁先回来先更新哪行。
    await withTaskGroup(of: Void.self) { group in
      group.addTask { @MainActor in
        let tieba = await TiebaEntry.accountSummary()
        guard gen == self.generation else { return }
        self.update(.tieba, Self.tiebaRow(tieba))
      }
      group.addTask { @MainActor in
        let zhihu = await ZhihuEntry.accountSummary()
        guard gen == self.generation else { return }
        self.update(.zhihu, Self.zhihuRow(zhihu))
      }
      if weibo.isLoggedIn {
        group.addTask { @MainActor in
          guard let profile = try? await WeiboEntry.ownProfile(),
            gen == self.generation
          else { return }
          self.update(.weibo, Self.weiboRow(
            weibo,
            name: profile.name.isEmpty ? weibo.name : profile.name,
            avatarURL: profile.avatarURL))
        }
      }
      if x.isLoggedIn {
        group.addTask { @MainActor in
          guard let profile = try? await XUnifiedAdapter().ownProfile(),
            gen == self.generation
          else { return }
          self.update(.x, Self.xRow(
            x,
            name: profile.author.name.isEmpty ? x.name : profile.author.name,
            avatarURL: profile.author.avatarURL,
            detail: profile.author.handle ?? x.detail))
        }
      }
    }
    if gen == generation { saveCache() }
  }

  private func update(_ platform: ShellPlatform, _ row: ShellAccountRow) {
    // 差异才发布：内容未变不触发 List 重渲染（闪烁根源）。
    if let index = rows.firstIndex(where: { $0.platform == platform }),
      rows[index] != row
    {
      rows[index] = row
    }
  }

  // MARK: 行构造（顺序微博/贴吧/知乎/X，用户 2026-12-22 定）

  private static func placeholderRow(_ platform: ShellPlatform) -> ShellAccountRow {
    ShellAccountRow(platform: platform, name: nil, avatarURL: nil, isLoggedIn: false, detail: nil)
  }

  private static func placeholderRows() -> [ShellAccountRow] {
    [ShellPlatform.weibo, .tieba, .zhihu, .x].map(placeholderRow)
  }

  private static func weiboRow(
    _ summary: WeiboAccountSummary, name: String?, avatarURL: URL?,
    detail: String? = nil
  ) -> ShellAccountRow {
    ShellAccountRow(
      platform: .weibo, name: name, avatarURL: avatarURL ?? summary.avatarURL,
      isLoggedIn: summary.isLoggedIn, detail: detail ?? summary.detail,
      authorRoute: summary.id.map {
        UnifiedAuthorRoute(
          platform: .weibo, authorID: $0, name: name ?? "",
          avatarURL: avatarURL ?? summary.avatarURL)
      },
      managedID: summary.id.map { "weibo:\($0)" })
  }

  private static func xRow(
    _ summary: WeiboAccountSummary, name: String?, avatarURL: URL?, detail: String?
  ) -> ShellAccountRow {
    ShellAccountRow(
      platform: .x, name: name, avatarURL: avatarURL ?? summary.avatarURL,
      isLoggedIn: summary.isLoggedIn, detail: detail,
      authorRoute: summary.id.map {
        UnifiedAuthorRoute(
          platform: .x, authorID: $0, name: name ?? "",
          handle: summary.handle.map { "@\($0)" },
          avatarURL: avatarURL ?? summary.avatarURL,
          owner: "x:\($0)")
      },
      managedID: summary.id.map { "x:\($0)" })
  }

  private static func tiebaRow(_ summary: TiebaAccountSummary) -> ShellAccountRow {
    ShellAccountRow(
      platform: .tieba, name: summary.name, avatarURL: summary.avatarURL,
      isLoggedIn: summary.isLoggedIn, detail: summary.detail,
      authorRoute: summary.id.map {
        UnifiedAuthorRoute(
          platform: .tieba, authorID: $0, name: summary.name ?? "",
          avatarURL: summary.avatarURL, portrait: summary.portrait)
      })
  }

  private static func zhihuRow(_ summary: ZhihuAccountSummary) -> ShellAccountRow {
    ShellAccountRow(
      platform: .zhihu, name: summary.name, avatarURL: summary.avatarURL,
      isLoggedIn: summary.isLoggedIn, detail: summary.detail,
      authorRoute: summary.profileKey.map {
        UnifiedAuthorRoute(
          platform: .zhihu, authorID: $0, name: summary.name ?? "",
          avatarURL: summary.avatarURL)
      })
  }

  // MARK: 本地缓存（下次打开立即上屏）

  private struct CachedRow: Codable {
    var platform: String
    var name: String?
    var avatarURL: String?
    var isLoggedIn: Bool
    var detail: String?
    var authorID: String?
    var portrait: String?
    var handle: String?
    var owner: String?
    var managedID: String?
  }

  private static let cacheKey = "shell.myAccountsCache.v1"

  private func saveCache() {
    let cached = rows.map { row in
      CachedRow(
        platform: row.platform.rawValue, name: row.name,
        avatarURL: row.avatarURL?.absoluteString,
        isLoggedIn: row.isLoggedIn, detail: row.detail,
        authorID: row.authorRoute?.authorID,
        portrait: row.authorRoute?.portrait,
        handle: row.authorRoute?.handle,
        owner: row.authorRoute?.owner,
        managedID: row.managedID)
    }
    if let data = try? JSONEncoder().encode(cached) {
      UserDefaults.standard.set(data, forKey: Self.cacheKey)
    }
  }

  private static func cachedRows() -> [ShellAccountRow]? {
    guard let data = UserDefaults.standard.data(forKey: cacheKey),
      let cached = try? JSONDecoder().decode([CachedRow].self, from: data),
      cached.count == 4
    else { return nil }
    let platforms: [ShellPlatform] = [.weibo, .tieba, .zhihu, .x]
    return zip(platforms, cached).map { platform, row in
      let avatarURL = row.avatarURL.flatMap(URL.init(string:))
      let unified: UnifiedPlatform
      switch platform {
      case .weibo: unified = .weibo
      case .tieba: unified = .tieba
      case .zhihu: unified = .zhihu
      case .x: unified = .x
      case .aggregate: unified = .weibo
      }
      return ShellAccountRow(
        platform: platform, name: row.name, avatarURL: avatarURL,
        isLoggedIn: row.isLoggedIn, detail: row.detail,
        authorRoute: row.authorID.map {
          UnifiedAuthorRoute(
            platform: unified, authorID: $0, name: row.name ?? "",
            handle: row.handle, avatarURL: avatarURL,
            owner: row.owner ?? "", portrait: row.portrait)
        },
        managedID: row.managedID)
    }
  }
}

struct MyPageView: View {
  /// 兼容旧入口回调（包 D 后账号行走统一用户页/登录宿主，
  /// 不再经此切换平台 override；保留参数防壳层调用点大改）。
  let onOpenAccount: (ShellPlatform, Bool) -> Void

  private var accountsModel: MyAccountsModel { MyAccountsModel.shared }
  private var accounts: [ShellAccountRow] { accountsModel.rows }
  @State private var settingsQuery = ""
  @State private var authorRoute: UnifiedAuthorRoute?
  @State private var showingFollowingUsers = false
  @State private var showingAddAccount = false
  @State private var loginPlatform: ShellLoginPlatform?
  @State private var removingAccount: ShellAccountRow?
  @State private var removeError: String?

  private var filteringSettings: Bool {
    !settingsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    NavigationStack {
      List {
        if !filteringSettings {
          Section {
            ForEach(accounts) { account in
              accountRow(account)
            }
            Button { showingAddAccount = true } label: {
              Label("添加账号", systemImage: "plus.circle")
                .foregroundStyle(.primary)
            }
          } header: {
            Text("账号")
          }
        }

        UnifiedSettingsView(accounts: accounts, filter: settingsQuery)
      }
      .toolbar(.hidden, for: .navigationBar)
      .safeAreaInset(edge: .top, spacing: 0) {
        ShellTopBar(title: "我的") {
          ShellTopBarSearchField(
            placeholder: "搜索设置项", text: $settingsQuery)
        } trailing: {
          Button { showingFollowingUsers = true } label: {
            Label("关注用户", systemImage: "person.2")
              .font(.subheadline.weight(.semibold))
              .padding(.horizontal, 12)
              .frame(height: 36)
              .glassEffect(.regular.interactive(), in: .capsule)
          }
          .accessibilityLabel("关注用户")
        }
      }
      .navigationDestination(item: $authorRoute) { route in
        UnifiedAuthorDestinationView(route: route)
      }
      .navigationDestination(isPresented: $showingFollowingUsers) {
        FollowingUsersView()
      }
    }
    .confirmationDialog(
      "添加账号", isPresented: $showingAddAccount, titleVisibility: .visible
    ) {
      ForEach([ShellLoginPlatform.weibo, .tieba, .zhihu, .x]) { platform in
        Button(platform.label) { loginPlatform = platform }
      }
      Button("取消", role: .cancel) {}
    }
    .confirmationDialog(
      removingAccount.map { "移除\($0.platform.rawValue)账号？" } ?? "移除账号？",
      isPresented: Binding(
        get: { removingAccount != nil },
        set: { if !$0 { removingAccount = nil } }),
      titleVisibility: .visible
    ) {
      Button("移除登录状态", role: .destructive) {
        if let account = removingAccount {
          removingAccount = nil
          Task { await remove(account) }
        }
      }
      Button("取消", role: .cancel) { removingAccount = nil }
    } message: {
      Text("只清除本机保存的该账号登录状态，不影响平台账号本身；之后可重新添加。")
    }
    .alert("移除失败", isPresented: Binding(
      get: { removeError != nil },
      set: { if !$0 { removeError = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: {
      Text(removeError ?? "")
    }
    .sheet(item: $loginPlatform, onDismiss: { Task { await reload() } }) { platform in
      loginHost(platform)
        .ignoresSafeArea()
    }
    .task { await accountsModel.loadIfNeeded() }
    .refreshable { await reload() }
  }

  @ViewBuilder
  private func accountRow(_ account: ShellAccountRow) -> some View {
    Button {
      if account.isLoggedIn, let route = account.authorRoute {
        authorRoute = route
      } else {
        switch account.platform {
        case .weibo: loginPlatform = .weibo
        case .tieba: loginPlatform = .tieba
        case .zhihu: loginPlatform = .zhihu
        case .x: loginPlatform = .x
        case .aggregate:
          onOpenAccount(account.platform, account.isLoggedIn)
        }
      }
    } label: {
      HStack(spacing: 12) {
        CachedRemoteImage(url: account.avatarURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Image(systemName: account.platform.icon)
            .frame(width: 40, height: 40)
            .background(account.platform.tint.opacity(0.14), in: Circle())
            .foregroundStyle(account.platform.tint)
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())

        VStack(alignment: .leading, spacing: 2) {
          Text(account.isLoggedIn ? (account.name ?? account.platform.rawValue) : "未登录")
            .foregroundStyle(.primary)
          // 昵称下不冗余显示平台名（右侧徽标已标明）；
          // detail 只显示 @handle / headline / 过期提示。
          if let detail = account.detail, !detail.isEmpty,
            detail != account.platform.rawValue
          {
            Text(detail)
              .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        Spacer()
        Text(account.platform.rawValue)
          .font(.caption2.weight(.semibold))
          .padding(.horizontal, 8).padding(.vertical, 3)
          .background(account.platform.tint.opacity(0.14), in: Capsule())
          .foregroundStyle(account.platform.tint)
        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if account.isLoggedIn {
        Button(role: .destructive) {
          removingAccount = account
        } label: {
          Image(systemName: "trash")
        }
        .accessibilityLabel("移除\(account.platform.rawValue)账号登录状态")
      }
    }
  }

  /// 各平台现有登录宿主（直达网页登录界面）。
  @ViewBuilder
  private func loginHost(_ platform: ShellLoginPlatform) -> some View {
    switch platform {
    case .weibo:
      CachedHostedViewController(
        make: { WeiboEntry.makeLoginViewController(feed: "weibo") })
    case .x:
      CachedHostedViewController(
        make: { WeiboEntry.makeLoginViewController(feed: "x") })
    case .zhihu:
      CachedHostedViewController(
        make: { ZhihuEntry.makeLoginViewController() })
    case .tieba:
      CachedHostedViewController(
        make: { TiebaEntry.makeLoginViewController() })
    }
  }

  /// 左滑删除 = 移除该账号本机登录态（各平台同一路径：
  /// 微博/X removeAccount、知乎 logout、贴吧 logout）。
  private func remove(_ account: ShellAccountRow) async {
    do {
      switch account.platform {
      case .weibo, .x:
        guard let managedID = account.managedID else {
          throw UnifiedAuthorError.message("找不到该账号的登录记录")
        }
        try await WeiboEntry.removeAccount(id: managedID)
      case .zhihu:
        ZhihuEntry.logout()
      case .tieba:
        try await TiebaEntry.logout()
      case .aggregate:
        break
      }
      await reload()
    } catch {
      removeError = error.localizedDescription
    }
  }

  private func reload() async {
    await accountsModel.reload()
  }
}

// MARK: - 统一设置（一套新应用设置，不是四套）
//
// 包 F（用户 2026-12-22 17:29 定）：按功能模块分区，不再
// 「全局上 / 分 App 下」分块重复；同类项合并一项管四平台，
// 改动同步写入各平台原 store 同键，读统一值；某平台无对应项
// 时该项只作用于有项平台并标注。平台独有项保留并标注平台名。
// 账号区在「我的」页本体，账号管理入口只在「账号与数据」
// 分区保留一份（账号区下重复入口已删）。
// 分区：外观 / 阅读 / 启动与刷新 / 内容过滤 / 屏蔽 /
// 互动与发布 / 通知与签到 / 账号与数据 / 检测更新 / 关于。

struct UnifiedSettingsView: View {
  let accounts: [ShellAccountRow]
  /// 我的页顶栏搜索设置项的过滤词（包 D）：空 = 全部显示，
  /// 非空只显示标题/关键词命中的设置项（分区随之显隐）。
  var filter: String = ""

  private var query: String {
    filter.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func show(_ keywords: String...) -> Bool {
    // 双向包含：搜「知乎字号」也能命中合并项「字号」。
    query.isEmpty || query == "设置" || keywords.contains {
      $0.localizedCaseInsensitiveContains(query)
        || query.localizedCaseInsensitiveContains($0)
    }
  }

  @AppStorage("shell.themeMode") private var themeMode = "system"
  @AppStorage(UnifiedSettings.showSensitiveMediaKey)
  private var showSensitiveMedia = false
  @AppStorage(UnifiedSettings.refreshOnLaunchKey)
  private var refreshOnLaunch = false
  @State private var weibo = WeiboEntry.settingsSnapshot()
  @State private var zhihu = ZhihuEntry.settingsSnapshot()
  @State private var tieba = TiebaEntry.settingsSnapshot()
  @State private var confirmingClearCache = false
  @State private var confirmingTiebaLogout = false
  @State private var tiebaLoggedOut = false
  @State private var tiebaLogoutError: String?
  @State private var signText = TiebaEntry.signProgressText()
  @State private var isSigning = TiebaEntry.isSigning
  @State private var signObserverID: UUID?

  private var tiebaLoggedIn: Bool {
    !tiebaLoggedOut
      && (accounts.first { $0.platform == .tieba }?.isLoggedIn ?? false)
  }

  var body: some View {
    Group {
      // MARK: 外观（主题/字号/图片质量/缓存上限，一项管四平台）
      if show("外观", "主题", "深色", "浅色", "字号", "图片", "缓存", "知乎", "贴吧", "微博") {
        Section {
          if show("外观", "主题", "深色", "浅色") {
            Picker("主题", selection: $themeMode) {
              Text("跟随系统").tag("system")
              Text("浅色").tag("light")
              Text("深色").tag("dark")
            }
          }
          if show("字号", "字体大小", "知乎", "贴吧", "微博") {
            Picker("字号", selection: unifiedFontSizeBinding) {
              Text("特小").tag("extraSmall")
              Text("小").tag("small")
              Text("标准").tag("standard")
              Text("大").tag("large")
              Text("特大").tag("extraLarge")
            }
          }
          if show("图片质量", "原图", "省流量", "手动加载", "贴吧", "微博") {
            Picker("图片质量", selection: unifiedImageQualityBinding) {
              Text("手动加载（贴吧）").tag("manual")
              Text("省流量").tag("dataSaver")
              Text("标准").tag("standard")
              Text("原图").tag("original")
            }
          }
          if show("缓存", "图片缓存") {
            Picker(
              "图片缓存上限（微博 / X）",
              selection: weiboIntBinding(\.imageCacheLimitMB)
            ) {
              ForEach([100, 300, 500, 1024], id: \.self) { mb in
                Text(mb >= 1024 ? "1 GB" : "\(mb) MB").tag(mb)
              }
            }
          }
          if show("缓存", "清除") {
            Button("清除图片缓存（微博 / X）") { confirmingClearCache = true }
              .badge(Text(weibo.imageCacheUsageText))
          }
        } header: {
          Text("外观")
        }
      }

      // MARK: 阅读
      if show("阅读", "字体", "实况", "自动播放") {
        Section {
          if show("阅读", "字体", "贴吧") {
            NavigationLink {
              TiebaReadingSettingsView(tieba: $tieba)
            } label: {
              Label("贴吧阅读设置（字体/间距/回复排序）", systemImage: "textformat.size")
            }
          }
          if show("实况", "自动播放") {
            Toggle(
              "自动播放实况照片（微博 / X）",
              isOn: weiboBoolBinding(\.autoplayLivePhotos))
          }
        } header: {
          Text("阅读")
        }
      }

      // MARK: 启动与刷新
      if show("启动", "刷新", "缓存") {
        Section {
          Toggle("进入应用立刻刷新", isOn: $refreshOnLaunch)
        } header: {
          Text("启动与刷新")
        }
      }

      // MARK: 内容过滤
      if show("内容过滤", "媒体", "敏感", "质量过滤", "盐选", "占位") {
        Section {
          if show("敏感", "媒体") {
            Toggle("显示被标记为敏感内容的媒体", isOn: $showSensitiveMedia)
          }
          if show("质量过滤", "知乎") {
            Toggle("知乎质量过滤", isOn: zhihuBoolBinding(\.qualityFilter))
          }
          if show("盐选", "付费") {
            Toggle("屏蔽知乎盐选付费内容", isOn: zhihuBoolBinding(\.blockPaidContent))
          }
          if show("占位", "屏蔽") {
            Toggle(
              "显示被屏蔽内容占位（知乎）",
              isOn: zhihuBoolBinding(\.showFilteredPlaceholder))
          }
        } header: {
          Text("内容过滤")
        }
      }

      // MARK: 屏蔽（词/用户/吧合并入口）
      if show("屏蔽", "过滤词", "关键词", "用户", "吧") {
        Section {
          NavigationLink {
            BlocklistHubView(weibo: $weibo, zhihu: $zhihu, tieba: $tieba)
          } label: {
            HStack {
              Text("屏蔽管理（词 / 用户 / 吧）")
              Spacer()
              Text(blocklistSummary).foregroundStyle(.secondary)
            }
          }
        } header: {
          Text("屏蔽")
        }
      }

      // MARK: 互动与发布（贴吧独有开关）
      if show("发帖", "回帖", "点赞", "互动", "发布") {
        Section {
          if show("发帖") {
            Toggle("允许发帖（贴吧）", isOn: tiebaBoolBinding(\.newThreadsEnabled) {
              TiebaEntry.updateSettings(newThreadsEnabled: $0)
            })
          }
          if show("回帖") {
            Toggle("允许回帖（贴吧）", isOn: tiebaBoolBinding(\.repliesEnabled) {
              TiebaEntry.updateSettings(repliesEnabled: $0)
            })
          }
          if show("点赞") {
            Toggle("允许点赞（贴吧）", isOn: tiebaBoolBinding(\.likesEnabled) {
              TiebaEntry.updateSettings(likesEnabled: $0)
            })
          }
        } header: {
          Text("互动与发布")
        }
      }

      // MARK: 通知与签到
      if show("通知", "签到", "角标") {
        Section {
          if show("签到") {
            Toggle(
              "每日自动签到（贴吧）",
              isOn: tiebaBoolBinding(\.automaticSignEnabled) {
                TiebaEntry.updateSettings(automaticSignEnabled: $0)
              })
            Button {
              TiebaEntry.startSignAll()
              isSigning = true
              signText = "正在签到…"
            } label: {
              HStack {
                Label("立即签到（贴吧）", systemImage: "hand.tap")
                Spacer()
                if isSigning { ProgressView().controlSize(.small) }
              }
            }
            .disabled(isSigning || !tiebaLoggedIn)
            if let signText {
              Text(signText).font(.footnote).foregroundStyle(.secondary)
            }
          }
        } header: {
          Text("通知与签到")
        }
      }

      // MARK: 账号与数据
      if show("账号", "数据", "本地保存", "退出", "登录") {
        Section {
          if show("账号", "微博", "X") {
            NavigationLink {
              WeiboAccountsSettingsView()
            } label: {
              Label("微博 / X 账号管理", systemImage: "person.2")
            }
          }
          if show("本地保存", "贴吧", "数据") {
            NavigationLink {
              TiebaSavedThreadsSettingsView {
                tieba = TiebaEntry.settingsSnapshot()
              }
            } label: {
              HStack {
                Label("贴吧本地保存的帖子", systemImage: "internaldrive")
                Spacer()
                Text("\(tieba.savedThreadCount) 个").foregroundStyle(.secondary)
              }
            }
          }
          if tiebaLoggedIn, show("退出", "登录", "贴吧") {
            Button("退出贴吧登录", role: .destructive) {
              confirmingTiebaLogout = true
            }
          }
        } header: {
          Text("账号与数据")
        }
      }

      #if DEBUG
        Section {
          LabeledContent("微博 / X 开发者诊断", value: "未搬")
        } header: {
          Text("开发者")
        }
      #endif

      // MARK: 检测更新（关于上面）
      if show("检测更新", "更新", "版本", "下载") {
        UpdateCheckSection()
      }

      // MARK: 关于（最底）
      if show("关于", "版本", "隐私", "许可", "条款", "上游", "开源") {
        AboutSection()
      }
    }
    .confirmationDialog("清除图片缓存", isPresented: $confirmingClearCache, titleVisibility: .visible) {
      Button("清除", role: .destructive) {
        Task {
          await WeiboEntry.clearImageCache()
          weibo = WeiboEntry.settingsSnapshot()
        }
      }
    } message: {
      Text("已下载的微博 / X 图片会被删除，之后浏览时重新下载。")
    }
    .confirmationDialog("退出贴吧登录？", isPresented: $confirmingTiebaLogout, titleVisibility: .visible) {
      Button("退出登录", role: .destructive) {
        Task {
          do {
            try await TiebaEntry.logout()
            tiebaLoggedOut = true
          } catch {
            tiebaLogoutError = error.localizedDescription
          }
        }
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("这会清除本机保存的百度登录状态。")
    }
    .alert("退出贴吧失败", isPresented: Binding(
      get: { tiebaLogoutError != nil },
      set: { if !$0 { tiebaLogoutError = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: {
      Text(tiebaLogoutError ?? "")
    }
    .onChange(of: themeMode) { _, mode in
      WeiboEntry.updateSettings(themeMode: mode)
      TiebaEntry.setAppearance(rawValue: mode)
    }
    .onAppear {
      weibo = WeiboEntry.settingsSnapshot()
      zhihu = ZhihuEntry.settingsSnapshot()
      tieba = TiebaEntry.settingsSnapshot()
      signText = TiebaEntry.signProgressText()
      isSigning = TiebaEntry.isSigning
      if signObserverID == nil {
        signObserverID = TiebaEntry.addSignProgressObserver { text in
          signText = text
          isSigning = TiebaEntry.isSigning
        }
      }
    }
    .onDisappear {
      if let signObserverID {
        TiebaEntry.removeSignProgressObserver(signObserverID)
        self.signObserverID = nil
      }
    }
  }

  private var blocklistSummary: String {
    let total = weibo.filterKeywords.count + zhihu.blockedKeywords.count
      + zhihu.blockedUsers.count + tieba.blocklist.count
    return "\(total) 条"
  }

  // MARK: 合并项绑定（一项管四平台，同步写入各原 store 同键）

  /// 字号统一档位：读微博 / X 档位为准；改动同步微博 / X
  /// textSize、知乎正文字号（14/16/17/19/21）、贴吧阅读字号
  /// （无特小档，映射 small）。只在用户改动时写入，不动已有
  /// 各平台原值之外的任何设置。
  private var unifiedFontSizeBinding: Binding<String> {
    Binding(
      get: { weibo.textSize },
      set: { level in
        weibo.textSize = level
        WeiboEntry.updateSettings(textSize: level)
        let zhihuSize: Double
        switch level {
        case "extraSmall": zhihuSize = 14
        case "small": zhihuSize = 16
        case "large": zhihuSize = 19
        case "extraLarge": zhihuSize = 21
        default: zhihuSize = 17
        }
        zhihu.fontSize = zhihuSize
        ZhihuEntry.updateSettings(fontSize: zhihuSize)
        let tiebaSize = level == "extraSmall" ? "small" : level
        tieba.readingFontSize = tiebaSize
        TiebaEntry.updateSettings(readingFontSize: tiebaSize)
      })
  }

  /// 图片质量统一档位：贴吧手动加载时显示手动档，其余读
  /// 微博 / X 档位；改动同步微博 / X imageQuality 与贴吧
  /// 媒体加载（manual/dataSaving/automatic）。知乎无对应项。
  private var unifiedImageQualityBinding: Binding<String> {
    Binding(
      get: {
        tieba.readingMediaLoading == "manual" ? "manual" : weibo.imageQuality
      },
      set: { level in
        switch level {
        case "manual":
          weibo.imageQuality = "dataSaver"
          WeiboEntry.updateSettings(imageQuality: "dataSaver")
          tieba.readingMediaLoading = "manual"
          TiebaEntry.updateSettings(readingMediaLoading: "manual")
        case "dataSaver":
          weibo.imageQuality = "dataSaver"
          WeiboEntry.updateSettings(imageQuality: "dataSaver")
          tieba.readingMediaLoading = "dataSaving"
          TiebaEntry.updateSettings(readingMediaLoading: "dataSaving")
        case "original":
          weibo.imageQuality = "original"
          WeiboEntry.updateSettings(imageQuality: "original")
          tieba.readingMediaLoading = "automatic"
          TiebaEntry.updateSettings(readingMediaLoading: "automatic")
        default:
          weibo.imageQuality = "standard"
          WeiboEntry.updateSettings(imageQuality: "standard")
          tieba.readingMediaLoading = "automatic"
          TiebaEntry.updateSettings(readingMediaLoading: "automatic")
        }
      })
  }

  // MARK: 单平台绑定（改动即同步模块原 store）

  private func weiboBoolBinding(_ key: WritableKeyPath<WeiboSettingsSnapshot, Bool>) -> Binding<Bool> {
    Binding(
      get: { weibo[keyPath: key] },
      set: { value in
        weibo[keyPath: key] = value
        WeiboEntry.updateSettings(autoplayLivePhotos: value)
      })
  }

  private func weiboIntBinding(_ key: WritableKeyPath<WeiboSettingsSnapshot, Int>) -> Binding<Int> {
    Binding(
      get: { weibo[keyPath: key] },
      set: { value in
        weibo[keyPath: key] = value
        WeiboEntry.updateSettings(imageCacheLimitMB: value)
      })
  }

  private func zhihuBoolBinding(_ key: WritableKeyPath<ZhihuSettingsSnapshot, Bool>) -> Binding<Bool> {
    Binding(
      get: { zhihu[keyPath: key] },
      set: { value in
        zhihu[keyPath: key] = value
        ZhihuEntry.updateSettings(
          qualityFilter: key == \.qualityFilter ? value : nil,
          blockPaidContent: key == \.blockPaidContent ? value : nil,
          showFilteredPlaceholder: key == \.showFilteredPlaceholder ? value : nil)
      })
  }

  private func tiebaBoolBinding(
    _ key: WritableKeyPath<TiebaSettingsSnapshot, Bool>,
    update: @escaping (Bool) -> Void
  ) -> Binding<Bool> {
    Binding(
      get: { tieba[keyPath: key] },
      set: { value in
        tieba[keyPath: key] = value
        update(value)
      })
  }
}

// MARK: - 统一设置子页：屏蔽管理（词/用户/吧合并入口）

struct BlocklistHubView: View {
  @Binding var weibo: WeiboSettingsSnapshot
  @Binding var zhihu: ZhihuSettingsSnapshot
  @Binding var tieba: TiebaSettingsSnapshot

  var body: some View {
    List {
      Section {
        NavigationLink {
          KeywordListEditorView(
            title: "微博 / X 内容过滤",
            prompt: "添加过滤关键词",
            emptyText: "暂无过滤关键词",
            maxCount: 100, maxLength: 200,
            keywords: weibo.filterKeywords
          ) { updated in
            WeiboEntry.updateSettings(filterKeywords: updated)
            weibo = WeiboEntry.settingsSnapshot()
          }
        } label: {
          HStack {
            Text("微博 / X 过滤关键词")
            Spacer()
            Text("\(weibo.filterKeywords.count) 个").foregroundStyle(.secondary)
          }
        }
      } header: {
        Text("微博 / X")
      }

      Section {
        NavigationLink {
          ZhihuBlocklistSettingsView(zhihu: $zhihu)
        } label: {
          HStack {
            Text("知乎屏蔽词与用户")
            Spacer()
            Text("\(zhihu.blockedKeywords.count) 个屏蔽词 · \(zhihu.blockedUsers.count) 个用户")
              .foregroundStyle(.secondary)
          }
        }
      } header: {
        Text("知乎")
      }

      Section {
        NavigationLink {
          TiebaBlocklistSettingsView(tieba: $tieba)
        } label: {
          HStack {
            Text("贴吧屏蔽关键词 / 用户 / 吧")
            Spacer()
            Text("\(tieba.blocklist.count) 条").foregroundStyle(.secondary)
          }
        }
      } header: {
        Text("贴吧")
      }
    }
    .navigationTitle("屏蔽管理")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      weibo = WeiboEntry.settingsSnapshot()
      zhihu = ZhihuEntry.settingsSnapshot()
      tieba = TiebaEntry.settingsSnapshot()
    }
  }
}

// MARK: - 统一设置子页：关键词列表（微博 / X 过滤词）

struct KeywordListEditorView: View {
  let title: String
  let prompt: String
  let emptyText: String
  var maxCount: Int? = nil
  var maxLength: Int? = nil
  @State private var keywords: [String]
  let onChange: ([String]) -> Void
  @State private var input = ""

  init(
    title: String, prompt: String, emptyText: String,
    maxCount: Int? = nil, maxLength: Int? = nil,
    keywords: [String], onChange: @escaping ([String]) -> Void
  ) {
    self.title = title
    self.prompt = prompt
    self.emptyText = emptyText
    self.maxCount = maxCount
    self.maxLength = maxLength
    _keywords = State(initialValue: keywords)
    self.onChange = onChange
  }

  var body: some View {
    List {
      Section {
        HStack(spacing: 8) {
          TextField(prompt, text: $input)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(add)
          Button("添加", action: add)
            .disabled(trimmedInput.isEmpty || isFull)
        }
        if keywords.isEmpty {
          Text(emptyText).foregroundStyle(.secondary)
        } else {
          ForEach(keywords, id: \.self) { keyword in
            Text(keyword)
          }
          .onDelete { offsets in
            keywords.remove(atOffsets: offsets)
            onChange(keywords)
          }
        }
      }
    }
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { EditButton() }
  }

  private var trimmedInput: String {
    var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if let maxLength { value = String(value.prefix(maxLength)) }
    return value
  }

  private var isFull: Bool {
    if let maxCount { return keywords.count >= maxCount }
    return false
  }

  private func add() {
    let value = trimmedInput
    guard !value.isEmpty, !isFull else { return }
    // 与模块规范化一致地去重（不区分大小写），避免界面与存储不一致。
    guard !keywords.contains(where: {
      $0.lowercased() == value.lowercased()
    }) else {
      input = ""
      return
    }
    keywords.append(value)
    input = ""
    onChange(keywords)
  }
}

// MARK: - 统一设置子页：知乎屏蔽

struct ZhihuBlocklistSettingsView: View {
  @Binding var zhihu: ZhihuSettingsSnapshot
  @State private var input = ""

  var body: some View {
    List {
      Section {
        HStack(spacing: 8) {
          TextField("添加屏蔽词", text: $input)
            .onSubmit(add)
          Button("添加", action: add)
            .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if zhihu.blockedKeywords.isEmpty {
          Text("暂无屏蔽词").foregroundStyle(.secondary)
        } else {
          ForEach(zhihu.blockedKeywords, id: \.self) { keyword in
            Text(keyword)
          }
          .onDelete { offsets in
            var updated = zhihu.blockedKeywords
            updated.remove(atOffsets: offsets)
            ZhihuEntry.updateSettings(blockedKeywords: updated)
            zhihu = ZhihuEntry.settingsSnapshot()
          }
        }
      } header: {
        Text("屏蔽词")
      }

      Section {
        if zhihu.blockedUsers.isEmpty {
          Text("长按信息流中的内容可以屏蔽作者").foregroundStyle(.secondary)
        } else {
          ForEach(zhihu.blockedUsers) { user in
            Text(user.name)
          }
          .onDelete { offsets in
            let ids = offsets.map { zhihu.blockedUsers[$0].id }
            ZhihuEntry.updateSettings(removeBlockedUserIDs: ids)
            zhihu = ZhihuEntry.settingsSnapshot()
          }
        }
      } header: {
        Text("屏蔽用户")
      }
    }
    .navigationTitle("知乎屏蔽设置")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { EditButton() }
  }

  private func add() {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return }
    ZhihuEntry.updateSettings(blockedKeywords: zhihu.blockedKeywords + [value])
    zhihu = ZhihuEntry.settingsSnapshot()
    input = ""
  }
}

// MARK: - 统一设置子页：贴吧屏蔽

struct TiebaBlocklistSettingsView: View {
  @Binding var tieba: TiebaSettingsSnapshot
  @State private var inputs: [String: String] = [:]
  @State private var clearKind: String?

  private let kinds: [(kind: String, header: String, prompt: String, empty: String)] = [
    ("keyword", "关键词", "添加关键词", "暂无屏蔽关键词"),
    ("user", "用户", "添加用户名", "暂无屏蔽用户"),
    ("forum", "吧", "添加吧名", "暂无屏蔽的吧"),
  ]

  var body: some View {
    List {
      ForEach(kinds, id: \.kind) { section in
        blockSection(section)
      }
    }
    .navigationTitle("贴吧屏蔽设置")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { EditButton() }
    .confirmationDialog(
      "清空\(header(for: clearKind))屏蔽？",
      isPresented: Binding(
        get: { clearKind != nil },
        set: { if !$0 { clearKind = nil } }),
      titleVisibility: .visible
    ) {
      Button("清空", role: .destructive) {
        if let clearKind {
          TiebaEntry.clearBlocklist(kind: clearKind)
          tieba = TiebaEntry.settingsSnapshot()
        }
        clearKind = nil
      }
      Button("取消", role: .cancel) { clearKind = nil }
    } message: {
      Text("此操作只会删除本机保存的屏蔽规则。")
    }
  }

  @ViewBuilder
  private func blockSection(
    _ section: (kind: String, header: String, prompt: String, empty: String)
  ) -> some View {
    let entries = tieba.blocklist.filter { $0.kind == section.kind }
    Section {
      HStack(spacing: 8) {
        TextField(section.prompt, text: inputBinding(section.kind))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .onSubmit { add(section.kind) }
        Button("添加") { add(section.kind) }
          .disabled(trimmed(section.kind).isEmpty)
      }
      if entries.isEmpty {
        Text(section.empty).foregroundStyle(.secondary)
      } else {
        ForEach(entries) { entry in
          HStack {
            Text(entry.value)
            if entry.kind == "user", let userID = entry.userID {
              Spacer()
              Text("UID \(userID)").font(.footnote).foregroundStyle(.secondary)
            }
          }
        }
        .onDelete { offsets in
          TiebaEntry.removeBlocklistEntries(ids: offsets.map { entries[$0].id })
          tieba = TiebaEntry.settingsSnapshot()
        }
        Button("清空", role: .destructive) { clearKind = section.kind }
      }
    } header: {
      Text(section.header)
    }
  }

  private func header(for kind: String?) -> String {
    kinds.first { $0.kind == kind }?.header ?? ""
  }

  private func inputBinding(_ kind: String) -> Binding<String> {
    Binding(get: { inputs[kind] ?? "" }, set: { inputs[kind] = $0 })
  }

  private func trimmed(_ kind: String) -> String {
    (inputs[kind] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func add(_ kind: String) {
    let value = trimmed(kind)
    guard !value.isEmpty else { return }
    TiebaEntry.addBlocklistEntry(kind: kind, value: value)
    tieba = TiebaEntry.settingsSnapshot()
    inputs[kind] = ""
  }
}

// MARK: - 统一设置子页：贴吧阅读设置

struct TiebaReadingSettingsView: View {
  @Binding var tieba: TiebaSettingsSnapshot
  @State private var showsFontImporter = false
  @State private var isImportingFont = false
  @State private var pendingFontDeletion: TiebaImportedFontSummary?
  @State private var fontError: String?

  var body: some View {
    Form {
      Section {
        Picker("字体", selection: stringBinding(\.readingFontFamily) {
          TiebaEntry.updateSettings(readingFontFamily: $0)
        }) {
          ForEach(tieba.fontChoices) { choice in
            Text(choice.title).tag(choice.id)
          }
        }
        .pickerStyle(.menu)

        Button {
          showsFontImporter = true
        } label: {
          if isImportingFont {
            HStack {
              ProgressView().controlSize(.small)
              Text("正在导入")
            }
          } else {
            Label("导入字体", systemImage: "doc.badge.plus")
          }
        }
        .disabled(isImportingFont || !tieba.fontStoreReady)

        ForEach(tieba.importedFonts) { font in
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text(font.displayName).lineLimit(1)
              Text(font.postScriptName)
                .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button(role: .destructive) {
              pendingFontDeletion = font
            } label: {
              Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("删除字体\(font.displayName)")
          }
        }
      } header: {
        Text("字体")
      }

      Section {
        Picker("字号", selection: stringBinding(\.readingFontSize) {
          TiebaEntry.updateSettings(readingFontSize: $0)
        }) {
          Text("小").tag("small")
          Text("标准").tag("standard")
          Text("大").tag("large")
          Text("特大").tag("extraLarge")
        }
        .pickerStyle(.segmented)

        Picker("正文间距", selection: stringBinding(\.readingLineSpacing) {
          TiebaEntry.updateSettings(readingLineSpacing: $0)
        }) {
          Text("紧凑").tag("compact")
          Text("标准").tag("standard")
          Text("宽松").tag("relaxed")
        }
        .pickerStyle(.segmented)

        Text("阅读设置会应用到主贴、楼层回复和楼中楼正文。")
          .font(.system(size: previewFontSize))
          .lineSpacing(previewLineSpacing)
          .padding(.vertical, 4)
      } header: {
        Text("正文")
      }

      Section {
        Picker("帖子回复默认排序", selection: replySortBinding) {
          Text("热门").tag(2)
          Text("正序").tag(0)
          Text("倒序").tag(1)
        }
        .pickerStyle(.segmented)
      } header: {
        Text("回复")
      }

      Section {
        Picker("媒体加载", selection: stringBinding(\.readingMediaLoading) {
          TiebaEntry.updateSettings(readingMediaLoading: $0)
        }) {
          VStack(alignment: .leading, spacing: 2) {
            Text("自动加载")
            Text("自动加载媒体，失败时尝试备用地址")
              .font(.footnote).foregroundStyle(.secondary)
          }
          .tag("automatic")
          VStack(alignment: .leading, spacing: 2) {
            Text("节省流量")
            Text("自动加载预览，不额外请求备用原图")
              .font(.footnote).foregroundStyle(.secondary)
          }
          .tag("dataSaving")
          VStack(alignment: .leading, spacing: 2) {
            Text("手动加载")
            Text("仅在点击后加载媒体")
              .font(.footnote).foregroundStyle(.secondary)
          }
          .tag("manual")
        }
        .pickerStyle(.inline)
      } header: {
        Text("图片与视频")
      }

      Section {
        Button("恢复默认设置", role: .destructive) {
          TiebaEntry.resetReadingPreferences()
          tieba = TiebaEntry.settingsSnapshot()
        }
        .disabled(isDefaultReading)
      }
    }
    .navigationTitle("贴吧阅读设置")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { tieba = TiebaEntry.settingsSnapshot() }
    .fileImporter(
      isPresented: $showsFontImporter,
      allowedContentTypes: [UTType(filenameExtension: "ttf"), UTType(filenameExtension: "otf")]
        .compactMap { $0 },
      allowsMultipleSelection: false
    ) { result in
      handleFontImport(result)
    }
    .confirmationDialog(
      "删除这个字体？",
      isPresented: Binding(
        get: { pendingFontDeletion != nil },
        set: { if !$0 { pendingFontDeletion = nil } }),
      titleVisibility: .visible
    ) {
      if let pendingFontDeletion {
        Button("删除字体", role: .destructive) {
          do {
            try TiebaEntry.removeImportedReaderFont(
              postScriptName: pendingFontDeletion.postScriptName)
            tieba = TiebaEntry.settingsSnapshot()
          } catch {
            fontError = error.localizedDescription
          }
          self.pendingFontDeletion = nil
        }
      }
      Button("取消", role: .cancel) { pendingFontDeletion = nil }
    } message: {
      Text("删除后使用这个字体的阅读设置会恢复为系统默认。")
    }
    .alert("字体操作失败", isPresented: Binding(
      get: { fontError != nil },
      set: { if !$0 { fontError = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: {
      Text(fontError ?? "")
    }
  }

  private var isDefaultReading: Bool {
    tieba.readingFontFamily == "system" && tieba.readingFontSize == "standard"
      && tieba.readingLineSpacing == "standard" && tieba.readingReplySort == 2
      && tieba.readingMediaLoading == "automatic"
  }

  private var previewFontSize: CGFloat {
    switch tieba.readingFontSize {
    case "small": return 17 * 0.90
    case "large": return 17 * 1.12
    case "extraLarge": return 17 * 1.25
    default: return 17
    }
  }

  private var previewLineSpacing: CGFloat {
    switch tieba.readingLineSpacing {
    case "compact": return 3
    case "relaxed": return 6
    default: return 4
    }
  }

  private func stringBinding(
    _ key: WritableKeyPath<TiebaSettingsSnapshot, String>,
    update: @escaping (String) -> Void
  ) -> Binding<String> {
    Binding(
      get: { tieba[keyPath: key] },
      set: { value in
        tieba[keyPath: key] = value
        update(value)
      })
  }

  private var replySortBinding: Binding<Int> {
    Binding(
      get: { tieba.readingReplySort },
      set: { value in
        tieba.readingReplySort = value
        TiebaEntry.updateSettings(readingReplySort: value)
      })
  }

  private func handleFontImport(_ result: Result<[URL], Error>) {
    do {
      guard let url = try result.get().first, !isImportingFont else { return }
      isImportingFont = true
      Task {
        do {
          try await TiebaEntry.importReaderFont(from: url)
          tieba = TiebaEntry.settingsSnapshot()
        } catch {
          fontError = error.localizedDescription
        }
        isImportingFont = false
      }
    } catch {
      fontError = error.localizedDescription
    }
  }
}

// MARK: - 统一设置子页：贴吧本地保存的帖子（简单版）

struct TiebaSavedThreadsSettingsView: View {
  let onChanged: () -> Void
  @State private var entries = TiebaEntry.savedThreads()
  @State private var searchText = ""
  @State private var storageText: String?
  @State private var confirmingClear = false
  @State private var errorMessage: String?

  private var visibleEntries: [TiebaSavedThreadSummary] {
    let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !keyword.isEmpty else { return entries }
    return entries.filter {
      $0.title.localizedCaseInsensitiveContains(keyword)
        || $0.authorName.localizedCaseInsensitiveContains(keyword)
        || $0.forumName.localizedCaseInsensitiveContains(keyword)
    }
  }

  var body: some View {
    List {
      Section {
        if entries.isEmpty {
          Text("还没有本地保存。在帖子页右上角的更多菜单中选择“保存到本地”。")
            .foregroundStyle(.secondary)
        } else if visibleEntries.isEmpty {
          Text("没有匹配的帖子，换个标题、作者或贴吧名称搜索。")
            .foregroundStyle(.secondary)
        } else {
          ForEach(visibleEntries) { entry in
            VStack(alignment: .leading, spacing: 3) {
              Text(entry.title).lineLimit(2)
              Text("\(entry.forumName) · \(entry.authorName) · \(entry.replyCount) 回复")
                .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
              HStack(spacing: 8) {
                Text(entry.savedAt, format: .dateTime.year().month().day())
                if entry.newReplyCount > 0 {
                  Text("+\(entry.newReplyCount) 新回复")
                    .foregroundStyle(.orange)
                }
              }
              .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
            .swipeActions(edge: .trailing) {
              Button("删除", role: .destructive) { remove(entry) }
            }
          }
        }
        if let storageText {
          LabeledContent("占用空间", value: storageText)
        }
        if !entries.isEmpty {
          Button("清空全部", role: .destructive) { confirmingClear = true }
        }
      }
    }
    .navigationTitle("本地保存的帖子")
    .navigationBarTitleDisplayMode(.inline)
    .searchable(text: $searchText, prompt: "搜索标题、作者或贴吧")
    .toolbar { EditButton() }
    .task { await refreshStorage() }
    .confirmationDialog("清空全部本地保存？", isPresented: $confirmingClear, titleVisibility: .visible) {
      Button("清空全部", role: .destructive) {
        Task {
          do {
            try await TiebaEntry.clearSavedThreads()
            reload()
          } catch {
            errorMessage = error.localizedDescription
          }
        }
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("帖子快照和离线媒体都会从这台设备删除。")
    }
    .alert("操作失败", isPresented: Binding(
      get: { errorMessage != nil },
      set: { if !$0 { errorMessage = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: {
      Text(errorMessage ?? "")
    }
  }


  private func remove(_ entry: TiebaSavedThreadSummary) {
    Task {
      do {
        try await TiebaEntry.removeSavedThread(id: entry.id)
        reload()
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  private func reload() {
    entries = TiebaEntry.savedThreads()
    onChanged()
    Task { await refreshStorage() }
  }

  private func refreshStorage() async {
    let bytes = await TiebaEntry.savedThreadsStorageByteCount()
    storageText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }
}

// MARK: - 统一设置子页：微博 / X 账号管理

struct WeiboAccountsSettingsView: View {
  @State private var accounts = WeiboEntry.managedAccounts()
  @State private var removing: WeiboManagedAccount?
  @State private var errorMessage: String?
  @State private var loginFeed: String?
  @State private var showingLogin = false

  var body: some View {
    List {
      ForEach([("weibo", "微博"), ("x", "X")], id: \.0) { platform, label in
        Section(label) {
          ForEach(accounts.filter { $0.platform == platform }) { account in
            VStack(alignment: .leading, spacing: 6) {
              Text(account.name).font(.headline)
              Text(statusText(account))
                .font(.footnote).foregroundStyle(.secondary)
              HStack(spacing: 16) {
                if account.expired {
                  Button("重新登录") { login(platform) }
                } else if platform == "weibo", !account.isCurrentWeibo {
                  Button("使用") {
                    _ = WeiboEntry.useWeiboAccount(id: account.id)
                    accounts = WeiboEntry.managedAccounts()
                  }
                }
                Spacer()
                Button("移除", role: .destructive) { removing = account }
              }
              .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
          }
          Button("添加\(label)账号", systemImage: "plus") { login(platform) }
        }
      }
    }
    .navigationTitle("微博 / X 账号管理")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { accounts = WeiboEntry.managedAccounts() }
    .sheet(isPresented: $showingLogin, onDismiss: {
      accounts = WeiboEntry.managedAccounts()
    }) {
      CachedHostedViewController(make: {
        WeiboEntry.makeLoginViewController(feed: loginFeed ?? "weibo")
      })
      .ignoresSafeArea()
    }
    .confirmationDialog(
      "移除账号",
      isPresented: Binding(
        get: { removing != nil },
        set: { if !$0 { removing = nil } }),
      titleVisibility: .visible,
      presenting: removing
    ) { account in
      Button("移除 \(account.name)", role: .destructive) {
        removing = nil
        Task {
          do {
            try await WeiboEntry.removeAccount(id: account.id)
            accounts = WeiboEntry.managedAccounts()
          } catch {
            errorMessage = error.localizedDescription
          }
        }
      }
      Button("取消", role: .cancel) { removing = nil }
    } message: { account in
      Text("移除 \(account.platformLabel) · \(account.name)？其他账号保持登录。")
    }
    .alert("操作失败", isPresented: Binding(
      get: { errorMessage != nil },
      set: { if !$0 { errorMessage = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: {
      Text(errorMessage ?? "")
    }
  }

  private func statusText(_ account: WeiboManagedAccount) -> String {
    if account.expired { return "登录已过期" }
    if account.isCurrentWeibo { return "已登录 · 微博功能当前账号" }
    return "已登录"
  }

  private func login(_ platform: String) {
    loginFeed = platform
    showingLogin = true
  }
}

// MARK: - 统一设置子页：模块关于文本（隐私 / 条款 / 许可）

struct ModuleAboutTextView: View {
  let title: String
  let text: String?
  let onlineURL: URL?
  var monospaced = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let text {
          ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
            if paragraph.hasPrefix("# ") {
              Text(String(paragraph.dropFirst(2))).font(.title2.bold())
            } else if paragraph.hasPrefix("## ") {
              Text(String(paragraph.dropFirst(3))).font(.headline).padding(.top, 8)
            } else {
              Text(paragraph)
                .font(monospaced ? .caption.monospaced() : .body)
                .textSelection(.enabled)
            }
          }
        } else {
          Text("暂时无法读取随包文本。").foregroundStyle(.secondary)
        }
        if let onlineURL {
          Link("查看在线版本", destination: onlineURL)
        }
      }
      .frame(maxWidth: 640, alignment: .leading)
      .padding(16)
      .frame(maxWidth: .infinity)
    }
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
  }

  private var paragraphs: [String] {
    (text ?? "").components(separatedBy: "\n\n").filter { !$0.isEmpty }
  }
}

/// 只创建一次的模块 VC 宿主（设置子页等），重渲染不重置其导航栈。
struct CachedHostedViewController: View {
  @State private var controller: UIViewController

  init(make: @escaping @MainActor () -> UIViewController) {
    // 急切创建（统一化）：旧写法 onAppear 才建 VC，push 目的地
    // 首帧只有 ProgressView 小尺寸透明布局，换入宿主后撑不满、
    // 无不透明底，根页透出来（关注吧点不进/详情黑屏同族）。
    _controller = State(initialValue: make())
  }

  var body: some View {
    HostedShellViewController(viewController: controller)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(.systemBackground))
  }
}
