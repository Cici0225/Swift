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

  /// 降级数据源的如实标注（包 C，不编造）：微博推荐实为热门/
  /// 发现流；贴吧关注为逐吧聚合（跨批排序不严格、每页多请求，
  /// 细节见 TiebaEntry.followingForumsPage 注释，UI 只留小字）。
  var placeholderNotices: [String] {
    switch mode {
    case .recommend: return ["微博为热门/发现流"]
    case .following: return ["贴吧为关注的吧逐吧聚合"]
    }
  }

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
      items = cached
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
      items = merged(collected)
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
    items = merged(collected)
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
        ForEach(model.placeholderNotices, id: \.self) { notice in
          HStack(spacing: 8) {
            Image(systemName: "info.circle")
            Text(notice).font(.footnote)
            Spacer()
          }
          .foregroundStyle(.secondary)
          .padding(12)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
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

struct ShellAccountRow: Identifiable {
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

struct MyPageView: View {
  /// 兼容旧入口回调（包 D 后账号行走统一用户页/登录宿主，
  /// 不再经此切换平台 override；保留参数防壳层调用点大改）。
  let onOpenAccount: (ShellPlatform, Bool) -> Void

  @State private var accounts: [ShellAccountRow] = []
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
          } footer: {
            Text("点账号进入该平台的我的主页（统一用户页）；左滑可移除该账号的本机登录状态。微博 / X 多账号切换在下方设置「账号与数据」里。")
          }

          Section {
            Text("设置").font(.title3.bold())
              .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
              .listRowBackground(Color.clear)
              .listRowSeparator(.hidden)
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
    } message: {
      Text("选择平台后直达该平台的网页登录界面。")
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
    .task { await reload() }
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
        AsyncImage(url: account.avatarURL) { image in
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
    let weibo = WeiboEntry.accountSummary(feed: "weibo")
    let x = WeiboEntry.accountSummary(feed: "x")
    let tieba = await TiebaEntry.accountSummary()
    let zhihu = await ZhihuEntry.accountSummary()

    // 微博/X 本机不存头像：登录后异步拉本人资料补头像/昵称
    // （包 D X 补头像，微博同理）；失败静默降级占位图标。
    var weiboAvatar = weibo.avatarURL
    var weiboName = weibo.name
    if weibo.isLoggedIn, let profile = try? await WeiboEntry.ownProfile() {
      weiboAvatar = profile.avatarURL ?? weiboAvatar
      if !profile.name.isEmpty { weiboName = profile.name }
    }
    var xAvatar = x.avatarURL
    var xName = x.name
    var xDetail = x.detail
    if x.isLoggedIn,
      let profile = try? await XUnifiedAdapter().ownProfile()
    {
      xAvatar = profile.author.avatarURL ?? xAvatar
      if !profile.author.name.isEmpty { xName = profile.author.name }
      if let handle = profile.author.handle { xDetail = handle }
    }

    // 顺序：微博 / 贴吧 / 知乎 / X（用户 2026-12-22 定）。
    accounts = [
      ShellAccountRow(
        platform: .weibo, name: weiboName, avatarURL: weiboAvatar,
        isLoggedIn: weibo.isLoggedIn, detail: weibo.detail,
        authorRoute: weibo.id.map {
          UnifiedAuthorRoute(
            platform: .weibo, authorID: $0, name: weiboName ?? "",
            avatarURL: weiboAvatar)
        },
        managedID: weibo.id.map { "weibo:\($0)" }),
      ShellAccountRow(
        platform: .tieba, name: tieba.name, avatarURL: tieba.avatarURL,
        isLoggedIn: tieba.isLoggedIn, detail: tieba.detail,
        authorRoute: tieba.id.map {
          UnifiedAuthorRoute(
            platform: .tieba, authorID: $0, name: tieba.name ?? "",
            avatarURL: tieba.avatarURL, portrait: tieba.portrait)
        }),
      ShellAccountRow(
        platform: .zhihu, name: zhihu.name, avatarURL: zhihu.avatarURL,
        isLoggedIn: zhihu.isLoggedIn, detail: zhihu.detail,
        authorRoute: zhihu.profileKey.map {
          UnifiedAuthorRoute(
            platform: .zhihu, authorID: $0, name: zhihu.name ?? "",
            avatarURL: zhihu.avatarURL)
        }),
      ShellAccountRow(
        platform: .x, name: xName, avatarURL: xAvatar,
        isLoggedIn: x.isLoggedIn, detail: xDetail,
        authorRoute: x.id.map {
          UnifiedAuthorRoute(
            platform: .x, authorID: $0, name: xName ?? "",
            handle: x.handle.map { "@\($0)" }, avatarURL: xAvatar,
            owner: "x:\($0)")
        },
        managedID: x.id.map { "x:\($0)" }),
    ]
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
        } footer: {
          Text("主题作用于全部平台。字号一项同步微博 / X、知乎正文与贴吧阅读字号（贴吧无「特小」档，按「小」处理；显示档位以微博 / X 为准，改动时三家统一）。图片质量同步微博 / X 与贴吧媒体加载（知乎无此项；「原图」档贴吧按自动加载，「手动加载」档微博 / X 按省流量）。图片缓存上限只有微博 / X 有对应项。")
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
        } footer: {
          Text("阅读字体、行距与回复排序为贴吧独有项；实况照片自动播放为微博 / X 独有项。")
        }
      }

      // MARK: 启动与刷新
      if show("启动", "刷新", "缓存") {
        Section {
          Toggle("进入应用立刻刷新", isOn: $refreshOnLaunch)
        } header: {
          Text("启动与刷新")
        } footer: {
          Text("关闭时缓存优先：打开应用先展示上次的时间线顶部，不自动刷新，双击首页 tab、下拉或滑到底才刷新。开启后每次进入首页立刻刷新。")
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
        } footer: {
          Text("敏感媒体为全局开关（如 X 的敏感标记是否直接显示）。质量过滤会隐藏知乎首页中低赞且未关注作者的回答、文章，以及回答数和关注数都很少的问题；盐选与占位为知乎独有项。")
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
        } footer: {
          Text("四平台屏蔽规则合并在一个入口：微博 / X 过滤关键词、知乎屏蔽词与用户、贴吧关键词/用户/吧。规则只保存在本机。")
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
        } footer: {
          Text("贴吧发帖和回帖使用非官方实验接口。开启并使用后，可能触发贴吧风控，造成内容被隐藏或删除、账号功能受限；极端情况下账号可能被冻结。关闭点赞后仍会显示点赞数量。")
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
          }
        } header: {
          Text("通知与签到")
        } footer: {
          Text(signFooterText)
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
        } footer: {
          Text("微博 / X 多账号切换在账号管理里；账号添加与移除在上方账号区。")
        }
      }

      #if DEBUG
        Section {
          LabeledContent("微博 / X 开发者诊断", value: "未搬")
        } header: {
          Text("开发者")
        } footer: {
          Text("模块设置页的开发者诊断（接口核对、模拟登录过期、按路径打开页面）依赖模块内部导航与调试探针，且只在 DEBUG 构建出现，未搬进统一设置。")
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

  private var signFooterText: String {
    var lines = [
      "通知暂无可调项：关注页角标只反映微博真实未读，贴吧/知乎/X 无未读计数接口。签到为贴吧独有项。",
    ]
    if let signText {
      lines.append(signText)
    } else if tiebaLoggedIn {
      lines.append("签到会按关注列表逐个请求，需要几秒到几十秒；同一天只会自动执行一次。")
    } else {
      lines.append("登录贴吧后可签到。")
    }
    return lines.joined(separator: "\n")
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
            footer: "命中正文、作者、引用或回复预览时折叠整条内容，不区分大小写。最多 100 个，每个最多 200 字。规则仅保存在本机，作用于微博与 X 帖子、评论；不改变平台账号设置，也不影响网页内容。",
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
      } footer: {
        Text("各平台规则分别保存在本机原存储中，互不影响；「吧」为贴吧独有屏蔽类型。")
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
  let footer: String
  var maxCount: Int? = nil
  var maxLength: Int? = nil
  @State private var keywords: [String]
  let onChange: ([String]) -> Void
  @State private var input = ""

  init(
    title: String, prompt: String, emptyText: String, footer: String,
    maxCount: Int? = nil, maxLength: Int? = nil,
    keywords: [String], onChange: @escaping ([String]) -> Void
  ) {
    self.title = title
    self.prompt = prompt
    self.emptyText = emptyText
    self.footer = footer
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
      } footer: {
        Text(footer)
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
      } footer: {
        Text("标题或摘要包含屏蔽词的内容将不会出现在信息流中。")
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
      } footer: {
        Text("屏蔽用户只能在信息流中长按内容添加，这里可以移除。")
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

  private let kinds: [(kind: String, header: String, footer: String, prompt: String, empty: String)] = [
    ("keyword", "关键词", "标题或内容包含关键词的帖子和楼层会被隐藏，不区分大小写。", "添加关键词", "暂无屏蔽关键词"),
    ("user", "用户", "可直接输入用户名；在用户主页中屏蔽可精确匹配账号。", "添加用户名", "暂无屏蔽用户"),
    ("forum", "吧", "填写吧名，无需带“吧”字后缀。", "添加吧名", "暂无屏蔽的吧"),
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
    _ section: (kind: String, header: String, footer: String, prompt: String, empty: String)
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
    } footer: {
      Text(section.footer)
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
      } footer: {
        Text("内置圆体、衬线和等宽只改变有对应字形的西文；更换中文字体请导入包含中文字形的 TTF 或 OTF。单个文件不超过 20 MB，最多导入 20 个，字体只保存在本机应用私有目录。")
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
      } footer: {
        Text("系统大字体仍会继续生效；首页和吧页的帖子摘要保持紧凑显示。")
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
      } footer: {
        Text("只影响新打开的帖子；恢复上次阅读位置时会使用正序定位。")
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
      } footer: {
        Text("此设置只影响帖子媒体和视频封面，不影响头像、贴吧图标或表情。")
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
        if !entries.isEmpty {
          Button("清空全部", role: .destructive) { confirmingClear = true }
        }
      } footer: {
        Text(footerText)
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

  private var footerText: String {
    var lines: [String] = []
    if let storageText {
      lines.append("共占用 \(storageText)，最多保存 100 个帖子。")
    }
    lines.append("这里可查看、搜索、删除和清空本地保存；离线快照详情阅读、备份导入导出、检查新回复依赖贴吧模块内的快照模型与离线媒体存储，未搬进统一设置。")
    return lines.joined(separator: "\n")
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
      Section {
        Text("此处管理微博和 X 的内容来源账号，不会创建独立账号。已连接账号的信息流会一起显示；移除仅清除本机登录状态。")
          .font(.footnote).foregroundStyle(.secondary)
      }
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
      Section {
        Text("账号主页入口依赖微博模块内部导航，未搬进统一设置；在对应平台的「我的」页进入。")
          .font(.footnote).foregroundStyle(.secondary)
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
  let make: @MainActor () -> UIViewController
  @State private var controller: UIViewController?

  var body: some View {
    Group {
      if let controller {
        HostedShellViewController(viewController: controller)
      } else {
        ProgressView()
      }
    }
    .onAppear {
      if controller == nil { controller = make() }
    }
  }
}
