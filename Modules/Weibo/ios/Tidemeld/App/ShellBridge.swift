import Foundation
import SwiftUI
import UIKit

/// 聚合流里的一条微博，壳层只读展示；点开走 openAggregateItem(id:owner:)。
/// 转发原文的一层投影（统一模型 quoted 用；更深链在详情页展开）。
public struct WeiboAggregateQuote: Sendable {
    public let id: String
    public let authorName: String
    public let text: String
    public let avatarURL: URL?
    public let date: Date?
    public let imageURLs: [URL]
    public let repostsCount: Int
    public let commentsCount: Int
    public let likesCount: Int
}

public struct WeiboAggregateItem: Identifiable, Sendable {
    public let id: String
    /// 来源账号 id（"weibo:<uid>"）；游客为 ""。
    public let owner: String
    public let authorName: String
    public let title: String
    public let text: String
    public let sourceLabel: String
    public let avatarURL: URL?
    public let date: Date?
    public let imageURLs: [URL]
    // 统一模型字段（2026-12-22 统一架构第 1 步补齐）。
    public let authorID: String
    public let authorVerified: Bool
    public let repostsCount: Int
    public let commentsCount: Int
    public let likesCount: Int
    public let liked: Bool
    public let quoted: WeiboAggregateQuote?
    public let videoCoverURL: URL?
    /// 广告/置顶标记（包 C）：沿用现有微博流处理——打标签不隐藏
    /// （Status.isAd 注释 PLAN §2），壳层以 kindLabel 呈现。
    public let isAd: Bool
    public let isPinned: Bool
    /// 作者是否已关注（推荐流过滤已关注、避免与关注页重复阅读）。
    public let authorFollowing: Bool

    public init(
        id: String, owner: String, authorName: String, title: String, text: String,
        sourceLabel: String, avatarURL: URL?, date: Date?, imageURLs: [URL],
        authorID: String = "", authorVerified: Bool = false,
        repostsCount: Int = 0, commentsCount: Int = 0, likesCount: Int = 0,
        liked: Bool = false, quoted: WeiboAggregateQuote? = nil,
        videoCoverURL: URL? = nil,
        isAd: Bool = false, isPinned: Bool = false,
        authorFollowing: Bool = false
    ) {
        self.id = id
        self.owner = owner
        self.authorName = authorName
        self.title = title
        self.text = text
        self.sourceLabel = sourceLabel
        self.avatarURL = avatarURL
        self.date = date
        self.imageURLs = imageURLs
        self.authorID = authorID
        self.authorVerified = authorVerified
        self.repostsCount = repostsCount
        self.commentsCount = commentsCount
        self.likesCount = likesCount
        self.liked = liked
        self.quoted = quoted
        self.videoCoverURL = videoCoverURL
        self.isAd = isAd
        self.isPinned = isPinned
        self.authorFollowing = authorFollowing
    }
}

public struct WeiboAggregatePage: Sendable {
    public let items: [WeiboAggregateItem]
    public let nextCursor: String?
    public let hasMore: Bool

    public init(items: [WeiboAggregateItem], nextCursor: String?, hasMore: Bool) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}

/// 壳层账号行展示用：name 为 nil 表示未登录。
public struct WeiboAccountSummary: Sendable {
    public let name: String?
    public let avatarURL: URL?
    public let isLoggedIn: Bool
    public let detail: String?
    /// 本人 uid（包 D：我的页点账号进统一用户页 / 左滑移除用）。
    public let id: String?
    /// X 的 @handle（微博为 screenName），无则 nil。
    public let handle: String?

    public init(
        name: String?, avatarURL: URL?, isLoggedIn: Bool, detail: String?,
        id: String? = nil, handle: String? = nil
    ) {
        self.name = name
        self.avatarURL = avatarURL
        self.isLoggedIn = isLoggedIn
        self.detail = detail
        self.id = id
        self.handle = handle
    }
}

extension WeiboEntry {
    /// true = 在页签根页（壳栏可见），详情 push 时 false。设置时若已有
    /// 最近状态会立即补发一次，壳层无需等下一次变化。
    public static var onChromeVisibilityChanged: ((Bool) -> Void)? {
        get { chromeVisibilityChanged }
        set {
            chromeVisibilityChanged = newValue
            if let lastChromeVisibility { newValue?(lastChromeVisibility) }
        }
    }

    /// 微博通知未读总数变化（remind/push_count 四类计数之和）；
    /// 设置时同样补发最近状态（如有）。
    public static var onUnreadChange: ((Int) -> Void)? {
        get { unreadChange }
        set {
            unreadChange = newValue
            if let lastUnread { newValue?(lastUnread) }
        }
    }

