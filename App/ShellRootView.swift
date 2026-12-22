import Observation
import SwiftUI
import TiebaModule
import UIKit
import WeiboModule
import ZhihuModule

// MARK: - 壳状态
//
// 顶栏五项平台（聚合/微博/贴吧/知乎/X，右上 + 发布/添加平台）+
// 底栏（前三连体宽胶囊 首页+消息+我的 / 右圆钮 搜索，系统液态玻璃，
// 按住拖动透镜跟随，滚动缩回只剩选中项）。微博/知乎已拆为壳层
// 统一页；贴吧/X 根 VC 经
// UIViewControllerRepresentable 嵌入并缓存保活：平台/页签切换
// 只显隐内容，不销毁，导航栈与列表状态保留。
//
// 底栏映射：
//   首页 -> 各平台 home（聚合为混排流）
//   消息 -> 微博/X notifications、贴吧 following（消息）、
//           知乎 following、聚合通知汇总页
//   我的 -> 共用 MyPageView（全平台同一页）
//   搜索 -> 微博/X search、贴吧 search、知乎 search、聚合搜索汇总页
// 从「我的」/聚合进入某平台账号、设置、详情时 platformOverride=true：
// 内容临时切到该平台根容器，底栏高亮不变，点任意底栏项恢复映射。

enum ShellTab: Int, CaseIterable {
  case home, following, mine, search
  var title: String { ["首页", "消息", "我的", "搜索"][rawValue] }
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
  case weiboRoot, xRoot, tiebaRoot, zhihuRoot
}

@MainActor
@Observable
final class ShellModel {
  var platform: ShellPlatform = .aggregate
  var tab: ShellTab = .home
  var platformOverride = false
  /// 各平台是否停在详情页（详情时收起壳层顶/底栏）。
  var detailVisible: [ShellPlatform: Bool] = [:]
  /// 微博通知未读总数（底栏「消息」角标；贴吧/知乎无未读计数接口，
  /// 角标只反映微博真实计数，无数据不编造）。
  var weiboUnreadCount = 0
  /// 滚动收起：向下滚内容时底栏缩小，上滚/切页签恢复。
  var bottomBarCollapsed = false
  private(set) var createdContents: Set<ShellContent> = [.aggregateHome]

  let tiebaController = TiebaShellController()
  let zhihuController = ZhihuShellController()
  let weiboController = WeiboShellController()
  private var rootViewControllers: [ShellContent: UIViewController] = [:]

  init() {
    tiebaController.onDetailVisibilityChanged = { [weak self] inDetail in
      self?.detailVisible[.tieba] = inDetail
    }
    zhihuController.onDetailVisibilityChanged = { [weak self] inDetail in
      self?.detailVisible[.zhihu] = inDetail
    }
    weiboController.onDetailVisibilityChanged = { [weak self] inDetail in
      self?.detailVisible[.weibo] = inDetail
    }
    // X 仍走模块根 VC（微博已拆统一页），chrome 状态只记 X。
    WeiboEntry.onChromeVisibilityChanged = { [weak self] atRoot in
      self?.detailVisible[.x] = !atRoot
    }
    WeiboEntry.refreshUnread()
    WeiboEntry.onUnreadChange = { [weak self] unread in
      self?.weiboUnreadCount = unread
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
    case .weibo: return .weiboRoot
    case .x: return .xRoot
    case .tieba: return .tiebaRoot
    case .zhihu: return .zhihuRoot
    }
  }

