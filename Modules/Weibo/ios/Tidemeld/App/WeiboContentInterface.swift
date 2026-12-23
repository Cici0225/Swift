import Foundation
import Observation
import SwiftUI
import UIKit

// 微博内容接口（统一架构第 4 步：微博拆）。
//
// 壳层统一微博页只经这里拿 DTO（feed/搜索热榜/详情/评论/通知/登录
// 状态），模块原生 UI 退出微博用户路径；X 独立页仍走 RootView，
// 与微博共用 AppGraph（拆 X 时在此预留解耦：本文件只碰微博
// session/api，不碰 X 状态）。文件保留原生 UI 待收尾清理，版权声明不变。

// MARK: - 壳层控制通道（与 ZhihuShellController 同构）

public enum WeiboShellTab: Hashable, CaseIterable, Sendable {
    case home
    case following
    case search
    case account
}

@MainActor
@Observable
public final class WeiboShellController {
    public init() {}

    public var selected: WeiboShellTab = .home
    /// 聚合搜索点微博热词时带入的查询词，统一搜索页消费后清空。
    public var pendingSearchQuery: String?
    /// 壳层右上 + 发微博请求计数，统一微博页观察后唤起发布/登录。
    public var composeRequest = 0
    public var onDetailVisibilityChanged: ((Bool) -> Void)?

    /// 由壳层统一微博页注册：根部时滚回顶部，详情页时回到根部。
    @ObservationIgnored public var reselectHandler: (@MainActor () -> Void)?

    public func reselect() {
        reselectHandler?()
    }
}

// MARK: - DTO

public struct WeiboMediaDTO: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case image, video }
    public let kind: Kind
    public let url: URL
    public let thumbnailURL: URL?
    public let width: Int?
    public let height: Int?
    public let durationSeconds: Int?
    /// 平台标记敏感（X possibly_sensitive）；微博恒 false。
    public let isSensitive: Bool

    public init(
        kind: Kind, url: URL, thumbnailURL: URL? = nil,
        width: Int? = nil, height: Int? = nil, durationSeconds: Int? = nil,
        isSensitive: Bool = false
    ) {
        self.kind = kind
        self.url = url
        self.thumbnailURL = thumbnailURL
        self.width = width
        self.height = height
        self.durationSeconds = durationSeconds
        self.isSensitive = isSensitive
    }
}

/// 一条微博的壳层投影；quoted 递归（转发链），详情页可逐层展开。
public final class WeiboPostDTO: Sendable, Identifiable {
    public let id: String
    /// 来源账号 id（"weibo:<uid>"）；游客为 ""。
    public let owner: String
    public let authorID: String
    public let authorName: String
    public let authorAvatarURL: URL?
    public let authorVerified: Bool
    public let date: Date?
    /// 纯文本正文（HTML 已摊平，@/#话题#/链接保留文字）。
    public let text: String
    /// 来源文案（如"微博网页版"）与发布地，无则 nil。
    public let sourceText: String?
    public let region: String?
    public let media: [WeiboMediaDTO]
    public let repostsCount: Int
    public let commentsCount: Int
    public let likesCount: Int
    public let liked: Bool
    public let quoted: WeiboPostDTO?
    /// 广告/置顶标记（包 C）：沿用现有微博流处理——打标签不隐藏。
    public let isAd: Bool
    public let isPinned: Bool
    /// 作者是否已关注（推荐流过滤已关注用）。
    public let authorFollowing: Bool

    public init(
        id: String, owner: String, authorID: String, authorName: String,
        authorAvatarURL: URL?, authorVerified: Bool, date: Date?, text: String,
        sourceText: String?, region: String?, media: [WeiboMediaDTO],
        repostsCount: Int, commentsCount: Int, likesCount: Int, liked: Bool,
        quoted: WeiboPostDTO?, isAd: Bool = false, isPinned: Bool = false,
        authorFollowing: Bool = false
    ) {
        self.id = id
        self.owner = owner
        self.authorID = authorID
        self.authorName = authorName
        self.authorAvatarURL = authorAvatarURL
        self.authorVerified = authorVerified
        self.date = date
        self.text = text
        self.sourceText = sourceText
        self.region = region
        self.media = media
        self.repostsCount = repostsCount
        self.commentsCount = commentsCount
        self.likesCount = likesCount
        self.liked = liked
        self.quoted = quoted
        self.isAd = isAd
        self.isPinned = isPinned
        self.authorFollowing = authorFollowing
    }
}