    static func notifyChromeVisibility(_ visible: Bool) {
        lastChromeVisibility = visible
        chromeVisibilityChanged?(visible)
    }

    static func notifyUnread(_ unread: Int) {
        lastUnread = unread
        unreadChange?(unread)
    }

    /// 壳底栏选页签："home" / "search" / "notifications" / "settings"。
    /// notifications 未登录（页签不存在）或名字不认识时返回 false；
    /// 重复选当前页签（且在根页）触发 reselect（回顶 / 刷新）。
    @discardableResult
    public static func selectTab(_ name: String) -> Bool {
        let tab: AppTab
        switch name.lowercased() {
        case "home": tab = .home
        case "search": tab = .search
        case "notifications": tab = .notifications
        case "settings": tab = .settings
        default: return false
        }
        let graph = ensureGraph()
        if tab == .notifications, graph.session.state.uid == nil { return false }
        // selection 的 setter 在重复选当前根页时 bump reselects。
        graph.router.selection.wrappedValue = tab
        return true
    }

    /// feed "weibo" = 当前会话账号；"x" = 第一个未过期的 X 账号。
    /// 本模块不保存自己账号的头像，avatarURL 恒为 nil。
    public static func accountSummary(feed: String) -> WeiboAccountSummary {
        let graph = ensureGraph()
        switch feed.lowercased() {
        case "weibo":
            if let account = graph.session.account {
                return WeiboAccountSummary(
                    name: account.screenName ?? account.uid, avatarURL: nil,
                    isLoggedIn: true,
                    detail: nil, id: account.uid, handle: account.screenName)
            }
            if case .signedOut(expired: true) = graph.session.state {
                let expired = graph.accounts.accounts.first {
                    $0.platform == .weibo && $0.expired
                }
                return WeiboAccountSummary(
                    name: expired?.name, avatarURL: nil, isLoggedIn: false,
                    detail: "登录已过期")
            }
            return WeiboAccountSummary(name: nil, avatarURL: nil, isLoggedIn: false, detail: nil)
        case "x":
            let accounts = graph.accounts.accounts.filter { $0.platform == .x }
            if let account = accounts.first(where: { !$0.expired }) {
                let active = accounts.filter { !$0.expired }.count
                return WeiboAccountSummary(
                    name: account.name, avatarURL: nil, isLoggedIn: true,
                    detail: account.session.account.screenName.map { "@\($0)" }
                        ?? (active > 1 ? "\(active) 个账号" : nil),
                    id: account.session.account.uid,
                    handle: account.session.account.screenName)
            }
            if let account = accounts.first {
                return WeiboAccountSummary(
                    name: account.name, avatarURL: nil, isLoggedIn: false,
                    detail: "登录已过期")
            }
            return WeiboAccountSummary(name: nil, avatarURL: nil, isLoggedIn: false, detail: nil)
        default:
            return WeiboAccountSummary(name: nil, avatarURL: nil, isLoggedIn: false, detail: nil)
        }
    }

    /// 在当前页签栈 push 账号管理页（已在栈顶则不重复 push）。
    public static func openAccounts() {
        let graph = ensureGraph()
        guard graph.router.paths[graph.router.tab]?.last != .accounts else { return }
        graph.router.push(.accounts)
    }

    /// 打开发现布页（"weibo" / "x" 按 feed 选账号）。呈现挂在根视图上，
    /// 壳层须先切到微博/X 平台根容器再调用；未登录时改唤起登录。
    public static func showCompose(feed: String) {
        setFeed(feed)
        let graph = ensureGraph()
        let isX = feed.lowercased() == "x"
        let signedIn = isX
            ? graph.accounts.accounts.contains { $0.platform == .x && !$0.expired }
            : graph.session.state.uid != nil
        if signedIn {
            graph.router.showingCompose = true
        } else {
            showLogin(feed: feed)
        }
    }

    /// 打开登录 sheet 并直达对应平台（"weibo" / "x"；其它值进平台选择页）。
    public static func showLogin(feed: String) {
        let graph = ensureGraph()
        graph.router.loginPlatform = SocialPlatform(rawValue: feed.lowercased())
        graph.router.showingLogin = true
    }

