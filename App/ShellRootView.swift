import Observation
import SwiftUI
import TiebaModule
import UIKit
import WeiboModule
import ZhihuModule

// MARK: - 壳状态
//
// 顶栏五项平台（聚合/微博/贴吧/知乎/X）+ 全平台统一底栏
// （首页/关注/我的/搜索，悬浮玻璃胶囊）。各模块根 VC 经
// UIViewControllerRepresentable 嵌入并缓存保活：平台/页签切换
// 只显隐内容，不销毁，导航栈与列表状态保留。
//
// 底栏映射：
//   首页 -> 各平台 home（聚合为混排流）
//   关注 -> 微博/X notifications、贴吧 following（消息）、
//           知乎 following、聚合通知汇总页
//   我的 -> 共用 MyPageView（全平台同一页）
//   搜索 -> 微博/X search、贴吧 search、知乎 search、聚合搜索汇总页
// 从「我的」/聚合进入某平台账号、设置、详情时 platformOverride=true：
// 内容临时切到该平台根容器，底栏高亮不变，点任意底栏项恢复映射。

enum ShellTab: Int, CaseIterable {
  case home, following, mine, search
  var title: String { ["首页", "关注", "我的", "搜索"][rawValue] }
  var icon: String { ["house", "bell", "person", "magnifyingglass"][rawValue] }
  /// magnifyingglass 无 .fill 变体，选中态保持原图靠胶囊高亮区分。
  var selectedIcon: String {
    ["house.fill", "bell.fill", "person.fill", "magnifyingglass"][rawValue]
  }
}

/// 一块可保活的内容。首次需要时才创建，之后常驻 ZStack 只显隐。
enum ShellContent: Hashable, CaseIterable {
  case aggregateHome, aggregateFollowing, aggregateSearch
  case mine
  case weiboRoot, tiebaRoot, zhihuRoot
}

@MainActor
@Observable
final class ShellModel {
  var platform: ShellPlatform = .aggregate
  var tab: ShellTab = .home
  var platformOverride = false
  /// 各平台是否停在详情页（详情时收起壳层顶/底栏）。
  var detailVisible: [ShellPlatform: Bool] = [:]
  /// 微博通知未读（底栏「关注」红点）。
  var weiboUnread = false
  private(set) var createdContents: Set<ShellContent> = [.aggregateHome]

  let tiebaController = TiebaShellController()
  let zhihuController = ZhihuShellController()
  private var rootViewControllers: [ShellContent: UIViewController] = [:]

  init() {
    tiebaController.onDetailVisibilityChanged = { [weak self] inDetail in
      self?.detailVisible[.tieba] = inDetail
    }
    zhihuController.onDetailVisibilityChanged = { [weak self] inDetail in
      self?.detailVisible[.zhihu] = inDetail
    }
    // 微博/X 共用同一根 VC 与页签栈，chrome 状态两平台共用一份。
    WeiboEntry.onChromeVisibilityChanged = { [weak self] atRoot in
      self?.detailVisible[.weibo] = !atRoot
      self?.detailVisible[.x] = !atRoot
    }
    WeiboEntry.onUnreadChange = { [weak self] unread in
      self?.weiboUnread = unread
    }
  }

  var currentContent: ShellContent {
    if tab == .mine, !platformOverride { return .mine }
    switch platform {
    case .aggregate:
      switch tab {
      case .home: return .aggregateHome
      case .following: return .aggregateFollowing
      case .search: return .aggregateSearch
      case .mine: return .mine  // 上面已处理（override 时聚合无根容器）
      }
    case .weibo, .x: return .weiboRoot
    case .tieba: return .tiebaRoot
    case .zhihu: return .zhihuRoot
    }
  }

  /// 详情页时隐藏顶栏与底栏（共用页/聚合页本身无详情态）。
  var chromeHidden: Bool {
    switch currentContent {
    case .weiboRoot, .tiebaRoot, .zhihuRoot:
      return detailVisible[platform] == true
    case .aggregateHome, .aggregateFollowing, .aggregateSearch, .mine:
      return false
    }
  }

  private func markCreated() {
    createdContents.insert(currentContent)
  }

  // MARK: 平台 / 页签切换

  func switchPlatform(_ next: ShellPlatform) {
    platform = next
    platformOverride = false
    markCreated()
    applySelection()
  }

  func selectTab(_ next: ShellTab) {
    if next == tab, !platformOverride {
      reselectCurrentTab()
      return
    }
    tab = next
    platformOverride = false
    markCreated()
    applySelection()
  }

  private func reselectCurrentTab() {
    switch platform {
    case .tieba: tiebaController.reselect()
    case .zhihu: zhihuController.reselect()
    case .weibo, .x: _ = WeiboEntry.selectTab(weiboTabName)
    case .aggregate: break
    }
  }

