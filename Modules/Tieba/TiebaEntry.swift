// TiebaEntry.swift — Swift 三合一壳层与贴吧模块（TiebaPure, GPL-3.0）的公开入口。
//
// 模块名 TiebaModule（framework），壳层只经本文件的 public API 与贴吧交互，
// TiebaPure/ 下源码保持 internal，不向壳层暴露。
//
// 导航实现选型（求稳妥，不改 TiebaPure 内部页面结构）：
// - 四个壳层页签各用一个独立 UIHostingController 子控制器承载、懒创建后保活，
//   每页内部沿用原有 NavigationStack（首页 ReaderSplitLayout 自带、我的 MeView
//   自带、消息/搜索由本文件包一层 NavigationStack），切页只切换子视图可见性，
//   各页导航栈与滚动位置互不影响。
// - openThread/openForum/openSettings 以 fullScreenCover 形式从根控制器呈现，
//   自带 NavigationStack 与「关闭」按钮（沿用原 ExternalRouteView 的做法），
//   不依赖当前页签的内部导航栈状态，任何页签下都能打开。
// - openSearch 切到搜索页签并以新关键词重建 SearchResultsView；openProfile
//   切到「我的」页签（MeView 即资料页，未登录时自带登录入口）。
// - 详情可见性：根控制器在可见期间以 0.2s 定时器检查当前页签子树——任一
//   UINavigationController 深度 > 1 或存在模态呈现（cover/sheet）即视为详情页，
//   变化时回调 onDetailVisibilityChanged。TiebaPure 内部导航路径不对外暴露，
//   UIKit 层级检查是无需改内部代码即可靠感知 push/pop 与模态的办法。
// - 主题跟随系统由壳层统一控制，本文件不套用 TiebaPure 自己的
//   preferredColorScheme（其设置页外观选项因此不生效，属预期）。

import Combine
import Foundation
import Observation
import SwiftUI
import UIKit

// MARK: - 壳层页签与控制器

/// 贴吧模块在壳层底栏中的四个页面。
public enum TiebaShellTab: Hashable, CaseIterable, Sendable {
    case home
    /// 消息（回复我的 / @我的）。
    case following
    /// 我的 / 资料页。
    case account
    case search
}

/// 壳层与贴吧模块之间的双向控制通道。
///
/// 壳层改 `selected` 切换页面；进入 / 退出详情页（push 或模态）时经
/// `onDetailVisibilityChanged` 通知壳层收起 / 恢复底栏。
/// 其余动作由根视图控制器在创建时注册 handler 实现；根视图尚未创建时
/// openThread/openForum/openSettings 会先排队，根视图出现后补发，
/// openSearch/openProfile 只改状态，根视图创建后自然生效。
@MainActor
@Observable
public final class TiebaShellController {
    public init() {}

    public var selected: TiebaShellTab = .home
    public var onDetailVisibilityChanged: ((Bool) -> Void)?

    // 以下为模块内部状态，不属于壳层 API。
    // 路线 A 原生 TabView：每页签一个根 VC，各自注册 handler，
    // 按 selected 分发，避免后创建的根覆盖先创建的。
    @ObservationIgnored var reselectHandlers: [TiebaShellTab: @MainActor () -> Void] = [:]
    @ObservationIgnored var openRouteHandlers: [TiebaShellTab: @MainActor (TiebaShellRoute) -> Void] = [:]
    /// 首页刷新令牌：reselect 在首页根部时递增，HomeView 据此滚回顶部并刷新。
    var homeRefreshToken = 0
    /// 搜索页签当前关键词与重建令牌（openSearch 时递增，强制以新词重建搜索页）。
    var searchKeyword = ""
    var searchToken = 0
    /// 根视图未就绪时排队的呈现型路由。
    @ObservationIgnored var pendingRoutes: [TiebaShellRoute] = []

    /// 再次点选当前页签：详情页时回到根部，根部时滚回顶部（首页同时刷新）。
    public func reselect() {
        reselectHandlers[selected]?()
    }

    /// 打开贴吧设置页（模态呈现，自带关闭按钮）。
    public func openSettings() {
        enqueue(.settings)
    }

    /// 打开「我的」资料页（切到 account 页签；未登录时该页显示登录入口）。
    public func openProfile() {
        selected = .account
    }

    /// 打开搜索页并以指定关键词搜索（空串则只打开搜索页）。
    public func openSearch(keyword: String) {
        searchKeyword = keyword
        searchToken &+= 1
        selected = .search
    }

    /// 打开指定贴吧（模态呈现）。`name` 为不带「吧」后缀的吧名（与接口一致），
    /// `id` 未知时传 0，页面按吧名加载。
    public func openForum(name: String, id: Int64) {
        enqueue(.forum(name: name, id: id))
    }

    /// 打开指定帖子详情（模态呈现）。
    public func openThread(id: Int64) {
        enqueue(.thread(id: id))
    }

    /// 打开指定帖子详情并带宿主已知的作者/吧名（统一 chrome 占位）。
    public func openThread(
        id: Int64, authorName: String?, authorAvatarURL: URL?, forumName: String?
    ) {
        enqueue(.thread(
            id: id, authorName: authorName,
            authorAvatarURL: authorAvatarURL, forumName: forumName))
    }

    private func enqueue(_ route: TiebaShellRoute) {
        if let handler = openRouteHandlers[selected] ?? openRouteHandlers.values.first {
            handler(route)
        } else {
            pendingRoutes.append(route)
        }
    }
}

/// 帖子种子（2026-12-23）：壳层预缓存/信息流已有的标题、正文、
/// 配图随路由进详情，首帧直接渲染主楼秒开，不再全屏转圈；
/// 接口返回后以真数据为准替换。字段均为宿主已知信息。
public struct TiebaThreadSeed: Equatable, Sendable {
    public let title: String?
    public let text: String
    public let imageURLs: [URL]
    public let authorID: Int64
    public let authorName: String
    public let authorPortrait: String?
    public let createdAt: Date?
    public let likeCount: Int
    public let isLiked: Bool

    public init(
        title: String?, text: String, imageURLs: [URL],
        authorID: Int64, authorName: String, authorPortrait: String?,
        createdAt: Date?, likeCount: Int, isLiked: Bool
    ) {
        self.title = title
        self.text = text
        self.imageURLs = imageURLs
        self.authorID = authorID
        self.authorName = authorName
        self.authorPortrait = authorPortrait
        self.createdAt = createdAt
        self.likeCount = likeCount
        self.isLiked = isLiked
    }
}

/// 呈现型路由（模块内部）。
enum TiebaShellRoute: Equatable {
    case settings
    case forum(name: String, id: Int64)
    /// authorName/authorAvatarURL/forumName 为宿主已知信息，
    /// 供统一详情 chrome 加载前占位（加载后以接口为准）；
    /// seed 为预缓存种子主楼，首帧秒开（2026-12-23）。
    case thread(
        id: Int64, authorName: String? = nil,
        authorAvatarURL: URL? = nil, forumName: String? = nil,
        seed: TiebaThreadSeed? = nil)
}

// MARK: - 壳层 DTO

/// 壳层账号管理页展示用的贴吧账号摘要。
public struct TiebaAccountSummary: Sendable {
    public let name: String?
    public let avatarURL: URL?
    public let isLoggedIn: Bool
    public let detail: String?
    /// 本人 uid / portrait（包 D：我的页点账号进统一用户页）。
    public let id: String?
    public let portrait: String?

    public init(
        name: String?, avatarURL: URL?, isLoggedIn: Bool, detail: String?,
        id: String? = nil, portrait: String? = nil
    ) {
        self.name = name
        self.avatarURL = avatarURL
        self.isLoggedIn = isLoggedIn
        self.detail = detail
        self.id = id
        self.portrait = portrait
    }
}

/// 贴吧作者资料 DTO（包 D：统一用户页与微博/知乎/X 同骨架）。
/// 数据来自模块已有 userProfile / userThreads 接口；
/// portrait 是关注/取关的必填标识，一并暴露。
public struct TiebaAuthorDTO: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let portrait: String
    public let avatarURL: URL?
    public let coverURL: URL?
    public let intro: String?
    public let location: String?
    public let followersCount: Int
    public let followingCount: Int
    public let threadCount: Int
    public let isFollowing: Bool
    public let isSelf: Bool
}

public struct TiebaAuthorPageDTO: Sendable {
    public let profile: TiebaAuthorDTO
    public let items: [TiebaAggregateItem]
    public let nextCursor: String?
    public let hasMore: Bool
}

/// 我关注的用户摘要（包 E 关注用户聚合页）：模块内 followList
/// 现成接口的壳层投影。portrait 是统一用户页关注/取关的必填
/// 标识，一并暴露；name 为贴吧用户名、displayName 为昵称。
public struct TiebaFollowedUserDTO: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let displayName: String
    public let portrait: String
    public let avatarURL: URL?
}

/// 我关注的用户一页（cursor 为页码字符串，totalCount 为
/// total_follow_num）。
public struct TiebaFollowedUsersPageDTO: Sendable {
    public let users: [TiebaFollowedUserDTO]
    public let nextCursor: String?
    public let hasMore: Bool
    public let totalCount: Int?
}

/// 关注的吧摘要。注意：TiebaPure 现有关注列表接口只返回 id/吧名/头像，
/// 无等级与今日签到状态，`levelName` 恒为 ""、`isSign` 恒为 false（近似项）。
public struct TiebaHotTopic: Identifiable, Sendable {
    public let id: Int64
    public let name: String
    public let discussNum: Int
    public init(id: Int64, name: String, discussNum: Int) {
        self.id = id; self.name = name; self.discussNum = discussNum
    }
}