    /// 聚合流的微博关注流一页。已登录用关注时间线分页（cursor 即 maxId）；
    /// 游客用 guestTimeline 首屏且无分页（cursor 非 nil 时返回空页）。
    public static func aggregatePage(cursor: String?) async throws -> WeiboAggregatePage {
        let graph = ensureGraph()
        if let uid = graph.session.state.uid {
            let page = try await graph.api.fetchHomeTimeline(uid: uid, maxId: cursor)
            return aggregatePage(of: page, owner: "weibo:\(uid)")
        }
        guard cursor == nil else {
            return WeiboAggregatePage(items: [], nextCursor: nil, hasMore: false)
        }
        try await graph.guestTimeline.refresh()
        // refresh 期间列表被重置（如页签首次 start）时结果会被 PagedList
        // 丢弃，此时 state 还不是 ready，再取一次首屏。
        if graph.guestTimeline.state.list == nil {
            try await graph.guestTimeline.refresh()
        }
        let page = Paged<Status>(items: graph.guestTimeline.items, nextCursor: nil)
        return aggregatePage(of: page, owner: "")
    }

    /// 聚合推荐的微博源（包 C）：hottimeline 热门/发现降级流，
    /// 假游标截断在 API 层。游客的 m.weibo.cn containerid=102803
    /// 首屏即同一热门内容（调研 §3），沿用 guestTimeline 无分页，
    /// 不拿无登录 jar 去打 weibo.com ajax 冒充。
    public static func aggregateRecommendPage(cursor: String?) async throws -> WeiboAggregatePage {
        let graph = ensureGraph()
        if let uid = graph.session.state.uid {
            let page = try await graph.api.fetchHotTimeline(maxId: cursor)
            return aggregatePage(of: page, owner: "weibo:\(uid)")
        }
        guard cursor == nil else {
            return WeiboAggregatePage(items: [], nextCursor: nil, hasMore: false)
        }
        try await graph.guestTimeline.refresh()
        if graph.guestTimeline.state.list == nil {
            try await graph.guestTimeline.refresh()
        }
        let page = Paged<Status>(items: graph.guestTimeline.items, nextCursor: nil)
        return aggregatePage(of: page, owner: "")
    }

    private static func aggregatePage(of page: Paged<Status>, owner: String) -> WeiboAggregatePage {
        cacheAggregateStatuses(page.items)
        let items = page.items.map { status in
            WeiboAggregateItem(
                id: status.id,
                owner: owner,
                authorName: status.user?.screenName ?? "",
                title: "",
                text: plainStatusText(status.text),
                sourceLabel: "微博",
                avatarURL: status.user?.avatarURL.flatMap { URL(string: $0) },
                date: status.createdAt,
                imageURLs: (status.pics + status.mixedPics).compactMap {
                    URL(string: $0.variant(for: 400).url)
                },
                authorID: status.user?.id ?? "",
                authorVerified: status.user?.verifiedType != nil,
                repostsCount: status.repostsCount,
                commentsCount: status.commentsCount,
                likesCount: status.likesCount,
                liked: status.liked,
                quoted: status.retweeted.map { quoted in
                    WeiboAggregateQuote(
                        id: quoted.id,
                        authorName: quoted.user?.screenName ?? "",
                        text: plainStatusText(quoted.text),
                        avatarURL: quoted.user?.avatarURL.flatMap { URL(string: $0) },
                        date: quoted.createdAt,
                        imageURLs: (quoted.pics + quoted.mixedPics).compactMap {
                            URL(string: $0.variant(for: 400).url)
                        },
                        repostsCount: quoted.repostsCount,
                        commentsCount: quoted.commentsCount,
                        likesCount: quoted.likesCount)
                },
                videoCoverURL: (status.video ?? status.mixedVideos.first)?
                    .coverURL.flatMap { URL(string: $0) },
                isAd: status.isAd, isPinned: status.pinned,
                authorFollowing: status.user?.following == true)
        }
        return WeiboAggregatePage(
            items: items, nextCursor: page.nextCursor, hasMore: page.nextCursor != nil)
    }

    static func cacheAggregateStatuses(_ statuses: [Status]) {
        for status in statuses {
            if aggregateStatuses[status.id] == nil {
                aggregateStatusOrder.append(status.id)
            }
            aggregateStatuses[status.id] = status
        }
        while aggregateStatusOrder.count > 500 {
            aggregateStatuses.removeValue(forKey: aggregateStatusOrder.removeFirst())
        }
    }

