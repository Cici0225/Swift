import SwiftUI
import UIKit

/// 壳接入入口：原 @main App 改为工厂，根视图与环境注入保持原样。
/// 聚合流 / 账号摘要 / 热搜词等壳层数据接口见下方 extension。
@MainActor
public enum ZhihuEntry {
    /// 最近一次 `makeRootViewController(controller:)` 传入的控制器，
    /// `openAggregateItem(id:)` 经它注册的 router 打开详情。弱引用，生命周期归壳层。
    private static weak var currentController: ZhihuShellController?

    /// 聚合流长持的分页加载器（构造与首页推荐流一致），游标只是已加载条数的标记，
    /// 真正的分页状态（`paging.next`）保存在 loader 内部。
    private static var aggregateLoader: PagedLoader<FeedItem>?
    /// 已返回给聚合层的条目缓存，供 `openAggregateItem(id:)` 还原 route 并上报已读。
    private static var aggregateItemsByID: [String: FeedItem] = [:]
    /// 首拉前是否已补游客 Cookie 并刷新账号资料。
    private static var aggregatePrimed = false

    public static func makeRootViewController(controller: ZhihuShellController) -> UIViewController {
        currentController = controller
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        let account = AccountStore.shared
        let settings = AppSettings.shared
        let root = MainTabView(controller: controller)
            .environment(account)
            .environment(settings)
            .task {
                await ZhihuClient.shared.ensureGuestCookies()
                await account.refreshProfile()
            }
        return UIHostingController(rootView: root)
    }
}

extension ZhihuEntry {
    /// 刷新账号资料后返回当前知乎账号摘要；未登录时名称 / 头像 / 说明均为 nil。
    public static func accountSummary() async -> ZhihuAccountSummary {
        await AccountStore.shared.refreshProfile()
        let account = AccountStore.shared
        guard account.isLoggedIn, let profile = account.profile else {
            return ZhihuAccountSummary(name: nil, avatarURL: nil, isLoggedIn: false, detail: nil)
        }
        return ZhihuAccountSummary(
            name: profile.name.isEmpty ? nil : profile.name,
            avatarURL: profile.avatarURL.flatMap(URL.init(string:)),
            isLoggedIn: true,
            detail: profile.headline.isEmpty ? nil : profile.headline
        )
    }

    /// 聚合流分页：`cursor == nil` 刷新第一页，非 nil 加载更多。
    /// 返回本次新增条目（刷新返回第一页全部，加载更多只返回新增部分）；
    /// 被本地过滤规则标记（`filterReason` 非空）的条目不进入聚合流。
    public static func aggregatePage(cursor: String?) async throws -> ZhihuAggregatePage {
        let loader = aggregateLoader ?? makeAggregateLoader()
        aggregateLoader = loader

        if !aggregatePrimed {
            aggregatePrimed = true
            await ZhihuClient.shared.ensureGuestCookies()
            await AccountStore.shared.refreshProfile()
        }

        let loadedBefore = loader.items.count
        // 游标非 nil 但 loader 从未成功加载过（如首拉失败后壳层直接重试加载更多）时按刷新处理。
        let isRefresh = cursor == nil || !loader.hasLoaded
        if isRefresh {
            await loader.refresh()
        } else {
            await loader.loadMore()
        }
        if let error = loader.error {
            throw error
        }

        let newItems = isRefresh ? loader.items : Array(loader.items.dropFirst(loadedBefore))
        let visibleItems = newItems.filter { $0.filterReason == nil }
        for item in visibleItems {
            aggregateItemsByID[item.id] = item
        }
        let hasMore = !loader.isEnd
        return ZhihuAggregatePage(
            items: visibleItems.map(aggregateItem(from:)),
            nextCursor: hasMore ? String(loader.items.count) : nil,
            hasMore: hasMore
        )
    }

    /// 打开聚合流条目：用缓存的 `FeedItem` 还原 route，经当前控制器注册的
    /// （当前页）router push 详情，并上报已读。条目未缓存、没有 route 或
    /// 根视图尚未创建时返回 false。
    public static func openAggregateItem(id: String) -> Bool {
        guard let item = aggregateItemsByID[id],
              let route = item.target.route,
              let controller = currentController,
              let openRoute = controller.openRouteHandler,
              openRoute(route) else {
            return false
        }
        LastReadReporter.shared.read(item)
        return true
    }

    public static func hotSearchWords() async throws -> [String] {
        try await ZhihuAPI.hotSearch()
    }

    /// 与首页推荐流（`HomeFeedView(source: .web)`）完全一致的 loader 构造：
    /// 网页版推荐源、本地内容过滤、请求前上报曝光。
    private static func makeAggregateLoader() -> PagedLoader<FeedItem> {
        let source = RecommendationSource.web
        return PagedLoader<FeedItem>(
            include: ZhihuAPI.feedInclude,
            appHeaders: { source.appHeaders },
            initialURL: { RecommendationSource.url },
            parse: { json in
                ContentFilter.apply(
                    FeedParser.items(from: json["data"].array),
                    options: .init(quality: source == .web)
                )
            },
            willLoad: { await LastReadReporter.shared.touch($0) }
        )
    }

    private static func aggregateItem(from item: FeedItem) -> ZhihuAggregateItem {
        let target = item.target
        return ZhihuAggregateItem(
            id: item.id,
            authorName: target.author?.name ?? "知乎用户",
            title: target.title,
            text: target.excerpt,
            sourceLabel: "知乎",
            avatarURL: target.author?.avatarURL,
            date: target.createdTime > 0 ? Date(timeIntervalSince1970: TimeInterval(target.createdTime)) : nil,
            imageURLs: target.thumbnail.map { [$0] } ?? []
        )
    }
}
