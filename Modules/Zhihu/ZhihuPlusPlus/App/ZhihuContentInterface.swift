import Foundation

// 知乎内容接口（统一架构第 2 步）：feed / 搜索 / 详情 / 评论 / 赞同。
// 壳层统一 UI 经此取 DTO，不再使用模块原生列表与详情视图；
// 登录态、游客 Cookie、签名、内容过滤仍由本模块数据层负责。
extension ZhihuEntry {

    static func primeIfNeeded() async {
        guard !aggregatePrimed else { return }
        aggregatePrimed = true
        await ZhihuClient.shared.ensureGuestCookies()
        await AccountStore.shared.refreshProfile()
    }

    // MARK: Feed 面（首页推荐单流 / 关注流 / 发现精选 / 热榜）

    /// 与聚合分页同语义：cursor nil 刷新，非 nil 只返回新增条目。
    /// 各面 loader 独立长持，互不干扰分页状态。
    public static func feedPage(
        surface: ZhihuFeedSurface, cursor: String?
    ) async throws -> ZhihuAggregatePage {
        await primeIfNeeded()
        // 关注流必须登录（z_c0）：未登录如实抛错占位，
        // 不用游客 moments_v3 冒充个人关注流（调研 2026-12-22）。
        if surface == .following, !AccountStore.shared.isLoggedIn {
            throw ZhihuError(
                message: "请先登录知乎，登录后可看关注流", statusCode: 401)
        }
        let loader = surfaceLoaders[surface.rawValue] ?? makeSurfaceLoader(surface)
        surfaceLoaders[surface.rawValue] = loader
        return try await page(from: loader, cursor: cursor, surface: surface)
    }

    private static func makeSurfaceLoader(_ surface: ZhihuFeedSurface) -> PagedLoader<FeedItem> {
        switch surface {
        case .home:
            // 首页推荐单流：网页版推荐源，与聚合 loader 构造一致但实例独立。
            let source = RecommendationSource.web
            return PagedLoader<FeedItem>(
                include: ZhihuAPI.feedInclude,
                appHeaders: { source.appHeaders },
                initialURL: { RecommendationSource.url },
                parse: { json in
                    ContentFilter.apply(
                        FeedParser.items(from: json["data"].array),
                        options: .init(quality: true))
                },
                willLoad: { await LastReadReporter.shared.touch($0) })
        case .following:
            // 关注流（包 B）：GET www.zhihu.com/api/v3/moments，
            // paging.next 分页、is_end 停（PagedLoader 既有机制）；
            // 不带 include，条目 moments_feed 由 FeedParser 既有
            // 分支解析（target + moment_desc 来源说明进统一卡片）。
            // 关注内容不做质量过滤（动作人未必是作者），屏蔽词/
            // 屏蔽用户/盐选过滤保留。签名 x-zse-93/96 走网页身份。
            return PagedLoader<FeedItem>(
                initialURL: {
                    "https://www.zhihu.com/api/v3/moments?limit=10&desktop=true"
                },
                parse: { json in
                    ContentFilter.apply(
                        FeedParser.items(from: json["data"].array),
                        options: .init(quality: false))
                })
        case .discover:
            // 发现精选：官方安卓 App 身份请求同一推荐地址（原搜索页发现分段）。
            let source = RecommendationSource.android
            return PagedLoader<FeedItem>(
                include: ZhihuAPI.feedInclude,
                appHeaders: { source.appHeaders },
                initialURL: { RecommendationSource.url },
                parse: { json in
                    ContentFilter.apply(
                        FeedParser.items(from: json["data"].array),
                        options: .init(quality: false))
                },
                willLoad: { await LastReadReporter.shared.touch($0) })
        case .hot:
            return PagedLoader<FeedItem>(
                initialURL: { ZhihuAPI.hotListURL },
                parse: { json in
                    ContentFilter.apply(
                        FeedParser.items(from: json["data"].array),
                        options: .init(quality: false, paid: false))
                })
        }
    }