public struct WeiboPostPage: Sendable {
    public let items: [WeiboPostDTO]
    public let nextCursor: String?
    public let hasMore: Bool

    public init(items: [WeiboPostDTO], nextCursor: String?, hasMore: Bool) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}

public final class WeiboCommentDTO: Sendable, Identifiable {
    public let id: String
    public let authorID: String
    public let authorName: String
    public let authorAvatarURL: URL?
    public let date: Date?
    public let text: String
    public let sourceText: String?
    public let imageURLs: [URL]
    public let likesCount: Int
    public let liked: Bool
    /// 楼中楼预览（完整列表走 commentRepliesPage）。
    public let children: [WeiboCommentDTO]
    public let childCount: Int

    public init(
        id: String, authorID: String, authorName: String, authorAvatarURL: URL?,
        date: Date?, text: String, sourceText: String?, imageURLs: [URL],
        likesCount: Int, liked: Bool, children: [WeiboCommentDTO], childCount: Int
    ) {
        self.id = id
        self.authorID = authorID
        self.authorName = authorName
        self.authorAvatarURL = authorAvatarURL
        self.date = date
        self.text = text
        self.sourceText = sourceText
        self.imageURLs = imageURLs
        self.likesCount = likesCount
        self.liked = liked
        self.children = children
        self.childCount = childCount
    }
}

public struct WeiboCommentPage: Sendable {
    public let items: [WeiboCommentDTO]
    public let nextCursor: String?
    public let hasMore: Bool
    public let total: Int?

    public init(items: [WeiboCommentDTO], nextCursor: String?, hasMore: Bool, total: Int?) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
        self.total = total
    }
}

public enum WeiboNoticeKindDTO: String, CaseIterable, Sendable, Hashable {
    case comments
    case mentionStatuses
    case mentionComments
    case likes

    public var label: String {
        switch self {
        case .comments: "评论"
        case .mentionStatuses: "@我的微博"
        case .mentionComments: "@我的评论"
        case .likes: "赞"
        }
    }
}

public struct WeiboNoticeDTO: Sendable, Identifiable {
    public let id: String
    public let kind: WeiboNoticeKindDTO
    public let actorID: String
    public let actorName: String
    public let actorAvatarURL: URL?
    public let date: Date?
    /// 摘要：评论正文 / 点赞说明 / @微博正文。
    public let summary: String
    /// 点开目标微博（统一详情路由），无则 nil。
    public let targetPost: WeiboPostDTO?

    public init(
        id: String, kind: WeiboNoticeKindDTO, actorID: String, actorName: String,
        actorAvatarURL: URL?, date: Date?, summary: String, targetPost: WeiboPostDTO?
    ) {
        self.id = id
        self.kind = kind
        self.actorID = actorID
        self.actorName = actorName
        self.actorAvatarURL = actorAvatarURL
        self.date = date
        self.summary = summary
        self.targetPost = targetPost
    }
}

public struct WeiboNoticePage: Sendable {
    public let items: [WeiboNoticeDTO]
    public let nextCursor: String?
    public let hasMore: Bool

    public init(items: [WeiboNoticeDTO], nextCursor: String?, hasMore: Bool) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}

public struct WeiboHotItemDTO: Sendable, Identifiable, Hashable {
    public let word: String
    public let query: String
    public let rank: Int?
    public let heat: Int64?
    public let badge: String?
    public let isPinned: Bool

    public var id: String { "\(isPinned ? "pin" : "\(rank ?? 0)"):\(query)" }

