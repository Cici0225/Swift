// 已停用（统一架构第 2 步，2026-12-22）：知乎首页/搜索/详情改由壳层
// 统一 UI 实现（App/ZhihuUnifiedPages.swift），本文件不再被任何用户路径引用；
// 保留文件与版权声明，收尾步统一清理。RouteView 仍供账号/设置宿主使用。
import SwiftUI

/// 首页顶栏高度（不含状态栏），首页列表据此留出顶部空间。
/// 顶栏只剩品牌字标 + 搜索框 + 设置一行，不再有「推荐 / 发现」分段。
let homeHeaderHeight: CGFloat = 52

/// 主界面：首页 / 关注 / 搜索 / 我的四页横向排成可跟手翻页的容器，
/// 底栏由壳层绘制，本模块只经 `ZhihuShellController` 与壳层同步选中页与详情可见性。
///
/// 系统 TabView 不支持左右滑动切换，所以改用分页 ScrollView 承载各页的导航栈。
/// 进入详情页后禁用翻页，横向手势留给全屏右滑返回（见 `FullScreenSwipeBack`），
/// 同时通知壳层收起底栏。
struct MainTabView: View {
    let controller: ZhihuShellController
    @State private var routers: [ZhihuShellTab: Router]
    @State private var scrolledPage: ZhihuShellTab?
    /// 翻页进度（0 = 首页），驱动首页顶栏随页面一起移出屏幕。
    @State private var pageProgress: CGFloat = 0

    init(controller: ZhihuShellController) {
        self.controller = controller
        let routers = Dictionary(uniqueKeysWithValues: ZhihuShellTab.allCases.map { ($0, Router()) })
        _routers = State(initialValue: routers)
        // 壳层可能预设了非首页的选中页，首帧就停在那一页，避免顶栏 / 页面闪现。
        _scrolledPage = State(initialValue: controller.selected)
        _pageProgress = State(initialValue: CGFloat(ZhihuShellTab.allCases.firstIndex(of: controller.selected) ?? 0))
        // 壳层动作操作当前页的导航栈。闭包弱引用 controller，避免
        // controller -> handler -> controller 的循环；routers 中的 Router 由闭包与视图共同持有。
        controller.reselectHandler = { [weak controller] in
            guard let controller, let router = routers[controller.selected] else { return }
            // 在详情页时先回到根页面，已在根页面时滚回顶部。
            if router.path.isEmpty {
                router.scrollToTop()
            } else {
                router.popToRoot()
            }
        }
        controller.openSettingsHandler = { [weak controller] in
            guard let controller else { return }
            routers[controller.selected]?.open(.settings)
        }
        controller.openRouteHandler = { [weak controller] route in
            guard let controller, let router = routers[controller.selected] else { return false }
            router.open(route)
            return true
        }
    }

    private var currentPage: ZhihuShellTab { scrolledPage ?? controller.selected }
    private var isAtRoot: Bool { routers[currentPage]!.path.isEmpty }
    private var homeAtRoot: Bool { routers[.home]!.path.isEmpty }

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(ZhihuShellTab.allCases, id: \.self) { page in
                        TabRoot(page: page, router: routers[page]!)
                            .containerRelativeFrame(.horizontal)
                            .id(page)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $scrolledPage)
            .scrollIndicators(.hidden)
            .scrollDisabled(!isAtRoot)
            // 键盘让位由各页自己处理（见 `KeyboardAvoidance`），翻页容器保持不动。
            .ignoresSafeArea(.keyboard)
            .modifier(PageProgressTracker(progress: $pageProgress))
            .overlay(alignment: .top) {
                // 首页顶栏固定在首页上方；滑向其他页时随页面一起移出屏幕。
                if homeAtRoot {
                    HomeHeader(
                        onSearch: {
                            withAnimation(.snappy) { controller.selected = .search }
                        },
                        onOpenSettings: { controller.openSettings() }
                    )
                    .offset(x: -max(0, pageProgress) * proxy.size.width)
                    .allowsHitTesting(currentPage == .home)
                    .transition(.opacity)
                }
            }
        }
        .onChange(of: isAtRoot) { _, atRoot in
            // 推迟到下一轮主循环，脱离导航更新所在的“禁用动画”事务，
            // 壳层底栏的收起 / 恢复动画才会生效。
            DispatchQueue.main.async {
                controller.onDetailVisibilityChanged?(!atRoot)
            }
        }
        .onChange(of: controller.selected) { _, page in
            // 壳层底栏 / 顶栏搜索按钮改了选中页：滚过去。
            // 与下方 scrolledPage 的回写靠相等判断防环。
            guard scrolledPage != page else { return }
            withAnimation(.snappy) { scrolledPage = page }
        }
        .onChange(of: scrolledPage) { _, page in
            // 用户横向滑动翻页：把新页同步给壳层底栏高亮。
            guard let page, controller.selected != page else { return }
            controller.selected = page
        }
        .onAppear {
            let page = controller.selected
            scrolledPage = page
            pageProgress = CGFloat(ZhihuShellTab.allCases.firstIndex(of: page) ?? 0)
            // 补报当前详情可见性（首次出现或从其他平台切回时），壳层据此决定底栏显隐。
            controller.onDetailVisibilityChanged?(!isAtRoot)
        }
    }
}