    private static func page(
        from loader: PagedLoader<FeedItem>, cursor: String?,
        surface: ZhihuFeedSurface
    ) async throws -> ZhihuAggregatePage {
        let loadedBefore = loader.items.count
        let isRefresh = cursor == nil || !loader.hasLoaded
        if isRefresh {
            await loader.refresh()
        } else {
            await loader.loadMore()
        }
        if loader.wasCancelled { throw CancellationError() }
        if let error = loader.error {
            recordVerificationURL(error.verificationURL)
            // 40352 风控走 verificationURL 分流（壳层去验证横幅）；
            // 401 未登录/失效补游客 Cookie 无用，直接抛错占位。
            if error.verificationURL == nil, error.statusCode != 401 {
                try await Task.sleep(for: .seconds(1.5))
                await ZhihuClient.shared.ensureGuestCookies()
                if isRefresh { await loader.refresh() } else { await loader.loadMore() }
            }
            if loader.wasCancelled { throw CancellationError() }
            if let retryError = loader.error {
                recordVerificationURL(retryError.verificationURL)
                throw retryError
            }
        }
        recordVerificationURL(nil)
        let newItems = isRefresh ? loader.items : Array(loader.items.dropFirst(loadedBefore))
        // 推荐/发现恢复接口推荐序（2026-12-23 用户定）：
        // 聚合推荐改交错混排后，知乎老回答不再被时间排序
        // 暴露，撤销 14 天严格过滤与深翻；关注流时间线、
        // 热榜榜单序同样保持接口顺序。
        let visibleItems = newItems.filter { $0.filterReason == nil }
        for item in visibleItems {
            aggregateItemsByID[item.id] = item
        }
        let hasMore = !loader.isEnd
        return ZhihuAggregatePage(
            items: visibleItems.map(enrichedItem(from:)),
            nextCursor: hasMore ? String(loader.items.count) : nil,
            hasMore: hasMore)
    }

    // MARK: 搜索

    public static func searchPage(query: String, cursor: String?) async throws -> ZhihuSearchPage {
        await primeIfNeeded()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if searchLoader == nil || searchQuery != trimmed || cursor == nil {
            searchQuery = trimmed
            searchLoader = PagedLoader<SearchResult>(
                include: "data[*].highlight,object,type",
                initialURL: { ZhihuAPI.searchURL(trimmed) },
                parse: { json in SearchResult.parse(json["data"].array) })
        }
        guard let loader = searchLoader else {
            return ZhihuSearchPage(items: [], people: [], nextCursor: nil, hasMore: false)
        }
        let loadedBefore = loader.items.count
        let isRefresh = cursor == nil || !loader.hasLoaded
        if isRefresh { await loader.refresh() } else { await loader.loadMore() }
        if let error = loader.error {
            recordVerificationURL(error.verificationURL)
            throw error
        }
        recordVerificationURL(nil)
        let newResults = isRefresh ? loader.items : Array(loader.items.dropFirst(loadedBefore))
        var items: [ZhihuAggregateItem] = []
        var people: [ZhihuPersonSummary] = []
        for result in newResults {
            switch result {
            case .content(let item):
                aggregateItemsByID[item.id] = item
                items.append(enrichedItem(from: item))
            case .people(let author):
                people.append(ZhihuPersonSummary(
                    id: author.id, name: author.name, headline: author.headline,
                    avatarURL: author.avatarURL, profileKey: author.profileKey))
            }
        }
        let hasMore = !loader.isEnd
        return ZhihuSearchPage(
            items: items, people: people,
            nextCursor: hasMore ? String(loader.items.count) : nil, hasMore: hasMore)
    }

    // MARK: 详情（回答 / 文章 / 想法 / 问题统一结构）

