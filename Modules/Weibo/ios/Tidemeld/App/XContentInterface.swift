import Foundation
import SwiftUI
import UIKit

// X 内容接口（统一架构第 7 步：X 拆）。
//
// 壳层统一 X 页只经这里拿 DTO（时间线/搜索/趋势/详情回复串/作者帖子/
// 点赞转发/登录状态），模块原生 UI 退出 X 用户路径；文件保留待收尾清理，
// 版权声明不变。与微博共用 AppGraph，但本文件只碰 X 账号与 xAPI，
// 不碰微博 session/api（解耦预留落地）。
//
// 接口实况（不编造）：
// - 时间线双态（包 B）：关注 HomeLatestTimeline（chronological）+
//   为你 HomeTimeline（x-web.json 录制值，queryId 404/422 自愈）。
// - 通知/私信/关注话题/收藏（bookmark）均无接口：壳层如实占位，
//   绝不借微博会话顶替（第 6 步错接在此根除）。
// - 搜索/趋势走 1.1 REST（见 XWebAPI.search/trends 注释）。

// MARK: - DTO

/// 一条 X 帖子的壳层投影；quoted 递归（引用帖），详情页可逐层展开。
public final class XPostDTO: Sendable, Identifiable {
    /// 原帖 id（转发时为被转原帖 id，与详情/点赞路由一致）。
    public let id: String
    /// 来源账号 id（"x:<uid>"）。
    public let owner: String
    public let authorID: String
    public let authorName: String
    public let handle: String
    public let authorAvatarURL: URL?
    public let date: Date?
    public let text: String
    public let media: [WeiboMediaDTO]
    public let repliesCount: Int
    public let repostsCount: Int
    public let likesCount: Int
    public let liked: Bool
    public let reposted: Bool
    public let quoted: XPostDTO?
    /// 转发者名（repost 上下文），非转发为 nil。
    public let repostedByName: String?
    /// 回复目标帖 id / @对象（回复串上下文）。
    public let replyToID: String?
    public let replyToHandles: [String]
    /// possibly_sensitive 等平台敏感标记（媒体遮罩 + 全局开关）。
    public let isSensitive: Bool
    public let isPinned: Bool

    public init(
        id: String, owner: String, authorID: String, authorName: String,
        handle: String, authorAvatarURL: URL?, date: Date?, text: String,
        media: [WeiboMediaDTO], repliesCount: Int, repostsCount: Int,
        likesCount: Int, liked: Bool, reposted: Bool, quoted: XPostDTO?,
        repostedByName: String?, replyToID: String?, replyToHandles: [String],
        isSensitive: Bool, isPinned: Bool
    ) {
        self.id = id
        self.owner = owner
        self.authorID = authorID
        self.authorName = authorName
        self.handle = handle
        self.authorAvatarURL = authorAvatarURL
        self.date = date
        self.text = text
        self.media = media
        self.repliesCount = repliesCount
        self.repostsCount = repostsCount
        self.likesCount = likesCount
        self.liked = liked
        self.reposted = reposted
        self.quoted = quoted
        self.repostedByName = repostedByName
        self.replyToID = replyToID
        self.replyToHandles = replyToHandles
        self.isSensitive = isSensitive
        self.isPinned = isPinned
    }
}

public struct XPostPage: Sendable {
    public let items: [XPostDTO]
    public let nextCursor: String?
    public let hasMore: Bool

    public init(items: [XPostDTO], nextCursor: String?, hasMore: Bool) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}

/// 详情一页：祖先链（被回复的帖）+ 焦点帖 + 回复串一页。
public struct XConversationDTO: Sendable {
    public let post: XPostDTO?
    public let ancestors: [XPostDTO]
    public let replies: [XPostDTO]
    public let nextCursor: String?
    public let hasMore: Bool

    public init(
        post: XPostDTO?, ancestors: [XPostDTO], replies: [XPostDTO],
        nextCursor: String?, hasMore: Bool
    ) {
        self.post = post
        self.ancestors = ancestors
        self.replies = replies
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }
}