  private var weiboTabName: String {
    switch tab {
    case .home: return "home"
    case .following: return "notifications"
    case .search: return "search"
    case .mine: return "settings"
    }
  }

  /// 按当前 platform/tab 驱动模块内部页签。override 期间不驱动，
  /// 显式动作（账号/设置/详情）自己定位，避免被映射覆盖。
  func applySelection() {
    guard !platformOverride, tab != .mine else { return }
    switch platform {
    case .aggregate:
      break
    case .weibo, .x:
      _ = rootViewController(for: .weiboRoot)
      WeiboEntry.setFeed(platform == .x ? "x" : "weibo")
      if !WeiboEntry.selectTab(weiboTabName), tab == .following {
        // 未登录没有通知页签：唤起登录，底栏回首页。
        WeiboEntry.showLogin(feed: platform == .x ? "x" : "weibo")
        tab = .home
        _ = WeiboEntry.selectTab("home")
      }
    case .tieba:
      switch tab {
      case .home: tiebaController.selected = .home
      case .following: tiebaController.selected = .following
      case .search: tiebaController.selected = .search
      case .mine: break
      }
    case .zhihu:
      switch tab {
      case .home: zhihuController.selected = .home
      case .following: zhihuController.selected = .following
      case .search: zhihuController.selected = .search
      case .mine: break
      }
    }
  }

  /// 模块内部横滑切页时把选中态同步回壳底栏（贴吧/知乎）。
  /// 滑到 account 页时底栏记为「我的」+ override，内容仍停在该平台根容器，
  /// 不会误切到共用 MyPageView。
  func syncFromTiebaSelection() {
    guard platform == .tieba, tab != .mine || platformOverride else { return }
    switch tiebaController.selected {
    case .home: setSyncedTab(.home)
    case .following: setSyncedTab(.following)
    case .search: setSyncedTab(.search)
    case .account:
      tab = .mine
      platformOverride = true
      markCreated()
    }
  }

  func syncFromZhihuSelection() {
    guard platform == .zhihu, tab != .mine || platformOverride else { return }
    switch zhihuController.selected {
    case .home: setSyncedTab(.home)
    case .following: setSyncedTab(.following)
    case .search: setSyncedTab(.search)
    case .account:
      tab = .mine
      platformOverride = true
      markCreated()
    }
  }

  private func setSyncedTab(_ synced: ShellTab) {
    guard tab != synced || platformOverride else { return }
    tab = synced
    platformOverride = false
    markCreated()
  }

  // MARK: 根 VC 缓存（保活）

  func rootViewController(for content: ShellContent) -> UIViewController {
    if let cached = rootViewControllers[content] { return cached }
    let viewController: UIViewController
    switch content {
    case .weiboRoot:
      viewController = WeiboEntry.makeRootViewController(
        feed: platform == .x ? "x" : "weibo")
      // 给悬浮底栏让位（微博模块内部未预留）。
      viewController.additionalSafeAreaInsets.bottom = 84
    case .tiebaRoot:
      viewController = TiebaEntry.makeRootViewController(controller: tiebaController)
      viewController.additionalSafeAreaInsets.bottom = 84
    case .zhihuRoot, .aggregateHome, .aggregateFollowing, .aggregateSearch, .mine:
      preconditionFailure("SwiftUI 内容不走根 VC 缓存: \(content)")
    }
    rootViewControllers[content] = viewController
    return viewController
  }

  /// 切到目标平台根容器后执行显式动作。先同步建根 VC（模块在此注册
  /// 路由 handler），再推迟一轮主循环等 Representable 挂载后执行。
  private func showPlatformRoot(
    _ target: ShellPlatform, tab newTab: ShellTab? = nil,
    action: @escaping @MainActor () -> Void
  ) {
    platform = target
    if let newTab { tab = newTab }
    platformOverride = true
    markCreated()
    switch currentContent {
    case .weiboRoot, .tiebaRoot:
      _ = rootViewController(for: currentContent)
    case .zhihuRoot, .aggregateHome, .aggregateFollowing, .aggregateSearch, .mine:
      break
    }
    Task { @MainActor in action() }
  }

  // MARK: 我的页 / 聚合页动作

  /// 点账号行：微博/X 未登录直达官方登录网页（不进设置页），
  /// 已登录进账号管理；知乎/贴吧进各自资料页（自带登录入口）。
  func openAccount(_ target: ShellPlatform, isLoggedIn: Bool) {
    showPlatformRoot(target) { [self] in
      switch target {
      case .weibo, .x:
        let feed = target == .x ? "x" : "weibo"
        WeiboEntry.setFeed(feed)
        if isLoggedIn {
          _ = WeiboEntry.selectTab("home")
          WeiboEntry.openAccounts()
        } else {
          WeiboEntry.showLogin(feed: feed)
        }
      case .zhihu:
        zhihuController.selected = .account
      case .tieba:
        tiebaController.openProfile()
      case .aggregate:
        break
      }
    }
  }