  /// 详情页时隐藏顶栏与底栏（共用页/聚合页本身无详情态）。
  var chromeHidden: Bool {
    switch currentContent {
    case .weiboRoot, .xRoot, .tiebaRoot, .zhihuRoot:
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
    bottomBarCollapsed = false
    platform = next
    platformOverride = false
    markCreated()
    applySelection()
  }

  func selectTab(_ next: ShellTab) {
    bottomBarCollapsed = false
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
    case .weibo: weiboController.reselect()
    case .x: _ = WeiboEntry.selectTab(weiboTabName)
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
    case .weibo:
      // 微博已拆：统一页由 weiboController 驱动；未登录消息页内给登录入口。
      switch tab {
      case .home: weiboController.selected = .home
      case .following: weiboController.selected = .following
      case .search: weiboController.selected = .search
      case .mine: break
      }
    case .x:
      _ = rootViewController(for: .xRoot)
      WeiboEntry.setFeed("x")
      if !WeiboEntry.selectTab(weiboTabName), tab == .following {
        // 未登录没有通知页签：唤起登录，底栏回首页。
        WeiboEntry.showLogin(feed: "x")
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
    case .xRoot:
      viewController = WeiboEntry.makeRootViewController(feed: "x")
      // 给悬浮底栏让位（微博模块内部未预留）。
      viewController.additionalSafeAreaInsets.bottom = 84
    case .tiebaRoot:
      viewController = TiebaEntry.makeRootViewController(controller: tiebaController)
      viewController.additionalSafeAreaInsets.bottom = 84
    case .weiboRoot, .zhihuRoot, .aggregateHome, .aggregateFollowing, .aggregateSearch, .mine:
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
    case .xRoot, .tiebaRoot:
      _ = rootViewController(for: currentContent)
    case .weiboRoot, .zhihuRoot, .aggregateHome, .aggregateFollowing, .aggregateSearch, .mine:
      break
    }
    Task { @MainActor in action() }
  }

  // MARK: 我的页 / 聚合页动作

  /// 点账号行：微博/X 未登录直达官方登录网页（不进设置页），
  /// 已登录进账号管理；知乎/贴吧进各自资料页（自带登录入口）。
  func openAccount(_ target: ShellPlatform, isLoggedIn: Bool) {
    if target == .weibo {
      // 微博账号页在统一微博页内（已登录账号管理 / 未登录登录入口）。
      platform = .weibo
      tab = .mine
      platformOverride = true
      weiboController.selected = .account
      markCreated()
      return
    }
    showPlatformRoot(target) { [self] in
      switch target {
      case .weibo:
        break
      case .x:
        WeiboEntry.setFeed("x")
        if isLoggedIn {
          _ = WeiboEntry.selectTab("home")
          WeiboEntry.openAccounts()
        } else {
          WeiboEntry.showLogin(feed: "x")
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
      // 微博聚合详情走壳层统一详情（WeiboAggregateDetailCover）。
      return nil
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
    platform = .weibo
    tab = .search
    platformOverride = false
    weiboController.pendingSearchQuery = word
    markCreated()
    applySelection()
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

  // MARK: 右上 + 发布（接各平台现有入口，不深做）

  /// 发微博 / 发 X 帖：切到对应平台根容器后唤起模块发现布页
  /// （未登录时模块改唤起登录）。
  func openCompose(_ target: ShellPlatform) {
    if target == .weibo {
      platform = .weibo
      tab = .home
      platformOverride = false
      markCreated()
      applySelection()
      weiboController.composeRequest += 1
      return
    }
    showPlatformRoot(target, tab: .home) {
      WeiboEntry.setFeed("x")
      _ = WeiboEntry.selectTab("home")
      WeiboEntry.showCompose(feed: "x")
    }
  }
}

// MARK: - 滚动收起底栏（壳层 SwiftUI 页上报）
//
// 聚合/知乎统一页的 ScrollView 经环境回调上报滚动方向；
// 托管模块页（微博/贴吧）内部滚动不经壳层，底栏保持展开，
// 详情收起行为不变。

struct ShellScrollCollapseKey: EnvironmentKey {
  static let defaultValue: @MainActor (CGFloat, CGFloat) -> Void = { _, _ in }
}

extension EnvironmentValues {
  var shellScrollCollapse: @MainActor (CGFloat, CGFloat) -> Void {
    get { self[ShellScrollCollapseKey.self] }
    set { self[ShellScrollCollapseKey.self] = newValue }
  }
}

extension View {
  /// 向下滚（内容上移）收起底栏，上滚或回到顶部恢复。
  func shellScrollCollapse() -> some View {
    modifier(ShellScrollCollapseModifier())
  }
}

private struct ShellScrollCollapseModifier: ViewModifier {
  @Environment(\.shellScrollCollapse) private var report

  func body(content: Content) -> some View {
    content.onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) {
      old, new in
      report(old, new)
    }
  }
}

// MARK: - 根视图

struct ShellRootView: View {
  @State private var model = ShellModel()
  @State private var presentedDetail: UnifiedPost?
  @State private var showingAddPlatform = false
  @State private var showingTiebaComposePicker = false
  @State private var lensDragX: CGFloat?
  @State private var lensPressing = false
  @State private var capsuleWidth: CGFloat = 288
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
    .environment(\.shellScrollCollapse) { old, new in
      if new > 80, new - old > 6 {
        model.bottomBarCollapsed = true
      } else if old - new > 6 || new <= 0 {
        model.bottomBarCollapsed = false
      }
    }
    .sheet(isPresented: $showingAddPlatform) { AddPlatformView() }
    .sheet(isPresented: $showingTiebaComposePicker) {
      TiebaComposeForumPicker { forum in
        showingTiebaComposePicker = false
        model.openForum(forum)
      }
    }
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
    case .weiboRoot:
      // 微博已拆：独立页为壳层统一 UI，模块只提供内容接口。
      WeiboUnifiedRootView(controller: model.weiboController)
    case .xRoot, .tiebaRoot:
      HostedViewController(viewController: model.rootViewController(for: content))
        .ignoresSafeArea(.container, edges: .bottom)
    }
  }

  // MARK: 顶栏：中央悬浮玻璃胶囊平台菜单 + 右上 +（发布/添加平台）

  private var topBar: some View {
    ZStack {
      platformMenu
      HStack {
        Spacer()
        plusMenu
      }
      .padding(.horizontal, 16)
    }
    .padding(.top, 4)
    .opacity(model.chromeHidden ? 0 : 1)
    .offset(y: model.chromeHidden ? -56 : 0)
    .allowsHitTesting(!model.chromeHidden)
  }

  private var platformMenu: some View {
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
    .accessibilityLabel("切换平台，当前\(model.platform.rawValue)")
  }

  /// 右上 +：发布（按当前平台接现有入口）与添加平台。
  /// 聚合无单一平台，给微博/贴吧两个发布入口；知乎无发布接口，置灰说明。
  private var plusMenu: some View {
    Menu {
      Section("发布") {
        switch model.platform {
        case .aggregate:
          Button {
            model.openCompose(.weibo)
          } label: {
            Label("发微博", systemImage: "square.and.pencil")
          }
          Button {
            showingTiebaComposePicker = true
          } label: {
            Label("发贴吧帖子", systemImage: "text.bubble")
          }
        case .weibo:
          Button {
            model.openCompose(.weibo)
          } label: {
            Label("发微博", systemImage: "square.and.pencil")
          }
        case .x:
          Button {
            model.openCompose(.x)
          } label: {
            Label("发帖子", systemImage: "square.and.pencil")
          }
        case .tieba:
          Button {
            showingTiebaComposePicker = true
          } label: {
            Label("发帖子（选吧）", systemImage: "text.bubble")
          }
        case .zhihu:
          Button {
          } label: {
            Label("知乎暂无发布入口", systemImage: "questionmark.bubble")
          }
          .disabled(true)
        }
      }
      Section {
        Button {
          showingAddPlatform = true
        } label: {
          Label("添加平台", systemImage: "plus.app")
        }
      }
    } label: {
      Image(systemName: "plus")
        .font(.body.weight(.semibold))
        .foregroundStyle(.primary)
        .frame(width: 40, height: 40)
        .glassEffect(.regular.interactive(), in: Circle())
    }
    .accessibilityLabel("发布或添加平台")
  }

  // MARK: 底栏：前三连体胶囊（首页+消息+我的）/ 右圆钮搜索
  //
  // 苹果正式称呼：Liquid Glass（液态玻璃）的 lensing（透镜折射）与
  // interactive glass；原生实现是 TabView + Tab(role:.search) +
  // tabBarMinimizeBehavior(.onScrollDown)。壳层每平台单根容器跨页签
  // 复用（贴吧/X 根 VC、统一页保活），与原生 TabView 多页签同时挂载
  // 冲突，故用 GlassEffectContainer + glassEffect(.clear.interactive())
  // 透镜 + 手势驱动模拟：按住拖动透镜跟手放大、折射下方图标与背景，
  // 松手落到最近页签；与原生的差距是透镜内图标不做系统级放大扭曲。
  // 滚动缩回（minimize）：控件高度不变，胶囊收缩到只剩选中项一栏，
  // 上滚/回顶/点按胶囊恢复展开（去掉旧 0.82 整体缩小）。

  private var bottomBar: some View {
    GlassEffectContainer(spacing: 10) {
      HStack(spacing: 10) {
        bottomCapsule
        searchButton
      }
    }
    .padding(.horizontal, 16)
    .padding(.bottom, 10)
    .opacity(model.chromeHidden ? 0 : 1)
    .offset(y: model.chromeHidden ? 90 : 0)
    .allowsHitTesting(!model.chromeHidden)
    .animation(.spring(duration: 0.38, bounce: 0.18), value: model.tab)
    .animation(.spring(duration: 0.42, bounce: 0.16), value: model.bottomBarCollapsed)
  }

  private var capsuleTabs: [ShellTab] { [.home, .following, .mine] }

  private var bottomCapsule: some View {
    GeometryReader { proxy in
      let totalWidth = proxy.size.width
      let tabWidth = model.bottomBarCollapsed ? totalWidth : totalWidth / 3
      ZStack(alignment: .leading) {
        if model.bottomBarCollapsed {
          // 缩回一栏：只剩选中项，控件高度不变，点按展开。
          bottomTabLabel(model.tab == .search ? .home : model.tab)
            .frame(width: totalWidth)
        } else {
          HStack(spacing: 0) {
            ForEach(capsuleTabs, id: \.self) { tab in
              bottomTabLabel(tab)
                .frame(width: tabWidth)
            }
          }
        }
        // 玻璃透镜：盖在图标上方折射下方内容，按住时放大跟手。
        Color.clear
          .frame(width: max(tabWidth - 8, 40), height: 46)
          .opacity(model.bottomBarCollapsed ? 0 : 1)
          .glassEffect(.clear.interactive(), in: .capsule)
          .scaleEffect(lensPressing ? 1.14 : 1)
          .offset(x: lensCenterX(tabWidth: tabWidth) - (tabWidth - 8) / 2)
          .allowsHitTesting(false)
      }
      .frame(width: totalWidth, height: 56)
      .contentShape(Capsule())
      .gesture(capsuleGesture(tabWidth: tabWidth))
      .onChange(of: totalWidth) { _, width in capsuleWidth = width }
      .onAppear { capsuleWidth = totalWidth }
    }
    .frame(height: 56)
    .frame(maxWidth: model.bottomBarCollapsed ? 108 : .infinity)
    .padding(4)
    .glassEffect(.regular, in: .capsule)
    .shadow(color: .black.opacity(0.12), radius: 16, y: 4)
  }

  private func lensCenterX(tabWidth: CGFloat) -> CGFloat {
    if let lensDragX {
      return min(max(lensDragX, tabWidth / 2), tabWidth * 2.5)
    }
    let index = capsuleTabs.firstIndex(of: model.tab) ?? 0
    return tabWidth * (CGFloat(index) + 0.5)
  }

  private func capsuleGesture(tabWidth: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 0)
      .onChanged { value in
        if model.bottomBarCollapsed { return }
        lensPressing = true
        lensDragX = value.location.x
      }
      .onEnded { value in
        let wasPressing = lensPressing
        lensPressing = false
        lensDragX = nil
        if model.bottomBarCollapsed {
          model.bottomBarCollapsed = false
          return
        }
        guard wasPressing else { return }
        let index = min(max(Int(value.location.x / tabWidth), 0), 2)
        model.selectTab(capsuleTabs[index])
      }
  }

  private var searchButton: some View {
    Button {
      model.bottomBarCollapsed = false
      model.selectTab(.search)
    } label: {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(model.tab == .search ? .primary : .secondary)
        .frame(width: 56, height: 56)
        .background {
          if model.tab == .search {
            Circle().fill(Color.primary.opacity(0.10))
          }
        }
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: Circle())
    .shadow(color: .black.opacity(0.12), radius: 16, y: 4)
    .accessibilityLabel("搜索")
    .accessibilityAddTraits(model.tab == .search ? .isSelected : [])
  }

  private func bottomTabLabel(_ tab: ShellTab) -> some View {
    VStack(spacing: 2) {
      Image(systemName: tab == model.tab ? tab.selectedIcon : tab.icon)
        .font(.system(size: 20))
        .scaleEffect(lensPressing && nearestDragTab == tab ? 1.18 : 1)
        .overlay(alignment: .topTrailing) {
          if tab == .following, model.weiboUnreadCount > 0 {
            Text(model.weiboUnreadCount > 99 ? "99+" : "\(model.weiboUnreadCount)")
              .font(.system(size: 10, weight: .bold))
              .foregroundStyle(.white)
              .padding(.horizontal, 4)
              .frame(minWidth: 16, minHeight: 16)
              .background(Color.red, in: Capsule())
              .offset(x: 14, y: -6)
          }
        }
      Text(tab.title)
        .font(.system(size: 10, weight: .medium))
    }
    .foregroundStyle(tab == model.tab || nearestDragTab == tab ? .primary : .secondary)
    .frame(height: 48)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(
      tab == .following && model.weiboUnreadCount > 0
        ? "消息，\(model.weiboUnreadCount) 条未读" : tab.title)
    .accessibilityAddTraits(tab == model.tab ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { model.selectTab(tab) }
  }

  private var nearestDragTab: ShellTab? {
    guard lensPressing, let lensDragX else { return nil }
    // tabWidth 未知时用胶囊近似宽估算最近项（仅影响高亮预览）。
    let tabWidth = max(capsuleWidth / 3, 1)
    let index = min(max(Int(lensDragX / tabWidth), 0), 2)
    return capsuleTabs[index]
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
      } else if post.id.platform == .weibo {
        WeiboAggregateDetailCover(post: post, onClose: onClose)
      } else if let controller {
        HostedShellViewController(viewController: controller)
          .ignoresSafeArea(.container, edges: .bottom)
          .edgeSwipeBack { onClose() }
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
      guard post.id.platform == .tieba, controller == nil, !failed else { return }
      controller = model.makeAggregateDetailViewController(post, onClose: onClose)
      failed = controller == nil
    }
  }
}

// MARK: - 右上 + 的两个页面

/// 添加平台：暂无新平台可加，给空状态说明（已接入的五项列明）。
private struct AddPlatformView: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section("已接入") {
          ForEach(ShellPlatform.allCases, id: \.self) { platform in
            HStack(spacing: 12) {
              Image(systemName: platform.icon)
                .frame(width: 32, height: 32)
                .background(platform.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(platform.tint)
              Text(platform.rawValue)
              Spacer()
              Image(systemName: "checkmark").foregroundStyle(.secondary)
            }
          }
        }
        Section {
          ContentUnavailableView(
            "暂无可添加的平台", systemImage: "plus.app",
            description: Text("后续接入新平台时，会从这里添加。"))
        }
      }
      .navigationTitle("添加平台")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
        }
      }
    }
  }
}