public struct TiebaForumSummary: Identifiable, Sendable {
    public let id: Int64
    public let name: String
    public let avatarURL: URL?
    public let levelName: String
    public let isSign: Bool

    public init(id: Int64, name: String, avatarURL: URL?, levelName: String, isSign: Bool) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
        self.levelName = levelName
        self.isSign = isSign
    }
}

/// 聚合流中的一条贴吧内容（壳层 DTO，不暴露模块内部模型）。
public struct TiebaAggregateItem: Identifiable, Sendable {
    public let id: String
    public let authorName: String
    public let avatarURL: URL?
    public let date: Date?
    public let title: String
    public let text: String
    public let imageURLs: [URL]
    public let sourceLabel: String
    // 统一模型字段（2026-12-22 统一架构第 1 步补齐）。
    public let forumName: String?
    public let authorLevelName: String?
    /// 作者 uid / portrait（阶段0：卡片点头像进统一用户页，
    /// portrait 为关注/取关必填标识）；未知时 id 为 ""。
    public let authorID: String
    public let authorPortrait: String?
    public let replyCount: Int
    public let viewCount: Int
    public let likeCount: Int
    public let isLiked: Bool
    public let hasVideo: Bool

    public init(
        id: String,
        authorName: String,
        avatarURL: URL?,
        date: Date?,
        title: String,
        text: String,
        imageURLs: [URL],
        sourceLabel: String,
        forumName: String? = nil,
        authorLevelName: String? = nil,
        authorID: String = "",
        authorPortrait: String? = nil,
        replyCount: Int = 0,
        viewCount: Int = 0,
        likeCount: Int = 0,
        isLiked: Bool = false,
        hasVideo: Bool = false
    ) {
        self.id = id
        self.authorName = authorName
        self.avatarURL = avatarURL
        self.date = date
        self.title = title
        self.text = text
        self.imageURLs = imageURLs
        self.sourceLabel = sourceLabel
        self.forumName = forumName
        self.authorLevelName = authorLevelName
        self.authorID = authorID
        self.authorPortrait = authorPortrait
        self.replyCount = replyCount
        self.viewCount = viewCount
        self.likeCount = likeCount
        self.isLiked = isLiked
        self.hasVideo = hasVideo
    }
}

/// 聚合流一页结果：`nextCursor` 为下一页页码字符串，无更多时为 nil。
public struct TiebaAggregatePage: Sendable {
    public let items: [TiebaAggregateItem]
    public let nextCursor: String?
    public let hasMore: Bool

    public init(items: [TiebaAggregateItem], nextCursor: String?, hasMore: Bool) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}

/// 壳层数据接口的如实报错（如关注吧动态未登录）：文案直接展示，
/// 不冒充空数据。模块内部错误类型不外露，统一经此或原样抛出。
public struct TiebaEntryError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    public init(message: String) { self.message = message }
}

// MARK: - 公开入口

public enum TiebaEntry {
    /// 创建贴吧根视图控制器。每次调用返回新控制器，但底层运行时
    /// （AppEnvironment、账号状态）为模块级单例，多次挂载共享同一登录态。
    @MainActor
    public static func makeRootViewController(controller: TiebaShellController) -> UIViewController {
        TiebaRootViewController(controller: controller, runtime: TiebaRuntime.shared)
    }

    /// 路线 A：原生 TabView 每页签一个固定页根 VC（只显示该页，
    /// 导航栈/滚动保活由壳层缓存 VC 实例保证）。
    @MainActor
    public static func makeTabViewController(
        tab: TiebaShellTab, controller: TiebaShellController
    ) -> UIViewController {
        TiebaRootViewController(
            controller: controller, runtime: TiebaRuntime.shared, fixedTab: tab)
    }

    /// 当前贴吧账号摘要；未登录时 isLoggedIn 为 false、其余为 nil。
    public static func accountSummary() async -> TiebaAccountSummary {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return await runtime.accountSummary()
    }

    /// 已关注的吧列表；未登录时返回空数组。
    public static func followedForums() async throws -> [TiebaForumSummary] {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.followedForums()
    }

    /// 订阅关注吧变化（2026-12-23 关注页预加载）：吧页关注/取消
    /// 成功后立即回调 (吧摘要, 是否关注)；账号切换/登出回调
    /// (nil, false)，壳层据此清缓存重拉。回调在主线程执行。
    @discardableResult
    public static func addFollowedForumsObserver(
        _ observer: @escaping @MainActor (TiebaForumSummary?, Bool) -> Void
    ) -> UUID {
        // 触碰运行时单例确保已订阅模块内变更通知。
        Task { @MainActor in _ = TiebaRuntime.shared }
        return TiebaForumFollowState.shared.addObserver(observer)
    }

    public static func removeFollowedForumsObserver(_ id: UUID) {
        TiebaForumFollowState.shared.removeObserver(id)
    }

    /// 聚合流分页：首页个性化推荐（与 HomeView 同一接口 personalizedThreads），
    /// `cursor` 为页码字符串，nil 表示第一页。条目已按本机屏蔽规则过滤。
    public static func aggregatePage(cursor: String?) async throws -> TiebaAggregatePage {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.aggregatePage(cursor: cursor)
    }

    /// 关注的吧动态一页（包 C 降级源，用户拍板语义=关注的吧、
    /// 不是关注的人，禁用 userlike）：关注吧列表逐吧聚合模拟，
    /// 无真接口。cursor 为不透明批次编码（nil=刷新并轮换起始批），
    /// 须登录，未登录抛错占位不冒充。聚合关注与贴吧独立页关注态共用。
    public static func followingForumsPage(cursor: String?) async throws -> TiebaAggregatePage {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.followingForumsPage(cursor: cursor)
    }

    /// 帖子搜索一页（统一搜索混排用；cursor 为页码字符串）。
    /// 内部走 TiebaAPI.searchThreads，条目已按本机屏蔽规则过滤。
    public static func searchPage(
        keyword: String, cursor: String?
    ) async throws -> TiebaAggregatePage {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.searchPage(keyword: keyword, cursor: cursor)
    }

    /// 热门标题。TiebaPure 无热搜/热门接口，近似实现：取首页推荐第一页的
    /// 帖子标题（去重、去空，最多 20 条）。
    public static func hotThreadTitles() async throws -> [String] {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.hotThreadTitles()
    }

    /// 本日热门吧。TiebaPure 无热门吧接口，近似实现：取首页
    /// 个性化推荐前两页，按吧聚合帖子数与回复/点赞热度排序，
    /// 最多 20 个。name 为接口原样吧名（不带「吧」后缀），
    /// 壳层点行以 name+id 进吧页。
    public static func hotForums() async throws -> [TiebaForumSummary] {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.hotForums()
    }

    /// 贴吧官方热议话题榜（/hottopic/browse/topicList，匿名可达，
    /// 2026-12-23 实测）。失败抛错，壳层如实显失败不冒充。
    public static func hotTopics() async throws -> [TiebaHotTopic] {
        var request = URLRequest(
            url: URL(string: "https://tieba.baidu.com/hottopic/browse/topicList")!)
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
            forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        struct Response: Decodable {
            struct Payload: Decodable {
                struct Bang: Decodable {
                    struct Item: Decodable {
                        let topic_id: Int64
                        let topic_name: String
                        let discuss_num: Int?
                    }
                    let topic_list: [Item]
                }
                let bang_topic: Bang
            }
            let data: Payload
        }
        return try JSONDecoder().decode(Response.self, from: data)
            .data.bang_topic.topic_list
            .map { TiebaHotTopic(id: $0.topic_id, name: $0.topic_name,
                                 discussNum: $0.discuss_num ?? 0) }
    }

    /// 作者主页一页（包 D 统一用户页）：资料 + 帖子第一页。
    /// userID/portrait/name 任一可定位（本人页三者齐全；
    /// 只有 uid 时 portrait 由资料回填）。cursor 为页码。
    public static func authorPage(
        userID: String, portrait: String?, name: String?, cursor: String?
    ) async throws -> TiebaAuthorPageDTO {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.authorPage(
            userID: userID, portrait: portrait, name: name, cursor: cursor)
    }

    /// 作者帖子分页（已知 uid 时续拉，不重复拉资料）。
    public static func authorThreadsPage(userID: String, cursor: String?)
        async throws -> TiebaAggregatePage
    {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.authorThreadsPage(userID: userID, cursor: cursor)
    }

    /// 关注 / 取关（包 D 统一用户页关注钮，用户点击触发、单发
    /// 不重试；原生用户页同一接口 setUserFollowed，portrait 必填）。
    public static func setFollowing(
        userID: String, portrait: String, name: String?, following: Bool
    ) async throws {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        try await runtime.setFollowing(
            userID: userID, portrait: portrait, name: name, following: following)
    }

    /// 我关注的用户一页（包 E 关注用户聚合页）：模块内
    /// userRelationships(.following) 即 /c/u/follow/followList
    /// 现成接口，此前只缺暴露；cursor 为页码字符串。未登录
    /// 抛错由壳层分区占位提示登录，不冒充空列表。只读列表，
    /// 不做批量取关。
    public static func followedUsersPage(cursor: String?)
        async throws -> TiebaFollowedUsersPageDTO
    {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.followedUsersPage(cursor: cursor)
    }

    /// 任意用户关注/粉丝一页（用户页计数点开）：模块
    /// userRelationships 本就按 userID+kind 取（followList/
    /// 粉丝端点现成），此前只暴露了我关注的。
    public static func relationshipsPage(
        userID: String, followers: Bool, cursor: String?
    ) async throws -> TiebaFollowedUsersPageDTO {
        let runtime = await MainActor.run { TiebaRuntime.shared }
        return try await runtime.relationshipsPage(
            userID: userID, followers: followers, cursor: cursor)
    }

