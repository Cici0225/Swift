// 壳层共用页面：聚合混排流 / 聚合消息 / 聚合搜索 / 共用「我的」。
// 自旧壳 TiebaLite/ShellPages.swift 复制，适配新贴吧模块：
// import TiebaNative -> TiebaModule、TiebaShellBridge -> TiebaEntry、
// accountSummary() 改为 async；一键签到经 onSignAll 回调走
// TiebaEntry.startSignAll()（无 presenter 参数）。
// 注：搜索统一走 UnifiedSearchView（2026-12-23 删聚合/贴吧/微博/知乎
// 四份不可达的单平台搜索，只剩统一搜索一份）。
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

  var unified: UnifiedPlatform? {
    switch self {
    case .aggregate: return nil
    case .weibo: return .weibo
    case .tieba: return .tieba
    case .zhihu: return .zhihu
    case .x: return .x
    }
  }

  var icon: String { unified?.icon ?? "square.stack.3d.up" }
  var tint: Color { unified?.tint ?? .accentColor }

  /// 顶栏胶囊 / 展开条目的双态标签：聚合推荐/聚合关注、
  /// 微博推荐/关注、贴吧推荐/关注、知乎推荐/关注、X 推荐/关注。
  func feedLabel(_ mode: FeedMode) -> String {
    self == .x ? "X \(mode.label)" : rawValue + mode.label
  }
}

// MARK: - 聚合混排流

struct AggregateFeedView: View {
  let mode: FeedMode
  var scrollToken = 0
  /// 当前双态是否可见（隐藏保活实例不响应双击刷新）。
  var isActive = true
  let onOpen: (UnifiedPost) -> Void
  @State private var model: UnifiedFeedModel

  init(
    mode: FeedMode, scrollToken: Int = 0, isActive: Bool = true,
    onOpen: @escaping (UnifiedPost) -> Void
  ) {
    self.mode = mode
    self.scrollToken = scrollToken
    self.isActive = isActive
    self.onOpen = onOpen
    let fetcher = AggregateFeedFetcher(mode: mode)
    _model = State(initialValue: UnifiedFeedModel(
      cacheName: "aggregate.\(mode.rawValue)",
      fallbackCacheName: mode == .recommend ? "aggregate.home" : nil,
      sortsByTime: true,
      fetch: { cursor in try await fetcher.fetch(cursor: cursor) }))
  }

  var body: some View {
    UnifiedFeedListView(
      model: model, topID: "aggregate-feed-top", errorTitle: nil,
      emptyTitle: "暂无聚合内容",
      emptyDescription: mode == .following
        ? "登录微博、贴吧、知乎后，这里会混排关注流（知乎关注流与贴吧关注的吧需登录）"
        : "登录微博、贴吧、知乎后，这里会混排三平台信息流",
      onOpen: onOpen, scrollToken: scrollToken, isActive: isActive)
  }
}

/// 壳层内嵌模块 VC 的通用宿主（聚合详情/设置/验证共用）。
struct HostedShellViewController: UIViewControllerRepresentable {
  let viewController: UIViewController
  func makeUIViewController(context: Context) -> UIViewController { viewController }
  func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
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

/// 登录 sheet 一份宿主：四平台同一入口 switch 只在这里，
/// 我的页/壳层/私信汇总共用，不再各写一份登录宿主。
struct LoginSheet: View {
  let platform: UnifiedPlatform

  var body: some View {
    CachedHostedViewController(make: {
      switch platform {
      case .weibo: return WeiboEntry.makeLoginViewController(feed: "weibo")
      case .x: return WeiboEntry.makeLoginViewController(feed: "x")
      case .zhihu: return ZhihuEntry.makeLoginViewController()
      case .tieba: return TiebaEntry.makeLoginViewController()
      }
    })
    .ignoresSafeArea()
  }
}

extension UnifiedPlatform: Identifiable {
  public var id: String { rawValue }
}

/// 贴吧签到状态单例（设置页/关注页共用一份，不再各读一次）。
@MainActor
@Observable
final class ShellTiebaSignState {
  static let shared = ShellTiebaSignState()
  private(set) var text: String?
  private(set) var isSigning = false
  private var observerID: UUID?

