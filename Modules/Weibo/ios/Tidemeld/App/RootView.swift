import SwiftUI

/// The home tabs, covered as a whole by pages in the outer navigation stack.
struct RootView: View {
    /// 路线 A 原生 TabView：非 nil 时只承载该页签。
    var fixedTab: AppTab?
    var tabShell: WeiboTabShellController?
    @Environment(AppGraph.self) private var graph
    /// The device's text size, which the text size setting moves from.
    @Environment(\.dynamicTypeSize) private var systemTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var media
    @State private var imageSources = ImageTransitionSources()
    /// Whether the app went to the background since it was last opened.
    @State private var away = false

    var body: some View {
        if graph.settings.settings.acceptedTermsVersion != ContentTerms.version {
            NavigationStack {
                TermsPage { graph.settings.update { $0.acceptedTermsVersion = ContentTerms.version } }
            }
            // 条款页阶段壳栏不显示。
            .onAppear { if isActiveRoot { WeiboEntry.notifyChromeVisibility(false) } }
            .tint(AppTheme.accent)
            .preferredColorScheme(graph.settings.settings.themeMode.colorScheme)
        } else {
            acceptedContent
        }
    }

    private var isActiveRoot: Bool {
        guard let fixedTab, let tabShell else { return true }
        return tabShell.activeTabName == fixedTab.shellName
    }

    private var acceptedContent: some View {
        let settings = graph.settings.settings
        return AppNavigation(tab: fixedTab ?? graph.router.tab) {
            HomeTabs(fixedTab: fixedTab)
        }
            .overlay { if isActiveRoot { ToastHost() } }
            .modifier(Presentations(media: media, enabled: isActiveRoot))
            .environment(graph.toasts)
            .environment(\.mediaNamespace, media)
            .environment(\.imageTransitionSources, imageSources)
            .tint(AppTheme.accent)
            .preferredColorScheme(settings.themeMode.colorScheme)
            .dynamicTypeSize(settings.textSize.applied(to: systemTypeSize))
            // Checks for unread notifications when the user signs in or opens
            // the app, and when they come back to it (at most once a minute),
            // never in between (PLAN §2).
            .task(id: graph.session.state.uid) {
                if graph.session.state.uid != nil { await graph.unread.check() }
            }
            #if DEBUG
                .task { DebugLaunch.apply(graph) }
            #endif
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .background: away = true
                case .active:
                    if away { graph.unread.requestCheck(minInterval: unreadRecheckInterval) }
                    away = false
                default: break
                }
            }
            // 壳栏可见性：当前页签栈为空（在根页）才显示，详情 push 时隐藏。
            // onAppear 补初始值（也是壳切回本平台时的再同步）。
            .onAppear {
                if isActiveRoot { WeiboEntry.notifyChromeVisibility(chromeVisible) }
                WeiboEntry.notifyUnread(graph.unread.state.total)
            }
            .onChange(of: chromeVisible) { _, visible in
                if isActiveRoot { WeiboEntry.notifyChromeVisibility(visible) }
            }
            .onChange(of: isActiveRoot) { _, active in
                if active { WeiboEntry.notifyChromeVisibility(chromeVisible) }
            }
            .onChange(of: graph.unread.state.total) { _, unread in
                WeiboEntry.notifyUnread(unread)
            }
    }

    private var chromeVisible: Bool {
        (graph.router.paths[fixedTab ?? graph.router.tab] ?? []).isEmpty
    }
}

/// The home page owns both bars and their controls.
///
/// 壳模式：底栏由壳层统一提供（贴吧式悬浮玻璃胶囊），本模块不再用
/// TabView——它嵌在 NavigationStack 里时 toolbarVisibility 藏不掉自带
/// 底栏，真机出现双底栏。改保活 ZStack：页签首次打开才创建，之后只
/// 显隐，导航栈与滚动位置保留；页签切换由壳底栏经 router.tab 驱动。
private struct HomeTabs: View {
    var fixedTab: AppTab?
    @Environment(AppGraph.self) private var graph
    @State private var searching = false
    @State private var noticeKind: NoticeKind = .comments
    @State private var width: CGFloat = 0
    @State private var visited: Set<AppTab> = [.home]

    private var effectiveTab: AppTab { fixedTab ?? graph.router.tab }

    var body: some View {
        ZStack {
            ForEach(fixedTab.map { [$0] } ?? AppTab.allCases, id: \.self) { tab in
                if visited.contains(tab), tab != .notifications || graph.session.state.uid != nil {
                    TabRoot(tab: tab) { page(tab) }
                        .opacity(effectiveTab == tab ? 1 : 0)
                        .allowsHitTesting(effectiveTab == tab)
                        .accessibilityHidden(effectiveTab != tab)
                        .zIndex(effectiveTab == tab ? 1 : 0)
                }
            }
        }
        .onChange(of: graph.router.tab) { _, tab in visited.insert(tab) }
        .onAppear { visited.insert(effectiveTab) }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { homeToolbar }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
    }

    @ViewBuilder
    private func page(_ tab: AppTab) -> some View {
        switch tab {
        case .home: TimelinePage()
        case .search: SearchPage(searching: $searching)
        case .notifications: NotificationsPage(kind: $noticeKind)
        case .settings: SettingsPage()
        }
    }

    private var title: String {
        switch effectiveTab {
        case .home: ""
        case .search: "搜索"
        case .notifications: "通知"
        case .settings: "设置"
        }
    }