    /// 登录宿主（包 D 添加账号：直达模块现有百度网页登录，
    /// 与「我的」页登录入口同一 LoginView）。
    @MainActor
    public static func makeLoginViewController() -> UIViewController {
        let runtime = TiebaRuntime.shared
        let root = TiebaLoginHostView()
            .environmentObject(runtime.environment)
        let hosting = UIHostingController(rootView: root)
        hosting.view.backgroundColor = .systemBackground
        return hosting
    }

    // MARK: 一键签到（用户点击触发）

    /// 是否正在签到（仅统计经 startSignAll 触发的运行）。
    public static var isSigning: Bool {
        TiebaSignState.shared.isSigning
    }

    /// 最近一次签到进度/结果文案；从未签到过时为 nil。
    public static func signProgressText() -> String? {
        TiebaSignState.shared.progressText
    }

    /// 订阅签到进度变化，回调在主线程执行，参数为最新进度文案。
    /// 返回观察者 id，供 removeSignProgressObserver 注销。
    @discardableResult
    public static func addSignProgressObserver(
        _ observer: @escaping @MainActor (String?) -> Void
    ) -> UUID {
        TiebaSignState.shared.addObserver(observer)
    }

    public static func removeSignProgressObserver(_ id: UUID) {
        TiebaSignState.shared.removeObserver(id)
    }

    /// 一键签到全部关注的吧。复用 ForumSignCoordinator（逐个串行请求、
    /// 同会话并发调用自动合并）；未登录时只更新进度文案、不发请求。
    /// 进度粒度受协调器限制：只有「开始 / 完成（含成功/已签/失败数）」两段文案。
    public static func startSignAll() {
        let state = TiebaSignState.shared
        guard state.beginRun() else { return }
        Task { @MainActor in
            let runtime = TiebaRuntime.shared
            await runtime.ensureAccountLoaded()
            guard let account = runtime.account else {
                state.finishRun(text: "未登录，无法签到")
                return
            }
            let coordinator = runtime.environment.forumSignCoordinator
            let summary = await coordinator.signAllFollowedForums(account: account)
            if let error = coordinator.lastError {
                state.finishRun(text: "签到失败：\(error)")
            } else {
                state.finishRun(text: ForumSignSummaryText.message(for: summary))
            }
        }
    }
}

// MARK: - 签到状态（线程安全，供壳层任意线程读）

final class TiebaSignState: @unchecked Sendable {
    static let shared = TiebaSignState()

    private let lock = NSLock()
    private var signing = false
    private var text: String?
    private var observers: [UUID: @MainActor (String?) -> Void] = [:]

    var isSigning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return signing
    }

    var progressText: String? {
        lock.lock()
        defer { lock.unlock() }
        return text
    }

    func addObserver(_ observer: @escaping @MainActor (String?) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        observers[id] = observer
        lock.unlock()
        return id
    }

    func removeObserver(_ id: UUID) {
        lock.lock()
        observers[id] = nil
        lock.unlock()
    }

    /// 返回 false 表示已有运行在进行，调用方应放弃本次触发。
    func beginRun() -> Bool {
        lock.lock()
        guard signing == false else {
            lock.unlock()
            return false
        }
        signing = true
        text = "正在签到…"
        let current = observers
        let currentText = text
        lock.unlock()
        notify(current, text: currentText)
        return true
    }

    func finishRun(text: String) {
        lock.lock()
        signing = false
        self.text = text
        let current = observers
        lock.unlock()
        notify(current, text: text)
    }

    private func notify(_ observers: [UUID: @MainActor (String?) -> Void], text: String?) {
        guard observers.isEmpty == false else { return }
        Task { @MainActor in
            for observer in observers.values {
                observer(text)
            }
        }
    }
}

/// 关注吧变化广播（线程安全，供壳层任意线程订阅）：运行时把
/// SocialRelationshipState.forumFollowDidChange 与账号切换转发到这里。
final class TiebaForumFollowState: @unchecked Sendable {
    static let shared = TiebaForumFollowState()

    private let lock = NSLock()
    private var observers: [UUID: @MainActor (TiebaForumSummary?, Bool) -> Void] = [:]

    func addObserver(
        _ observer: @escaping @MainActor (TiebaForumSummary?, Bool) -> Void
    ) -> UUID {
        let id = UUID()
        lock.lock()
        observers[id] = observer
        lock.unlock()
        return id
    }

    func removeObserver(_ id: UUID) {
        lock.lock()
        observers[id] = nil
        lock.unlock()
    }

    func notify(forum: TiebaForumSummary?, isFollowed: Bool) {
        lock.lock()
        let current = observers
        lock.unlock()
        guard current.isEmpty == false else { return }
        Task { @MainActor in
            for observer in current.values {
                observer(forum, isFollowed)
            }
        }
    }
}

// MARK: - 模块运行时（原 TiebaPureApp + RootView 的状态逻辑）

/// 模块级单例：持有 AppEnvironment 与各 store、当前账号，并处理账号切换
/// 失效屏障、登录失效自动退出、每日自动签到（沿用 TiebaPure 原行为，
/// 受其设置页「自动签到」开关控制，默认关）。
@MainActor
final class TiebaRuntime: ObservableObject {
    static let shared = TiebaRuntime()

    let environment: AppEnvironment
    let appearanceStore: AppAppearanceStore
    let readingPreferencesStore: ReadingPreferencesStore
    let readerFontStore: ReaderFontStore

    @Published private(set) var account: Account?
    @Published private(set) var didLoadAccount = false

    /// 登录失效提示的呈现通道，由根视图控制器注册；未注册时先暂存。
    var presentNotice: ((String, String) -> Void)? {
        didSet {
            if let pendingNotice, let presentNotice {
                self.pendingNotice = nil
                presentNotice(pendingNotice.0, pendingNotice.1)
            }
        }
    }
    private var pendingNotice: (String, String)?

    /// 关注吧逐吧聚合的起始批轮换计数（包 C）：每次刷新
    /// （cursor=nil）取当前值作起始批再递增，下拉刷新换一批吧打头，
    /// 避免永远只看列表前几个吧。聚合关注与贴吧关注态共用此计数。
    private var followingForumsRotation = 0
    private var cancellables: Set<AnyCancellable> = []
    private var accountLoadTask: Task<Void, Never>?
    private var accountTransitionTask: Task<Void, Never>?
    private var accountTransitionGeneration = 0
    private var expiringSession: AccountSessionIdentity?
    private var sessionExpirationTask: Task<Void, Never>?

    private init() {
        environment = AppEnvironment.live()
        // 互动与发布开关已从设置删除（2026-12-23）：发帖/回帖/
        // 点赞恒开，点赞保留且可取消；旧开关关过也不被卡住。
        environment.contentSubmissionSettingsStore.setNewThreadsEnabled(true)
        environment.contentSubmissionSettingsStore.setRepliesEnabled(true)
        environment.contentSubmissionSettingsStore.setLikesEnabled(true)
        appearanceStore = AppAppearanceStore.live()
        readingPreferencesStore = ReadingPreferencesStore.live()
        readerFontStore = ReaderFontStore.shared

        // 原 TiebaPureApp 的字体就绪后对账逻辑。
        readerFontStore.$isReady
            .filter { $0 }
            .sink { [weak self] _ in
                guard let self else { return }
                readingPreferencesStore.reconcileAvailableImportedFonts(readerFontStore.entries)
            }
            .store(in: &cancellables)

        environment.accountStore.accountDidChange
            .sink { [weak self] newAccount in
                guard let self else { return }
                accountTransitionGeneration &+= 1
                let generation = accountTransitionGeneration
                accountTransitionTask?.cancel()
                accountTransitionTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await updateAccount(newAccount, generation: generation)
                    guard Task.isCancelled == false,
                          generation == accountTransitionGeneration else { return }
                    didLoadAccount = true
                    await signAutomaticallyIfNeeded()
                }
            }
            .store(in: &cancellables)

        environment.sessionExpirationMonitor.expiredSessions
            .sink { [weak self] session in
                self?.handleSessionExpiration(session)
            }
            .store(in: &cancellables)

        // 关注吧变化转发壳层（关注页预加载仓即时增删，不等进页重拉）。
        environment.socialRelationshipState.forumFollowDidChange
            .sink { change in
                TiebaForumFollowState.shared.notify(
                    forum: TiebaForumSummary(
                        id: change.forum.id,
                        name: change.forum.name,
                        avatarURL: change.forum.avatarURL,
                        levelName: "",
                        isSign: false),
                    isFollowed: change.isFollowed)
            }
            .store(in: &cancellables)

        // 账号切换/登出：通知壳层清关注吧缓存并重拉。
        environment.accountStore.accountDidChange
            .sink { _ in
                TiebaForumFollowState.shared.notify(forum: nil, isFollowed: false)
            }
            .store(in: &cancellables)

        // 回到前台时尝试每日自动签到（协调器内有按日戳记，一天至多一次）。
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self, didLoadAccount else { return }
                Task { @MainActor [weak self] in
                    await self?.signAutomaticallyIfNeeded()
                }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(
            for: UIApplication.didReceiveMemoryWarningNotification
        )
        .sink { _ in
            InlineContentTextMeasurementCache.drain()
            InlineContentTextViewPool.drain()
            Task {
                await TiebaImagePipeline.shared.releaseDecodedImageCache()
            }
        }
        .store(in: &cancellables)

        accountLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let generation = accountTransitionGeneration
            let loadedAccount = try? await environment.accountStore.load()
            guard generation == accountTransitionGeneration else { return }
            await updateAccount(loadedAccount, generation: generation)
            guard generation == accountTransitionGeneration else { return }
            didLoadAccount = true
            await signAutomaticallyIfNeeded()
        }
    }

    /// 等待首次账号加载完成（聚合/签到等入口在根视图未挂载时也能拿到账号）。
    func ensureAccountLoaded() async {
        await accountLoadTask?.value
    }

    private func signAutomaticallyIfNeeded() async {
        await environment.forumSignCoordinator.signAutomaticallyIfNeeded(account: account)
    }

    // MARK: 账号切换与登录失效（移植自原 RootView）

    private func handleSessionExpiration(_ session: AccountSessionIdentity) {
        guard SessionExpirationHandlingPolicy.shouldHandle(
            reportedSession: session,
            currentAccount: account,
            expiringSession: expiringSession
        ) else { return }

        expiringSession = session
        showNotice(title: "登录已失效", message: "当前账号的登录状态已失效，应用将退出该账号，请重新登录。")
        sessionExpirationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await environment.logoutCoordinator.logOut()
            } catch is CancellationError {
                if account?.sessionIdentity == session {
                    expiringSession = nil
                }
            } catch {
                if account?.sessionIdentity == session {
                    expiringSession = nil
                    showNotice(
                        title: "自动退出失败",
                        message: "登录状态已失效，但未能清理本机账号数据。\(ReaderErrorMessage.message(for: error))"
                    )
                }
            }
            sessionExpirationTask = nil
        }
    }

    private func showNotice(title: String, message: String) {
        if let presentNotice {
            presentNotice(title, message)
        } else {
            pendingNotice = (title, message)
        }
    }

    private func updateAccount(_ newAccount: Account?, generation: Int) async {
        let previousAccount = account
        let invalidatedAccountID = AccountTransitionPolicy.invalidatedAccountID(
            previous: previousAccount,
            next: newAccount
        )
        let invalidatedSession = AccountTransitionPolicy.invalidatedSession(
            previous: previousAccount,
            next: newAccount
        )
        if let invalidatedSession {
            environment.socialMutationCoordinator.establishInvalidationBarrier(
                session: invalidatedSession
            )
            environment.forumSignCoordinator.establishInvalidationBarrier(
                session: invalidatedSession
            )
        }
        if let invalidatedAccountID {
            environment.contentSubmissionCoordinator.establishInvalidationBarrier(
                accountID: invalidatedAccountID
            )
        }
        var socialDrain: Task<Void, Never>?
        if let invalidatedSession {
            socialDrain = Task { @MainActor [environment] in
                await environment.socialMutationCoordinator.drainInvalidatedOperations(
                    session: invalidatedSession
                )
            }
        }
        var contentDrain: Task<Void, Never>?
        if let invalidatedAccountID {
            contentDrain = Task { @MainActor [environment] in
                await environment.contentSubmissionCoordinator.drainInvalidatedOperations(
                    accountID: invalidatedAccountID
                )
            }
        }
        var forumSignDrain: Task<Void, Never>?
        if let invalidatedSession {
            forumSignDrain = Task { @MainActor [environment] in
                await environment.forumSignCoordinator.drainInvalidatedOperations(
                    session: invalidatedSession
                )
            }
        }
        if let socialDrain { await socialDrain.value }
        if let contentDrain { await contentDrain.value }
        if let forumSignDrain { await forumSignDrain.value }
        defer {
            if let invalidatedAccountID {
                environment.contentSubmissionCoordinator.endInvalidation(
                    accountID: invalidatedAccountID
                )
            }
            if let invalidatedSession {
                environment.forumSignCoordinator.endInvalidation(session: invalidatedSession)
                environment.socialMutationCoordinator.endInvalidation(session: invalidatedSession)
            }
        }

        if let previousAccount, invalidatedSession != nil {
            environment.socialRelationshipState.reset(accountID: previousAccount.id)
        }
        guard Task.isCancelled == false,
              generation == accountTransitionGeneration else { return }
        account = newAccount
        if newAccount?.sessionIdentity != expiringSession {
            expiringSession = nil
        }
        if AccountTransitionPolicy.shouldReleaseGlobalInvalidation(
            previous: previousAccount,
            next: newAccount
        ) {
            environment.contentSubmissionCoordinator.endInvalidation()
            environment.socialMutationCoordinator.endInvalidation()
            environment.forumSignCoordinator.endInvalidation()
        }
    }

    // MARK: 壳层数据接口实现

    func accountSummary() async -> TiebaAccountSummary {
        await ensureAccountLoaded()
        guard let account else {
            return TiebaAccountSummary(name: nil, avatarURL: nil, isLoggedIn: false, detail: nil)
        }
        let name = account.displayName.isEmpty ? account.name : account.displayName
        return TiebaAccountSummary(
            name: name.isEmpty ? nil : name,
            avatarURL: account.portraitURL,
            isLoggedIn: true,
            detail: nil,
            id: account.uid,
            portrait: account.portrait
        )
    }

    /// 模块边界统一转错误：内部枚举不外泄到壳层
    /// （否则 localizedDescription 桥接成「TiebaAPIError 错误0」，
    /// 真实 code/message 全丢）。
    static func entryError(_ error: Error) -> TiebaEntryError {
        if let entry = error as? TiebaEntryError { return entry }
        if case let TiebaAPIError.response(code, message) = error {
            return TiebaEntryError(
                message: message.isEmpty ? "贴吧接口错误（\(code)）" : message)
        }
        return TiebaEntryError(message: ReaderErrorMessage.message(for: error))
    }

    /// 作者主页（包 D）：userProfile + userThreads 同原生用户页
    /// 接口；帖子投影与聚合流同一 TiebaAggregateItem 形态。
    func authorPage(
        userID: String, portrait: String?, name: String?, cursor: String?
    ) async throws -> TiebaAuthorPageDTO {
        await ensureAccountLoaded()
        var uid = Int64(userID) ?? 0
        var resolvedPortrait = portrait ?? ""
        // 标识守卫（统一化）：id/portrait 皆空时先按名字解析，
        // 不再发出 friendUidPortrait="" 的必失败请求。
        if uid <= 0, resolvedPortrait.isEmpty {
            guard let name, !name.isEmpty else {
                throw TiebaEntryError(message: "该作者没有可打开的主页（缺少标识）")
            }
            do {
                let resolved = try await environment.api.resolveUser(named: name)
                uid = resolved.id
                resolvedPortrait = resolved.portrait
            } catch {
                throw TiebaEntryError(
                    message: "贴吧搜索未找到名为「\(name)」的用户主页")
            }
        }
        let summary = UserSummary(
            id: uid, name: name ?? "", displayName: name ?? "",
            portrait: resolvedPortrait)
        let profile: UserProfile
        do {
            profile = try await environment.api.userProfile(
                account: account, user: summary)
        } catch {
            // uid 失效时 portrait 兜底重试一次。
            guard uid > 0, !resolvedPortrait.isEmpty else {
                throw Self.entryError(error)
            }
            do {
                profile = try await environment.api.userProfile(
                    account: account,
                    user: UserSummary(
                        id: 0, name: name ?? "", displayName: name ?? "",
                        portrait: resolvedPortrait))
            } catch {
                throw Self.entryError(error)
            }
        }
        // 资料/帖子解耦：帖子失败不丢资料（空页上屏，
        // 续拉时再报错呈现真实原因）。
        let page = (try? await authorThreadsPage(
            userID: String(profile.user.id), cursor: cursor))
            ?? TiebaAggregatePage(items: [], nextCursor: nil, hasMore: false)
        let dto = TiebaAuthorDTO(
            id: String(profile.user.id),
            name: profile.user.displayNameResolved,
            portrait: profile.user.portrait,
            avatarURL: profile.user.portraitURL,
            coverURL: profile.backgroundURL,
            intro: profile.intro.isEmpty ? nil : profile.intro,
            location: profile.location,
            followersCount: profile.followerCount,
            followingCount: profile.followingCount,
            threadCount: profile.threadCount,
            isFollowing: profile.isFollowed,
            isSelf: profile.isCurrentUser
                || (account != nil && account?.uid == String(profile.user.id)))
        return TiebaAuthorPageDTO(
            profile: dto, items: page.items,
            nextCursor: page.nextCursor, hasMore: page.hasMore)
    }

    func authorThreadsPage(userID: String, cursor: String?)
        async throws -> TiebaAggregatePage
    {
        await ensureAccountLoaded()
        guard let uid = Int64(userID), uid > 0 else {
            throw TiebaEntryError(message: "缺少作者标识")
        }
        let pageNumber = max(1, cursor.flatMap(Int.init) ?? 1)
        let result: UserThreadsPage
        do {
            result = try await environment.api.userThreads(
                account: account, userID: uid, page: pageNumber)
        } catch {
            throw Self.entryError(error)
        }
        let items = result.threads
            .filter(TiebaContentFilter.shouldKeep(thread:))
            .map { thread in
                TiebaAggregateItem(
                    id: String(thread.id),
                    authorName: thread.author.displayNameResolved,
                    avatarURL: thread.author.portraitURL,
                    date: thread.createdAt ?? thread.lastReplyAt,
                    title: thread.title,
                    text: thread.textPreview,
                    imageURLs: thread.blocks.compactMap { block in
                        if case let .image(image) = block {
                            return image.originalURL ?? image.thumbnailURL
                        }
                        return nil
                    },
                    sourceLabel: "贴吧",
                    forumName: thread.forumDisplayNameResolved,
                    authorLevelName: thread.author.levelName,
                    authorID: thread.author.id > 0 ? String(thread.author.id) : "",
                    authorPortrait: thread.author.portrait.isEmpty ? nil : thread.author.portrait,
                    replyCount: thread.replyCount,
                    viewCount: thread.viewCount,
                    likeCount: thread.likeCount,
                    isLiked: thread.isLiked,
                    hasVideo: thread.hasVideo)
            }
        return TiebaAggregatePage(
            items: items,
            nextCursor: result.hasMore ? String(pageNumber + 1) : nil,
            hasMore: result.hasMore)
    }

    /// 关注 / 取关（包 D）：与原生用户页同一 setUserFollowed；
    /// portrait 必填，未登录 / 对自己操作抛错由壳层提示。
    func setFollowing(
        userID: String, portrait: String, name: String?, following: Bool
    ) async throws {
        await ensureAccountLoaded()
        guard let account else {
            throw TiebaEntryError(message: "登录贴吧后可关注")
        }
        guard !portrait.isEmpty else {
            throw TiebaEntryError(message: "缺少作者标识，无法关注")
        }
        guard account.uid != userID else {
            throw TiebaEntryError(message: "不能关注自己")
        }
        let user = UserSummary(
            id: Int64(userID) ?? 0, name: name ?? "",
            displayName: name ?? "", portrait: portrait)
        try await environment.api.setUserFollowed(
            account: account, user: user, followed: following)
    }

    /// 我关注的用户一页（包 E）：followList 现成接口暴露，
    /// pn 页码分页、has_more 判尾、total_follow_num 计数。
    func followedUsersPage(cursor: String?) async throws -> TiebaFollowedUsersPageDTO {
        await ensureAccountLoaded()
        guard let account else {
            throw TiebaEntryError(message: "请先登录贴吧")
        }
        return try await relationshipsPage(
            userID: account.uid, followers: false, cursor: cursor)
    }

    func relationshipsPage(
        userID: String, followers: Bool, cursor: String?
    ) async throws -> TiebaFollowedUsersPageDTO {
        await ensureAccountLoaded()
        guard let account else {
            throw TiebaEntryError(message: "请先登录贴吧")
        }
        guard let target = Int64(userID), target > 0 else {
            throw TiebaEntryError(message: "缺少作者标识")
        }
        let pageNumber = max(1, cursor.flatMap(Int.init) ?? 1)
        let page = try await environment.api.userRelationships(
            account: account, userID: target,
            kind: followers ? .followers : .following, page: pageNumber)
        let users = page.users.map { user in
            TiebaFollowedUserDTO(
                id: String(user.id),
                name: user.name,
                displayName: user.displayNameResolved,
                portrait: user.portrait,
                avatarURL: user.portraitURL)
        }
        let hasMore = page.hasMore && !users.isEmpty
        return TiebaFollowedUsersPageDTO(
            users: users,
            nextCursor: hasMore ? String(pageNumber + 1) : nil,
            hasMore: hasMore,
            totalCount: page.totalCount > 0 ? page.totalCount : nil)
    }

    func followedForums() async throws -> [TiebaForumSummary] {
        await ensureAccountLoaded()
        guard let account else { return [] }
        let forums = try await environment.api.followedForums(account: account)
        // 接口不含等级/签到状态，levelName/isSign 为近似空值（见 DTO 注释）。
        return forums.map {
            TiebaForumSummary(
                id: $0.id,
                name: $0.name,
                avatarURL: $0.avatarURL,
                levelName: "",
                isSign: false
            )
        }
    }

    func aggregatePage(cursor: String?) async throws -> TiebaAggregatePage {
        await ensureAccountLoaded()
        let page = max(1, cursor.flatMap(Int.init) ?? 1)
        let threads = try await environment.api.personalizedThreads(
            account: account,
            page: page,
            loadType: page == 1 ? 1 : 2
        )
        let items = threads
            .filter(TiebaContentFilter.shouldKeep(thread:))
            .map { thread in
                TiebaAggregateItem(
                    id: String(thread.id),
                    authorName: thread.author.displayNameResolved,
                    avatarURL: thread.author.portraitURL,
                    date: thread.createdAt ?? thread.lastReplyAt,
                    title: thread.title,
                    text: thread.textPreview,
                    imageURLs: thread.blocks.compactMap { block in
                        if case let .image(image) = block {
                            return image.originalURL ?? image.thumbnailURL
                        }
                        return nil
                    },
                    sourceLabel: "贴吧",
                    forumName: thread.forumDisplayNameResolved,
                    authorLevelName: thread.author.levelName,
                    authorID: thread.author.id > 0 ? String(thread.author.id) : "",
                    authorPortrait: thread.author.portrait.isEmpty ? nil : thread.author.portrait,
                    replyCount: thread.replyCount,
                    viewCount: thread.viewCount,
                    likeCount: thread.likeCount,
                    isLiked: thread.isLiked,
                    hasVideo: thread.hasVideo
                )
            }
        let hasMore = threads.isEmpty == false
        return TiebaAggregatePage(
            items: items,
            nextCursor: hasMore ? String(page + 1) : nil,
            hasMore: hasMore
        )
    }

    /// 关注的吧逐吧聚合（包 C 降级，无真接口；调研
    /// -推荐关注双流-2026-12-22 §4 的 qaqmin 已验证模式）：
    /// getforumlist 全量关注吧 → 每页一批 5 个吧并发拉 frs/page
    /// （sort_type=0 回复时间，category=.replyTime）→ 过滤置顶与
    /// 本机屏蔽、按帖 id 去重、按 lastReplyAt 倒序混排。
    /// cursor 编码 "v1:<起始批>:<批偏移>:<pn>"：批偏移轮完所有吧
    /// 后 pn+1，上限 5 页；cursor=nil 为刷新，起始批轮换一位。
    /// 代价如实：每页约 1+5 请求（关注吧列表每页重拉，保证批次
    /// 与当前关注一致；关注 50 吧一轮 10 页才覆盖全部），跨批
    /// 排序不严格 chronological（批内按最后回复倒序，批与批之间
    /// 只是追加），批次顺序只能按接口返回序（列表无等级字段）。
    /// 并发上限 5（即一批），单吧约 3 秒超时、失败静默跳过；
    /// 整批全失败才抛错，不拿空页冒充没有动态。权重：frs 一页
    /// 约 30 帖，5 吧直混会淹没聚合另外两源，故每吧过滤后至多
    /// 取最新 10 帖、整页混排后至多 30 条（与微博 20/知乎 10
    /// 同量级）；被截掉的旧帖在 pn 轮次里以更旧页形式再出现。
    func followingForumsPage(cursor: String?) async throws -> TiebaAggregatePage {
        await ensureAccountLoaded()
        guard let account else {
            throw TiebaEntryError(message: "请先登录贴吧")
        }
        let forums = try await environment.api.followedForums(account: account)
        guard forums.isEmpty == false else {
            return TiebaAggregatePage(items: [], nextCursor: nil, hasMore: false)
        }
        let batchSize = 5
        let maxPage = 5
        let batchCount = (forums.count + batchSize - 1) / batchSize

        let startBatch: Int
        let batchOffset: Int
        let page: Int
        if let cursor {
            // 游标损坏/关注吧数变化导致越界时如实结束，不猜位置。
            let parts = cursor.split(separator: ":").map(String.init)
            guard parts.count == 4, parts[0] == "v1",
                let start = Int(parts[1]), let offset = Int(parts[2]),
                let pn = Int(parts[3]),
                start >= 0, offset >= 0, offset < batchCount,
                pn >= 1, pn <= maxPage
            else {
                return TiebaAggregatePage(items: [], nextCursor: nil, hasMore: false)
            }
            startBatch = start % batchCount
            batchOffset = offset
            page = pn
        } else {
            startBatch = followingForumsRotation % batchCount
            followingForumsRotation += 1
            batchOffset = 0
            page = 1
        }

        let batchIndex = (startBatch + batchOffset) % batchCount
        let batch = Array(
            forums[(batchIndex * batchSize)..<min(forums.count, (batchIndex + 1) * batchSize)])
        let api = environment.api
        // 一批 5 个吧并发（上限即批大小），单吧 3 秒超时静默跳过。
        var collected: [ThreadSummary] = []
        var failures = 0
        await withTaskGroup(of: [ThreadSummary]?.self) { group in
            for forum in batch {
                group.addTask {
                    await Self.forumThreadsWithTimeout(
                        api: api, account: account, forumName: forum.name, page: page)
                }
            }
            for await threads in group {
                if let threads {
                    // 每吧至多最新 10 帖（frs 已按回复时间排序，
                    // 先滤置顶/屏蔽再截，避免置顶占额）。
                    collected += threads
                        .filter { $0.isTop == false }
                        .filter(TiebaContentFilter.shouldKeep(thread:))
                        .prefix(10)
                } else {
                    failures += 1
                }
            }
        }
        if collected.isEmpty, failures == batch.count {
            throw TiebaEntryError(message: "关注的吧动态加载失败，请稍后重试")
        }

        var seen = Set<Int64>()
        let items = collected
            .filter { seen.insert($0.id).inserted }
            .sorted {
                ($0.lastReplyAt ?? $0.createdAt ?? .distantPast)
                    > ($1.lastReplyAt ?? $1.createdAt ?? .distantPast)
            }
            .prefix(30)
            .map { thread in
                TiebaAggregateItem(
                    id: String(thread.id),
                    authorName: thread.author.displayNameResolved,
                    avatarURL: thread.author.portraitURL,
                    date: thread.lastReplyAt ?? thread.createdAt,
                    title: thread.title,
                    text: thread.textPreview,
                    imageURLs: thread.blocks.compactMap { block in
                        if case let .image(image) = block {
                            return image.originalURL ?? image.thumbnailURL
                        }
                        return nil
                    },
                    sourceLabel: "贴吧",
                    forumName: thread.forumDisplayNameResolved,
                    authorLevelName: thread.author.levelName,
                    authorID: thread.author.id > 0 ? String(thread.author.id) : "",
                    authorPortrait: thread.author.portrait.isEmpty ? nil : thread.author.portrait,
                    replyCount: thread.replyCount,
                    viewCount: thread.viewCount,
                    likeCount: thread.likeCount,
                    isLiked: thread.isLiked,
                    hasVideo: thread.hasVideo
                )
            }

        // 下一页：先轮完所有吧（批偏移+1），再 pn+1，上限 maxPage。
        let nextCursor: String?
        if batchOffset + 1 < batchCount {
            nextCursor = "v1:\(startBatch):\(batchOffset + 1):\(page)"
        } else if page < maxPage {
            nextCursor = "v1:\(startBatch):0:\(page + 1)"
        } else {
            nextCursor = nil
        }
        return TiebaAggregatePage(
            items: items, nextCursor: nextCursor, hasMore: nextCursor != nil)
    }

    /// 单吧拉取竞速 3 秒超时：超时/失败返回 nil 由调用方静默跳过。
    /// 超时后取消竞速组，底层请求随取消终止（URLSession 尊重取消）；
    /// 即便个别请求未及时停，也不再占用本页等待。
    private static func forumThreadsWithTimeout(
        api: any TiebaAPIService, account: Account, forumName: String, page: Int
    ) async -> [ThreadSummary]? {
        await withTaskGroup(of: [ThreadSummary]?.self) { group in
            group.addTask {
                try? await api.forumThreads(
                    account: account, forumName: forumName,
                    page: page, category: .replyTime)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return nil
            }
            // 先到者胜：请求先回用其结果（失败为 nil），
            // 睡眠先到即超时（nil）。随后取消另一方。
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    func searchPage(keyword: String, cursor: String?) async throws -> TiebaAggregatePage {
        await ensureAccountLoaded()
        let page = max(1, cursor.flatMap(Int.init) ?? 1)
        let result = try await environment.api.searchThreads(
            keyword: keyword, page: page, sortType: 5, filterType: 2,
            forumName: nil, pageSize: 30)
        let items = result.results.map { item in
            TiebaAggregateItem(
                id: String(item.threadID),
                authorName: item.author.displayNameResolved,
                avatarURL: item.author.portraitURL,
                date: item.createdAt,
                title: item.title,
                text: item.content,
                imageURLs: item.blocks.compactMap { block in
                    if case let .image(image) = block {
                        return image.originalURL ?? image.thumbnailURL
                    }
                    return nil
                },
                sourceLabel: "贴吧",
                forumName: item.forumName.isEmpty ? nil : item.forumName,
                authorLevelName: item.author.levelName,
                authorID: item.author.id > 0 ? String(item.author.id) : "",
                authorPortrait: item.author.portrait.isEmpty ? nil : item.author.portrait,
                replyCount: item.replyCount,
                viewCount: 0,
                likeCount: item.likeCount,
                isLiked: false,
                hasVideo: item.blocks.contains { block in
                    if case .video = block { return true }
                    return false
                }
            )
        }
        return TiebaAggregatePage(
            items: items,
            nextCursor: result.hasMore ? String(page + 1) : nil,
            hasMore: result.hasMore
        )
    }

    func hotThreadTitles() async throws -> [String] {
        await ensureAccountLoaded()
        // 无热门接口，近似：首页推荐第一页标题去重。
        let threads = try await environment.api.personalizedThreads(
            account: account,
            page: 1,
            loadType: 1
        )
        var seen = Set<String>()
        var titles: [String] = []
        for thread in threads where TiebaContentFilter.shouldKeep(thread: thread) {
            let title = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard title.isEmpty == false, seen.insert(title).inserted else { continue }
            titles.append(title)
            if titles.count >= 20 { break }
        }
        return titles
    }

    func hotForums() async throws -> [TiebaForumSummary] {
        await ensureAccountLoaded()
        var threads: [ThreadSummary] = []
        for page in 1...2 {
            let batch = try await environment.api.personalizedThreads(
                account: account, page: page, loadType: page == 1 ? 1 : 2)
            threads += batch.filter(TiebaContentFilter.shouldKeep(thread:))
            if batch.isEmpty { break }
        }
        // 按吧聚合：热度 = 帖子数权重 + 回复 + 点赞；同吧保留
        // 首见的 id/头像。吧名用接口原样（路由名不加「吧」）。
        struct Bucket {
            var summary: TiebaForumSummary
            var heat: Int
        }
        var buckets: [String: Bucket] = [:]
        for thread in threads {
            guard let raw = thread.forumName?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                raw.isEmpty == false
            else { continue }
            let heat = 10 + thread.replyCount + thread.likeCount
            if var bucket = buckets[raw] {
                bucket.heat += heat
                buckets[raw] = bucket
            } else {
                buckets[raw] = Bucket(
                    summary: TiebaForumSummary(
                        id: thread.forumID ?? 0, name: raw,
                        avatarURL: thread.forumAvatarURL,
                        levelName: "", isSign: false),
                    heat: heat)
            }
        }
        return buckets.values
            .sorted { $0.heat > $1.heat }
            .prefix(20)
            .map(\.summary)
    }
}

// MARK: - 环境注入

extension View {
    /// 注入原 TiebaPureApp 的全部 environmentObject 与阅读偏好环境值。
    /// 不注入 preferredColorScheme：主题由壳层跟随系统统一控制。
    func tiebaEnvironment(_ runtime: TiebaRuntime) -> some View {
        environmentObject(runtime.environment)
            .environmentObject(runtime.environment.contentSubmissionSettingsStore)
            .environmentObject(runtime.environment.forumSignSettingsStore)
            .environmentObject(runtime.environment.forumSignCoordinator)
            .environmentObject(runtime.appearanceStore)
            .environmentObject(runtime.readingPreferencesStore)
            .environmentObject(runtime.readerFontStore)
            .environment(\.readingPreferences, runtime.readingPreferencesStore.preferences)
    }
}

// MARK: - 页签根视图

private struct TiebaTabRootView: View {
    let tab: TiebaShellTab
    let controller: TiebaShellController
    @ObservedObject var runtime: TiebaRuntime
    // 阅读偏好变化时需重建环境值，故观察该 store。
    @ObservedObject var readingPreferencesStore: ReadingPreferencesStore

    var body: some View {
        Group {
            if runtime.didLoadAccount == false {
                ProgressView()
                    .controlSize(.large)
            } else {
                tabContent
            }
        }
        .tiebaEnvironment(runtime)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .home:
            // HomeView 经 ReaderSplitLayout 自带 NavigationStack。
            // 壳层首页：隐藏宿主导航栏（标题+搜索钮与壳胶囊/+ 重叠），
            // 内容顶部留壳顶栏空间（胶囊高 40 + 上边距，约 56）。
            HomeView(
                account: runtime.account,
                refreshToken: controller.homeRefreshToken,
                shellChromeHidden: true,
                shellTopInset: 56
            )
        case .following:
            NavigationStack {
                if let account = runtime.account {
                    MessagesView(account: account)
                } else {
                    TiebaLoginPromptView()
                }
            }
        case .account:
            // MeView 自带 NavigationStack，未登录时自带登录入口。
            MeView(account: runtime.account)
        case .search:
            NavigationStack {
                SearchResultsView(
                    account: runtime.account,
                    scope: .global,
                    initialKeyword: controller.searchKeyword
                )
                // openSearch 递增令牌后以新关键词重建（initialKeyword 只在
                // 首次构造时生效），代价是重置搜索页内部状态。
                .id(controller.searchToken)
            }
        }
    }
}