    public init(
        word: String, query: String, rank: Int?, heat: Int64?, badge: String?,
        isPinned: Bool
    ) {
        self.word = word
        self.query = query
        self.rank = rank
        self.heat = heat
        self.badge = badge
        self.isPinned = isPinned
    }
}

/// 作者主页资料 DTO（第二包 C 组：统一作者主页用）。
/// 数据来自模块已有 `fetchProfile(uid:screenName:)`，不新增接口猜测。
public struct WeiboAuthorDTO: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let avatarURL: URL?
    public let verified: Bool
    public let description: String?
    public let location: String?
    public let verifiedReason: String?
    public let coverURL: URL?
    public let followersCount: Int?
    public let friendsCount: Int?
    public let statusesCount: Int?
    public let following: Bool
    public let followsMe: Bool
    /// 是否本人（包 D 关注钮守卫：本人不显示关注钮）。
    public let isSelf: Bool

    public init(
        id: String, name: String, avatarURL: URL?, verified: Bool,
        description: String?, location: String?, verifiedReason: String?,
        coverURL: URL?, followersCount: Int?, friendsCount: Int?,
        statusesCount: Int?, following: Bool, followsMe: Bool,
        isSelf: Bool = false
    ) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
        self.verified = verified
        self.description = description
        self.location = location
        self.verifiedReason = verifiedReason
        self.coverURL = coverURL
        self.followersCount = followersCount
        self.friendsCount = friendsCount
        self.statusesCount = statusesCount
        self.following = following
        self.followsMe = followsMe
        self.isSelf = isSelf
    }
}

/// 作者主页一页：资料 + 帖子分页（cursor 为页码字符串）。
public struct WeiboAuthorPageDTO: Sendable {
    public let profile: WeiboAuthorDTO
    public let items: [WeiboPostDTO]
    public let nextCursor: String?
    public let hasMore: Bool

    public init(
        profile: WeiboAuthorDTO, items: [WeiboPostDTO],
        nextCursor: String?, hasMore: Bool
    ) {
        self.profile = profile
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}

/// 我关注的用户一页（包 E 关注用户聚合页；cursor 为页码字符串，
/// totalCount 为服务端 total_number，拿不到为 nil 不编造）。
public struct WeiboFollowingUsersPage: Sendable {
    public let items: [WeiboAuthorDTO]
    public let nextCursor: String?
    public let hasMore: Bool
    public let totalCount: Int?

    public init(
        items: [WeiboAuthorDTO], nextCursor: String?, hasMore: Bool,
        totalCount: Int?
    ) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
        self.totalCount = totalCount
    }
}

// MARK: - 内容接口

extension WeiboEntry {
    public static var isWeiboLoggedIn: Bool {
        ensureGraph().session.state.uid != nil
    }

    /// 首页关注流一页（与聚合共用 aggregatePage 的取数与缓存，
    /// 这里投影为递归 DTO）。游客为 guestTimeline 首屏、无分页。
    public static func homePage(cursor: String?) async throws -> WeiboPostPage {
        let graph = ensureGraph()
        if let uid = graph.session.state.uid {
            let page = try await graph.api.fetchHomeTimeline(uid: uid, maxId: cursor)
            cacheAggregateStatuses(page.items)
            return WeiboPostPage(
                items: page.items.map { dto(of: $0, owner: "weibo:\(uid)") },
                nextCursor: page.nextCursor, hasMore: page.nextCursor != nil)
        }
        guard cursor == nil else {
            return WeiboPostPage(items: [], nextCursor: nil, hasMore: false)
        }
        try await graph.guestTimeline.refresh()
        if graph.guestTimeline.state.list == nil {
            try await graph.guestTimeline.refresh()
        }
        cacheAggregateStatuses(graph.guestTimeline.items)
        return WeiboPostPage(
            items: graph.guestTimeline.items.map { dto(of: $0, owner: "") },
            nextCursor: nil, hasMore: false)
    }