/// 读取横向翻页进度。`onScrollGeometryChange` 需要 iOS 18；iOS 17 上顶栏在翻页结束后再移动。
private struct PageProgressTracker: ViewModifier {
    @Binding var progress: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.width > 0 ? geometry.contentOffset.x / geometry.containerSize.width : 0
            } action: { _, newValue in
                progress = newValue
            }
        } else {
            content
        }
    }
}

/// 每页拥有独立的导航栈与路由。
private struct TabRoot: View {
    let page: ZhihuShellTab
    let router: Router

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.path) {
            rootView
                // 给壳层悬浮底栏让出位置；只加在根页面，详情页底栏收起后不占空间。
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 84) }
                .background(FullScreenSwipeBack())
                .navigationDestination(for: Route.self) { route in
                    // 加在每个详情页上：加在 NavigationStack 外面时，推入的页面收不到这段安全区。
                    RouteView(route: route).keyboardAvoidance()
                }
        }
        .environment(router)
        .sheet(item: Binding(
            get: { router.safariURL.map(IdentifiableURL.init) },
            set: { router.safariURL = $0?.url }
        )) { item in
            SafariView(url: item.url).ignoresSafeArea()
        }
        .sheet(item: Binding(
            get: { router.verificationURL.map(IdentifiableURL.init) },
            set: { router.verificationURL = $0?.url }
        )) { item in
            VerificationView(url: item.url)
        }
    }

    @ViewBuilder
    private var rootView: some View {
        switch page {
        case .home: HomeFeedView(source: .web)
        case .following: FollowingPlaceholderView()
        case .search: SearchCompositeView()
        case .account: AccountView()
        }
    }
}

/// 关注页占位：知乎++ 暂无通知接口，关注动态暂时无法在这里显示。
private struct FollowingPlaceholderView: View {
    var body: some View {
        ContentUnavailableView {
            Label("关注", systemImage: "bell.slash")
        } description: {
            Text("知乎++ 暂无通知接口，关注的人的新动态暂时无法在这里显示。")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .navigationTitle("关注")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 搜索页复合视图：热榜 / 发现 / 搜索三段，ZStack 保活——
/// 首次切到的分段才挂载，挂载后切走不销毁，列表数据与状态保留。
/// 三段共用搜索页的导航栈，详情都 push 在这一栈上。
private struct SearchCompositeView: View {
    private enum Segment: String, CaseIterable, Hashable {
        case hot = "热榜"
        case discover = "发现"
        case search = "搜索"
    }

    @State private var segment: Segment = .hot
    @State private var visited: Set<Segment> = [.hot]

    var body: some View {
        VStack(spacing: 0) {
            Picker("搜索", selection: $segment) {
                ForEach(Segment.allCases, id: \.self) { segment in
                    Text(segment.rawValue).tag(segment)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Theme.pagePadding + 4)
            .padding(.vertical, 8)
            .background(Theme.background)

            ZStack {
                if visited.contains(.hot) {
                    HotListView(showsNavigationTitle: false)
                        .opacity(segment == .hot ? 1 : 0)
                        .allowsHitTesting(segment == .hot)
                }
                if visited.contains(.discover) {
                    // 发现流以官方安卓 App 身份请求；顶栏空间由分段控件占，不再留首页顶栏高度。
                    HomeFeedView(source: .android, topInset: 0, hidesNavigationBar: false)
                        .opacity(segment == .discover ? 1 : 0)
                        .allowsHitTesting(segment == .discover)
                }
                if visited.contains(.search) {
                    // searchable 只在搜索分段激活时注册，否则隐藏的分段也会把搜索框挂到导航栏上。
                    SearchView(isActive: segment == .search, showsNavigationTitle: false)
                        .opacity(segment == .search ? 1 : 0)
                        .allowsHitTesting(segment == .search)
                }
            }
        }
        .navigationTitle(segment.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: segment) { _, newValue in
            visited.insert(newValue)
        }
    }
}

struct IdentifiableURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct RouteView: View {
    let route: Route

    var body: some View {
        switch route {
        case .answer(let id):
            ContentDetailView(kind: .answer, id: id)
        case .article(let id):
            ContentDetailView(kind: .article, id: id)
        case .question(let id):
            QuestionView(id: id)
        case .pin(let id):
            PinView(id: id)
        case .people(let token):
            PeopleView(token: token)
        case .comments(let kind, let id):
            CommentsView(kind: kind, id: id)
        case .childComments(let id):
            ChildCommentsView(commentID: id)
        case .collections(let token):
            CollectionsView(token: token)
        case .collection(let id, let title):
            CollectionItemsView(id: id, title: title)
        case .dailyStory(let id, let title):
            DailyStoryView(id: id, title: title)
        case .search:
            SearchView()
        case .settings:
            SettingsView()
        case .history:
            HistoryView()
        case .blocklist:
            BlocklistView()
        case .web(let url):
            SafariView(url: url).ignoresSafeArea().toolbar(.hidden, for: .navigationBar)
        case .video:
            // Router.open 直接弹出系统播放器，视频不会进入导航栈。
            EmptyView()
        }
    }
}