/// 未登录时的消息页：登录入口（MessagesView 本身只有提示文案、无登录按钮）。
private struct TiebaLoginPromptView: View {
    @State private var showsLogin = false

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("登录后查看消息")
                .font(.headline)
            Text("登录后可以在这里查看回复我的和@我的消息。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                showsLogin = true
            } label: {
                Label("手机号验证码登录", systemImage: "iphone.gen2")
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("消息")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsLogin) {
            NavigationStack {
                LoginView()
                    .navigationTitle("手机号验证码登录")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("关闭") { showsLogin = false }
                        }
                    }
            }
        }
    }
}

/// 路由根视图。模态呈现时自带 NavigationStack 与关闭按钮；
/// embedded（壳层导航栈 push）时不套内层栈、不套 VC 宿主，
/// 直接作为纯 SwiftUI 目的地进外层栈，返回走外层 pop
/// （2026-12-23 修关注吧点不进/帖子进不去：外层 push 目的地
/// 里嵌 Representable→HostingController→内层 NavigationStack
/// 是两 bug 同一根因）。帖内进吧/进用户/搜索的
/// navigationDestination 都注册在页面自身，挂外层栈同样生效。
private struct TiebaRouteRootView: View {
    let route: TiebaShellRoute
    @ObservedObject var runtime: TiebaRuntime
    @ObservedObject var readingPreferencesStore: ReadingPreferencesStore
    let onClose: () -> Void
    var embedded = false