    /// 首页推荐态一页（包 C 降级源）：hottimeline 热门/发现流，
    /// 与关注流同域同形状；假游标截断在 API 层（游标为 1/不变/空
    /// 即无更多），刷新换一批。游客沿用 guestTimeline 首屏——
    /// m.weibo.cn containerid=102803 即同一热门内容，无分页。
    public static func recommendPage(cursor: String?) async throws -> WeiboPostPage {
        let graph = ensureGraph()
        if let uid = graph.session.state.uid {
            let page = try await graph.api.fetchHotTimeline(maxId: cursor)
            cacheAggregateStatuses(page.items)
            return WeiboPostPage(
                items: page.items.map { dto(of: $0, owner: "weibo:\(uid)") },
                nextCursor: page.nextCursor, hasMore: page.nextCursor != nil)
        }
        guard cursor == nil else {
            return WeiboPostPage(items: [], nextCursor: nil, hasMore: false)
        }
        try await graph.guestTimeline.refresh()
        if graph.guestTimeline.state.list == nil {
            try await graph.guestTimeline.refresh()
        }
        cacheAggregateStatuses(graph.guestTimeline.items)
        return WeiboPostPage(
            items: graph.guestTimeline.items.map { dto(of: $0, owner: "") },
            nextCursor: nil, hasMore: false)
    }

    /// 详情：全文正文 + 当前计数 + 新签视频地址。owner 是其它未过期
    /// 微博账号时走该账号的 api；取不到时回退聚合缓存投影。
    public static func detail(id: String, owner: String) async throws -> WeiboPostDTO {
        let graph = ensureGraph()
        let api: WeiboAPI
        if owner.isEmpty || owner == graph.session.state.uid.map({ "weibo:\($0)" }) {
            api = graph.api
        } else if let scoped = graph.forAccount(owner) {
            api = scoped.api
        } else if let cached = aggregateStatuses[id] {
            return dto(of: cached, owner: owner)
        } else {
            throw WeiboError.api("来源账号不可用")
        }
        do {
            let status = try await api.fetchStatus(id)
            cacheAggregateStatuses([status])
            return dto(of: status, owner: owner)
        } catch {
            if let cached = aggregateStatuses[id] {
                return dto(of: cached, owner: owner)
            }
            throw error
        }
    }

    /// 评论一页（hot 按热度 / time 按时间）。
    public static func commentsPage(
        statusID: String, authorID: String, cursor: String?, hot: Bool
    ) async throws -> WeiboCommentPage {
        let page = try await ensureGraph().api.fetchComments(
            statusId: statusID, authorId: authorID,
            order: hot ? .hot : .time, maxId: cursor)
        return WeiboCommentPage(
            items: page.items.map(dto(of:)),
            nextCursor: page.nextCursor, hasMore: page.nextCursor != nil,
            total: page.total)
    }

    /// 楼中楼回复一页。
    public static func commentRepliesPage(
        commentID: String, authorID: String, cursor: String?
    ) async throws -> WeiboCommentPage {
        let page = try await ensureGraph().api.fetchReplies(
            commentId: commentID, authorId: authorID, maxId: cursor)
        return WeiboCommentPage(
            items: page.items.map(dto(of:)),
            nextCursor: page.nextCursor, hasMore: page.nextCursor != nil,
            total: page.total)
    }

    /// 热搜榜（置顶 + 榜单，带排名/热度/角标）。
    public static func hotSearchItems() async throws -> [WeiboHotItemDTO] {
        let hot = try await ensureGraph().api.fetchHotSearch()
        return hot.pinned.map { dto(of: $0, pinned: true) }
            + hot.items.map { dto(of: $0, pinned: false) }
    }

    /// 搜索微博一页（cursor 为页码字符串）。游客无搜索接口，抛错由
    /// 壳层提示登录（原原生页游客走网页搜索，统一页不嵌网页）。
    public static func searchPage(query: String, cursor: String?) async throws -> WeiboPostPage {
        let graph = ensureGraph()
        guard let uid = graph.session.state.uid else {
            throw WeiboError.api("登录后可搜索微博")
        }
        let page = Int(cursor ?? "1") ?? 1
        let results = try await graph.api.searchStatuses(query, page: page)
        cacheAggregateStatuses(results.statuses.items)
        return WeiboPostPage(
            items: results.statuses.items.map { dto(of: $0, owner: "weibo:\(uid)") },
            nextCursor: results.statuses.nextCursor,
            hasMore: results.statuses.nextCursor != nil)
    }