    /// 打开聚合条目详情：切回 home 页签并 push 详情，缓存的 Status 作
    /// initial。owner 为当前账号或游客（""）走 .status；owner 是其它
    /// 未过期微博账号走 .account(owner, .status)；owner 不认识返回 false。
    @discardableResult
    public static func openAggregateItem(id: String, owner: String) -> Bool {
        guard !id.isEmpty else { return false }
        let graph = ensureGraph()
        let route: Route
        if owner.isEmpty || owner == graph.session.state.uid.map({ "weibo:\($0)" }) {
            route = .status(id: id, initial: aggregateStatuses[id])
        } else if let account = graph.accounts.find(owner),
            account.platform == .weibo, !account.expired
        {
            route = .account(owner, .status(id: id, initial: aggregateStatuses[id]))
        } else {
            return false
        }
        graph.router.tab = .home
        if graph.router.paths[.home]?.last != route {
            graph.router.push(route)
        }
        return true
    }

    /// 微博热搜词（置顶 + 榜单，去重保序）。
    public static func hotSearchWords() async throws -> [String] {
        let hot = try await ensureGraph().api.fetchHotSearch()
        var seen = Set<String>()
        return (hot.pinned + hot.items).map(\.word).filter { seen.insert($0).inserted }
    }

    /// 选 search 页签并打开搜索结果（游客走网页搜索，与热搜页一致）。
    public static func openSearch(query: String) {
        let graph = ensureGraph()
        _ = selectTab("search")
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let guest = graph.session.account == nil
        let route: Route = guest ? .web(weiboSearchURL(trimmed)) : .searchResults(trimmed)
        guard graph.router.paths[.search]?.last != route else { return }
        graph.router.openSearch(trimmed, asGuest: guest)
    }
}

// MARK: - 聚合详情宿主与统一设置接口

/// 壳层统一设置页读写的微博/X 设置快照（原始值与模块内部枚举一致）。
public struct WeiboSettingsSnapshot: Sendable {
    public var themeMode: String
    public var textSize: String
    public var imageQuality: String
    public var autoplayLivePhotos: Bool
    public var imageCacheLimitMB: Int
    public var filterKeywordCount: Int
    /// 内容过滤关键词（已按模块规则规范化：去重、截断、最多 100 个）。
    public var filterKeywords: [String]
    public var imageCacheUsageText: String
    /// 全局缓存用量汇总用（字节）。
    public var imageCacheUsageBytes: Int64
}

/// 统一设置页「微博 / X 账号管理」子页用的一条已连接账号。
public struct WeiboManagedAccount: Identifiable, Sendable {
    /// 模块账号键（"weibo:<uid>" / "x:<uid>"），use/remove 的入参。
    public let id: String
    /// "weibo" / "x"。
    public let platform: String
    public let platformLabel: String
    public let name: String
    public let expired: Bool
    /// 是否为微博功能当前账号（仅微博账号可能为 true）。
    public let isCurrentWeibo: Bool
}

/// 微博模块随包分发的关于文本（隐私政策 / 使用条款 / 开源许可全文），
/// 统一设置页原生子页渲染用；读不到时为 nil。
public struct WeiboAboutTexts: Sendable {
    public let privacyPolicy: String?
    public let terms: String?
    public let license: String?
}

extension WeiboEntry {
    /// 聚合页打开微博详情：详情推在壳层呈现的独立导航栈上（外部栈），
    /// 内部再进主页/楼中楼也走同一栈，关闭后返回聚合原位置。
    /// owner 不认识时返回 nil，壳层回退旧路径。
    public static func makeAggregateDetailViewController(
        id: String, owner: String, onClose: @escaping @MainActor () -> Void
    ) -> UIViewController? {
        guard !id.isEmpty else { return nil }
        let graph = ensureGraph()
        let route: Route
        if owner.isEmpty || owner == graph.session.state.uid.map({ "weibo:\($0)" }) {
            route = .status(id: id, initial: aggregateStatuses[id])
        } else if let account = graph.accounts.find(owner),
            account.platform == .weibo, !account.expired
        {
            route = .account(owner, .status(id: id, initial: aggregateStatuses[id]))
        } else {
            return nil
        }
        // 根路由单独保存，externalPath 只装之后 push 的页面，
        // 否则 NavigationStack 会把根页再推一遍。
        externalRootRoute = route
        graph.router.externalPath = []
        let view = ExternalDetailHost(onClose: onClose)
            .environment(graph)
        return UIHostingController(rootView: view)
    }

    /// 外部详情关闭时清理外部栈，避免之后模块内 push 误入已关闭的栈。
    public static func clearExternalDetail() {
        externalRootRoute = nil
        ensureGraph().router.externalPath = nil
    }