  func openForum(_ forum: TiebaForumSummary) {
    showPlatformRoot(.tieba) { [self] in
      tiebaController.openForum(name: forum.name, id: forum.id)
    }
  }

  /// 聚合详情宿主：详情推在壳层呈现的独立导航栈上，三平台同一
  /// 全屏转场；关闭后回到聚合原位置（聚合页状态不销毁）。
  func makeAggregateDetailViewController(
    _ post: UnifiedPost, onClose: @escaping @MainActor () -> Void
  ) -> UIViewController? {
    switch post.id.platform {
    case .weibo:
      return WeiboEntry.makeAggregateDetailViewController(
        id: post.id.rawID, owner: post.routeOwner, onClose: onClose)
    case .tieba:
      guard let id = Int64(post.id.rawID) else { return nil }
      return TiebaEntry.makeThreadDetailViewController(id: id, onClose: onClose)
    case .zhihu:
      // 知乎聚合详情走壳层统一详情（ZhihuAggregateDetailCover），不经模块 VC。
      return nil
    case .x:
      return nil
    }
  }

  func clearAggregateDetail() {
    WeiboEntry.clearExternalDetail()
  }

  func openAggregateFollowing(_ target: ShellPlatform) {
    platform = target
    tab = .following
    platformOverride = false
    markCreated()
    applySelection()
  }

  func openWeiboSearch(_ word: String) {
    showPlatformRoot(.weibo, tab: .search) {
      WeiboEntry.setFeed("weibo")
      WeiboEntry.openSearch(query: word)
    }
  }

  func openTiebaSearch(_ word: String) {
    showPlatformRoot(.tieba, tab: .search) { [self] in
      tiebaController.openSearch(keyword: word)
    }
  }

  func openZhihuSearch(word: String? = nil) {
    platform = .zhihu
    tab = .search
    platformOverride = false
    if let word { zhihuController.pendingSearchQuery = word }
    markCreated()
    applySelection()
  }
}

// MARK: - 根视图

struct ShellRootView: View {
  @State private var model = ShellModel()
  @Namespace private var bottomPill
  @State private var presentedDetail: UnifiedPost?
  @AppStorage("shell.themeMode") private var themeMode = "system"