    private var isThreadRoute: Bool {
        if case .thread = route { return true }
        return false
    }

    var body: some View {
        Group {
            if embedded {
                content
            } else {
                NavigationStack {
                    content
                        .toolbar {
                            // 帖子详情自带统一 chrome 左胶囊返回（onClose），
                            // 不再叠系统关闭按钮；设置/进吧保留关闭。
                            if !isThreadRoute {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button("关闭", action: onClose)
                                }
                            }
                        }
                }
            }
        }
        .tiebaEnvironment(runtime)
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private var content: some View {
        switch route {
        case .settings:
            SettingsView(account: runtime.account)
        case let .forum(name, id):
            ForumThreadsView(
                account: runtime.account,
                forum: Forum(
                    id: id,
                    name: name,
                    displayName: name.hasSuffix("吧") ? name : "\(name)吧",
                    avatarURL: nil,
                    memberCount: 0,
                    threadCount: 0
                )
            )
        case let .thread(id, authorName, authorAvatarURL, forumName, seed):
            ThreadDetailView(
                account: runtime.account, threadID: id,
                mainPostFallback: seed.flatMap {
                    ThreadMainPostFallback(seed: $0, threadID: id)
                },
                unifiedChrome: true, onClose: onClose,
                usesSystemBack: embedded,
                initialAuthorName: authorName,
                initialAuthorAvatarURL: authorAvatarURL,
                initialForumName: forumName,
                initialTitle: seed?.title)
        }
    }
}