    /// id 形如 "answer:123"，与 feed 条目 id 一致。
    public static func detail(id: String) async throws -> ZhihuDetailItem {
        await primeIfNeeded()
        let (kind, rawID) = parseID(id)
        if let item = aggregateItemsByID[id] {
            LastReadReporter.shared.read(item)
        }
        switch kind {
        case .answer, .article:
            let detail = try await ZhihuAPI.contentDetail(kind: kind, id: rawID)
            ReadingHistory.shared.record(detail)
            var item = ZhihuDetailItem(
                id: id, kindLabel: kind.label, title: detail.title,
                bodyText: bodyText(fromHTML: detail.html),
                imageURLs: imageURLs(fromHTML: detail.html, cover: detail.titleImage),
                authorName: detail.author?.name ?? "知乎用户",
                authorHeadline: detail.author?.headline.isEmpty == false
                    ? detail.author?.headline : nil,
                authorBadgeText: detail.author?.badgeText,
                avatarURL: detail.author?.avatarURL,
                date: detail.createdTime > 0
                    ? Date(timeIntervalSince1970: TimeInterval(detail.createdTime)) : nil,
                voteupCount: detail.voteupCount, commentCount: detail.commentCount,
                answerCount: 0, followerCount: 0,
                voteState: detail.voteState == .up ? 1 : (detail.voteState == .down ? -1 : 0),
                isLoggedIn: AccountStore.shared.isLoggedIn,
                shareURL: detail.shareURL, relatedItems: [],
                isFavorited: detail.isFavorited == true, favoriteCount: detail.favoriteCount)
            item.authorID = detail.author?.id ?? ""
            item.authorProfileKey = detail.author?.profileKey
            // 回答右胶囊是问题标题（非话题）：带 questionID 点进问题详情，
            // topics 保持空——详情接口未返回所属问题的话题，不冒充。
            item.questionID = detail.questionID
            item.bodyBlocks = bodyBlocks(fromHTML: detail.html, cover: detail.titleImage)
            return item
        case .pin:
            let pin = try await ZhihuAPI.pin(rawID)
            var item = ZhihuDetailItem(
                id: id, kindLabel: kind.label, title: "",
                bodyText: bodyText(fromHTML: pin.html),
                imageURLs: imageURLs(fromHTML: pin.html, cover: nil),
                authorName: pin.author?.name ?? "知乎用户",
                authorHeadline: pin.author?.headline.isEmpty == false
                    ? pin.author?.headline : nil,
                authorBadgeText: pin.author?.badgeText,
                avatarURL: pin.author?.avatarURL,
                date: pin.createdTime > 0
                    ? Date(timeIntervalSince1970: TimeInterval(pin.createdTime)) : nil,
                voteupCount: pin.likeCount, commentCount: pin.commentCount,
                answerCount: 0, followerCount: 0, voteState: 0,
                isLoggedIn: AccountStore.shared.isLoggedIn,
                shareURL: URL(string: "https://www.zhihu.com/pin/\(rawID)"),
                relatedItems: [])
            item.authorID = pin.author?.id ?? ""
            item.authorProfileKey = pin.author?.profileKey
            item.bodyBlocks = bodyBlocks(fromHTML: pin.html, cover: nil)
            return item
        case .question:
            let question = try await ZhihuAPI.question(rawID)
            // 问题详情下方带回答列表（第一页），点开走统一详情。
            var related: [ZhihuAggregateItem] = []
            if let json = try? await ZhihuClient.shared.json(
                .get, ZhihuAPI.questionFeedsURL(rawID, order: "default"),
                include: ZhihuAPI.feedInclude) {
                let answers = ContentFilter.apply(
                    FeedParser.items(from: json["data"].array),
                    options: .init(quality: false))
                for item in answers where item.filterReason == nil {
                    aggregateItemsByID[item.id] = item
                    related.append(enrichedItem(from: item))
                }
            }
            var item = ZhihuDetailItem(
                id: id, kindLabel: kind.label, title: question.title,
                bodyText: bodyText(fromHTML: question.detailHTML),
                imageURLs: imageURLs(fromHTML: question.detailHTML, cover: nil),
                authorName: question.author?.name ?? "知乎用户",
                authorHeadline: question.author?.headline.isEmpty == false
                    ? question.author?.headline : nil,
                authorBadgeText: question.author?.badgeText,
                avatarURL: question.author?.avatarURL, date: nil,
                voteupCount: 0, commentCount: question.commentCount,
                answerCount: question.answerCount, followerCount: question.followerCount,
                voteState: 0, isLoggedIn: AccountStore.shared.isLoggedIn,
                shareURL: URL(string: "https://www.zhihu.com/question/\(rawID)"),
                relatedItems: related)
            item.authorID = question.author?.id ?? ""
            item.authorProfileKey = question.author?.profileKey
            // 真话题来源：问题详情 topics 字段（questionInclude 含 topics）。
            item.topics = question.topics
            item.bodyBlocks = bodyBlocks(fromHTML: question.detailHTML, cover: nil)
            return item
        default:
            throw ZhihuError(message: "暂不支持打开该知乎内容")
        }
    }