    @ToolbarContentBuilder private var homeToolbar: some ToolbarContent {
        if effectiveTab == .home { TimelineToolbar() }
        if effectiveTab == .search, graph.session.account != nil {
            ToolbarItem(placement: .primaryAction) {
                Button(searching ? "取消搜索" : "搜索微博", systemImage: searching ? "xmark" : "magnifyingglass") {
                    searching.toggle()
                }
                .labelStyle(.iconOnly)
            }
        }
        if effectiveTab == .notifications, graph.session.account != nil {
            ToolbarItem(placement: .principal) {
                NotificationKindBar(kind: $noticeKind).frame(width: min(max(width - 32, 0), 400))
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}

/// Sheets, covers and dialogs over the whole app, as the router asks for them.
/// 壳层聚合详情宿主（ShellBridge）复用同一套呈现，故非 private。
struct Presentations: ViewModifier {
    let media: Namespace.ID
    /// 路线 A 多页签根并存时，只有激活根呈现，避免隐藏页签抢 sheet。
    var enabled = true
    @Environment(AppGraph.self) private var graph

    func body(content: Content) -> some View {
        @Bindable var router = graph.router
        let context = router.presentationAccount.flatMap { graph.forAccount($0) } ?? graph
        content
            .sheet(isPresented: gated($router.showingLogin)) { LoginFlowPage() }
            .sheet(isPresented: gated($router.showingCompose)) { ComposePage().environment(context) }
            .sheet(item: gated($router.repost)) { RepostSheet(request: $0).environment(context) }
            .sheet(item: gated($router.commentComposer)) { CommentComposer(request: $0).environment(context) }
            .sheet(item: gated($router.web), onDismiss: {}) { WebSheet(request: $0).environment(context) }
            .fullScreenCover(item: gated($router.viewer)) { request in
                ImageViewer(request: request).environment(context)
                    .modifier(ZoomTransition(sourceID: request.sourceID, namespace: media))
            }
            .fullScreenCover(item: gated($router.video)) { VideoPlayerPage(request: $0).environment(context) }
            .confirmationDialog(
                "确定删除这条微博吗？", isPresented: deleting, titleVisibility: .visible,
                presenting: router.deletion
            ) { request in
                Button("删除", role: .destructive) { context.confirmDelete(request) }
            }
    }

    private func gated(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { enabled && binding.wrappedValue },
            set: { binding.wrappedValue = $0 })
    }

    private func gated<T>(_ binding: Binding<T?>) -> Binding<T?> {
        Binding(
            get: { enabled ? binding.wrappedValue : nil },
            set: { binding.wrappedValue = $0 })
    }

    private var deleting: Binding<Bool> {
        Binding(
            get: { enabled && graph.router.deletion != nil },
            set: { if !$0 { graph.router.deletion = nil } })
    }
}

/// Pushes every secondary page over the entire home, including its tab bar.
/// The system owns both the push transition and interactive back navigation.
struct AppNavigation<Root: View>: View {
    var tab: AppTab
    @ViewBuilder let root: () -> Root
    @Environment(AppGraph.self) private var graph

    var body: some View {
        NavigationStack(path: graph.router.path(tab)) {
            root()
                .navigationDestination(for: Route.self) { route in
                    RouteView(route: route)
                        .environment(
                            \.isCurrentNavigationPage, graph.router.paths[tab]?.last == route
                        )
                }
        }
    }
}

extension AppTab {
    var shellName: String {
        switch self {
        case .home: "home"
        case .search: "search"
        case .notifications: "notifications"
        case .settings: "settings"
        }
    }
}

/// Only the selected home tab may react to scrolling while home is visible.
private struct TabRoot<Root: View>: View {
    let tab: AppTab
    @ViewBuilder let root: () -> Root
    @Environment(AppGraph.self) private var graph

    var body: some View {
        root().environment(
            \.isCurrentNavigationPage, graph.router.paths[tab, default: []].isEmpty
        )
    }
}

/// The page of [route].
struct RouteView: View {
    let route: Route
    @Environment(AppGraph.self) private var graph

    var body: some View {
        switch route {
        case .accounts: AccountsPage()
        case .account(let key, let route):
            if let context = graph.forAccount(key) {
                AnyView(RouteView(route: route).environment(context))
            } else {
                AnyView(AccountsPage())
            }
        case .status(let id, let initial): StatusDetailPage(id: id, initial: initial)
        case .comments(let thread): CommentRepliesPage(thread: thread)
        case .profile(let uid, let initial): ProfilePage(uid: uid, initial: initial)
        case .profileByName(let name): ProfilePage(screenName: name)
        case .searchResults(let query): SearchResultsPage(query: query)
        case .web(let url):
            if let owner = graph.router.accountKey {
                AccountWebPage(owner: owner, url: url)
            } else {
                InAppBrowser(url: url)
            }
        case .xProfile(let owner, let user): XProfilePage(owner: owner, user: user)
        case .xStatus(let owner, let id, let initial): XDetailPage(owner: owner, id: id, initial: initial)
        case .accountWeb(let owner, let url): AccountWebPage(owner: owner, url: url)
        case .textSize: TextSizePage()
        case .about: AboutPage()
        case .privacy: PrivacyPage()
        case .terms: TermsPage()
        case .report(let report): PlatformReportPage(report: report)
        case .licenses: LicensesPage()
        case .diagnostics: DiagnosticsPage()
        }
    }
}

/// Zooms a viewer out of the tile it was opened from, when there is one.
struct ZoomTransition: ViewModifier {
    let sourceID: String?
    let namespace: Namespace.ID
    @Environment(\.imageTransitionSources) private var sources

    func body(content: Content) -> some View {
        if let sourceID {
            content.navigationTransition(.zoom(sourceID: sourceID, in: namespace))
                .background {
                    if let sources { ImageTransitionAlignment(sourceID: sourceID, sources: sources) }
                }
        } else {
            content
        }
    }
}