// MARK: - 根视图控制器

@MainActor
private final class TiebaRootViewController: UIViewController {
    private let controller: TiebaShellController
    private let runtime: TiebaRuntime
    /// 非 nil 时只承载该页签（原生 TabView 每页签一根）。
    private let fixedTab: TiebaShellTab?
    private var tabControllers: [TiebaShellTab: UIViewController] = [:]
    private var detailTimer: Timer?
    private var lastDetailVisibility: Bool?

    init(
        controller: TiebaShellController, runtime: TiebaRuntime,
        fixedTab: TiebaShellTab? = nil
    ) {
        self.controller = controller
        self.runtime = runtime
        self.fixedTab = fixedTab
        super.init(nibName: nil, bundle: nil)
    }

    private var effectiveTab: TiebaShellTab { fixedTab ?? controller.selected }
    private var isActiveRoot: Bool {
        fixedTab == nil || fixedTab == controller.selected
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        show(tab: effectiveTab)
        if fixedTab == nil { observeSelectedTab() }

        let tabs = fixedTab.map { [$0] } ?? TiebaShellTab.allCases
        for tab in tabs {
            controller.reselectHandlers[tab] = { [weak self] in
                self?.handleReselect()
            }
            controller.openRouteHandlers[tab] = { [weak self] route in
                self?.present(route: route)
            }
        }
        runtime.presentNotice = { [weak self] title, message in
            self?.presentNotice(title: title, message: message)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startDetailMonitoring()
        // 补发根视图就绪前排队的路由（只由当前激活根补发，
        // 避免隐藏页签根抢先呈现），并同步一次当前详情状态。
        if isActiveRoot {
            let pending = controller.pendingRoutes
            controller.pendingRoutes = []
            pending.forEach { present(route: $0) }
        }
        reportDetailVisibility(force: lastDetailVisibility == nil)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        detailTimer?.invalidate()
        detailTimer = nil
    }

    // MARK: 页签切换（子控制器懒创建、保活）

    private func observeSelectedTab() {
        withObservationTracking {
            _ = controller.selected
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                show(tab: controller.selected)
                observeSelectedTab()
            }
        }
    }

    private func show(tab: TiebaShellTab) {
        let child = tabController(for: tab)
        for (key, existing) in tabControllers {
            existing.view.isHidden = key != tab
        }
        if child.parent == nil {
            addChild(child)
            child.view.frame = view.bounds
            child.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(child.view)
            child.didMove(toParent: self)
        }
        child.view.isHidden = false
        view.bringSubviewToFront(child.view)
        reportDetailVisibility()
    }

    private func tabController(for tab: TiebaShellTab) -> UIViewController {
        if let existing = tabControllers[tab] {
            return existing
        }
        let root = TiebaTabRootView(
            tab: tab,
            controller: controller,
            runtime: runtime,
            readingPreferencesStore: runtime.readingPreferencesStore
        )
        let hosting = UIHostingController(rootView: root)
        tabControllers[tab] = hosting
        return hosting
    }

    // MARK: 路由呈现与提示

    private func present(route: TiebaShellRoute) {
        guard view.window != nil else {
            controller.pendingRoutes.append(route)
            return
        }
        var presenter: UIViewController = self
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        let root = TiebaRouteRootView(
            route: route,
            runtime: runtime,
            readingPreferencesStore: runtime.readingPreferencesStore,
            onClose: { [weak presenter] in
                presenter?.dismiss(animated: true)
            }
        )
        let hosting = UIHostingController(rootView: root)
        hosting.modalPresentationStyle = .fullScreen
        presenter.present(hosting, animated: true) { [weak self] in
            self?.reportDetailVisibility()
        }
    }

    private func presentNotice(title: String, message: String) {
        guard view.window != nil else { return }
        var presenter: UIViewController = self
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        presenter.present(alert, animated: true)
    }

    // MARK: reselect

    private func handleReselect() {
        guard let child = tabControllers[effectiveTab] else { return }
        let navigationControllers = Self.navigationControllers(in: child)
        let pushed = navigationControllers.filter { $0.viewControllers.count > 1 }
        if pushed.isEmpty == false {
            pushed.forEach { $0.popToRootViewController(animated: true) }
            return
        }
        if effectiveTab == .home {
            // HomeView 的 refreshToken 语义：根部时滚回顶部并刷新。
            controller.homeRefreshToken &+= 1
            return
        }
        if let scrollView = Self.firstScrollableView(in: child.view) {
            scrollView.setContentOffset(
                CGPoint(x: scrollView.contentOffset.x, y: -scrollView.adjustedContentInset.top),
                animated: true
            )
        }
    }

    // MARK: 详情可见性监测

    private func startDetailMonitoring() {
        detailTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.reportDetailVisibility()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        detailTimer = timer
    }

    private func reportDetailVisibility(force: Bool = false) {
        guard isActiveRoot else { return }
        let visible = isDetailVisible
        guard force || visible != lastDetailVisibility else { return }
        lastDetailVisibility = visible
        controller.onDetailVisibilityChanged?(visible)
    }

    private var isDetailVisible: Bool {
        // 任一模态呈现（cover/sheet/图片查看器等）都视为详情层。
        var presenter: UIViewController? = self
        while let current = presenter {
            if current.presentedViewController != nil {
                return true
            }
            presenter = current.presentedViewController
        }
        guard let child = tabControllers[effectiveTab] else { return false }
        return Self.navigationControllers(in: child).contains {
            $0.viewControllers.count > 1
        }
    }

    private static func navigationControllers(in root: UIViewController) -> [UINavigationController] {
        var result: [UINavigationController] = []
        var stack: [UIViewController] = [root]
        while let current = stack.popLast() {
            if let navigation = current as? UINavigationController {
                result.append(navigation)
            }
            stack.append(contentsOf: current.children)
        }
        return result
    }

    private static func firstScrollableView(in view: UIView) -> UIScrollView? {
        if let scrollView = view as? UIScrollView,
           scrollView.contentSize.height > scrollView.bounds.height + 1 {
            return scrollView
        }
        for subview in view.subviews {
            if let found = firstScrollableView(in: subview) {
                return found
            }
        }
        return nil
    }
}

// MARK: - 壳层 push 目的地与统一设置接口

extension TiebaEntry {
    /// 帖子详情纯 SwiftUI 目的地（壳层导航栈直接 push）。
    /// onClose 由壳层 pop；左胶囊返回与边缘手势见 ThreadDetailView。
    @MainActor
    public struct ThreadDetailHostView: View {
        private let id: Int64
        private let authorName: String?
        private let authorAvatarURL: URL?
        private let forumName: String?
        private let seed: TiebaThreadSeed?
        private let onClose: @MainActor () -> Void

        public init(
            id: Int64, onClose: @escaping @MainActor () -> Void,
            authorName: String? = nil, authorAvatarURL: URL? = nil,
            forumName: String? = nil, seed: TiebaThreadSeed? = nil
        ) {
            self.id = id
            self.authorName = authorName
            self.authorAvatarURL = authorAvatarURL
            self.forumName = forumName
            self.seed = seed
            self.onClose = onClose
        }

        public var body: some View {
            let runtime = TiebaRuntime.shared
            TiebaRouteRootView(
                route: .thread(
                    id: id, authorName: authorName,
                    authorAvatarURL: authorAvatarURL, forumName: forumName,
                    seed: seed),
                runtime: runtime,
                readingPreferencesStore: runtime.readingPreferencesStore,
                onClose: onClose, embedded: true)
        }
    }

    /// 进吧纯 SwiftUI 目的地（壳层导航栈直接 push，关注页
    /// 关注的吧）。返回走系统 back button + interactive pop。
    @MainActor
    public struct ForumHostView: View {
        private let name: String
        private let id: Int64
        private let onClose: @MainActor () -> Void

        public init(
            name: String, id: Int64,
            onClose: @escaping @MainActor () -> Void
        ) {
            self.name = name
            self.id = id
            self.onClose = onClose
        }

        public var body: some View {
            let runtime = TiebaRuntime.shared
            TiebaRouteRootView(
                route: .forum(name: name, id: id),
                runtime: runtime,
                readingPreferencesStore: runtime.readingPreferencesStore,
                onClose: onClose, embedded: true)
        }
    }

    /// 全局图片缓存管理（设置页统一上限/清除/用量，含贴吧）。
    public static func applyImageCacheLimit(megabytes: Int) {
        Task { await TiebaImagePipeline.shared.applyCacheLimit(megabytes: megabytes) }
    }

    public static func clearImageCache() async {
        await TiebaImagePipeline.shared.clearCaches()
    }

    public static func imageCacheUsageBytes() async -> Int {
        await TiebaImagePipeline.shared.diskUsageBytes
    }

    /// 显示模式（system/light/dark），壳层统一主题同步用。
    @MainActor
    public static var appearanceRawValue: String {
        TiebaRuntime.shared.appearanceStore.selection.rawValue
    }