    // MARK: 作者主页（第二包 C 组：people / memberContent 真接入）

    /// 作者资料。profileKey 为 url_token（或 member id），
    /// 来自详情/评论 DTO 的 authorProfileKey 或搜索 people 结果。
    public static func authorProfile(profileKey: String) async throws -> ZhihuAuthorDTO {
        await primeIfNeeded()
        let key = profileKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key != "0" else {
            throw ZhihuError(message: "该作者没有可打开的主页（匿名或缺少标识）")
        }
        let profile = try await ZhihuAPI.people(key)
        return ZhihuAuthorDTO(
            id: profile.id,
            profileKey: profile.urlToken.isEmpty ? key : profile.urlToken,
            name: profile.name, headline: profile.headline,
            description: profile.description, avatarURL: profile.avatarURL,
            coverURL: profile.coverURL, followerCount: profile.followerCount,
            followingCount: profile.followingCount,
            answerCount: profile.answerCount, articleCount: profile.articleCount,
            voteupCount: profile.voteupCount, isFollowing: profile.isFollowing,
            isSelf: AccountStore.shared.profile?.urlToken != nil
                && AccountStore.shared.profile?.urlToken == profile.urlToken)
    }

    /// 关注 / 取关（包 D：统一用户页关注钮，用户点击触发、单发
    /// 不重试）。模块 ZhihuAPI.followMember 走 POST/DELETE
    /// /members/{token}/followers，xsrf 与签名由 ZhihuClient
    /// 自动处理；未登录 / 对自己操作直接抛错由壳层提示。
    public static func setFollowing(profileKey: String, following: Bool) async throws {
        await primeIfNeeded()
        guard AccountStore.shared.isLoggedIn else {
            throw ZhihuError(message: "登录知乎后可关注", statusCode: 401)
        }
        let key = profileKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key != "0" else {
            throw ZhihuError(message: "该作者没有可关注的主页（匿名或缺少标识）")
        }
        guard AccountStore.shared.profile?.urlToken != key else {
            throw ZhihuError(message: "不能关注自己")
        }
        try await ZhihuAPI.followMember(key, follow: following)
    }

    /// 我关注的用户一页（包 E）：GET /api/v4/members/{token}/
    /// followees（调研-关注用户与关注按钮-微博知乎-2026-12-22 §3
    /// 实证端点与 include），paging.next 分页、is_end 停，
    /// 与 authorContentPage 同一不透明 cursor 模式；签名/xsrf
    /// 由 ZhihuClient 自动处理。未登录抛 401 由壳层分区占位
    /// 提示登录，不冒充空列表。只读列表，不做批量取关。
    public static func followingUsersPage(cursor: String?)
        async throws -> ZhihuFollowingUsersPage
    {
        await primeIfNeeded()
        guard AccountStore.shared.isLoggedIn,
            let token = AccountStore.shared.profile?.urlToken, !token.isEmpty
        else {
            throw ZhihuError(message: "请先登录知乎", statusCode: 401)
        }
        return try await relationshipsPage(
            profileKey: token, followers: false, cursor: cursor)
    }

