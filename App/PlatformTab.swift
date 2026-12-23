// 平台页签统一骨架（2026-12-23 彻底统一）：五平台共用一份
// PlatformTabModel（导航栈/重选 token/登录发布 sheet 状态）+
// 一份 PlatformTabView（NavigationStack/双态分页/详情目的地/
// 可见性上报）+ 一份 DualFeedPager（visited 门控）。平台差异
// 只剩 home/mine 内容槽与登录判断闭包，不再各写一套。
import SwiftUI
import WeiboModule

@MainActor
@Observable
final class PlatformTabModel {
  /// 每页签独立导航栈（home/mine 各自 push）。
  var paths: [ShellTab: [UnifiedPost]] = [:]
  /// 双击首页页签滚顶刷新 token（五平台统一机制，通知通道退役）。
  var homeScrollToken = 0
  var showingLogin = false
  var showingCompose = false
  private let isLoggedIn: () -> Bool
  private let canCompose: Bool

  init(isLoggedIn: @escaping () -> Bool = { true }, canCompose: Bool = false) {
    self.isLoggedIn = isLoggedIn
    self.canCompose = canCompose
  }

  func pathBinding(_ tab: ShellTab) -> Binding<[UnifiedPost]> {
    Binding(get: { self.paths[tab] ?? [] }, set: { self.paths[tab] = $0 })
  }

  func push(_ post: UnifiedPost, tab: ShellTab) {
    paths[tab, default: []].appendPush(post)
  }

  func pop(tab: ShellTab) {
    if !(paths[tab] ?? []).isEmpty { paths[tab]?.removeLast() }
  }

  /// 重选当前页签：有栈弹回根；无栈且首页滚顶刷新。
  func reselect(tab: ShellTab) {
    if (paths[tab] ?? []).isEmpty {
      if tab == .home { homeScrollToken += 1 }
    } else {
      paths[tab] = []
    }
  }

  /// 右上 + 发布：已登录开发布 sheet，未登录改登录。
  func requestCompose() {
    guard canCompose else { return }
    if isLoggedIn() {
      showingCompose = true
    } else {
      showingLogin = true
    }
  }
}

/// 双态分页容器：原生 page TabView 跟手 + visited 门控
/// （首次切到才建实例，之后保活；五平台同一逻辑）。
struct DualFeedPager<Content: View>: View {
  let feedMode: FeedMode
  var onModeChange: (FeedMode) -> Void = { _ in }
  @ViewBuilder let content: (FeedMode, Bool) -> Content
  // 两页预渲染（2026-12-23 横滑掉帧）：推荐/关注首次即建实例
  // 并预加载，横滑中不再新建整页列表/触发首屏布局。
  @State private var visited: Set<FeedMode> = Set(FeedMode.allCases)

  var body: some View {
    FeedModePager(feedMode: feedMode, onModeChange: onModeChange) { mode in
      if visited.contains(mode) || mode == feedMode {
        content(mode, mode == feedMode)
      } else {
        Color.clear
      }
    }
    .onAppear { visited.insert(feedMode) }
    .onChange(of: feedMode) { _, mode in visited.insert(mode) }
  }
}

/// 平台页签根骨架：home 双态流 / mine 账号页两槽；
/// following/search 强制统合不走这里（壳层截走统一页）。
struct PlatformTabView<Home: View, Mine: View>: View {
  let model: PlatformTabModel
  let tab: ShellTab
  var isActive = true
  var feedMode: FeedMode = .recommend
  var onFeedModeChange: (FeedMode) -> Void = { _ in }
  var onDetailVisibilityChanged: (Bool) -> Void = { _ in }
  var onAppearExtra: () -> Void = {}
  @ViewBuilder let home: (FeedMode, Bool, @escaping (UnifiedPost) -> Void) -> Home
  @ViewBuilder let mine: () -> Mine

  var body: some View {
    NavigationStack(path: model.pathBinding(tab)) {
      Group {
        switch tab {
        case .home:
          DualFeedPager(feedMode: feedMode, onModeChange: onFeedModeChange) { mode, active in
            home(mode, active) { post in model.push(post, tab: .home) }
          }
        case .mine:
          mine()
        case .following, .search:
          Color.clear
        }
      }
      .background(Color(.systemBackground))
      .toolbar(.hidden, for: .navigationBar)
      .toolbar(.visible, for: .tabBar)
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedDetailDestination(
          post: post,
          onOpenRelated: { model.push($0, tab: tab) },
          onClose: { model.pop(tab: tab) })
      }
    }
    .onAppear {
      if isActive {
        onDetailVisibilityChanged(!(model.paths[tab] ?? []).isEmpty)
      }
      onAppearExtra()
    }
    .onChange(of: model.paths[tab] ?? []) { _, path in
      if isActive { onDetailVisibilityChanged(!path.isEmpty) }
    }
    .onChange(of: isActive) { _, active in
      if active {
        onDetailVisibilityChanged(!(model.paths[tab] ?? []).isEmpty)
      }
    }
  }
}

/// 微博/X 共用账号页形态：已登录账号宿主，未登录占位+登录钮
/// （同一账号宿主，仅文案不同，参数化一份）。
struct PlatformMineView: View {
  let platformLabel: String
  let isLoggedIn: Bool
  let loginHint: String
  let onLogin: () -> Void

  var body: some View {
    if isLoggedIn {
      CachedHostedViewController(make: { WeiboEntry.makeAccountsViewController() })
        .padding(.top, 52)
    } else {
      ContentUnavailableView {
        Label("未登录\(platformLabel)", systemImage: "person.crop.circle.badge.questionmark")
      } description: {
        Text(loginHint)
      } actions: {
        Button("登录\(platformLabel)", action: onLogin)
          .buttonStyle(.glassProminent)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .padding(.top, 52)
    }
  }
}