/// 贴吧发帖先选吧：进吧后用吧内现有发帖入口（用户纯看不发言，
/// 入口接现有即可）。未登录/无关注吧时给说明。
private struct TiebaComposeForumPicker: View {
  let onPick: (TiebaForumSummary) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var forums: [TiebaForumSummary] = []
  @State private var loadError: String?
  @State private var loaded = false

  var body: some View {
    NavigationStack {
      List {
        if let loadError {
          Text("关注的吧加载失败：\(loadError)")
            .font(.footnote).foregroundStyle(.secondary)
        } else if loaded, forums.isEmpty {
          ContentUnavailableView(
            "暂无关注的吧", systemImage: "text.bubble",
            description: Text("登录贴吧并关注贴吧后，可在这里选吧发帖。"))
        }
        ForEach(forums) { forum in
          Button { onPick(forum) } label: {
            HStack(spacing: 12) {
              AsyncImage(url: forum.avatarURL) { image in
                image.resizable().scaledToFill()
              } placeholder: {
                Image(systemName: "text.bubble")
                  .frame(width: 36, height: 36)
                  .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                  .foregroundStyle(.blue)
              }
              .frame(width: 36, height: 36)
              .clipShape(RoundedRectangle(cornerRadius: 8))
              Text(forum.name.hasSuffix("吧") ? forum.name : forum.name + "吧")
                .foregroundStyle(.primary)
              Spacer()
              Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
          }
        }
      }
      .navigationTitle("选吧发帖")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }
        }
      }
      .task {
        do {
          forums = try await TiebaEntry.followedForums()
        } catch {
          loadError = error.localizedDescription
        }
        loaded = true
      }
    }
  }
}
