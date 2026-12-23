import Observation
import SwiftUI
import TiebaModule
import UIKit
import WeiboModule
import ZhihuModule

// MARK: - 壳状态（路线 A：全原生 TabView，2026-12-22 用户拍板）
//
// 底栏为系统原生 TabView：首页/消息（角标）/我的三连体胶囊 +
// Tab(role:.search) 搜索独立圆钮 + tabBarMinimizeBehavior(.onScrollDown)，
// lensing 透镜与向两侧收缩 minimize 全由系统提供（研究见
// 底栏研究-2026-12-22.md，MeloX 同款原生用法）。
//
// 结构：每个页签内容按平台切换，同一页签内各平台变体首次访问后
// 常驻 ZStack 只显隐（保活滚动/导航）；贴吧每页签一个固定页根 VC 缓存保活；
// 知乎/微博/X 统一页每页签独立 NavigationStack。
// 顶栏五项平台切换、右上 +、共用我的页、统一设置、聚合混排（不含 X）
// 保持不变。从「我的」进入某平台账号时 platformOverride=true：
// 我的页签内容临时切到该平台账号页，点任意页签恢复映射。

enum ShellTab: Int, CaseIterable {
  case home, following, mine, search
  var title: String { ["首页", "关注", "我的", "搜索"][rawValue] }
  var icon: String { ["house", "heart", "person", "magnifyingglass"][rawValue] }
}

/// 一块可保活内容：某平台在某页签下的变体。
/// 共用「我的」页记为 (aggregate, mine)。
struct ShellContentKey: Hashable {
  let platform: ShellPlatform
  let tab: ShellTab
}

@MainActor
@Observable
final class ShellModel {
  var platform: ShellPlatform = .aggregate
  var tab: ShellTab = .home
  var platformOverride = false
  /// 首页双态（包 B）：默认推荐，根页左滑切关注、右滑回推荐；
  /// 顶栏胶囊与展开条目标签带双态。聚合不含 X。
  var feedMode: FeedMode = .recommend
  /// 各平台是否停在详情页（详情时收起顶栏与原生底栏）。
  var detailVisible: [ShellPlatform: Bool] = [:]
  /// 微博通知未读总数（「消息」角标；贴吧/知乎无未读计数接口，
  /// 角标只反映微博真实计数，无数据不编造）。
  var weiboUnreadCount = 0
  /// 统一搜索：搜索页自带搜索框（不再挂 TabView 的 searchable，
  /// 避免 search role morph 把底栏换成搜索框后不复现）；壳层只保留
  /// 关键词、筛选与提交令牌供搜索页读写。
  var searchQuery = ""
  var searchSubmitToken = 0
  /// 单一全局 searchable 呈现态（2026-12-24 苹果文档梳理
  /// 路径 A）：.searchable 挂 TabView 本体，搜索页不再自带框。
  var searchPresented = false
  private(set) var createdContents: Set<ShellContentKey> = [
    ShellContentKey(platform: .aggregate, tab: .home)
  ]