  var body: some View {
    ZStack {
      ForEach(ShellContent.allCases, id: \.self) { content in
        if model.createdContents.contains(content) {
          contentView(content)
            .opacity(content == model.currentContent ? 1 : 0)
            .allowsHitTesting(content == model.currentContent)
            .accessibilityHidden(content != model.currentContent)
            .zIndex(content == model.currentContent ? 1 : 0)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(.systemBackground))
    .overlay(alignment: .top) { topBar }
    .overlay(alignment: .bottom) { bottomBar }
    .animation(.snappy(duration: 0.25), value: model.chromeHidden)
    .animation(.snappy(duration: 0.25), value: model.currentContent)
    .onChange(of: model.tiebaController.selected) { _, _ in
      model.syncFromTiebaSelection()
    }
    .onChange(of: model.zhihuController.selected) { _, _ in
      model.syncFromZhihuSelection()
    }
    .preferredColorScheme(
      themeMode == "light" ? .light : themeMode == "dark" ? .dark : nil)
    .fullScreenCover(item: $presentedDetail, onDismiss: {
      model.clearAggregateDetail()
    }) { post in
      AggregateDetailCover(post: post, model: model) {
        presentedDetail = nil
      }
    }
  }

  @ViewBuilder
  private func contentView(_ content: ShellContent) -> some View {
    switch content {
    case .aggregateHome:
      AggregateFeedView { post in presentedDetail = post }
    case .aggregateFollowing:
      AggregateFollowingView { target in model.openAggregateFollowing(target) }
    case .aggregateSearch:
      AggregateSearchView(
        onOpenWeiboSearch: { word in model.openWeiboSearch(word) },
        onOpenTiebaSearch: { word in model.openTiebaSearch(word) },
        onOpenZhihuSearch: { word in model.openZhihuSearch(word: word) })
    case .mine:
      MyPageView(
        onOpenAccount: { target, isLoggedIn in
          model.openAccount(target, isLoggedIn: isLoggedIn)
        },
        onOpenForum: { forum in model.openForum(forum) },
        onSignAll: { TiebaEntry.startSignAll() })
    case .zhihuRoot:
      // 知乎已拆：独立页为壳层统一 UI，模块只提供内容接口。
      ZhihuUnifiedRootView(controller: model.zhihuController)
    case .weiboRoot, .tiebaRoot:
      HostedViewController(viewController: model.rootViewController(for: content))
        .ignoresSafeArea(.container, edges: .bottom)
    }
  }

  // MARK: 顶栏：中央悬浮玻璃胶囊平台菜单

  private var topBar: some View {
    Menu {
      ForEach(ShellPlatform.allCases, id: \.self) { candidate in
        Button {
          model.switchPlatform(candidate)
        } label: {
          if candidate == model.platform {
            Label(candidate.rawValue, systemImage: "checkmark")
          } else {
            Label(candidate.rawValue, systemImage: candidate.icon)
          }
        }
      }
    } label: {
      HStack(spacing: 5) {
        Image(systemName: model.platform.icon)
          .font(.subheadline.weight(.semibold))
        Text(model.platform.rawValue)
          .font(.subheadline.weight(.semibold))
        Image(systemName: "chevron.down")
          .font(.caption2.weight(.bold))
          .foregroundStyle(.secondary)
      }
      .foregroundStyle(.primary)
      .padding(.horizontal, 16)
      .frame(height: 40)
      .glassEffect(.regular.interactive(), in: .capsule)
    }
    .padding(.top, 4)
    .opacity(model.chromeHidden ? 0 : 1)
    .offset(y: model.chromeHidden ? -56 : 0)
    .allowsHitTesting(!model.chromeHidden)
    .accessibilityLabel("切换平台，当前\(model.platform.rawValue)")
  }

  // MARK: 底栏：悬浮玻璃胶囊四项，选中胶囊滑动高亮

  private var bottomBar: some View {
    HStack(spacing: 0) {
      ForEach(ShellTab.allCases, id: \.self) { tab in
        Button {
          model.selectTab(tab)
        } label: {
          VStack(spacing: 2) {
            Image(systemName: tab == model.tab ? tab.selectedIcon : tab.icon)
              .font(.system(size: 20))
              .overlay(alignment: .topTrailing) {
                if tab == .following, model.weiboUnread {
                  Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)
                    .offset(x: 6, y: -2)
                }
              }
            Text(tab.title)
              .font(.system(size: 10, weight: .medium))
          }
          .foregroundStyle(tab == model.tab ? .primary : .secondary)
          .frame(maxWidth: .infinity)
          .frame(height: 52)
          .background {
            if tab == model.tab {
              Capsule()
                .fill(Color.primary.opacity(0.10))
                .matchedGeometryEffect(id: "bottomPill", in: bottomPill)
            }
          }
          .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(tab == model.tab ? .isSelected : [])
      }
    }
    .padding(5)
    .glassEffect(.regular, in: .capsule)
    .shadow(color: .black.opacity(0.12), radius: 16, y: 4)
    .padding(.horizontal, 24)
    .padding(.bottom, 6)
    .opacity(model.chromeHidden ? 0 : 1)
    .offset(y: model.chromeHidden ? 90 : 0)
    .allowsHitTesting(!model.chromeHidden)
    .animation(.spring(duration: 0.38, bounce: 0.18), value: model.tab)
  }
}

/// 把模块根 VC 嵌入 SwiftUI。VC 由 ShellModel 缓存保活，
/// Representable 本身不创建/销毁，只交出同一实例。
private struct HostedViewController: UIViewControllerRepresentable {
  let viewController: UIViewController

  func makeUIViewController(context: Context) -> UIViewController {
    viewController
  }

  func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

/// 聚合详情全屏宿主：VC 只创建一次，视图重渲染不重置详情导航栈。
private struct AggregateDetailCover: View {
  let post: UnifiedPost
  let model: ShellModel
  let onClose: @MainActor () -> Void
  @State private var controller: UIViewController?
  @State private var failed = false

  var body: some View {
    Group {
      if post.id.platform == .zhihu {
        ZhihuAggregateDetailCover(post: post, onClose: onClose)
      } else if let controller {
        HostedShellViewController(viewController: controller)
          .ignoresSafeArea(.container, edges: .bottom)
      } else if failed {
        ContentUnavailableView(
          "无法打开详情", systemImage: "exclamationmark.triangle",
          description: Text("该条目来源账号不可用"))
          .overlay(alignment: .topLeading) {
            Button("关闭") { onClose() }.padding()
          }
      } else {
        ProgressView()
      }
    }
    .onAppear {
      guard post.id.platform != .zhihu, controller == nil, !failed else { return }
      controller = model.makeAggregateDetailViewController(post, onClose: onClose)
      failed = controller == nil
    }
  }
}