    /// 消息通知一页（四类）。取列表即在微博侧标已读，与原生页一致；
    /// 之后刷新未读角标。
    public static func noticesPage(
        kind: WeiboNoticeKindDTO, cursor: String?
    ) async throws -> WeiboNoticePage {
        let graph = ensureGraph()
        guard let uid = graph.session.state.uid else {
            throw WeiboError.api("登录后可查看消息")
        }
        let owner = "weibo:\(uid)"
        let page: WeiboNoticePage
        switch kind {
        case .comments:
            let raw = try await graph.api.fetchCommentNotices(maxId: cursor)
            page = WeiboNoticePage(
                items: raw.items.map { dto(of: $0, kind: kind, owner: owner) },
                nextCursor: raw.nextCursor, hasMore: raw.nextCursor != nil)
        case .mentionComments:
            let raw = try await graph.api.fetchMentionComments(maxId: cursor)
            page = WeiboNoticePage(
                items: raw.items.map { dto(of: $0, kind: kind, owner: owner) },
                nextCursor: raw.nextCursor, hasMore: raw.nextCursor != nil)
        case .mentionStatuses:
            let raw = try await graph.api.fetchMentionStatuses(maxId: cursor)
            cacheAggregateStatuses(raw.items)
            page = WeiboNoticePage(
                items: raw.items.map { status in
                    WeiboNoticeDTO(
                        id: status.id, kind: kind,
                        actorID: status.user?.id ?? "",
                        actorName: status.user?.screenName ?? "",
                        actorAvatarURL: status.user?.avatarURL.flatMap { URL(string: $0) },
                        date: status.createdAt,
                        summary: plainStatusText(status.text),
                        targetPost: dto(of: status, owner: owner))
                },
                nextCursor: raw.nextCursor, hasMore: raw.nextCursor != nil)
        case .likes:
            let raw = try await graph.api.fetchLikeNotices(maxId: cursor)
            page = WeiboNoticePage(
                items: raw.items.map { notice in
                    WeiboNoticeDTO(
                        id: notice.id, kind: kind,
                        actorID: notice.user?.id ?? "",
                        actorName: notice.user?.screenName ?? "",
                        actorAvatarURL: notice.user?.avatarURL.flatMap { URL(string: $0) },
                        date: notice.createdAt,
                        summary: notice.comment.map { "赞了你的评论：\(plainStatusText($0.text))" }
                            ?? "赞了你的微博",
                        targetPost: notice.status.map { dto(of: $0, owner: owner) })
                },
                nextCursor: raw.nextCursor, hasMore: raw.nextCursor != nil)
        }
        // 列表已取，该类在微博侧已读：本地角标同步清掉这一类。
        graph.unread.markRead(noticeKind(of: kind))
        notifyUnread(graph.unread.state.total)
        return page
    }

    public static func likeStatus(id: String, liked: Bool) async throws {
        try await ensureGraph().api.likeStatus(id, liked: liked)
    }

    public static func likeComment(id: String, liked: Bool) async throws {
        try await ensureGraph().api.likeComment(id, liked: liked)
    }

    /// 作者主页：by uid（详情左胶囊/评论作者）或 by screenName
    /// （正文 @提及只带名字）。先解析资料拿到 uid，再拉帖子一页；
    /// cursor 为页码字符串，nil 取第一页。
    public static func authorPage(
        uid: String?, screenName: String?, cursor: String?
    ) async throws -> WeiboAuthorPageDTO {
        let graph = ensureGraph()
        let cleanUID = uid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = screenName?
            .trimmingCharacters(in: CharacterSet(charactersIn: "@ \t\n"))
        guard (cleanUID?.isEmpty == false) || (cleanName?.isEmpty == false) else {
            throw WeiboError.api("缺少作者标识")
        }
        let profile = try await graph.api.fetchProfile(
            uid: cleanUID?.isEmpty == false ? cleanUID : nil,
            screenName: cleanUID?.isEmpty == false ? nil : cleanName)
        let page = try await authorPostsPage(
            uid: profile.user.id, cursor: cursor)
        return WeiboAuthorPageDTO(
            profile: dto(of: profile), items: page.items,
            nextCursor: page.nextCursor, hasMore: page.hasMore)
    }

