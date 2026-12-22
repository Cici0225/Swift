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
    public var onDetailVisibilityChanged: ((Bool) -> Void)?

    /// 由 `MainTabView` 注册：当前页在根部时滚回顶部，在详情页时回到根部。
    @ObservationIgnored var reselectHandler: (@MainActor () -> Void)?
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
        actionText: String? = nil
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

    public init(name: String?, avatarURL: URL?, isLoggedIn: Bool, detail: String?) {
        self.name = name
        self.avatarURL = avatarURL
        self.isLoggedIn = isLoggedIn
        self.detail = detail
    }
}