    /// 任意用户关注/粉丝一页（用户页计数点开）：members/{token}/
    /// followees|followers 同 include/分页（调研-关注用户与
    /// 关注按钮-微博知乎-2026-12-22 §3 实证）。
    public static func relationshipsPage(
        profileKey: String, followers: Bool, cursor: String?
    ) async throws -> ZhihuFollowingUsersPage {
        await primeIfNeeded()
        guard AccountStore.shared.isLoggedIn else {
            throw ZhihuError(message: "请先登录知乎", statusCode: 401)
        }
        let key = profileKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key != "0" else {
            throw ZhihuError(message: "该作者没有可打开的主页（匿名或缺少标识）")
        }
        let segment = followers ? "followers" : "followees"
        let url = cursor
            ?? "https://www.zhihu.com/api/v4/members/\(ZhihuClient.percentEncode(key))/\(segment)?offset=0&limit=20"
        let json = try await ZhihuClient.shared.json(
            .get, url,
            include: "data[*].answer_count,articles_count,gender,follower_count,is_followed,is_following,badge[?(type=best_answerer)].topics")
        let people = json["data"].array.compactMap { member -> ZhihuPersonSummary? in
            guard let author = Author(json: member), !author.id.isEmpty,
                author.id != "0"
            else { return nil }
            return ZhihuPersonSummary(
                id: author.id, name: author.name, headline: author.headline,
                avatarURL: author.avatarURL, profileKey: author.profileKey)
        }
        let next = json["paging"]["next"].nonEmptyString
        let isEnd = json["paging"]["is_end"].bool ?? (next == nil)
        return ZhihuFollowingUsersPage(
            people: people,
            nextCursor: isEnd ? nil : next,
            hasMore: !isEnd && next != nil && !people.isEmpty,
            totalCount: json["paging"]["totals"].int)
    }

    /// 作者回答/文章分页。cursor 为上一页 paging.next（不透明），
    /// nil 取第一页；解析与原生 PeopleView 同一 include/FeedParser。
    public static func authorContentPage(
        profileKey: String, kind: ZhihuAuthorContentKind, cursor: String?
    ) async throws -> ZhihuAuthorContentPage {
        await primeIfNeeded()
        let key = profileKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key != "0" else {
            throw ZhihuError(message: "该作者没有可打开的主页（匿名或缺少标识）")
        }
        let url = cursor ?? ZhihuAPI.memberContentURL(
            key, kind: kind == .articles ? .article : .answer)
        let json = try await ZhihuClient.shared.json(
            .get, url,
            include: "data[*].excerpt,voteup_count,comment_count,created_time,updated_time,question,author")
        let parsed = FeedParser.items(from: json["data"].array)
            .filter { $0.filterReason == nil }
        for item in parsed {
            aggregateItemsByID[item.id] = item
        }
        let next = json["paging"]["next"].nonEmptyString
        let isEnd = json["paging"]["is_end"].bool ?? (next == nil)
        return ZhihuAuthorContentPage(
            items: parsed.map(enrichedItem(from:)),
            nextCursor: isEnd ? nil : next,
            hasMore: !isEnd && next != nil)
    }

    /// aggregateItem + 作者标识补齐（aggregateItem 本体在
    /// ZhihuPlusPlusApp.swift，本组不改该文件，在此重组 DTO）。
    static func enrichedItem(from item: FeedItem) -> ZhihuAggregateItem {
        let base = aggregateItem(from: item)
        return ZhihuAggregateItem(
            id: base.id, authorName: base.authorName, title: base.title,
            text: base.text, sourceLabel: base.sourceLabel,
            avatarURL: base.avatarURL, date: base.date,
            imageURLs: base.imageURLs, kindLabel: base.kindLabel,
            authorHeadline: base.authorHeadline,
            authorBadgeText: base.authorBadgeText,
            voteupCount: base.voteupCount, commentCount: base.commentCount,
            answerCount: base.answerCount, followerCount: base.followerCount,
            actionText: base.actionText, metricText: base.metricText,
            authorID: item.target.author?.id ?? "",
            authorProfileKey: item.target.author?.profileKey,
            topics: [])
    }

    // MARK: 收藏（第 7 步补齐：详情收藏星接真接口）

    /// 收藏夹列表（含当前内容是否在该夹中）。回答/文章支持；
    /// 想法/问题无收藏接口，抛错由壳层如实提示。
    public static func favoriteFolders(id: String) async throws -> [ZhihuFavoriteFolder] {
        await primeIfNeeded()
        let (kind, rawID) = parseID(id)
        guard kind == .answer || kind == .article else {
            throw ZhihuError(message: "该内容形态暂不支持收藏")
        }
        return try await ZhihuAPI.favoriteFolders(kind: kind, id: rawID).map {
            ZhihuFavoriteFolder(
                id: $0.id, title: $0.title, isPublic: $0.isPublic,
                itemCount: $0.itemCount, isFavorited: $0.isFavorited)
        }
    }