    @MainActor
    public static func setAppearance(rawValue: String) {
        guard let appearance = AppAppearance(rawValue: rawValue) else { return }
        TiebaRuntime.shared.appearanceStore.select(appearance)
    }

    @MainActor
    public static var automaticSignEnabled: Bool {
        TiebaRuntime.shared.environment.forumSignSettingsStore.automaticSignEnabled
    }

    @MainActor
    public static func setAutomaticSignEnabled(_ enabled: Bool) {
        TiebaRuntime.shared.environment.forumSignSettingsStore
            .setAutomaticSignEnabled(enabled)
    }

    // MARK: 统一设置页（设置完全统一：原生子页读写同一批 store）

    @MainActor
    public static func settingsSnapshot() -> TiebaSettingsSnapshot {
        let runtime = TiebaRuntime.shared
        let submission = runtime.environment.contentSubmissionSettingsStore
        let reading = runtime.readingPreferencesStore.preferences
        let fontStore = runtime.readerFontStore
        var fontChoices = ReaderFontFamily.builtInChoices.map {
            TiebaFontChoice(id: $0.rawValue, title: $0.title)
        }
        fontChoices += fontStore.entries.compactMap { font in
            font.family.map { TiebaFontChoice(id: $0.rawValue, title: font.displayName) }
        }
        return TiebaSettingsSnapshot(
            newThreadsEnabled: submission.newThreadsEnabled,
            repliesEnabled: submission.repliesEnabled,
            likesEnabled: submission.likesEnabled,
            automaticSignEnabled:
                runtime.environment.forumSignSettingsStore.automaticSignEnabled,
            readingFontFamily: reading.fontFamily.rawValue,
            readingFontSize: reading.fontSize.rawValue,
            readingLineSpacing: reading.lineSpacing.rawValue,
            readingReplySort: reading.defaultReplySort.rawValue,
            readingMediaLoading: reading.mediaLoading.rawValue,
            fontChoices: fontChoices,
            importedFonts: fontStore.entries.map {
                TiebaImportedFontSummary(
                    id: $0.postScriptName, displayName: $0.displayName,
                    postScriptName: $0.postScriptName)
            },
            fontStoreReady: fontStore.isReady,
            blocklist: BlocklistStore.shared.entries.map {
                TiebaBlocklistEntrySummary(
                    id: $0.id, kind: $0.kind.rawValue, value: $0.value,
                    userID: $0.userID)
            },
            savedThreadCount: SavedThreadStore.shared.entries.count)
    }

    /// 只写非 nil 项，全部落回原 store / 原存储键；原始值与模块枚举一致，
    /// 无法识别的原始值忽略。
    @MainActor
    public static func updateSettings(
        newThreadsEnabled: Bool? = nil, repliesEnabled: Bool? = nil,
        likesEnabled: Bool? = nil, automaticSignEnabled: Bool? = nil,
        readingFontFamily: String? = nil, readingFontSize: String? = nil,
        readingLineSpacing: String? = nil, readingReplySort: Int? = nil,
        readingMediaLoading: String? = nil
    ) {
        let runtime = TiebaRuntime.shared
        let submission = runtime.environment.contentSubmissionSettingsStore
        if let newThreadsEnabled { submission.setNewThreadsEnabled(newThreadsEnabled) }
        if let repliesEnabled { submission.setRepliesEnabled(repliesEnabled) }
        if let likesEnabled { submission.setLikesEnabled(likesEnabled) }
        if let automaticSignEnabled {
            runtime.environment.forumSignSettingsStore
                .setAutomaticSignEnabled(automaticSignEnabled)
        }
        let readingStore = runtime.readingPreferencesStore
        if let readingFontFamily,
           let family = ReaderFontFamily(rawValue: readingFontFamily) {
            readingStore.select(fontFamily: family)
        }
        if let readingFontSize, let size = ReaderFontSize(rawValue: readingFontSize) {
            readingStore.select(fontSize: size)
        }
        if let readingLineSpacing,
           let spacing = ReaderLineSpacing(rawValue: readingLineSpacing) {
            readingStore.select(lineSpacing: spacing)
        }
        if let readingReplySort, let sort = ThreadReplySort(rawValue: readingReplySort) {
            readingStore.select(defaultReplySort: sort)
        }
        if let readingMediaLoading,
           let policy = ReaderMediaLoadingPolicy(rawValue: readingMediaLoading) {
            readingStore.select(mediaLoading: policy)
        }
    }

    @MainActor
    public static func resetReadingPreferences() {
        TiebaRuntime.shared.readingPreferencesStore.reset()
    }

    /// 导入阅读字体并选中（与模块阅读设置页同一路径：TTF/OTF、
    /// 单个不超过 20 MB、最多 20 个，校验在 ReaderFontStore 内）。
    @MainActor
    public static func importReaderFont(from url: URL) async throws {
        let runtime = TiebaRuntime.shared
        let imported = try await runtime.readerFontStore.importFont(from: url)
        guard let family = imported.family else {
            throw ReaderFontStoreError.invalidFont
        }
        runtime.readingPreferencesStore.select(fontFamily: family)
    }

    /// 删除已导入字体；正被选中的话阅读字体恢复系统默认（同模块页）。
    @MainActor
    public static func removeImportedReaderFont(postScriptName: String) throws {
        let runtime = TiebaRuntime.shared
        guard let font = runtime.readerFontStore.entries.first(
            where: { $0.postScriptName == postScriptName }) else { return }
        let wasSelected = runtime.readingPreferencesStore.preferences.fontFamily
            == font.family
        try runtime.readerFontStore.remove(font)
        if wasSelected {
            runtime.readingPreferencesStore.select(fontFamily: .system)
        }
    }

    /// kind: "keyword" / "user" / "forum"；规范化与上限在 BlocklistStore 内。
    @MainActor
    public static func addBlocklistEntry(kind: String, value: String) {
        let store = BlocklistStore.shared
        switch kind {
        case "keyword": store.addKeyword(value)
        case "user": store.addUser(id: nil, displayName: value)
        case "forum": store.addForum(named: value)
        default: break
        }
    }

    @MainActor
    public static func removeBlocklistEntries(ids: [String]) {
        BlocklistStore.shared.remove(ids: Set(ids))
    }

    @MainActor
    public static func clearBlocklist(kind: String) {
        guard let kind = BlocklistEntryKind(rawValue: kind) else { return }
        BlocklistStore.shared.clear(kind: kind)
    }

    /// 本地保存的帖子摘要（统一设置页简单版列表用；离线快照详情阅读、
    /// 备份导入导出与检查新回复依赖模块内快照模型，未对外暴露）。
    @MainActor
    public static func savedThreads() -> [TiebaSavedThreadSummary] {
        SavedThreadStore.shared.entries.map { snapshot in
            TiebaSavedThreadSummary(
                id: snapshot.id,
                title: snapshot.thread.title,
                forumName: snapshot.forum.displayName,
                authorName: snapshot.thread.author.displayNameResolved,
                savedAt: snapshot.savedAt,
                replyCount: snapshot.thread.replyCount,
                newReplyCount: snapshot.newReplyCount)
        }
    }

    @MainActor
    public static func savedThreadsStorageByteCount() async -> Int64 {
        let mediaStore = SavedThreadStore.shared.mediaStore
        return await Task.detached(priority: .utility) {
            mediaStore.storageByteCount()
        }.value
    }

    @MainActor
    public static func removeSavedThread(id: Int64) async throws {
        try await SavedThreadStore.shared.removeWithoutBlocking(threadID: id)
    }

    @MainActor
    public static func clearSavedThreads() async throws {
        try await SavedThreadStore.shared.clearWithoutBlocking()
    }

    /// 退出贴吧登录（清除本机保存的百度登录状态，与模块设置页同一路径）。
    @MainActor
    public static func logout() async throws {
        try await TiebaRuntime.shared.environment.logoutCoordinator.logOut()
    }
}

/// 壳层统一设置页读写的贴吧设置快照（原始值与模块内部枚举一致）。
public struct TiebaSettingsSnapshot: Sendable {
    public var newThreadsEnabled: Bool
    public var repliesEnabled: Bool
    public var likesEnabled: Bool
    public var automaticSignEnabled: Bool
    public var readingFontFamily: String
    public var readingFontSize: String
    public var readingLineSpacing: String
    public var readingReplySort: Int
    public var readingMediaLoading: String
    public var fontChoices: [TiebaFontChoice]
    public var importedFonts: [TiebaImportedFontSummary]
    public var fontStoreReady: Bool
    public var blocklist: [TiebaBlocklistEntrySummary]
    public var savedThreadCount: Int
}

public struct TiebaFontChoice: Identifiable, Sendable {
    /// ReaderFontFamily 原始值（内置名或 "imported:<PostScript 名>"）。
    public let id: String
    public let title: String
}

public struct TiebaImportedFontSummary: Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let postScriptName: String
}

public struct TiebaBlocklistEntrySummary: Identifiable, Sendable {
    public let id: String
    /// "keyword" / "user" / "forum"。
    public let kind: String
    public let value: String
    public let userID: Int64?
}

public struct TiebaSavedThreadSummary: Identifiable, Sendable {
    public let id: Int64
    public let title: String
    public let forumName: String
    public let authorName: String
    public let savedAt: Date
    public let replyCount: Int
    public let newReplyCount: Int
}


/// 添加账号登录宿主（包 D）：模块现有百度网页登录页 + 关闭钮，
/// 登录成功后账号经 accountStore 落盘、runtime 自动刷新。
private struct TiebaLoginHostView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LoginView()
                .navigationTitle("登录贴吧")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                }
        }
    }
}