  let tiebaController = TiebaShellController()
  let zhihuController = ZhihuShellController()
  let weiboController = WeiboShellController()
  /// 五平台统一页签模型（导航栈/重选 token/登录发布状态一份逻辑）。
  let aggregateModel = PlatformTabModel()
  let tiebaModel = PlatformTabModel()
  let zhihuModel = PlatformTabModel()
  let weiboModel = PlatformTabModel(
    isLoggedIn: { WeiboEntry.isWeiboLoggedIn }, canCompose: true)
  let xModel = PlatformTabModel(
    isLoggedIn: { WeiboEntry.isXLoggedIn }, canCompose: true)
  private var rootViewControllers: [ShellContentKey: UIViewController] = [:]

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
    // 关注吧启动预载（缓存秒显+后台刷新），进关注页无感。
    FollowedForumsStore.shared.preload()
    WeiboEntry.refreshUnread()
    WeiboEntry.onUnreadChange = { [weak self] unread in
      self?.weiboUnreadCount = unread
    }
    zhihuController.reselectHandler = { [weak self] in
      guard let self else { return }
      zhihuModel.reselect(tab: tab)
    }
    weiboController.reselectHandler = { [weak self] in
      guard let self else { return }
      weiboModel.reselect(tab: tab)
    }
  }

  var currentKey: ShellContentKey {
    if tab == .mine, !platformOverride {
      return ShellContentKey(platform: .aggregate, tab: .mine)
    }
    return ShellContentKey(platform: platform, tab: tab)
  }

  /// 顶栏显隐：聚合切换+右上 + 只在首页根页显示（用户 2026-12-22 定）；
  /// 关注/我的/搜索强制统合，无平台顶栏，故非首页恒 true。
  /// 注意：这只管顶栏，绝不能拿来算底栏——见 tabBarHidden(for:)。
  var chromeHidden: Bool {
    guard tab == .home else { return true }
    // 只认 pushedCount 一份（2026-12-23 退出帖子顶/底栏
    // 复现延迟）：导航 path/detailVisible 在交互 pop 时
    // 更新偏晚，与 onDisappear 计数叠加成转场结束后才
    // 复现。pushedCount 现由探针 VC 在 viewWillDisappear
    // （pop 转场开始）减，顶/底栏立刻出现、无动画。
    // 首页所有详情/作者/话题目的地都挂 hidesShellChrome
    // 登记，不靠 path 兜底。
    return ShellChromeVisibility.shared.pushedCount > 0
  }

  /// 某页签内容应向 TabView 声明的底栏显隐。
  ///
  /// 根因（2026-12-22 修复包1）：旧写法在 tabContent 外层写
  /// `toolbar(chromeHidden && tab == .home ? .hidden : .visible, for: .tabBar)`，
  /// 其中 tab 是该页签自身的参数。切到关注/我的/搜索后 chromeHidden
  /// 恒 true，而首页那份 tabContent 的 tab 恒为 .home，于是首页内容
  /// 持续向 TabView 声明 .hidden 并泄漏到当前页签：底栏一进非首页
  /// 页签就消失、不复现；回首页 chromeHidden 变 false 又恢复，
  /// 与真机症状完全吻合。
  ///
  /// 修法：底栏显隐只由「该页签自身是否正被选中且停在详情」决定，
  /// 非选中页签一律声明 .visible，不参与隐藏。关注/搜索/我的的详情
  /// 隐藏由 destination 自己的 .toolbar(.hidden, for: .tabBar)
  /// （pushed 页级）负责，pop 回根页后外层 .visible 保证复现。
  func tabBarHidden(for contentTab: ShellTab) -> Bool {
    guard contentTab == tab else { return false }
    // 与 chromeHidden 同一份 pushedCount（见上）：pop 转场
    // 开始即翻 .visible，底栏立刻复现，不等 path 更新/
    // onDisappear。目的地自身 .toolbar(.hidden) 仍在，
    // 进详情时隐藏口径不变。
    return ShellChromeVisibility.shared.pushedCount > 0
  }

  private func markCreated() {
    createdContents.insert(currentKey)
  }

  // MARK: 平台 / 页签切换

  func switchPlatform(_ next: ShellPlatform) {
    platform = next
    platformOverride = false
    markCreated()
    applySelection()
  }

  func switchFeedMode(_ next: FeedMode) {
    guard next != feedMode else { return }
    feedMode = next
    markCreated()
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
    if tab == .search { return }
    // 五平台统一重选：有栈弹根、无栈首页滚顶刷新；
    // 贴吧非首页托管页仍走模块 reselect。
    switch platform {
    case .aggregate: aggregateModel.reselect(tab: tab)
    case .tieba:
      if tab == .home { tiebaModel.reselect(tab: tab) }
      else { tiebaController.reselect() }
    case .zhihu: zhihuModel.reselect(tab: tab)
    case .weibo: weiboModel.reselect(tab: tab)
    case .x: xModel.reselect(tab: tab)
    }
  }


  /// 同步各模块内部选中态与 X 激活根。override 期间由显式动作定位，
  /// 这里只同步 X 激活根与贴吧 handler 分发所需的 selected。
  func applySelection() {
    // X 已拆统一页（第 7 步），不再激活模块根/同步 feed。
    // 关注/搜索强制统合，不再同步各模块内部页签（避免 X 未登录
    // 把关注页拽去登录等旧逻辑）。
    guard tab == .home || (tab == .mine && platformOverride) else { return }
    switch platform {
    case .aggregate:
      break
    case .weibo:
      weiboController.selected = weiboShellTab
    case .x:
      break  // 统一页自管导航；未登录首页/我的页内直达登录
    case .tieba:
      tiebaController.selected = tiebaShellTab
    case .zhihu:
      zhihuController.selected = zhihuShellTab
    }
  }

  private var tiebaShellTab: TiebaShellTab {
    switch tab {
    case .home: return .home
    case .following: return .following
    case .search: return .search
    case .mine: return .account
    }
  }

  private var zhihuShellTab: ZhihuShellTab {
    switch tab {
    case .home: return .home
    case .following: return .following
    case .search: return .search
    case .mine: return .account
    }
  }

  private var weiboShellTab: WeiboShellTab {
    switch tab {
    case .home: return .home
    case .following: return .following
    case .search: return .search
    case .mine: return .account
    }
  }

  /// 模块内部动作改 selected 时同步回壳（贴吧 openProfile/openSearch、
  /// 知乎账号页等）。
  func syncFromTiebaSelection() {
    guard platform == .tieba else { return }
    switch tiebaController.selected {
    case .home: setSyncedTab(.home)
    case .following: setSyncedTab(.following)
    case .search: setSyncedTab(.search)
    case .account:
      if tab != .mine || !platformOverride {
        tab = .mine
        platformOverride = true
        markCreated()
      }
    }
  }

  func syncFromZhihuSelection() {
    guard platform == .zhihu else { return }
    switch zhihuController.selected {
    case .home: setSyncedTab(.home)
    case .following: setSyncedTab(.following)
    case .search: setSyncedTab(.search)
    case .account:
      if tab != .mine || !platformOverride {
        tab = .mine
        platformOverride = true
        markCreated()
      }
    }
  }

  private func setSyncedTab(_ synced: ShellTab) {
    guard tab != synced || platformOverride else { return }
    // applySelection 主动同步 selected 时 tab 已一致，不会走到这里；
    // 模块内部动作（openSearch 等）才需要把壳页签跟过去。
    tab = synced
    platformOverride = false
    markCreated()
  }

  // MARK: 根 VC 缓存（贴吧每页签一根，保活）

  func rootViewController(for key: ShellContentKey) -> UIViewController {
    if let cached = rootViewControllers[key] { return cached }
    let viewController: UIViewController
    switch key.platform {
    case .tieba:
      let tiebaTab: TiebaShellTab
      switch key.tab {
      case .home: tiebaTab = .home
      case .following: tiebaTab = .following
      case .search: tiebaTab = .search
      case .mine: tiebaTab = .account
      }
      viewController = TiebaEntry.makeTabViewController(
        tab: tiebaTab, controller: tiebaController)
    case .aggregate, .weibo, .zhihu, .x:
      preconditionFailure("SwiftUI 内容不走根 VC 缓存: \(key)")
    }
    rootViewControllers[key] = viewController
    return viewController
  }

  /// 切到目标平台后执行显式动作。先同步建根 VC（模块在此注册
  /// handler），再推迟一轮主循环等挂载后执行。
  private func showPlatformRoot(
    _ target: ShellPlatform, tab newTab: ShellTab? = nil,
    action: @escaping @MainActor () -> Void
  ) {
    platform = target
    if let newTab { tab = newTab }
    platformOverride = true
    markCreated()
    if target == .tieba {
      _ = rootViewController(for: currentKey)
    }
    applySelection()
    Task { @MainActor in action() }
  }

  // MARK: 我的页 / 聚合页动作

  /// 点账号行：微博/X 未登录直达官方登录网页（不进设置页），
  /// 已登录进账号管理；知乎/贴吧进各自资料页（自带登录入口）。
  func openAccount(_ target: ShellPlatform, isLoggedIn: Bool) {
    if target == .weibo {
      platform = .weibo
      tab = .mine
      platformOverride = true
      weiboController.selected = .account
      markCreated()
      applySelection()
      return
    }
    showPlatformRoot(target, tab: .mine) { [self] in
      switch target {
      case .weibo:
        break
      case .x:
        // 未登录直达官方登录网页；已登录我的页即账号管理。
        if !isLoggedIn { xModel.showingLogin = true }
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
    // 阶段0：发帖选吧等壳层入口先切到首页贴吧可见栈再呈现；
    // 关注页进吧已改当前导航栈 push，不走这里。旧实现不切
    // 页签，路由排进当前页签永不挂载的贴吧根 VC 无限 pending。
    showPlatformRoot(.tieba, tab: .home) { [self] in
      tiebaController.selected = .home
      tiebaController.openForum(name: forum.name, id: forum.id)
    }
  }

  func openAggregateFollowing(_ target: ShellPlatform) {
    platform = target
    tab = .following
    platformOverride = false
    markCreated()
    applySelection()
  }

  func signAllTieba() { TiebaEntry.startSignAll() }

  /// 统一搜索里跳贴吧模块搜索页前，先把关键词塞给贴吧控制器。
  func prepareTiebaSearch(keyword: String) {
    _ = rootViewController(for: ShellContentKey(platform: .tieba, tab: .search))
    tiebaController.openSearch(keyword: keyword)
  }

  /// 详情话题位等打开统一搜索：切搜索页签，搜索页据提交令牌
  /// 以 searchQuery 立即搜索（搜索框在搜索页自带）。
  func openUnifiedSearch(query: String) {
    searchQuery = query
    tab = .search
    platformOverride = false
    markCreated()
    searchSubmitToken += 1
  }

  // MARK: 右上 + 发布（接各平台现有入口，不深做）

  func openCompose(_ target: ShellPlatform) {
    if target == .weibo {
      platform = .weibo
      tab = .home
      platformOverride = false
      markCreated()
      applySelection()
      weiboModel.requestCompose()
      return
    }
    // X 发帖走统一发帖页（CreateTweet）；此前误开微博 ComposePage 已根除。
    platform = .x
    tab = .home
    platformOverride = false
    markCreated()
    applySelection()
    xModel.requestCompose()
  }
}

// MARK: - 根视图（原生 TabView）

struct ShellRootView: View {
  @State private var model = ShellModel()
  @State private var showingAddPlatform = false
  /// 底栏展开覆盖（包 A）：系统 .onScrollDown 反向滚动不展开，
  /// 探针检测到反向滚动满阈值时置 true 切 .never 展开底栏，
  /// 下滚/回顶/切平台页签时复位切回 .onScrollDown 武装收缩。
  /// 见 TabBarMinimizeProbe 根因说明。
  @State private var tabBarExpandedOverride = false
  /// 底栏大概率收缩中（探针上报）：两段式点选，收缩时
  /// 第一次点任意页签只展开底栏、不切页不重选，再点才进页。
  @State private var tabBarMinimizedLikely = false
  @State private var showingTiebaComposePicker = false
  /// 全局搜索作用域（searchScopes）：全部=微博/贴吧/知乎
  /// 默认勾选（X 默认关需梯子），单选平台只搜该平台；
  /// 与搜索页筛选 sheet 共用同一组 AppStorage 勾选键。
  @State private var searchScope = "全部"
  @AppStorage(UnifiedSettings.searchIncludeWeiboKey) private var includeWeibo = true
  @AppStorage(UnifiedSettings.searchIncludeTiebaKey) private var includeTieba = true
  @AppStorage(UnifiedSettings.searchIncludeZhihuKey) private var includeZhihu = true
  @AppStorage(UnifiedSettings.searchIncludeXKey) private var includeX = false
  @AppStorage(UnifiedSettings.themeModeKey) private var themeMode = "system"
  @AppStorage(UnifiedSettings.themeColorKey) private var themeColor = "blue"
  @AppStorage(UnifiedSettings.themeColorCustomKey) private var themeColorCustom = ""

  var body: some View {
    TabView(selection: tabSelection) {
      Tab("首页", systemImage: "house", value: ShellTab.home) {
        tabContent(.home)
      }
      Tab("关注", systemImage: "heart", value: ShellTab.following) {
        tabContent(.following)
      }
      .badge(model.weiboUnreadCount)
      Tab("我的", systemImage: "person", value: ShellTab.mine) {
        tabContent(.mine)
      }
      Tab("搜索", systemImage: "magnifyingglass", value: ShellTab.search, role: .search) {
        tabContent(.search)
      }
    }
    .tabBarMinimizeBehavior(
      // 收缩只在首页（2026-12-23 真机）：系统收缩后左下
      // 显示选中/上一页签图标，搜索页收缩会剩「我的」圆钮，
      // 用户要求左下是首页。非首页不收缩、整栏常驻，
      // 首页收缩左下即首页图标。
      (tabBarExpandedOverride || model.tab != .home) ? .never : .onScrollDown)
    // 搜索圆钮无 lensing 是系统 Button appearance 预期行为（透镜轨道
    // 只在主胶囊内）。搜索框改由搜索页自带，不再挂 TabView 的
    // searchable/searchScopes/tabViewSearchActivation：系统 morph
    // 会把底栏换成搜索框且呈现态易残留，底栏不复现。Tab(role:.search)
    // 保留，只作独立圆钮切页签。
    // 单一全局搜索（路径 A）：searchable 挂 TabView 本体，
    // 点搜索圆钮字段取代底栏展开，Cancel 回原标签；
    // scopes 做平台作用域。× 只清文本、Cancel 关闭，
    // 为原生语义（无右×关闭定制位）。
    .searchable(
      text: Binding(
        get: { model.searchQuery },
        set: { model.searchQuery = $0 }),
      isPresented: Binding(
        get: { model.searchPresented },
        set: { model.searchPresented = $0 }),
      prompt: "搜索全部平台")
    .searchScopes($searchScope) {
      Text("全部").tag("全部")
      Text("微博").tag("微博")
      Text("贴吧").tag("贴吧")
      Text("知乎").tag("知乎")
      Text("X").tag("X")
    }
    .onSubmit(of: .search) {
      model.tab = .search
      model.platformOverride = false
      model.searchSubmitToken += 1
    }
    .onChange(of: searchScope) { _, scope in
      switch scope {
      case "微博": includeWeibo = true; includeTieba = false; includeZhihu = false; includeX = false
      case "贴吧": includeWeibo = false; includeTieba = true; includeZhihu = false; includeX = false
      case "知乎": includeWeibo = false; includeTieba = false; includeZhihu = true; includeX = false
      case "X": includeWeibo = false; includeTieba = false; includeZhihu = false; includeX = true
      default: includeWeibo = true; includeTieba = true; includeZhihu = true; includeX = false
      }
    }
    .overlay(alignment: .top) { topBar }
    .onChange(of: model.tab) { _, _ in
      tabBarExpandedOverride = false
      tabBarMinimizedLikely = false
    }
    .onChange(of: model.platform) { _, _ in tabBarExpandedOverride = false }
    .onChange(of: model.feedMode) { _, _ in tabBarExpandedOverride = false }
    .onChange(of: model.tiebaController.selected) { _, _ in
      model.syncFromTiebaSelection()
    }
    .onChange(of: model.zhihuController.selected) { _, _ in
      model.syncFromZhihuSelection()
    }
    .tint(
      (ThemeColorOption(rawValue: themeColor) ?? .blue).color)
    .preferredColorScheme(
      themeMode == "light" ? .light : themeMode == "dark" ? .dark : nil)
    .sheet(isPresented: $showingAddPlatform) { AddPlatformView() }
    .sheet(isPresented: $showingTiebaComposePicker) {
      TiebaComposeForumPicker { forum in
        showingTiebaComposePicker = false
        model.openForum(forum)
      }
    }
    .sheet(isPresented: weiboLoginBinding) {
      LoginSheet(platform: .weibo)
    }
    .sheet(isPresented: weiboComposeBinding) {
      CachedHostedViewController(make: { WeiboEntry.makeComposeViewController() })
        .ignoresSafeArea()
    }
    .sheet(isPresented: xLoginBinding) {
      LoginSheet(platform: .x)
    }
    .sheet(isPresented: xComposeBinding) {
      XComposeView()
    }
  }

  /// 页签选择绑定：用户点选/拖选经 selectTab（含重选语义），
  /// 程序化改 model.tab 不经此绑定。
  private var tabSelection: Binding<ShellTab> {
    Binding(
      get: { model.tab },
      set: { next in
        // 两段式点选（2026-12-23 真机追加）：底栏收缩时
        // 第一次点先展开（切 .never），不切页、不触发重选
        // 滚顶；展开后再点才进对应页。搜索圆钮同此。
        if tabBarMinimizedLikely, !tabBarExpandedOverride {
          tabBarMinimizedLikely = false
          tabBarExpandedOverride = true
          return
        }
        model.selectTab(next)
      })
  }

  private var weiboLoginBinding: Binding<Bool> {
    Binding(
      get: { model.weiboModel.showingLogin },
      set: { model.weiboModel.showingLogin = $0 })
  }

  private var weiboComposeBinding: Binding<Bool> {
    Binding(
      get: { model.weiboModel.showingCompose },
      set: { model.weiboModel.showingCompose = $0 })
  }

  private var xLoginBinding: Binding<Bool> {
    Binding(
      get: { model.xModel.showingLogin },
      set: { model.xModel.showingLogin = $0 })
  }

  private var xComposeBinding: Binding<Bool> {
    Binding(
      get: { model.xModel.showingCompose },
      set: { model.xModel.showingCompose = $0 })
  }

  /// 一个页签的内容：首页各平台变体保活 ZStack 只显当前平台；
  /// 关注/搜索强制统合（一套界面）；我的共用页（账号 override 除外）。
  @ViewBuilder
  private func tabContent(_ tab: ShellTab) -> some View {
    Group {
      switch tab {
      case .following:
        UnifiedFollowingView(model: model)
      case .search:
        UnifiedSearchView(model: model)
      case .mine where !model.platformOverride:
        MyPageView(topBarCollapsed: model.tab != .mine)
      case .home, .mine:
        ZStack {
          ForEach(ShellPlatform.allCases, id: \.self) { platform in
            let key = ShellContentKey(platform: platform, tab: tab)
            if model.createdContents.contains(key) {
              platformContent(platform, tab: tab)
                .keepAliveVisible(isVisible(platform, tab: tab))
                .zIndex(isVisible(platform, tab: tab) ? 1 : 0)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(.systemBackground))
    .background {
      TabBarMinimizeProbe(
        isActive: model.tab == tab,
        identity: "\(tab.rawValue)-\(model.platform.rawValue)-\(model.platformOverride)-\(model.feedMode.rawValue)",
        expandedOverride: $tabBarExpandedOverride,
        minimizedLikely: $tabBarMinimizedLikely)
    }
    // 双态横滑已改原生 FeedModePager 分页跟手，自定义探针退役。
    // 底栏显隐按页签自身状态声明（见 ShellModel.tabBarHidden）：
    // 非选中页签恒 .visible，绝不让首页的隐藏声明泄漏到其他页签；
    // 各页签详情 destination 自带 .hidden，pop 后靠这里的 .visible 复现。
    .toolbar(model.tabBarHidden(for: tab) ? .hidden : .visible, for: .tabBar)
  }

  private func isVisible(_ platform: ShellPlatform, tab: ShellTab) -> Bool {
    guard tab == model.tab else { return false }
    if tab == .mine, !model.platformOverride {
      return platform == .aggregate
    }
    return platform == model.platform
  }

  @ViewBuilder
  private func platformContent(_ platform: ShellPlatform, tab: ShellTab) -> some View {
    switch platform {
    case .aggregate:
      switch tab {
      case .home:
        PlatformTabView(
          model: model.aggregateModel, tab: tab,
          isActive: isVisible(platform, tab: tab),
          feedMode: model.feedMode,
          onFeedModeChange: { model.switchFeedMode($0) },
          onDetailVisibilityChanged: { model.detailVisible[.aggregate] = $0 }
        ) { mode, active, push in
          AggregateFeedView(
            mode: mode, scrollToken: model.aggregateModel.homeScrollToken,
            isActive: active, onOpen: push)
        } mine: {
          Color.clear
        }
      case .following:
        Color.clear
      case .search:
        // 搜索统一走 UnifiedSearchView，此分支不可达（2026-12-23 删聚合搜索）。
        Color.clear
      case .mine:
        MyPageView(topBarCollapsed: model.tab != .mine)
      }
    case .zhihu:
      ZhihuUnifiedTabView(
        controller: model.zhihuController, model: model.zhihuModel, tab: tab,
        isActive: isVisible(platform, tab: tab), feedMode: model.feedMode,
        onFeedModeChange: { model.switchFeedMode($0) })
    case .weibo:
      WeiboUnifiedTabView(
        controller: model.weiboController, model: model.weiboModel, tab: tab,
        isActive: isVisible(platform, tab: tab), feedMode: model.feedMode,
        onFeedModeChange: { model.switchFeedMode($0) })
    case .x:
      XUnifiedTabView(
        model: model.xModel, tab: tab,
        isActive: isVisible(platform, tab: tab), feedMode: model.feedMode,
        onFeedModeChange: { model.switchFeedMode($0) },
        onDetailVisibilityChanged: { model.detailVisible[.x] = $0 })
    case .tieba:
      if tab == .home {
        // 贴吧双态同为统一卡片流，走统一 PlatformTabView 骨架
        // （单导航栈，详情在分页器之上，与其它四家同形）。
        PlatformTabView(
          model: model.tiebaModel, tab: tab,
          isActive: isVisible(platform, tab: tab),
          feedMode: model.feedMode,
          onFeedModeChange: { model.switchFeedMode($0) },
          onDetailVisibilityChanged: { model.detailVisible[.tieba] = $0 }
        ) { mode, active, push in
          TiebaFollowingFeedView(
            mode: mode, scrollToken: model.tiebaModel.homeScrollToken,
            isActive: active, onOpen: push)
        } mine: {
          Color.clear
        }
      } else {
        HostedShellViewController(
          viewController: model.rootViewController(
            for: ShellContentKey(platform: platform, tab: tab)))
      }
    }
  }

  // MARK: 顶栏：中央悬浮玻璃胶囊平台菜单 + 右上 +（发布/添加平台）

  /// 首页顶栏三段式（包 D）：左粗体「首页」无胶囊 / 中聚合
  /// 推荐·聚合关注双态胶囊（点击展开平台条目不变）/ 右 + 发帖。
  /// 只在首页根页显示（chromeHidden 语义不变），详情页收起；
  /// 双态横滑探针挂页签 VC view，顶栏 overlay 不在其子树、
  /// 不误触横滑。
  private var topBar: some View {
    // 首页布局（2026-12-23）：平台胶囊左上取代「首页」标题，
    // 推荐/关注分段居中，右 + 不变。
    ShellTopBar(centerAbsolutely: true) {
      platformPickerMenu
    } center: {
      feedModePicker
    } trailing: {
      plusMenu
    }
    .shellTopBarCollapse(collapsed: model.chromeHidden)
  }

  /// 顶栏胶囊双态（包 B）：聚合推荐/聚合关注等，默认推荐；
  /// 点击展开条目不变（聚合/微博/贴吧/知乎/X），标签带双态。
  /// 双态切换靠首页根页横滑（FeedModeSwipeProbe）。
  /// 阶段1统一顶栏：平台菜单（压缩为图标+平台名）+ 原生
  /// segmented 分段玻璃（推荐/关注，选中玻璃块系统提供）。
  /// 推荐/关注原生分段（居中）：选中玻璃块系统提供，与
  /// FeedModePager 横滑 selection 双向同步跟手。
  private var feedModePicker: some View {
    Picker("双态", selection: Binding(
      get: { model.feedMode },
      set: { model.switchFeedMode($0) })
    ) {
      ForEach(FeedMode.allCases, id: \.self) { mode in
        Text(mode.label).tag(mode)
      }
    }
    .pickerStyle(.segmented)
    .controlSize(.large)
    .frame(width: 160, height: ShellTopBarMetrics.controlHeight)
  }

  private var platformPickerMenu: some View {
    Menu {
      ForEach(ShellPlatform.allCases, id: \.self) { candidate in
        Button {
          model.switchPlatform(candidate)
        } label: {
          if candidate == model.platform {
            Label(candidate.feedLabel(model.feedMode), systemImage: "checkmark")
          } else {
            Label(candidate.feedLabel(model.feedMode), systemImage: candidate.icon)
          }
        }
      }
    } label: {
      // 只留图标圆形，与右侧 + 对称（2026-12-23）；平台名在
      // 点击展开的列表里以图标+文字显示。
      ShellTopBarCircleIcon(systemName: model.platform.icon)
    }
    .accessibilityLabel(
      "切换平台，当前\(model.platform.feedLabel(model.feedMode))，左滑切关注右滑回推荐")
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
      ShellTopBarCircleIcon(systemName: "plus")
    }
    .accessibilityLabel("发布或添加平台")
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
  // 读关注吧预加载仓，打开即显不现场加载。
  private var forums: [TiebaForumSummary] { FollowedForumsStore.shared.forums }
  private var loadError: String? { FollowedForumsStore.shared.error }
  private var loaded: Bool { FollowedForumsStore.shared.hasLoaded }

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
              ForumAvatarView(url: forum.avatarURL, size: 36)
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
      .task { await FollowedForumsStore.shared.refresh() }
    }
  }
}