    /// 收藏 / 取消收藏到指定收藏夹（用户点击触发）。
    public static func setFavorite(id: String, folderID: String, add: Bool) async throws {
        let (kind, rawID) = parseID(id)
        try await ZhihuAPI.setFavorite(kind: kind, id: rawID, folderID: folderID, add: add)
    }

    public static func createFavoriteFolder(title: String) async throws {
        try await ZhihuAPI.createFavoriteFolder(title: title, isPublic: false)
    }

    /// 赞同 / 取消赞同 / 反对，返回最新赞同数（用户点击触发，不自动操作）。
    public static func vote(id: String, state: Int) async throws -> Int? {
        let (kind, rawID) = parseID(id)
        let voteState: VoteState = state > 0 ? .up : (state < 0 ? .down : .neutral)
        return try await ZhihuAPI.vote(kind: kind, id: rawID, state: voteState)
    }

    // MARK: 评论

    /// cursor 为上一页返回的 paging.next 地址（不透明），nil 取第一页。
    public static func commentsPage(id: String, cursor: String?, hot: Bool = true) async throws -> ZhihuCommentsPage {
        await primeIfNeeded()
        let (kind, rawID) = parseID(id)
        // 热门=score（默认热度序），正序/倒序=ts（时间序，方向壳层本地排）。
        let url = cursor ?? ZhihuAPI.rootCommentsURL(kind: kind, id: rawID, order: hot ? "score" : "ts")
        let json = try await ZhihuClient.shared.json(.get, url)
        let items = json["data"].array.compactMap(Comment.init(json:)).map(commentItem(from:))
        let next = json["paging"]["next"].nonEmptyString
        let isEnd = json["paging"]["is_end"].bool ?? (next == nil)
        return ZhihuCommentsPage(
            items: items, nextCursor: isEnd ? nil : next, hasMore: !isEnd && next != nil)
    }

    /// 展开某条评论的楼中楼。
    public static func childComments(commentID: String) async throws -> [ZhihuCommentItem] {
        let json = try await ZhihuClient.shared.json(
            .get, ZhihuAPI.childCommentsURL(commentID))
        return json["data"].array.compactMap(Comment.init(json:)).map(commentItem(from:))
    }

    public static func likeComment(commentID: String, like: Bool) async throws {
        try await ZhihuAPI.likeComment(commentID, like: like)
    }

    /// 发评论 / 回复（用户点击触发），返回新评论 DTO。
    public static func postComment(
        id: String, text: String, replyToCommentID: String?
    ) async throws -> ZhihuCommentItem? {
        let (kind, rawID) = parseID(id)
        let comment = try await ZhihuAPI.postComment(
            kind: kind, id: rawID, text: text, replyTo: replyToCommentID)
        return comment.map(commentItem(from:))
    }

    private static func commentItem(from comment: Comment) -> ZhihuCommentItem {
        let item = ZhihuCommentItem(
            id: comment.id,
            authorName: comment.author?.name ?? "知乎用户",
            avatarURL: comment.author?.avatarURL,
            text: comment.text, imageURL: comment.imageURL,
            likeCount: comment.likeCount, liked: comment.liked,
            date: comment.createdTime > 0
                ? Date(timeIntervalSince1970: TimeInterval(comment.createdTime)) : nil,
            replyToName: comment.replyToName, authorTag: comment.authorTag,
            childCount: comment.childCommentCount,
            children: comment.childComments.map(commentItem(from:)))
        item.authorID = comment.author?.id ?? ""
        item.authorProfileKey = comment.author?.profileKey
        return item
    }

    // MARK: 工具

    static func parseID(_ id: String) -> (ContentKind, String) {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = ContentKind(rawValue: parts[0]) else {
            return (.unknown, id)
        }
        return (kind, parts[1])
    }