  private init() {
    refresh()
    observerID = TiebaEntry.addSignProgressObserver { [weak self] text in
      self?.text = text
      self?.isSigning = TiebaEntry.isSigning
    }
  }

  func refresh() {
    text = TiebaEntry.signProgressText()
    isSigning = TiebaEntry.isSigning
  }

  func start() {
    TiebaEntry.startSignAll()
    isSigning = true
    text = "正在签到…"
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

  private static let cacheKey = UnifiedSettings.myAccountsCacheKey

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
    DefaultsJSONStore.save(cached, key: Self.cacheKey)
  }

  private static func cachedRows() -> [ShellAccountRow]? {
    guard let cached = DefaultsJSONStore.load([CachedRow].self, key: cacheKey),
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
  /// 顶栏收缩触发（壳层传：我的页签未选中时收起，四页统一）。
  var topBarCollapsed = false
  private var accountsModel: MyAccountsModel { MyAccountsModel.shared }
  private var accounts: [ShellAccountRow] { accountsModel.rows }
  @State private var settingsQuery = ""
  @State private var authorRoute: UnifiedAuthorRoute?
  @State private var showingFollowingUsers = false
  @State private var showingAddAccount = false
  @State private var loginPlatform: UnifiedPlatform?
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
            ShellTopBarCircleIcon(systemName: "person.2")
          }
          .accessibilityLabel("关注用户")
        }
        .shellTopBarCollapse(collapsed: topBarCollapsed)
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
      ForEach([UnifiedPlatform.weibo, .tieba, .zhihu, .x]) { platform in
        Button(platform.rawValue) { loginPlatform = platform }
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
    .errorAlert($removeError, title: "移除失败")
    .sheet(item: $loginPlatform, onDismiss: { Task { await reload() } }) { platform in
      LoginSheet(platform: platform)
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
        loginPlatform = account.platform.unified
      }
    } label: {
      HStack(spacing: 12) {
        AvatarView(
          url: account.avatarURL, size: 40,
          placeholderIcon: account.platform.icon,
          placeholderTint: account.platform.tint)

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
        if let unified = account.platform.unified {
          PlatformBadge(platform: unified)
        }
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

/// 设置快照一份 store（微博/知乎/贴吧三快照 + refresh + 泛型绑定，
/// 设置页与屏蔽/阅读子页共用，不再各持一份 @State 快照）。
@MainActor
@Observable
final class SettingsStore {
  var weibo = WeiboEntry.settingsSnapshot()
  var zhihu = ZhihuEntry.settingsSnapshot()
  var tieba = TiebaEntry.settingsSnapshot()

  func refresh() {
    refreshWeibo(); refreshZhihu(); refreshTieba()
  }
  func refreshWeibo() { weibo = WeiboEntry.settingsSnapshot() }
  func refreshZhihu() { zhihu = ZhihuEntry.settingsSnapshot() }
  func refreshTieba() { tieba = TiebaEntry.settingsSnapshot() }

  func weiboBinding<Value>(
    _ key: WritableKeyPath<WeiboSettingsSnapshot, Value>,
    update: @escaping (Value) -> Void
  ) -> Binding<Value> {
    Binding(
      get: { self.weibo[keyPath: key] },
      set: { value in
        self.weibo[keyPath: key] = value
        update(value)
      })
  }

  func zhihuBinding<Value>(
    _ key: WritableKeyPath<ZhihuSettingsSnapshot, Value>,
    update: @escaping (Value) -> Void
  ) -> Binding<Value> {
    Binding(
      get: { self.zhihu[keyPath: key] },
      set: { value in
        self.zhihu[keyPath: key] = value
        update(value)
      })
  }

  func tiebaBinding<Value>(
    _ key: WritableKeyPath<TiebaSettingsSnapshot, Value>,
    update: @escaping (Value) -> Void
  ) -> Binding<Value> {
    Binding(
      get: { self.tieba[keyPath: key] },
      set: { value in
        self.tieba[keyPath: key] = value
        update(value)
      })
  }
}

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

  @AppStorage(UnifiedSettings.themeModeKey) private var themeMode = "system"
  @AppStorage(UnifiedSettings.showSensitiveMediaKey)
  private var showSensitiveMedia = false
  @AppStorage(UnifiedSettings.refreshOnLaunchKey)
  private var refreshOnLaunch = false
  @State private var store = SettingsStore()
  private var weibo: WeiboSettingsSnapshot { store.weibo }
  private var zhihu: ZhihuSettingsSnapshot { store.zhihu }
  private var tieba: TiebaSettingsSnapshot { store.tieba }
  @State private var confirmingClearCache = false
  /// 贴吧图片缓存用量（全局汇总徽标用，异步读）。
  @State private var tiebaCacheBytes = 0
  @State private var confirmingTiebaLogout = false
  @State private var tiebaLoggedOut = false
  @State private var tiebaLogoutError: String?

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
              "图片缓存上限",
              selection: imageCacheLimitBinding
            ) {
              ForEach([100, 300, 500, 1024], id: \.self) { mb in
                Text(mb >= 1024 ? "1 GB" : "\(mb) MB").tag(mb)
              }
            }
          }
          if show("缓存", "清除") {
            Button("清除图片缓存") { confirmingClearCache = true }
              .badge(Text(totalImageCacheUsageText))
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
              TiebaReadingSettingsView(store: store)
            } label: {
              Label("阅读设置（字体/字号/间距/回复排序）", systemImage: "textformat.size")
            }
          }
          if show("实况", "自动播放") {
            Toggle(
              "自动播放实况照片（微博 / X）",
              isOn: store.weiboBinding(\.autoplayLivePhotos) {
                WeiboEntry.updateSettings(autoplayLivePhotos: $0)
              })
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
            Toggle(
              "知乎质量过滤",
              isOn: store.zhihuBinding(\.qualityFilter) {
                ZhihuEntry.updateSettings(qualityFilter: $0)
              })
          }
          if show("盐选", "付费") {
            Toggle(
              "屏蔽知乎盐选付费内容",
              isOn: store.zhihuBinding(\.blockPaidContent) {
                ZhihuEntry.updateSettings(blockPaidContent: $0)
              })
          }
          if show("占位", "屏蔽") {
            Toggle(
              "显示被屏蔽内容占位（知乎）",
              isOn: store.zhihuBinding(\.showFilteredPlaceholder) {
                ZhihuEntry.updateSettings(showFilteredPlaceholder: $0)
              })
          }
        } header: {
          Text("内容过滤")
        }
      }

      // MARK: 屏蔽（词/用户/吧合并入口）
      if show("屏蔽", "过滤词", "关键词", "用户", "吧") {
        Section {
          NavigationLink {
            BlocklistHubView(store: store)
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
            Toggle("允许发帖（贴吧）", isOn: store.tiebaBinding(\.newThreadsEnabled) {
              TiebaEntry.updateSettings(newThreadsEnabled: $0)
            })
          }
          if show("回帖") {
            Toggle("允许回帖（贴吧）", isOn: store.tiebaBinding(\.repliesEnabled) {
              TiebaEntry.updateSettings(repliesEnabled: $0)
            })
          }
          if show("点赞") {
            Toggle("允许点赞（贴吧）", isOn: store.tiebaBinding(\.likesEnabled) {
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
              isOn: store.tiebaBinding(\.automaticSignEnabled) {
                TiebaEntry.updateSettings(automaticSignEnabled: $0)
              })
            Button {
              ShellTiebaSignState.shared.start()
            } label: {
              HStack {
                Label("立即签到（贴吧）", systemImage: "hand.tap")
                Spacer()
                if ShellTiebaSignState.shared.isSigning {
                  ProgressView().controlSize(.small)
                }
              }
            }
            .disabled(ShellTiebaSignState.shared.isSigning || !tiebaLoggedIn)
            if let signText = ShellTiebaSignState.shared.text {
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
          if show("本地收藏", "收藏", "数据") {
            NavigationLink {
              LocalCollectionsView()
            } label: {
              Label("本地收藏（微博 / X）", systemImage: "star")
            }
          }
          if show("本地保存", "贴吧", "数据") {
            NavigationLink {
              TiebaSavedThreadsSettingsView {
                store.refreshTieba()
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
          // 全局清除：四平台 + 壳层缓存一并清（2026-12-23）。
          await WeiboEntry.clearImageCache()
          await TiebaEntry.clearImageCache()
          ZhihuEntry.clearImageCache()
          UnifiedImageCache.shared.clear()
          store.refreshWeibo()
          tiebaCacheBytes = await TiebaEntry.imageCacheUsageBytes()
        }
      }
    } message: {
      Text("已下载的图片会被删除，之后浏览时重新下载。")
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
    .errorAlert($tiebaLogoutError, title: "退出贴吧失败")
    .onChange(of: themeMode) { _, mode in
      WeiboEntry.updateSettings(themeMode: mode)
      TiebaEntry.setAppearance(rawValue: mode)
    }
    .onAppear {
      store.refresh()
      ShellTiebaSignState.shared.refresh()
      // 全局缓存上限迁移：已有设置值同步到贴吧/知乎，
      // 不必等用户重新选一档才生效。
      TiebaEntry.applyImageCacheLimit(megabytes: store.weibo.imageCacheLimitMB)
      ZhihuEntry.applyImageCacheLimit(megabytes: store.weibo.imageCacheLimitMB)
      Task { tiebaCacheBytes = await TiebaEntry.imageCacheUsageBytes() }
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
        store.weibo.textSize = level
        WeiboEntry.updateSettings(textSize: level)
        let zhihuSize: Double
        switch level {
        case "extraSmall": zhihuSize = 14
        case "small": zhihuSize = 16
        case "large": zhihuSize = 19
        case "extraLarge": zhihuSize = 21
        default: zhihuSize = 17
        }
        store.zhihu.fontSize = zhihuSize
        ZhihuEntry.updateSettings(fontSize: zhihuSize)
        let tiebaSize = level == "extraSmall" ? "small" : level
        store.tieba.readingFontSize = tiebaSize
        TiebaEntry.updateSettings(readingFontSize: tiebaSize)
        UserDefaults.standard.set(
          tiebaSize, forKey: UnifiedSettings.readingFontSizeKey)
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
          store.weibo.imageQuality = "dataSaver"
          WeiboEntry.updateSettings(imageQuality: "dataSaver")
          store.tieba.readingMediaLoading = "manual"
          TiebaEntry.updateSettings(readingMediaLoading: "manual")
        case "dataSaver":
          store.weibo.imageQuality = "dataSaver"
          WeiboEntry.updateSettings(imageQuality: "dataSaver")
          store.tieba.readingMediaLoading = "dataSaving"
          TiebaEntry.updateSettings(readingMediaLoading: "dataSaving")
        case "original":
          store.weibo.imageQuality = "original"
          WeiboEntry.updateSettings(imageQuality: "original")
          store.tieba.readingMediaLoading = "automatic"
          TiebaEntry.updateSettings(readingMediaLoading: "automatic")
        default:
          store.weibo.imageQuality = "standard"
          WeiboEntry.updateSettings(imageQuality: "standard")
          store.tieba.readingMediaLoading = "automatic"
          TiebaEntry.updateSettings(readingMediaLoading: "automatic")
        }
        UserDefaults.standard.set(
          store.tieba.readingMediaLoading,
          forKey: UnifiedSettings.readingMediaLoadingKey)
      })
  }

  /// 图片缓存上限一份口径（全局）：同步四平台 + 壳层缓存
  /// + 存储键（2026-12-23 补贴吧/知乎，此前只管微博/壳层）。
  private var imageCacheLimitBinding: Binding<Int> {
    Binding(
      get: { store.weibo.imageCacheLimitMB },
      set: { value in
        store.weibo.imageCacheLimitMB = value
        WeiboEntry.updateSettings(imageCacheLimitMB: value)
        TiebaEntry.applyImageCacheLimit(megabytes: value)
        ZhihuEntry.applyImageCacheLimit(megabytes: value)
        UserDefaults.standard.set(
          value, forKey: UnifiedSettings.imageCacheLimitMBKey)
        UnifiedImageCache.shared.applyLimit(megabytes: value)
      })
  }

  /// 全局图片缓存用量：微博模块 + 壳层/知乎 URLCache +
  /// 贴吧管线，三处磁盘用量合计。
  private var totalImageCacheUsageText: String {
    let total = weibo.imageCacheUsageBytes
      + Int64(UnifiedImageCache.shared.diskUsageBytes)
      + Int64(tiebaCacheBytes)
    let mb = Double(total) / 1024 / 1024
    if mb >= 1024 { return String(format: "%.1f GB", mb / 1024) }
    if mb >= 1 { return String(format: "%.0f MB", mb) }
    return String(format: "%.0f KB", Double(total) / 1024)
  }
}

// MARK: - 统一设置子页：屏蔽管理（词/用户/吧合并入口）

struct BlocklistHubView: View {
  let store: SettingsStore
  private var weibo: WeiboSettingsSnapshot { store.weibo }
  private var zhihu: ZhihuSettingsSnapshot { store.zhihu }
  private var tieba: TiebaSettingsSnapshot { store.tieba }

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
            store.refreshWeibo()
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
          ZhihuBlocklistSettingsView(store: store)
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
          TiebaBlocklistSettingsView(store: store)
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
    .onAppear { store.refresh() }
  }
}

// MARK: - 统一设置子页：屏蔽编辑器（一套 section 组件装三平台）

/// 屏蔽列表 section（统一化合并）：此前微博关键词/知乎屏蔽词/
/// 贴吧关键词·用户·吧三份编辑器各写一遍输入行+列表+删除，
/// 现共用本组件，平台差异只剩数据与写回回调。
struct BlocklistSectionView<Item: Identifiable>: View {
  let header: String?
  let prompt: String
  let emptyText: String
  let items: [Item]
  let label: (Item) -> String
  var detail: ((Item) -> String?)? = nil
  var maxCount: Int? = nil
  var maxLength: Int? = nil
  /// nil 时无输入行（知乎屏蔽用户只删不加）。
  var onAdd: ((String) -> Void)? = nil
  let onDelete: (IndexSet) -> Void
  var onClear: (() -> Void)? = nil
  @State private var input = ""

  private var trimmedInput: String {
    var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if let maxLength { value = String(value.prefix(maxLength)) }
    return value
  }

  private var isFull: Bool {
    if let maxCount { return items.count >= maxCount }
    return false
  }

  var body: some View {
    Section {
      if onAdd != nil {
        HStack(spacing: 8) {
          TextField(prompt, text: $input)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onSubmit(add)
          Button("添加", action: add)
            .disabled(trimmedInput.isEmpty || isFull)
        }
      }
      if items.isEmpty {
        Text(emptyText).foregroundStyle(.secondary)
      } else {
        ForEach(items) { item in
          HStack {
            Text(label(item))
            if let detail = detail?(item) {
              Spacer()
              Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
          }
        }
        .onDelete(perform: onDelete)
        if let onClear {
          Button("清空", role: .destructive, action: onClear)
        }
      }
    } header: {
      if let header { Text(header) }
    }
  }

  private func add() {
    let value = trimmedInput
    guard !value.isEmpty, !isFull, let onAdd else { return }
    // 去重一份语义（不区分大小写，三平台编辑器共用）。
    guard !items.contains(where: {
      label($0).lowercased() == value.lowercased()
    }) else {
      input = ""
      return
    }
    onAdd(value)
    input = ""
  }
}

/// 字符串列表的 Identifiable 包装（屏蔽词以词本身为身份）。
struct BlocklistWord: Identifiable {
  let word: String
  var id: String { word }
}

/// 屏蔽编辑器容器一份（List/标题/EditButton，三平台共用）。
struct BlocklistEditorView<Content: View>: View {
  let title: String
  @ViewBuilder var content: () -> Content

  var body: some View {
    List { content() }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { EditButton() }
  }
}

struct KeywordListEditorView: View {
  let title: String
  let prompt: String
  let emptyText: String
  var maxCount: Int? = nil
  var maxLength: Int? = nil
  @State private var keywords: [String]
  let onChange: ([String]) -> Void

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
    BlocklistEditorView(title: title) {
      BlocklistSectionView(
        header: nil, prompt: prompt, emptyText: emptyText,
        items: keywords.map(BlocklistWord.init),
        label: { $0.word }, maxCount: maxCount, maxLength: maxLength,
        onAdd: { value in
          // 与模块规范化一致地去重（不区分大小写）。
          guard !keywords.contains(where: {
            $0.lowercased() == value.lowercased()
          }) else { return }
          keywords.append(value)
          onChange(keywords)
        },
        onDelete: { offsets in
          keywords.remove(atOffsets: offsets)
          onChange(keywords)
        })
    }
  }
}

struct ZhihuBlocklistSettingsView: View {
  let store: SettingsStore
  private var zhihu: ZhihuSettingsSnapshot { store.zhihu }

  var body: some View {
    BlocklistEditorView(title: "知乎屏蔽设置") {
      BlocklistSectionView(
        header: "屏蔽词", prompt: "添加屏蔽词", emptyText: "暂无屏蔽词",
        items: zhihu.blockedKeywords.map(BlocklistWord.init),
        label: { $0.word },
        onAdd: { value in
          ZhihuEntry.updateSettings(blockedKeywords: zhihu.blockedKeywords + [value])
          store.refreshZhihu()
        },
        onDelete: { offsets in
          var updated = zhihu.blockedKeywords
          updated.remove(atOffsets: offsets)
          ZhihuEntry.updateSettings(blockedKeywords: updated)
          store.refreshZhihu()
        })
      BlocklistSectionView(
        header: "屏蔽用户", prompt: "", emptyText: "长按信息流中的内容可以屏蔽作者",
        items: zhihu.blockedUsers,
        label: { $0.name },
        onDelete: { offsets in
          let ids = offsets.map { zhihu.blockedUsers[$0].id }
          ZhihuEntry.updateSettings(removeBlockedUserIDs: ids)
          store.refreshZhihu()
        })
    }
  }
}

struct TiebaBlocklistSettingsView: View {
  let store: SettingsStore
  private var tieba: TiebaSettingsSnapshot { store.tieba }
  @State private var clearKind: String?

  private let kinds: [(kind: String, header: String, prompt: String, empty: String)] = [
    ("keyword", "关键词", "添加关键词", "暂无屏蔽关键词"),
    ("user", "用户", "添加用户名", "暂无屏蔽用户"),
    ("forum", "吧", "添加吧名", "暂无屏蔽的吧"),
  ]

  var body: some View {
    BlocklistEditorView(title: "贴吧屏蔽设置") {
      ForEach(kinds, id: \.kind) { section in
        let entries = tieba.blocklist.filter { $0.kind == section.kind }
        BlocklistSectionView(
          header: section.header, prompt: section.prompt,
          emptyText: section.empty, items: entries,
          label: { $0.value },
          detail: { entry in
            entry.kind == "user" ? entry.userID.map { "UID \($0)" } : nil
          },
          onAdd: { value in
            TiebaEntry.addBlocklistEntry(kind: section.kind, value: value)
            store.refreshTieba()
          },
          onDelete: { offsets in
            TiebaEntry.removeBlocklistEntries(ids: offsets.map { entries[$0].id })
            store.refreshTieba()
          },
          onClear: { clearKind = section.kind })
      }
    }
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
          store.refreshTieba()
        }
        clearKind = nil
      }
      Button("取消", role: .cancel) { clearKind = nil }
    } message: {
      Text("此操作只会删除本机保存的屏蔽规则。")
    }
  }

  private func header(for kind: String?) -> String {
    kinds.first { $0.kind == kind }?.header ?? ""
  }
}

