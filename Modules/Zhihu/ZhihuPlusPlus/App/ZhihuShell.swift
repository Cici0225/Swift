import Foundation
import Observation

/// 知乎模块在壳层底栏中的四个页面，与 `MainTabView` 的横向分页一一对应。
public enum ZhihuShellTab: Hashable, CaseIterable, Sendable {
    case home
    case following
    case search
    case account
}

/// 壳层与知乎模块之间的双向控制通道。
///
/// 壳层改 `selected` 切换页面，用户横向滑动时模块把新页写回 `selected`；
/// 进入 / 退出详情页时经 `onDetailVisibilityChanged` 通知壳层收起 / 恢复底栏。
/// `reselect()` 与 `openSettings()` 的实际实现由 `MainTabView` 在创建时注册
/// （操作当前页的导航栈），根视图尚未创建时调用为无操作。
@MainActor
@Observable
public final class ZhihuShellController {
    public init() {}

    public var selected: ZhihuShellTab = .home
    /// 聚合搜索点知乎热词时带入的查询词，统一搜索页消费后清空。
    public var pendingSearchQuery: String?
    public var onDetailVisibilityChanged: ((Bool) -> Void)?

    /// 由壳层统一知乎页注册：根部时滚回顶部，详情页时回到根部。
    @ObservationIgnored public var reselectHandler: (@MainActor () -> Void)?
    /// 由 `MainTabView` 注册：经当前页的 router push 设置页。
    @ObservationIgnored var openSettingsHandler: (@MainActor () -> Void)?
    /// 由 `MainTabView` 注册：经当前页的 router 打开一条内容，返回是否打开成功。
    @ObservationIgnored var openRouteHandler: (@MainActor (Route) -> Bool)?

    public func reselect() {
        reselectHandler?()
    }

    public func openSettings() {
        openSettingsHandler?()
    }
}

/// 聚合流中的一条知乎内容（壳层 DTO，不暴露模块内部模型）。
public struct ZhihuAggregateItem: Identifiable, Sendable {
    public let id: String
    public let authorName: String
    public let title: String
    public let text: String
    public let sourceLabel: String
    public let avatarURL: URL?
    public let date: Date?
    public let imageURLs: [URL]
    // 统一模型字段（2026-12-22 统一架构第 1 步补齐）。
    public let kindLabel: String
    public let authorHeadline: String?
    public let authorBadgeText: String?
    public let voteupCount: Int
    public let commentCount: Int
    public let answerCount: Int
    public let followerCount: Int
    public let actionText: String?
    /// 热榜热度文本（如“1101 万热度”），非热榜为 nil。
    public let metricText: String?
    /// 作者标识（第二包 C 组补）：authorID 为知乎 member id，
    /// authorProfileKey 为 url_token（主页路由键，匿名用户为 nil）。
    /// 旧构造点不传时为空/nil，内容接口在 feed/搜索/相关回答处补齐。
    public let authorID: String
    public let authorProfileKey: String?
    /// 话题名（仅问题详情 topics 字段有来源；feed 条目无话题数据时为空，
    /// 不拿问题标题冒充话题）。
    public let topics: [String]

    public init(
        id: String,
        authorName: String,
        title: String,
        text: String,
        sourceLabel: String,
        avatarURL: URL?,
        date: Date?,
        imageURLs: [URL],
        kindLabel: String = "",
        authorHeadline: String? = nil,
        authorBadgeText: String? = nil,
        voteupCount: Int = 0,
        commentCount: Int = 0,
        answerCount: Int = 0,
        followerCount: Int = 0,
        actionText: String? = nil,
        metricText: String? = nil,
        authorID: String = "",
        authorProfileKey: String? = nil,
        topics: [String] = []
    ) {
        self.id = id
        self.authorName = authorName
        self.title = title
        self.text = text
        self.sourceLabel = sourceLabel
        self.avatarURL = avatarURL
        self.date = date
        self.imageURLs = imageURLs
        self.kindLabel = kindLabel
        self.authorHeadline = authorHeadline
        self.authorBadgeText = authorBadgeText
        self.voteupCount = voteupCount
        self.commentCount = commentCount
        self.answerCount = answerCount
        self.followerCount = followerCount
        self.actionText = actionText
        self.metricText = metricText
        self.authorID = authorID
        self.authorProfileKey = authorProfileKey
        self.topics = topics
    }
}