    public static func settingsSnapshot() -> WeiboSettingsSnapshot {
        let graph = ensureGraph()
        let settings = graph.settings.settings
        return WeiboSettingsSnapshot(
            themeMode: settings.themeMode.rawValue,
            textSize: settings.textSize.rawValue,
            imageQuality: settings.imageQuality.rawValue,
            autoplayLivePhotos: settings.autoplayLivePhotos,
            imageCacheLimitMB: settings.imageCacheLimitMB,
            filterKeywordCount: ContentFilter.keywords(settings.filterKeywords).count,
            filterKeywords: ContentFilter.keywords(settings.filterKeywords),
            imageCacheUsageText: formatBytes(Int64(graph.images.diskUsage)),
            imageCacheUsageBytes: Int64(graph.images.diskUsage))
    }

    public static func updateSettings(
        themeMode: String? = nil, textSize: String? = nil,
        imageQuality: String? = nil, autoplayLivePhotos: Bool? = nil,
        imageCacheLimitMB: Int? = nil, filterKeywords: [String]? = nil
    ) {
        ensureGraph().settings.update { settings in
            if let themeMode, let value = ThemeMode(rawValue: themeMode) {
                settings.themeMode = value
            }
            if let textSize, let value = TextSize(rawValue: textSize) {
                settings.textSize = value
            }
            if let imageQuality, let value = ImageQuality(rawValue: imageQuality) {
                settings.imageQuality = value
            }
            if let autoplayLivePhotos { settings.autoplayLivePhotos = autoplayLivePhotos }
            if let imageCacheLimitMB { settings.imageCacheLimitMB = imageCacheLimitMB }
            if let filterKeywords {
                // 与模块内容过滤编辑页同一规范化（每行一个、去重、
                // 每个最多 200 字、最多 100 个），写回同一存储键。
                settings.filterKeywords = ContentFilter
                    .keywords(filterKeywords.joined(separator: "\n"))
                    .joined(separator: "\n")
            }
        }
    }

    public static func clearImageCache() async {
        await ensureGraph().images.clear()
    }

    // MARK: 统一设置页账号管理与关于（设置完全统一后不再宿主模块设置页）

    /// 已连接的微博 / X 账号（统一设置页原生账号管理子页用）。
    public static func managedAccounts() -> [WeiboManagedAccount] {
        let graph = ensureGraph()
        return graph.accounts.accounts.map { account in
            WeiboManagedAccount(
                id: account.id,
                platform: account.platform.rawValue,
                platformLabel: account.platform.label,
                name: account.name,
                expired: account.expired,
                isCurrentWeibo: account.platform == .weibo
                    && graph.session.state.uid == account.session.account.uid)
        }
    }

    /// 把某个微博账号设为微博功能当前账号；账号不存在/已过期返回 false。
    @discardableResult
    public static func useWeiboAccount(id: String) -> Bool {
        ensureGraph().accounts.useWeibo(id)
    }

    /// 移除账号（只清本机登录状态，与模块账号管理页同一路径）。
    public static func removeAccount(id: String) async throws {
        try await ensureGraph().accounts.remove(id)
    }

    /// 关于文本全文（与模块关于页读同一批随包资源）。
    public static func aboutTexts() -> WeiboAboutTexts {
        func text(_ resource: String, _ ext: String?) -> String? {
            Bundle.main.url(forResource: resource, withExtension: ext)
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
        return WeiboAboutTexts(
            privacyPolicy: text("PRIVACY", "md"),
            terms: text("TERMS", "md"),
            license: text("LICENSE", nil))
    }
}

/// 外部导航栈宿主：根为 externalPath 首项，push/pop 与模块内一致；
/// 呈现（登录/发帖/图片查看等）复用 RootView 的 Presentations。
private struct ExternalDetailHost: View {
    let onClose: @MainActor () -> Void
    @Environment(AppGraph.self) private var graph
    @Namespace private var media
    @State private var imageSources = ImageTransitionSources()

    var body: some View {
        NavigationStack(path: graph.router.externalPathBinding) {
            Group {
                if let root = WeiboEntry.externalRootRoute {
                    RouteView(route: root)
                } else {
                    Color.clear
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { onClose() }
                }
            }
            .navigationDestination(for: Route.self) { route in
                RouteView(route: route)
            }
        }
        .overlay { ToastHost() }
        .modifier(Presentations(media: media))
        .environment(graph.toasts)
        .environment(\.mediaNamespace, media)
        .environment(\.imageTransitionSources, imageSources)
        .tint(AppTheme.accent)
        .preferredColorScheme(graph.settings.settings.themeMode.colorScheme)
    }
}