/// X 作者资料 DTO（包 D：统一用户页头图/简介/计数/关注态）。
/// 数据来自模块已有 XWebAPI.profile 解析（UserByRestId /
/// UserByScreenName），此前壳层只拼空 profile。
public struct XAuthorDTO: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let handle: String
    public let avatarURL: URL?
    public let coverURL: URL?
    public let description: String?
    public let location: String?
    public let followersCount: Int?
    public let followingCount: Int?
    public let postsCount: Int?
    public let following: Bool
    public let followsMe: Bool
    public let verified: Bool
    public let isProtected: Bool
    /// 是否本人（关注钮守卫）。
    public let isSelf: Bool
    /// 受保护账号关注请求待确认（「已请求」态）；资料接口不带
    /// 此标志，关注写操作回读后由 xSetFollowing 返回。
    public let isRequested: Bool

    public init(
        id: String, name: String, handle: String, avatarURL: URL?,
        coverURL: URL?, description: String?, location: String?,
        followersCount: Int?, followingCount: Int?, postsCount: Int?,
        following: Bool, followsMe: Bool, verified: Bool,
        isProtected: Bool, isSelf: Bool, isRequested: Bool = false
    ) {
        self.id = id
        self.name = name
        self.handle = handle
        self.avatarURL = avatarURL
        self.coverURL = coverURL
        self.description = description
        self.location = location
        self.followersCount = followersCount
        self.followingCount = followingCount
        self.postsCount = postsCount
        self.following = following
        self.followsMe = followsMe
        self.verified = verified
        self.isProtected = isProtected
        self.isSelf = isSelf
        self.isRequested = isRequested
    }
}

/// 我关注的用户一页（包 E 关注用户聚合页）。Following 响应不带
/// 关注总数，totalCount 恒 nil（壳层只显已加载数，不编造）；
/// owner 为来源 X 账号 id（行点击进统一用户页路由用）。
public struct XFollowingUsersPage: Sendable {
    public let items: [XAuthorDTO]
    public let nextCursor: String?
    public let hasMore: Bool
    public let owner: String

    public init(items: [XAuthorDTO], nextCursor: String?, hasMore: Bool, owner: String) {
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
        self.owner = owner
    }
}

// MARK: - 内容接口

extension WeiboEntry {
    public static var isXLoggedIn: Bool {
        ensureGraph().accounts.accounts.contains { $0.platform == .x && !$0.expired }
    }

    /// 当前 X 账号（第一个未过期）；无则 nil。
    private static func xAccount(owner: String = "") throws -> SocialAccount {
        let graph = ensureGraph()
        let account = owner.isEmpty
            ? graph.accounts.accounts.first { $0.platform == .x && !$0.expired }
            : graph.accounts.find(owner)
        guard let account, account.platform == .x, !account.expired else {
            throw WeiboError.api("请先登录 X")
        }
        return account
    }

    private static func xAPI() throws -> XWebAPI {
        guard let api = ensureGraph().xAPI else {
            throw WeiboError.api("X 接口配置不可用")
        }
        return api
    }

    /// Cookie 回写 + 会话过期标记（与 XInteractions 同语义，独立实现
    /// 以免统一页依赖原生 UI 的交互状态机）。
    private static func xCookies(
        _ account: SocialAccount
    ) -> @Sendable (Cookies) async -> Void {
        { cookies in
            await MainActor.run {
                let graph = ensureGraph()
                if graph.accounts.find(account.id)?.revision == account.revision {
                    graph.accounts.updateCookies(account.id, cookies: cookies)
                }
            }
        }
    }

    private static func xRead<T>(
        owner: String = "",
        _ action: (SocialAccount, XWebAPI) async throws -> T
    ) async throws -> T {
        let account = try xAccount(owner: owner)
        do {
            return try await action(account, try xAPI())
        } catch {
            if error as? WeiboError == .sessionExpired {
                let graph = ensureGraph()
                if graph.accounts.find(account.id)?.revision == account.revision {
                    graph.accounts.expire(account.id)
                }
            }
            throw error
        }
    }

    /// 首页关注时间线一页（HomeLatestTimeline，chronological）。
    public static func xHomePage(cursor: String?) async throws -> XPostPage {
        try await xRead { account, api in
            let page = try await api.timeline(
                account.session, cursor: cursor, onCookies: xCookies(account))
            return XPostPage(
                items: page.items.map { dto(of: $0, owner: account.id) },
                nextCursor: page.nextCursor, hasMore: page.nextCursor != nil)
        }
    }

    /// 为你时间线一页（HomeTimeline，包 B；失败如实抛错，
    /// 不拖累关注流与其他平台）。
    public static func xForYouPage(cursor: String?) async throws -> XPostPage {
        try await xRead { account, api in
            let page = try await api.timeline(
                account.session, cursor: cursor, forYou: true,
                onCookies: xCookies(account))
            return XPostPage(
                items: page.items.map { dto(of: $0, owner: account.id) },
                nextCursor: page.nextCursor, hasMore: page.nextCursor != nil)
        }
    }

    /// 搜索一页（1.1 REST，cursor 为 max_id）。
    public static func xSearchPage(query: String, cursor: String?) async throws -> XPostPage {
        try await xRead { account, api in
            let page = try await api.search(
                account.session, query: query, cursor: cursor,
                onCookies: xCookies(account))
            return XPostPage(
                items: page.items.map { dto(of: $0, owner: account.id) },
                nextCursor: page.nextCursor, hasMore: page.nextCursor != nil)
        }
    }