/// 聚合流一页增量结果：`items` 只含本次新拉到的条目，`nextCursor` 为不透明游标。
public struct ZhihuAggregatePage: Sendable {
    public let items: [ZhihuAggregateItem]
    public let nextCursor: String?
    public let hasMore: Bool

    public init(items: [ZhihuAggregateItem], nextCursor: String?, hasMore: Bool) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}

/// 壳层账号管理页展示用的知乎账号摘要。
public struct ZhihuAccountSummary: Sendable {
    public let name: String?
    public let avatarURL: URL?
    public let isLoggedIn: Bool
    public let detail: String?
    /// 本人 url_token（包 D：我的页点账号进统一用户页）。
    public let profileKey: String?

    public init(
        name: String?, avatarURL: URL?, isLoggedIn: Bool, detail: String?,
        profileKey: String? = nil
    ) {
        self.name = name
        self.avatarURL = avatarURL
        self.isLoggedIn = isLoggedIn
        self.detail = detail
        self.profileKey = profileKey
    }
}


// MARK: - 内容接口 DTO（统一架构第 2 步：知乎拆）
//
// 知乎模块只保留内容接口：登录、feed、详情、评论、搜索热榜数据层。
// 壳层统一 UI 只认以下 DTO，经 App/UnifiedAdapters.swift 转统一模型；
// 模块原生列表/详情 UI（MainTabView/FeedViews/ContentViews/CommentsView）
// 已退出全部用户路径，仅保留文件与版权声明（账号/设置/登录宿主仍用
// AccountViews/WebAuthViews）。连接器有 delete_file，但删文件会连带
// 账号/设置引用，本步停用引用不删文件，收尾步再清。

/// 知乎独立页的 feed 面：首页推荐单流 / 关注流 / 发现精选 / 热榜。
/// following 为包 B 新增：api/v3/moments 关注动态（须登录）。
public enum ZhihuFeedSurface: String, Sendable {
    case home
    case following
    case discover
    case hot
}

/// 搜索结果中的用户摘要。
public struct ZhihuPersonSummary: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let headline: String
    public let avatarURL: URL?
    public let profileKey: String?
}

public struct ZhihuSearchPage: Sendable {
    public let items: [ZhihuAggregateItem]
    public let people: [ZhihuPersonSummary]
    public let nextCursor: String?
    public let hasMore: Bool
}

/// 正文图文块（2026-12-23 知乎重排版）：按 HTML 原顺序拆，
/// 图片留在对应段落下面，长文不再正文一段、图片全堆文末。
public struct ZhihuBodyBlock: Sendable {
    public enum Kind: Sendable { case text, image }
    public let kind: Kind
    public let text: String?
    public let imageURL: URL?
    public let imageWidth: Int?
    public let imageHeight: Int?

    public init(text: String) {
        kind = .text
        self.text = text
        imageURL = nil
        imageWidth = nil
        imageHeight = nil
    }

    public init(imageURL: URL, width: Int?, height: Int?) {
        kind = .image
        text = nil
        self.imageURL = imageURL
        imageWidth = width
        imageHeight = height
    }
}