// MARK: - 统一设置子页：阅读设置（全局，2026-12-23 由贴吧
// 阅读设置升全局：字体/导入字体/正文字号/行距/媒体加载
// 壳层与贴吧同生效；回复排序仅贴吧有对应接口）

struct TiebaReadingSettingsView: View {
  let store: SettingsStore
  private var tieba: TiebaSettingsSnapshot { store.tieba }
  @State private var showsFontImporter = false
  @State private var isImportingFont = false
  @State private var pendingFontDeletion: TiebaImportedFontSummary?
  @State private var fontError: String?

  var body: some View {
    Form {
      Section {
        Picker("字体", selection: stringBinding(\.readingFontFamily) {
          TiebaEntry.updateSettings(readingFontFamily: $0)
          UserDefaults.standard.set(
            $0, forKey: UnifiedSettings.readingFontFamilyKey)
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
        Picker("正文字号", selection: fontSizeBinding) {
          Text("小").tag("small")
          Text("标准").tag("standard")
          Text("大").tag("large")
          Text("特大").tag("extraLarge")
        }
        .pickerStyle(.segmented)

        Picker("正文间距", selection: stringBinding(\.readingLineSpacing) {
          TiebaEntry.updateSettings(readingLineSpacing: $0)
          UserDefaults.standard.set(
            $0, forKey: UnifiedSettings.readingLineSpacingKey)
        }) {
          Text("紧凑").tag("compact")
          Text("标准").tag("standard")
          Text("宽松").tag("relaxed")
        }
        .pickerStyle(.segmented)

        Text("阅读设置会应用到主贴、楼层回复和楼中楼正文。")
          .font(UnifiedReadingStyle.font(
            family: tieba.readingFontFamily, size: previewFontSize))
          .lineSpacing(previewLineSpacing)
          .padding(.vertical, 4)
      } header: {
        Text("正文")
      }

      Section {
        Picker("媒体加载", selection: mediaLoadingBinding) {
          Text("自动").tag("automatic")
          Text("省流量").tag("dataSaving")
          Text("手动").tag("manual")
        }
        .pickerStyle(.segmented)
      } header: {
        Text("媒体")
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
        Button("恢复默认设置", role: .destructive) {
          TiebaEntry.resetReadingPreferences()
          store.refreshTieba()
          syncShellReadingKeys()
        }
        .disabled(isDefaultReading)
      }
    }
    .navigationTitle("阅读设置")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      store.refreshTieba()
      // 迁移：贴吧已有阅读偏好同步为全局口径。
      syncShellReadingKeys()
    }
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
            store.refreshTieba()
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
    .errorAlert($fontError, title: "字体操作失败")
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
    store.tiebaBinding(key, update: update)
  }

  /// 正文字号全局绑定：贴吧 + 壳层键 + 微博档位 + 知乎字号
  /// 同步（与外观「字号」同一映射）。
  private var fontSizeBinding: Binding<String> {
    Binding(
      get: { tieba.readingFontSize },
      set: { level in
        store.tieba.readingFontSize = level
        TiebaEntry.updateSettings(readingFontSize: level)
        UserDefaults.standard.set(
          level, forKey: UnifiedSettings.readingFontSizeKey)
        store.weibo.textSize = level
        WeiboEntry.updateSettings(textSize: level)
        let zhihuSize: Double
        switch level {
        case "small": zhihuSize = 16
        case "large": zhihuSize = 19
        case "extraLarge": zhihuSize = 21
        default: zhihuSize = 17
        }
        store.zhihu.fontSize = zhihuSize
        ZhihuEntry.updateSettings(fontSize: zhihuSize)
      })
  }

  /// 媒体加载全局绑定：贴吧 + 壳层键（壳层媒体区手动加载）
  /// + 微博图片质量档位同步。
  private var mediaLoadingBinding: Binding<String> {
    Binding(
      get: { tieba.readingMediaLoading },
      set: { level in
        store.tieba.readingMediaLoading = level
        TiebaEntry.updateSettings(readingMediaLoading: level)
        UserDefaults.standard.set(
          level, forKey: UnifiedSettings.readingMediaLoadingKey)
        let quality = level == "automatic" ? "standard" : "dataSaver"
        store.weibo.imageQuality = quality
        WeiboEntry.updateSettings(imageQuality: quality)
      })
  }

  private func syncShellReadingKeys() {
    let defaults = UserDefaults.standard
    defaults.set(tieba.readingFontFamily, forKey: UnifiedSettings.readingFontFamilyKey)
    defaults.set(tieba.readingFontSize, forKey: UnifiedSettings.readingFontSizeKey)
    defaults.set(tieba.readingLineSpacing, forKey: UnifiedSettings.readingLineSpacingKey)
    defaults.set(tieba.readingMediaLoading, forKey: UnifiedSettings.readingMediaLoadingKey)
  }

  private var replySortBinding: Binding<Int> {
    store.tiebaBinding(\.readingReplySort) {
      TiebaEntry.updateSettings(readingReplySort: $0)
    }
  }

  private func handleFontImport(_ result: Result<[URL], Error>) {
    do {
      guard let url = try result.get().first, !isImportingFont else { return }
      isImportingFont = true
      Task {
        do {
          try await TiebaEntry.importReaderFont(from: url)
          store.refreshTieba()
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
    .errorAlert($errorMessage)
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
  @State private var loginPlatform: UnifiedPlatform?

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
    .sheet(item: $loginPlatform, onDismiss: {
      accounts = WeiboEntry.managedAccounts()
    }) { platform in
      LoginSheet(platform: platform)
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
    .errorAlert($errorMessage)
  }

  private func statusText(_ account: WeiboManagedAccount) -> String {
    if account.expired { return "登录已过期" }
    if account.isCurrentWeibo { return "已登录 · 微博功能当前账号" }
    return "已登录"
  }

  private func login(_ platform: String) {
    loginPlatform = platform == "x" ? .x : .weibo
  }
}

// MARK: - 本地收藏夹列表（微博 / X 无收藏真接口）

struct LocalCollectionsView: View {
  @State private var posts = LocalCollectionStore.all()
  @State private var selectedPost: UnifiedPost?

  var body: some View {
    List {
      if posts.isEmpty {
        ContentUnavailableView(
          "暂无本地收藏", systemImage: "star",
          description: Text("在微博 / X 详情点收藏后，会保存在本机这里。"))
      }
      ForEach(posts) { post in
        UnifiedPostCard(post: post) {
          selectedPost = post.freshPushCopy()
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowSeparator(.hidden)
        .swipeActions(edge: .trailing) {
          Button(role: .destructive) {
            _ = LocalCollectionStore.toggle(post)
            posts = LocalCollectionStore.all()
          } label: {
            Image(systemName: "trash")
          }
          .accessibilityLabel("取消收藏")
        }
      }
    }
    .listStyle(.plain)
    .navigationTitle("本地收藏")
    .navigationBarTitleDisplayMode(.inline)
    .navigationDestination(item: $selectedPost) { post in
      UnifiedDetailDestination(
        post: post,
        onOpenRelated: { selectedPost = $0.freshPushCopy() },
        onClose: { selectedPost = nil })
    }
    .onAppear { posts = LocalCollectionStore.all() }
  }
}

// MARK: - 统一设置子页：模块关于文本（隐私 / 条款 / 许可）

/// 关于文本一份（隐私/条款/许可证共用段落渲染）。
struct ModuleAboutTextView: View {
  let title: String
  let text: String?
  let onlineURL: URL?
  var monospaced = false
  var intro: String? = nil
  var onlineTitle = "查看在线版本"

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let intro {
          Text(intro).font(.footnote).foregroundStyle(.secondary)
        }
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
          Link(onlineTitle, destination: onlineURL)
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