    /// 作者帖子分页（已知 uid 时续拉，不重复拉资料）。
    public static func authorPostsPage(uid: String, cursor: String?)
        async throws -> WeiboPostPage
    {
        let graph = ensureGraph()
        let pageNumber = max(1, Int(cursor ?? "1") ?? 1)
        let page = try await graph.api.fetchUserStatuses(uid: uid, page: pageNumber)
        cacheAggregateStatuses(page.items)
        let owner = graph.session.state.uid.map { "weibo:\($0)" } ?? ""
        return WeiboPostPage(
            items: page.items.map { dto(of: $0, owner: owner) },
            nextCursor: page.nextCursor, hasMore: page.nextCursor != nil)
    }

    /// 发评论 / 回复评论（用户点击触发；模块已有 postComment）。
    /// 未登录直接抛错由壳层如实提示，不自动登录、不重试发送。
    public static func postComment(
        statusID: String, text: String, replyToCommentID: String?
    ) async throws -> WeiboCommentDTO? {
        let graph = ensureGraph()
        guard graph.session.state.uid != nil else {
            throw WeiboError.api("登录微博后可评论")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw WeiboError.api("评论内容为空")
        }
        let comment = try await graph.api.postComment(
            statusId: statusID, text: trimmed, replyTo: replyToCommentID)
        return comment.map(dto(of:))
    }

    /// 本人资料（包 D：我的页微博头像/昵称补全，只拉资料
    /// 不拉帖子）。未登录抛错，壳层静默降级占位图标。
    public static func ownProfile() async throws -> WeiboAuthorDTO {
        let graph = ensureGraph()
        guard let uid = graph.session.state.uid else {
            throw WeiboError.api("请先登录微博")
        }
        return dto(of: try await graph.api.fetchProfile(uid: uid))
    }