/// 统一详情 DTO：回答 / 文章 / 想法 / 问题同一结构。
/// bodyText 为保留段落换行的纯文本（搜索/摘要用），imageURLs
/// 为全部配图，bodyBlocks 为图文混排顺序（详情渲染用）。
public struct ZhihuDetailItem: Sendable {
    public let id: String  // "kind:rawID"，与 feed 条目 id 一致
    public let kindLabel: String
    public let title: String
    public let bodyText: String
    public let imageURLs: [URL]
    public let authorName: String
    public let authorHeadline: String?
    public let authorBadgeText: String?
    public let avatarURL: URL?
    public let date: Date?
    public let voteupCount: Int
    public let commentCount: Int
    public let answerCount: Int
    public let followerCount: Int
    public let voteState: Int  // 1 赞同 / -1 反对 / 0 未表态
    public let isLoggedIn: Bool
    public let shareURL: URL?
    /// 问题详情的回答列表（其余形态为空），点开走统一详情。
    public let relatedItems: [ZhihuAggregateItem]
    /// 收藏状态（第 7 步接真接口；想法/问题无收藏接口时恒 false/0）。
    public var isFavorited: Bool = false
    public var favoriteCount: Int = 0
    /// 作者标识（第二包 C 组补）：主页路由键优先 profileKey（url_token），
    /// 匿名用户（id "0"）两者皆空，壳层如实提示无主页。
    public var authorID: String = ""
    public var authorProfileKey: String? = nil
    /// 真话题名：仅问题详情的 topics 字段（questionInclude 含 topics）。
    /// 回答/文章详情接口未返回所属问题话题，保持空，右胶囊不冒充话题；
    /// 回答改带 questionID，右胶囊显示问题标题、点进问题详情。
    public var topics: [String] = []
    /// 回答所属问题 id（右胶囊问题标题路由），其余形态为 nil。
    public var questionID: String? = nil
    /// 图文混排块（HTML 原顺序）；为空时壳层回退旧渲染。
    public var bodyBlocks: [ZhihuBodyBlock] = []
}

/// 作者主页资料 DTO（第二包 C 组：统一作者主页用，
/// 数据来自模块已有 ZhihuAPI.people / memberContentURL）。
public struct ZhihuAuthorDTO: Sendable, Identifiable {
    public let id: String
    public let profileKey: String
    public let name: String
    public let headline: String
    public let description: String
    public let avatarURL: URL?
    public let coverURL: URL?
    public let followerCount: Int
    public let followingCount: Int
    public let answerCount: Int
    public let articleCount: Int
    public let voteupCount: Int
    public let isFollowing: Bool
    /// 是否本人（包 D 关注钮守卫）。
    public let isSelf: Bool
}

/// 作者主页内容面：回答 / 文章分页。
public enum ZhihuAuthorContentKind: String, Sendable, CaseIterable {
    case answers
    case articles
}

public struct ZhihuAuthorContentPage: Sendable {
    public let items: [ZhihuAggregateItem]
    public let nextCursor: String?
    public let hasMore: Bool
}

/// 我关注的用户一页（包 E 关注用户聚合页；cursor 为 paging.next
/// 不透明地址，totalCount 为 paging.totals，拿不到为 nil）。
public struct ZhihuFollowingUsersPage: Sendable {
    public let people: [ZhihuPersonSummary]
    public let nextCursor: String?
    public let hasMore: Bool
    public let totalCount: Int?
}

/// 收藏夹 DTO（统一详情收藏面板用）。
public struct ZhihuFavoriteFolder: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let isPublic: Bool
    public let itemCount: Int
    public let isFavorited: Bool
}

/// 统一评论 DTO（楼中楼递归）。
public final class ZhihuCommentItem: Identifiable, @unchecked Sendable {
    public let id: String
    public let authorName: String
    public let avatarURL: URL?
    public let text: String
    public let imageURL: URL?
    public let likeCount: Int
    public let liked: Bool
    public let date: Date?
    public let replyToName: String?
    public let authorTag: String?
    public let childCount: Int
    public var children: [ZhihuCommentItem]
    /// 评论作者标识（第二包 C 组补，点头像进主页用）。
    public var authorID: String = ""
    public var authorProfileKey: String? = nil

    public init(
        id: String, authorName: String, avatarURL: URL?, text: String,
        imageURL: URL?, likeCount: Int, liked: Bool, date: Date?,
        replyToName: String?, authorTag: String?, childCount: Int,
        children: [ZhihuCommentItem]
    ) {
        self.id = id
        self.authorName = authorName
        self.avatarURL = avatarURL
        self.text = text
        self.imageURL = imageURL
        self.likeCount = likeCount
        self.liked = liked
        self.date = date
        self.replyToName = replyToName
        self.authorTag = authorTag
        self.childCount = childCount
        self.children = children
    }
}

public struct ZhihuCommentsPage: Sendable {
    public let items: [ZhihuCommentItem]
    public let nextCursor: String?
    public let hasMore: Bool
}