    /// 趋势词（1.1 trends/place 全球）。
    public static func xTrendWords() async throws -> [String] {
        try await xRead { account, api in
            try await api.trends(account.session, onCookies: xCookies(account))
        }
    }

    /// 详情：祖先链 + 焦点帖 + 回复串第一页（TweetDetail）。
    public static func xDetail(id: String, owner: String) async throws -> XConversationDTO {
        try await xRead(owner: owner) { account, api in
            let page = try await api.conversation(
                account.session, id: id, cursor: nil, onCookies: xCookies(account))
            return XConversationDTO(
                post: page.post.map { dto(of: $0, owner: account.id) },
                ancestors: page.ancestors.map { dto(of: $0, owner: account.id) },
                replies: page.replies.items.map { dto(of: $0, owner: account.id) },
                nextCursor: page.replies.nextCursor,
                hasMore: page.replies.nextCursor != nil)
        }
    }

    /// 回复串下一页（只取 replies，祖先/焦点不重复投影）。
    public static func xRepliesPage(
        id: String, owner: String, cursor: String?
    ) async throws -> XPostPage {
        try await xRead(owner: owner) { account, api in
            let page = try await api.conversation(
                account.session, id: id, cursor: cursor, onCookies: xCookies(account))
            return XPostPage(
                items: page.replies.items.map { dto(of: $0, owner: account.id) },
                nextCursor: page.replies.nextCursor,
                hasMore: page.replies.nextCursor != nil)
        }
    }

    /// 作者帖子一页（UserTweets，详情点头像进主页用）。
    public static func xAuthorPostsPage(
        authorID: String, owner: String, cursor: String?
    ) async throws -> XPostPage {
        try await xRead(owner: owner) { account, api in
            let page = try await api.userPosts(
                account.session, uid: authorID, cursor: cursor,
                onCookies: xCookies(account))
            return XPostPage(
                items: page.items.map { dto(of: $0, owner: account.id) },
                nextCursor: page.nextCursor, hasMore: page.nextCursor != nil)
        }
    }

    /// 点赞 / 取消（用户点击触发）。
    public static func xLike(id: String, owner: String, liked: Bool) async throws {
        try await xRead(owner: owner) { account, api in
            try await api.like(
                account.session, id: id, liked: liked, onCookies: xCookies(account))
        }
    }

    /// 转发 / 取消转发（用户点击触发）。
    public static func xRepost(id: String, owner: String, reposted: Bool) async throws {
        try await xRead(owner: owner) { account, api in
            try await api.repost(
                account.session, id: id, reposted: reposted,
                onCookies: xCookies(account))
        }
    }

    /// 作者资料（包 D）：authorID 优先走 UserByRestId，只有
    /// handle 时走 UserByScreenName（顺带修 @提及进主页）。
    /// 未登录抛错（X 资料需登录会话，与时间线同语义）。
    public static func xAuthorProfile(
        authorID: String, handle: String?, owner: String
    ) async throws -> XAuthorDTO {
        try await xRead(owner: owner) { account, api in
            let cleanHandle = handle?
                .trimmingCharacters(in: CharacterSet(charactersIn: "@ \t\n"))
            let profile = try await api.profile(
                account.session,
                user: XProfileUser(
                    id: authorID.isEmpty ? nil : authorID,
                    handle: cleanHandle?.isEmpty == false ? cleanHandle : nil),
                onCookies: xCookies(account))
            return dto(of: profile, ownUID: account.session.account.uid)
        }
    }

    /// 本人资料（包 D：我的页 X 头像/昵称/@handle 补全）。
    /// 未登录抛错，壳层静默降级为占位图标。
    public static func xOwnProfile() async throws -> XAuthorDTO {
        let account = try xAccount()
        return try await xAuthorProfile(
            authorID: account.session.account.uid, handle: nil, owner: account.id)
    }