    /// 关注 / 取关（包 D：统一用户页关注钮，用户点击触发、单发
    /// 不重试）。模块 changeUserRelationship 已含回读校验与账号
    /// 切换守卫；未登录 / 对自己操作直接抛错由壳层提示。
    /// 返回回读确认后的 following 状态。
    public static func setFollowing(uid: String, following: Bool) async throws -> Bool {
        let graph = ensureGraph()
        guard let ownUID = graph.session.state.uid else {
            throw WeiboError.api("登录微博后可关注")
        }
        let target = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw WeiboError.api("缺少作者标识") }
        guard target != ownUID else { throw WeiboError.api("不能关注自己") }
        let result = try await graph.api.changeUserRelationship(
            uid: target, following: following,
            isCurrent: { await MainActor.run { ensureGraph().session.state.uid == ownUID } })
        return result.following
    }

    /// 我关注的用户一页（包 E）：ajax/friendships/friends，
    /// page 递增分页（语义真机未验，见 WeiboAPI.fetchFollowing
    /// 注释）；未登录抛错由壳层分区占位提示登录，不冒充空列表。
    /// 只读列表，不做批量取关等写操作。
    public static func followingUsersPage(cursor: String?)
        async throws -> WeiboFollowingUsersPage
    {
        let graph = ensureGraph()
        guard let uid = graph.session.state.uid else {
            throw WeiboError.api("请先登录微博")
        }
        return try await relationshipsPage(uid: uid, fans: false, cursor: cursor)
    }

    /// 任意用户关注/粉丝一页（用户页计数点开）：登录态只作
    /// 通道，uid 为目标用户；未登录抛错由壳层占位。
    public static func relationshipsPage(uid: String, fans: Bool, cursor: String?)
        async throws -> WeiboFollowingUsersPage
    {
        let graph = ensureGraph()
        guard graph.session.state.uid != nil else {
            throw WeiboError.api("请先登录微博")
        }
        let target = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw WeiboError.api("缺少作者标识") }
        let pageNumber = max(1, Int(cursor ?? "1") ?? 1)
        let page = try await graph.api.fetchRelationships(
            uid: target, fans: fans, page: pageNumber)
        return WeiboFollowingUsersPage(
            items: page.items.map(dto(of:)),
            nextCursor: page.nextCursor, hasMore: page.nextCursor != nil,
            totalCount: page.total)
    }

    // 接口实况（第二包 C 组核查）：模块/API 内无微博收藏
    // favorites create/destroy 或等价端点（只有点赞 setLike/cancelLike
    // 与 X 的 FavoriteTweet，那是点赞不是收藏）。不猜未验证端点，
    // 壳层走本地收藏夹持久化并标注「本地收藏」。

    /// 未读角标刷新（统一微博页/壳层在打开与回前台时调用；
    /// 原生 RootView 不再是微博入口，不能只靠它驱动）。
    public static func refreshUnread() {
        let graph = ensureGraph()
        Task { @MainActor in
            await graph.unread.check(minInterval: unreadRecheckInterval)
            notifyUnread(graph.unread.state.total)
        }
    }

    // MARK: 登录 / 账号 / 发布宿主（统一微博页用，模块只剩这些宿主）

    /// 登录页宿主（直达微博官方登录网页，与原 showLogin 同一页）。
    public static func makeLoginViewController(feed: String) -> UIViewController {
        let graph = ensureGraph()
        graph.router.loginPlatform = SocialPlatform(rawValue: feed.lowercased())
        let view = LoginFlowPage()
            .environment(graph)
            // 阶段0止血：LoginPage 内 ToastHost 读 @Environment(Toasts.self)，
            // 漏注入一渲染即 fatal error（添加微博/X 账号闪退根因）。
            .environment(graph.toasts)
            .tint(AppTheme.accent)
            .preferredColorScheme(graph.settings.settings.themeMode.colorScheme)
        return UIHostingController(rootView: view)
    }

    /// 账号管理宿主（自带导航栈，内部呈现复用 Presentations）。
    public static func makeAccountsViewController() -> UIViewController {
        let graph = ensureGraph()
        graph.router.externalPath = []
        let view = ExternalAccountsHost()
            .environment(graph)
            .environment(graph.toasts)
        return UIHostingController(rootView: view)
    }

    /// 发微博宿主（未登录时壳层改走登录宿主）。
    public static func makeComposeViewController() -> UIViewController {
        let graph = ensureGraph()
        let view = ComposePage()
            .environment(graph)
            .environment(graph.toasts)
            .tint(AppTheme.accent)
            .preferredColorScheme(graph.settings.settings.themeMode.colorScheme)
        return UIHostingController(rootView: view)
    }

    // MARK: DTO 投影

    private static func noticeKind(of kind: WeiboNoticeKindDTO) -> NoticeKind {
        switch kind {
        case .comments: .comments
        case .mentionStatuses: .mentionStatuses
        case .mentionComments: .mentionComments
        case .likes: .likes
        }
    }

    private static func dto(of profile: UserProfile) -> WeiboAuthorDTO {
        WeiboAuthorDTO(
            id: profile.user.id, name: profile.user.screenName,
            avatarURL: profile.user.avatarURL.flatMap { URL(string: $0) },
            verified: profile.user.verifiedType != nil,
            description: profile.description, location: profile.location,
            verifiedReason: profile.verifiedReason,
            coverURL: profile.coverURL.flatMap { URL(string: $0) },
            followersCount: profile.followersCount.map { Int(clamping: $0) },
            friendsCount: profile.friendsCount.map { Int(clamping: $0) },
            statusesCount: profile.statusesCount.map { Int(clamping: $0) },
            following: profile.following, followsMe: profile.followsMe,
            isSelf: ensureGraph().session.state.uid == profile.user.id)
    }

    private static func dto(of item: HotSearchItem, pinned: Bool) -> WeiboHotItemDTO {
        WeiboHotItemDTO(
            word: item.word, query: item.query, rank: item.rank,
            heat: item.heat, badge: item.badge, isPinned: pinned)
    }

    private static func dto(of notice: CommentNotice, kind: WeiboNoticeKindDTO, owner: String)
        -> WeiboNoticeDTO
    {
        WeiboNoticeDTO(
            id: notice.id, kind: kind,
            actorID: notice.comment.user?.id ?? "",
            actorName: notice.comment.user?.screenName ?? "",
            actorAvatarURL: notice.comment.user?.avatarURL.flatMap { URL(string: $0) },
            date: notice.comment.createdAt,
            summary: plainStatusText(notice.comment.text),
            targetPost: notice.status.map { dto(of: $0, owner: owner) })
    }

    private static func dto(of comment: Comment) -> WeiboCommentDTO {
        WeiboCommentDTO(
            id: comment.id,
            authorID: comment.user?.id ?? "",
            authorName: comment.user?.screenName ?? "",
            authorAvatarURL: comment.user?.avatarURL.flatMap { URL(string: $0) },
            date: comment.createdAt,
            text: plainStatusText(comment.text),
            sourceText: comment.source,
            imageURLs: comment.pics.compactMap { URL(string: $0.variant(for: 400).url) },
            likesCount: comment.likesCount,
            liked: comment.liked,
            children: comment.replies.map(dto(of:)),
            childCount: comment.replyCount)
    }

    private static func dto(of status: Status, owner: String) -> WeiboPostDTO {
        var media: [WeiboMediaDTO] = []
        if status.mixedMedia.isEmpty {
            media += status.pics.map(mediaDTO(of:))
            if let video = status.video { media.append(mediaDTO(of: video)) }
        } else {
            for item in status.mixedMedia {
                switch item {
                case .pic(let pic): media.append(mediaDTO(of: pic))
                case .video(let video): media.append(mediaDTO(of: video))
                }
            }
        }
        return WeiboPostDTO(
            id: status.id, owner: owner,
            authorID: status.user?.id ?? "",
            authorName: status.user?.screenName ?? "",
            authorAvatarURL: status.user?.avatarURL.flatMap { URL(string: $0) },
            authorVerified: status.user?.verifiedType != nil,
            date: status.createdAt,
            text: plainStatusText(status.text),
            sourceText: status.source,
            region: status.region,
            media: media,
            repostsCount: status.repostsCount,
            commentsCount: status.commentsCount,
            likesCount: status.likesCount,
            liked: status.liked,
            quoted: status.retweeted.map { dto(of: $0, owner: owner) },
            isAd: status.isAd, isPinned: status.pinned,
            authorFollowing: status.user?.following == true)
    }

    private static func mediaDTO(of pic: PicInfo) -> WeiboMediaDTO {
        let variant = pic.variant(for: 800)
        return WeiboMediaDTO(
            kind: .image,
            url: URL(string: variant.url) ?? URL(string: "about:blank")!,
            thumbnailURL: URL(string: pic.variant(for: 400).url),
            width: variant.width > 0 ? variant.width : nil,
            height: variant.height > 0 ? variant.height : nil)
    }

    private static func mediaDTO(of video: VideoInfo) -> WeiboMediaDTO {
        let cover = video.coverURL.flatMap { URL(string: $0) }
        let stream = video.streamURLs.first.flatMap { URL(string: $0) }
        return WeiboMediaDTO(
            kind: .video,
            url: stream ?? cover ?? URL(string: "about:blank")!,
            thumbnailURL: cover,
            width: nil, height: nil,
            durationSeconds: video.duration)
    }
}

private struct ExternalAccountsHost: View {
    @Environment(AppGraph.self) private var graph
    @Namespace private var media
    @State private var imageSources = ImageTransitionSources()

    var body: some View {
        NavigationStack(path: graph.router.externalPathBinding) {
            AccountsPage()
                .navigationTitle("账号")
                .navigationBarTitleDisplayMode(.inline)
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
        .onDisappear { WeiboEntry.clearExternalDetail() }
    }
}