    /// HTML 正文转保留段落的纯文本（统一详情渲染；富文本样式后续步细化）。
    static func bodyText(fromHTML html: String) -> String {
        var text = html
        text = text.replacingOccurrences(
            of: "(?s)<(script|style)[^>]*>.*?</\\1>", with: "",
            options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(
            of: "<br\\s*/?>", with: "\n",
            options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(
            of: "</(p|div|h[1-6]|blockquote|li|figure)>", with: "\n\n",
            options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(
            of: "<li[^>]*>", with: "· ",
            options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = HTML.decodeEntities(text)
        // 折叠连续空行与行首尾空白。
        let lines = text.components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        var result: [String] = []
        for line in lines {
            if line.isEmpty {
                if result.last?.isEmpty == false { result.append("") }
            } else {
                result.append(line)
            }
        }
        return result.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func imageURLs(fromHTML html: String, cover: URL?) -> [URL] {
        var urls: [URL] = []
        if let cover { urls.append(cover) }
        let pattern = "<img[^>]+(?:data-original|src)=\"([^\"]+)\""
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: .caseInsensitive) else { return urls }
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range(at: 1), in: html) else { continue }
            let raw = HTML.decodeEntities(String(html[range]))
            if let url = URL(string: raw), !urls.contains(url) {
                urls.append(url)
            }
            if urls.count >= 99 { break }
        }
        return urls
    }

    /// 图文混排拆块（2026-12-23 知乎重排版）：以 <img> 为界切
    /// HTML，图片前后的文字各自成段、图片留在原位置；图注
    /// figcaption 在图后文字段里，自然落在图片下面。封面图
    /// 不在正文里时置于最前（与旧 imageURLs 口径一致），
    /// 已在正文出现则不重复。公式图等小图同样按原位展示。
    static func bodyBlocks(fromHTML html: String, cover: URL?) -> [ZhihuBodyBlock] {
        var blocks: [ZhihuBodyBlock] = []
        var seenImages: Set<String> = []
        func appendText(_ segment: String) {
            for paragraph in bodyText(fromHTML: segment)
                .components(separatedBy: "\n")
            {
                let trimmed = paragraph.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    blocks.append(ZhihuBodyBlock(text: trimmed))
                }
            }
        }
        func appendImage(url: URL, width: Int?, height: Int?) {
            guard seenImages.insert(url.absoluteString).inserted else { return }
            blocks.append(ZhihuBodyBlock(
                imageURL: url, width: width, height: height))
        }
        // 封面已在正文里出现时不置顶，留在它原来的位置。
        if let cover, !html.contains(cover.absoluteString) {
            appendImage(url: cover, width: nil, height: nil)
        }
        let pattern = "<img\\b[^>]*>"
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: .caseInsensitive)
        else {
            appendText(html)
            return blocks
        }
        var cursor = html.startIndex
        var imageCount = 0
        for match in regex.matches(
            in: html, range: NSRange(html.startIndex..., in: html))
        {
            guard let range = Range(match.range, in: html) else { continue }
            appendText(String(html[cursor..<range.lowerBound]))
            cursor = range.upperBound
            let tag = String(html[range])
            // 原图优先 data-original / data-actualsrc，src 兜底
            // （懒加载占位图不能当正文图）。
            guard let raw = attribute("data-original", in: tag)
                ?? attribute("data-actualsrc", in: tag)
                ?? attribute("src", in: tag),
                let url = URL(string: HTML.decodeEntities(raw)),
                url.scheme == "http" || url.scheme == "https"
            else { continue }
            appendImage(
                url: url,
                width: attribute("data-rawwidth", in: tag).flatMap(Int.init)
                    ?? attribute("width", in: tag).flatMap(Int.init),
                height: attribute("data-rawheight", in: tag).flatMap(Int.init)
                    ?? attribute("height", in: tag).flatMap(Int.init))
            imageCount += 1
            if imageCount >= 99 { break }
        }
        appendText(String(html[cursor...]))
        return blocks
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "\(name)\\s*=\\s*\"([^\"]+)\""
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: .caseInsensitive),
            let match = regex.firstMatch(
                in: tag, range: NSRange(tag.startIndex..., in: tag)),
            let range = Range(match.range(at: 1), in: tag)
        else { return nil }
        let value = String(tag[range])
        return value.isEmpty ? nil : value
    }
}