    /// 关注 / 取关（包 D：统一用户页关注钮，用户点击触发、单发
    /// 不重试）。模块 changeRelationship 走 REST friendships/
    /// create|destroy 并回读 friendships/show 确认；受保护账号
    /// 关注后为「已请求」态。写操作未经真实账号验收（模块文档
    /// 明示），首次真机点击即验收，失败如实抛错不自动重试。
    /// 返回 (following, requested) 确认后状态。
    public static func xSetFollowing(
        authorID: String, owner: String, following: Bool
    ) async throws -> (following: Bool, requested: Bool) {
        let target = authorID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw WeiboError.api("缺少作者标识") }
        return try await xRead(owner: owner) { account, api in
            guard target != account.session.account.uid else {
                throw WeiboError.api("不能关注自己")
            }
            let revision = account.revision
            let result = try await api.changeRelationship(
                account.session, uid: target, action: .follow(following),
                onCookies: xCookies(account),
                isCurrent: {
                    await MainActor.run {
                        ensureGraph().accounts.find(account.id)?.revision == revision
                    }
                })
            return (result.following, result.requested)
        }
    }

    /// 我关注的用户一页（包 E）：GraphQL Following 新接口，
    /// queryId 走包 B 自愈机制；未登录抛错由壳层分区占位。
    /// X 需梯子，壳层懒加载（点开才拉），失效只占位本区。
    public static func xFollowingUsersPage(cursor: String?)
        async throws -> XFollowingUsersPage
    {
        try await xRead { account, api in
            let page = try await api.following(
                account.session, cursor: cursor, onCookies: xCookies(account))
            return XFollowingUsersPage(
                items: page.items.map {
                    dto(of: $0, ownUID: account.session.account.uid)
                },
                nextCursor: page.nextCursor, hasMore: page.nextCursor != nil,
                owner: account.id)
        }
    }

    /// 任意用户关注/粉丝一页（用户页计数点开）；需梯子，
    /// 失效如实抛错由壳层占位本页。
    public static func xRelationshipsPage(
        authorID: String, followers: Bool, owner: String, cursor: String?
    ) async throws -> XFollowingUsersPage {
        let target = authorID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { throw WeiboError.api("缺少作者标识") }
        return try await xRead(owner: owner) { account, api in
            let page = try await api.relationships(
                account.session, userID: target, followers: followers,
                cursor: cursor, onCookies: xCookies(account))
            return XFollowingUsersPage(
                items: page.items.map {
                    dto(of: $0, ownUID: account.session.account.uid)
                },
                nextCursor: page.nextCursor, hasMore: page.nextCursor != nil,
                owner: account.id)
        }
    }

    /// 新发帖（右上 +；纯看不发言，入口接现有即可）。
    public static func xPublish(text: String) async throws {
        _ = try await xRead { account, api in
            try await api.publishNew(
                account.session, text: text, onCookies: xCookies(account))
        }
    }

    // MARK: DTO 投影

    private static func dto(of profile: XUserProfile, ownUID: String) -> XAuthorDTO {
        XAuthorDTO(
            id: profile.user.id ?? "",
            name: profile.user.name ?? profile.user.handle ?? "",
            handle: profile.user.handle ?? "",
            avatarURL: profile.user.avatar.flatMap { URL(string: $0) },
            coverURL: profile.coverURL.flatMap { URL(string: $0) },
            description: profile.description,
            location: profile.location,
            followersCount: profile.followers.map { Int(clamping: $0) },
            followingCount: profile.following.map { Int(clamping: $0) },
            postsCount: profile.posts.map { Int(clamping: $0) },
            following: profile.followed,
            followsMe: profile.followsYou,
            verified: profile.verified,
            isProtected: profile.protected,
            isSelf: profile.user.id == ownUID)
    }

    private static func dto(of post: XPost, owner: String) -> XPostDTO {
        XPostDTO(
            id: post.originalID, owner: owner,
            authorID: post.authorID ?? "",
            authorName: post.author, handle: post.handle,
            authorAvatarURL: post.avatar.flatMap { URL(string: $0) },
            date: post.createdAt, text: post.text,
            media: post.media.map { mediaDTO(of: $0, sensitive: post.sensitive) },
            repliesCount: post.metrics.replies,
            repostsCount: post.metrics.reposts,
            likesCount: post.metrics.likes,
            liked: post.metrics.liked, reposted: post.metrics.reposted,
            quoted: post.quote.map { dto(of: $0.post, owner: owner) },
            repostedByName: post.repostedBy,
            replyToID: post.replyTo, replyToHandles: post.replyToHandles,
            isSensitive: post.sensitive, isPinned: post.pinned)
    }

    private static func mediaDTO(of media: MixedMedia, sensitive: Bool) -> WeiboMediaDTO {
        switch media {
        case .pic(let pic):
            let variant = pic.variant(for: 800)
            return WeiboMediaDTO(
                kind: .image,
                url: URL(string: variant.url) ?? URL(string: "about:blank")!,
                thumbnailURL: URL(string: pic.variant(for: 400).url),
                width: variant.width > 0 ? variant.width : nil,
                height: variant.height > 0 ? variant.height : nil,
                isSensitive: sensitive)
        case .video(let video):
            let cover = video.coverURL.flatMap { URL(string: $0) }
            let stream = video.streamURLs.first.flatMap { URL(string: $0) }
            let aspect = video.aspectRatio
            return WeiboMediaDTO(
                kind: .video,
                url: stream ?? cover ?? URL(string: "about:blank")!,
                thumbnailURL: cover,
                width: aspect.map { Int($0 * 1000) },
                height: aspect == nil ? nil : 1000,
                durationSeconds: video.duration,
                isSensitive: sensitive)
        }
    }
}
