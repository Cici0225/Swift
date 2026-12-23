// 平台适配器：平台 DTO → UnifiedPost（统一架构第 1 步）。
//
// 这是壳层唯一 import 平台模块做数据转换的地方；UI 只认统一模型。
// 各平台独立页 UI 后续逐个拆时，详情/评论/通知适配也加在这里，
// 直到模块只剩内容接口。X 先预留接口，拆 X 时实现（敏感标记
// 数据层 possibly_sensitive 已解析，届时映射到 UnifiedMedia.isSensitive）。
import Foundation
import Observation
import TiebaModule
import WeiboModule
import ZhihuModule

struct WeiboUnifiedAdapter: UnifiedPlatformAdapter {
  let platform: UnifiedPlatform = .weibo
  /// 聚合双态（包 C）：false = 关注流 friendstimeline；
  /// true = 推荐态 hottimeline 热门/发现降级流（假游标截断在模块层）。
  var aggregateRecommend = false

  func page(cursor: String?) async throws -> UnifiedPage {
    if aggregateRecommend {
      // 个性化推荐 + 过滤已关注；过滤后不足 8 条自动深翻补齐
      // （最多 4 页），避免整页都是已关注时刷出空段。
      var items: [UnifiedPost] = []
      var seen: Set<String> = []
      var next = cursor
      var hasMore = false
      for _ in 0..<4 {
        let page = try await WeiboEntry.aggregateRecommendPage(cursor: next)
        let kept = await WeiboRecommendFilter.dropFollowed(
          page.items.map(Self.post(from:)))
        for item in kept where seen.insert(item.id.rawID).inserted {
          items.append(item)
        }
        hasMore = page.hasMore
        guard items.count < 8, page.hasMore, let n = page.nextCursor,
          n != next
        else { next = page.nextCursor; break }
        next = n
      }
      return UnifiedPage(items: items, nextCursor: next, hasMore: hasMore)
    }
    let page = try await WeiboEntry.aggregatePage(cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  static func post(from item: WeiboAggregateItem) -> UnifiedPost {
    var media = item.imageURLs.map { UnifiedMedia(kind: .image, url: $0) }
    if let cover = item.videoCoverURL {
      media.append(UnifiedMedia(kind: .video, url: cover, thumbnailURL: cover))
    }
    var post = UnifiedPost(
      id: UnifiedPostID(platform: .weibo, rawID: item.id),
      routeOwner: item.owner,
      author: UnifiedAuthor(
        id: item.authorID, name: item.authorName,
        avatarURL: item.avatarURL, isVerified: item.authorVerified),
      createdAt: item.date,
      body: RichText(parsing: item.text),
      media: media,
      counts: UnifiedCounts(
        comments: item.commentsCount, reposts: item.repostsCount,
        likes: item.likesCount),
      viewerState: UnifiedViewerState(
        isLiked: item.liked, isFollowingAuthor: item.authorFollowing),
      // 广告/置顶沿用现有微博流处理：打标签不隐藏。
      kindLabel: item.isAd ? "广告" : (item.isPinned ? "置顶" : nil))
    if let quoted = item.quoted {
      post.quoted = UnifiedPostBox(UnifiedPost(
        id: UnifiedPostID(platform: .weibo, rawID: quoted.id),
        author: UnifiedAuthor(name: quoted.authorName, avatarURL: quoted.avatarURL),
        createdAt: quoted.date,
        body: RichText(parsing: quoted.text),
        media: quoted.imageURLs.map { UnifiedMedia(kind: .image, url: $0) },
        counts: UnifiedCounts(
          comments: quoted.commentsCount, reposts: quoted.repostsCount,
          likes: quoted.likesCount)))
      // 转发语即本体正文；本体为空时只显示原文，避免空卡。
      if post.body.isEmpty {
        post.repostContext = UnifiedRepostContext(author: post.author)
      }
    }
    return post
  }
}

/// 微博推荐流已关注过滤：先认帖子自带的 following 标记；接口没带
/// 标记时用关注名单兜底（名单缓存 30 分钟，拉取失败只认标记、
/// 不挡推荐流）。只作用于推荐流，关注流/搜索/作者页不过滤。
enum WeiboRecommendFilter {
  private static var cachedIDs: Set<String> = []
  private static var cachedAt: Date?
  private static var inFlight: Task<Set<String>, Never>?

  @MainActor
  static func dropFollowed(_ posts: [UnifiedPost]) async -> [UnifiedPost] {
    let marked = posts.filter { !$0.viewerState.isFollowingAuthor }
    // 全部带标记且已过滤，或未登录：不必拉名单。
    guard await MainActor.run(body: { WeiboEntry.isWeiboLoggedIn }) else {
      return marked
    }
    // 关注名单不阻塞推荐首屏（run #110 首页黑屏嫌疑）：
    // 无缓存时后台拉、这次只认帖子自带标记，下次刷新
    // 名单已就绪再兜底过滤。
    let ids = followedIDsNonBlocking()
    guard !ids.isEmpty else { return marked }
    return marked.filter { !ids.contains($0.author.id) }
  }

  @MainActor
  private static func followedIDsNonBlocking() -> Set<String> {
    if let cachedAt, Date().timeIntervalSince(cachedAt) < 1800 {
      return cachedIDs
    }
    if inFlight == nil {
      inFlight = Task { await followedIDs() }
    }
    return cachedIDs
  }

  @MainActor
  private static func followedIDs() async -> Set<String> {
    if let cachedAt, Date().timeIntervalSince(cachedAt) < 1800 {
      return cachedIDs
    }
    let task = Task<Set<String>, Never> {
      var ids: Set<String> = []
      var cursor: String?
      // 上限 20 页防失控；关注再多也先过滤已拉到的部分。
      for _ in 0..<20 {
        guard let page = try? await WeiboEntry.followingUsersPage(
          cursor: cursor)
        else { break }
        ids.formUnion(page.items.map(\.id))
        guard page.hasMore, let next = page.nextCursor,
          next != cursor
        else { break }
        cursor = next
      }
      return ids
    }
    inFlight = task
    let ids = await task.value
    inFlight = nil
    if !ids.isEmpty {
      cachedIDs = ids
      cachedAt = Date()
    }
    return ids
  }
}

struct TiebaUnifiedAdapter: UnifiedPlatformAdapter {
  let platform: UnifiedPlatform = .tieba
  /// 聚合双态（包 C）：false = 推荐 personalized；
  /// true = 关注态「关注的吧」逐吧聚合降级源（须登录）。
  var aggregateFollowing = false

  func page(cursor: String?) async throws -> UnifiedPage {
    let page = aggregateFollowing
      ? try await TiebaEntry.followingForumsPage(cursor: cursor)
      : try await TiebaEntry.aggregatePage(cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  /// 贴吧独立页关注态（包 C）：关注的吧逐吧聚合，统一卡片流。
  func followingPage(cursor: String?) async throws -> UnifiedPage {
    let page = try await TiebaEntry.followingForumsPage(cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  /// 贴吧搜索进统一混排（第 7 步补齐：TiebaAPI.searchThreads 包装）。
  func searchPage(query: String, cursor: String?) async throws -> UnifiedPage {
    let page = try await TiebaEntry.searchPage(keyword: query, cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  static func post(from item: TiebaAggregateItem) -> UnifiedPost {
    UnifiedPost(
      id: UnifiedPostID(platform: .tieba, rawID: item.id),
      author: UnifiedAuthor(
        id: item.authorID, name: item.authorName,
        avatarURL: item.avatarURL,
        badgeText: item.authorLevelName,
        portrait: item.authorPortrait),
      createdAt: item.date,
      title: item.title.isEmpty ? nil : item.title,
      body: RichText(plain: item.text),
      media: item.imageURLs.map { UnifiedMedia(kind: .image, url: $0) },
      counts: UnifiedCounts(
        comments: item.replyCount, likes: item.likeCount, views: item.viewCount),
      viewerState: UnifiedViewerState(isLiked: item.isLiked),
      source: item.forumName.map { UnifiedSourceRef(name: $0) },
      kindLabel: item.hasVideo ? "视频" : nil)
  }
}

struct ZhihuUnifiedAdapter: UnifiedPlatformAdapter {
  let platform: UnifiedPlatform = .zhihu
  /// 聚合双态（包 B）：nil = 推荐（aggregatePage，与双态前一致）；
  /// .following = 知乎关注流 moments（须登录，未登录抛错占位）。
  var aggregateSurface: ZhihuFeedSurface? = nil

  func page(cursor: String?) async throws -> UnifiedPage {
    if aggregateSurface == .following {
      return try await feedPage(surface: .following, cursor: cursor)
    }
    let page = try await ZhihuEntry.aggregatePage(cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  static func post(from item: ZhihuAggregateItem) -> UnifiedPost {
    UnifiedPost(
      id: UnifiedPostID(platform: .zhihu, rawID: item.id),
      author: UnifiedAuthor(
        id: item.authorProfileKey ?? item.authorID,
        name: item.authorName, handle: item.authorHeadline,
        avatarURL: item.avatarURL, badgeText: item.authorBadgeText),
      createdAt: item.date,
      title: item.title.isEmpty ? nil : item.title,
      body: RichText(plain: item.text),
      media: item.imageURLs.map { UnifiedMedia(kind: .image, url: $0) },
      counts: UnifiedCounts(
        comments: item.commentCount, upvotes: item.voteupCount,
        answers: item.answerCount > 0 ? item.answerCount : nil,
        followers: item.followerCount > 0 ? item.followerCount : nil),
      kindLabel: item.kindLabel.isEmpty ? nil : item.kindLabel,
      actionText: item.actionText ?? item.metricText)
  }
}

/// X 适配（统一架构第 7 步）：时间线/搜索/详情回复串/作者帖子。
/// 聚合流不含 X（需梯子），本适配器不参与混排，只供 X 独立页与
/// 统一搜索 scopes 的 X 筛选位。
struct XUnifiedAdapter: UnifiedPlatformAdapter {
  let platform: UnifiedPlatform = .x
  /// 关注时间线（HomeLatestTimeline）。
  func page(cursor: String?) async throws -> UnifiedPage {
    let page = try await WeiboEntry.xHomePage(cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  /// 为你（HomeTimeline，包 B 真接口；queryId 自愈在模块层）。
  func forYouPage(cursor: String?) async throws -> UnifiedPage {
    let page = try await WeiboEntry.xForYouPage(cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  func searchPage(query: String, cursor: String?) async throws -> UnifiedPage {
    let page = try await WeiboEntry.xSearchPage(query: query, cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  func detail(id: String, owner: String) async throws
    -> (post: UnifiedPost?, ancestors: [UnifiedPost], replies: [UnifiedPost],
        nextCursor: String?, hasMore: Bool)
  {
    let page = try await WeiboEntry.xDetail(id: id, owner: owner)
    return (
      page.post.map(Self.post(from:)),
      page.ancestors.map(Self.post(from:)),
      page.replies.map(Self.post(from:)),
      page.nextCursor, page.hasMore)
  }

  func repliesPage(id: String, owner: String, cursor: String?) async throws -> UnifiedPage {
    let page = try await WeiboEntry.xRepliesPage(id: id, owner: owner, cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  func authorPostsPage(authorID: String, owner: String, cursor: String?) async throws
    -> UnifiedPage
  {
    let page = try await WeiboEntry.xAuthorPostsPage(
      authorID: authorID, owner: owner, cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  static func post(from dto: XPostDTO) -> UnifiedPost {
    var post = UnifiedPost(
      id: UnifiedPostID(platform: .x, rawID: dto.id),
      routeOwner: dto.owner,
      author: UnifiedAuthor(
        id: dto.authorID, name: dto.authorName,
        handle: "@\(dto.handle)",
        avatarURL: dto.authorAvatarURL),
      createdAt: dto.date,
      body: RichText(parsing: dto.text),
      media: dto.media.map { media in
        UnifiedMedia(
          kind: media.kind == .video ? .video : .image,
          url: media.url, thumbnailURL: media.thumbnailURL,
          width: media.width, height: media.height,
          isSensitive: media.isSensitive,
          durationSeconds: media.durationSeconds)
      },
      counts: UnifiedCounts(
        comments: dto.repliesCount, reposts: dto.repostsCount,
        likes: dto.likesCount),
      viewerState: UnifiedViewerState(
        isLiked: dto.liked, isReposted: dto.reposted),
      kindLabel: dto.isPinned ? "置顶" : nil,
      actionText: dto.repostedByName.map { "\($0) 转发了" })
    if let quoted = dto.quoted {
      post.quoted = UnifiedPostBox(Self.post(from: quoted))
    }
    if let repostedBy = dto.repostedByName {
      post.repostContext = UnifiedRepostContext(
        author: UnifiedAuthor(name: repostedBy))
    }
    return post
  }
}

/// 聚合混排的适配器集合（微博/贴吧/知乎，不含 X）。
/// 双态数据源（包 C 补齐降级源）：推荐 = 贴吧 personalized +
/// 知乎 recommend + 微博 hottimeline 热门/发现（降级，页内标注
/// 来源）；关注 = 微博 friendstimeline + 知乎 moments + 贴吧
/// 关注的吧逐吧聚合（降级，须登录）。聚合推荐引入微博热门后与
/// 微博独立页推荐重复属预期语义；混排口径（2026-12-23 用户定）：
/// 推荐三源交错混排、保留各平台内部画像/推荐序，不按时间线；
/// 关注保持时间线混排。
enum UnifiedAdapters {
  /// 平台 -> 适配器一份工厂（搜索/关注用户/热榜/话题共用，
  /// 不再各处 switch 分发）。
  static func adapter(for platform: UnifiedPlatform)
    -> any UnifiedPlatformAdapter
  {
    switch platform {
    case .weibo: return WeiboUnifiedAdapter()
    case .tieba: return TiebaUnifiedAdapter()
    case .zhihu: return ZhihuUnifiedAdapter()
    case .x: return XUnifiedAdapter()
    }
  }

  static func aggregate(mode: FeedMode) -> [any UnifiedPlatformAdapter] {
    switch mode {
    case .recommend:
      return [
        WeiboUnifiedAdapter(aggregateRecommend: true),
        TiebaUnifiedAdapter(), ZhihuUnifiedAdapter(),
      ]
    case .following:
      return [
        WeiboUnifiedAdapter(),
        TiebaUnifiedAdapter(aggregateFollowing: true),
        ZhihuUnifiedAdapter(aggregateSurface: .following),
      ]
    }
  }
}

// MARK: - 知乎独立页适配（统一架构第 2 步）

extension ZhihuUnifiedAdapter {
  func feedPage(surface: ZhihuFeedSurface, cursor: String?) async throws -> UnifiedPage {
    // 知乎完全打不开兜底（2026-12-23 真机）：home 首屏
    // 失败/空结果时降级发现流，先能看内容，错误不吞给
    // 整页空白；分页（cursor 非空）不降级免混序。
    let page: ZhihuAggregatePage
    do {
      page = try await ZhihuEntry.feedPage(surface: surface, cursor: cursor)
      if surface == .home, cursor == nil, page.items.isEmpty {
        page = try await ZhihuEntry.feedPage(surface: .discover, cursor: nil)
      }
    } catch {
      guard surface == .home, cursor == nil else { throw error }
      page = try await ZhihuEntry.feedPage(surface: .discover, cursor: nil)
    }
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  func searchPage(query: String, cursor: String?) async throws -> UnifiedPage {
    let page = try await searchPageWithPeople(query: query, cursor: cursor)
    return UnifiedPage(
      items: page.items, nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  func searchPeople(query: String) async throws -> [ZhihuPersonSummary] {
    try await searchPageWithPeople(query: query, cursor: nil).people
  }

  private func searchPageWithPeople(query: String, cursor: String?) async throws
    -> (items: [UnifiedPost], people: [ZhihuPersonSummary], nextCursor: String?, hasMore: Bool)
  {
    let page = try await ZhihuEntry.searchPage(query: query, cursor: cursor)
    return (page.items.map(Self.post(from:)), page.people, page.nextCursor, page.hasMore)
  }

  /// 统一详情：DTO → UnifiedPost（title+富文本 body+媒体+计数），
  /// 相关回答（问题详情）一并转统一模型。
  func detail(id: String) async throws -> (post: UnifiedPost, related: [UnifiedPost], raw: ZhihuDetailItem) {
    let item = try await ZhihuEntry.detail(id: id)
    var post = UnifiedPost(
      id: UnifiedPostID(platform: .zhihu, rawID: item.id),
      author: UnifiedAuthor(
        id: item.authorProfileKey ?? item.authorID,
        name: item.authorName, handle: item.authorHeadline,
        avatarURL: item.avatarURL, badgeText: item.authorBadgeText),
      createdAt: item.date,
      title: item.title.isEmpty ? nil : item.title,
      body: RichText(plain: item.bodyText),
      // media 与图文块同源（大图翻页池），无块回退 imageURLs。
      media: item.bodyBlocks.isEmpty
        ? item.imageURLs.map { UnifiedMedia(kind: .image, url: $0) }
        : item.bodyBlocks.compactMap { block in
            block.imageURL.map {
              UnifiedMedia(
                kind: .image, url: $0,
                width: block.imageWidth, height: block.imageHeight)
            }
          },
      // 图文混排（知乎重排版）：图片留在原段落下，详情按序渲染。
      bodyBlocks: item.bodyBlocks.map { block in
        UnifiedBodyBlock(
          kind: block.kind == .image ? .image : .text,
          text: block.text,
          media: block.imageURL.map {
            UnifiedMedia(
              kind: .image, url: $0,
              width: block.imageWidth, height: block.imageHeight)
          })
      },
      counts: UnifiedCounts(
        comments: item.commentCount, upvotes: item.voteupCount,
        answers: item.answerCount > 0 ? item.answerCount : nil,
        followers: item.followerCount > 0 ? item.followerCount : nil,
        favorites: item.favoriteCount > 0 ? item.favoriteCount : nil),
      viewerState: UnifiedViewerState(
        vote: item.voteState, isCollected: item.isFavorited),
      kindLabel: item.kindLabel)
    post.seq = 0
    return (post, item.relatedItems.map(Self.post(from:)), item)
  }

  func commentsPage(id: String, cursor: String?, hot: Bool = true) async throws
    -> (items: [UnifiedComment], nextCursor: String?, hasMore: Bool)
  {
    let page = try await ZhihuEntry.commentsPage(id: id, cursor: cursor, hot: hot)
    return (page.items.map(Self.comment(from:)), page.nextCursor, page.hasMore)
  }

  func childComments(commentID: String) async throws -> [UnifiedComment] {
    try await ZhihuEntry.childComments(commentID: commentID).map(Self.comment(from:))
  }

  static func comment(from item: ZhihuCommentItem) -> UnifiedComment {
    UnifiedComment(
      id: UnifiedPostID(platform: .zhihu, rawID: item.id),
      author: UnifiedAuthor(
        id: item.authorProfileKey ?? item.authorID,
        name: item.authorName,
        handle: item.authorTag,
        avatarURL: item.avatarURL),
      createdAt: item.date,
      body: RichText(plain: item.text),
      media: item.imageURL.map { [UnifiedMedia(kind: .image, url: $0)] } ?? [],
      likeCount: item.likeCount, isLiked: item.liked,
      children: item.children.map { UnifiedCommentBox(comment(from: $0)) },
      replyToAuthorName: item.replyToName,
      childCount: item.childCount)
  }
}

// MARK: - 微博独立页适配（统一架构第 4 步）

extension WeiboUnifiedAdapter {
  /// 微博独立页推荐态：hottimeline 个性化算法推流（登录态按
  /// 画像），过滤已关注；不足 8 条深翻补齐（最多 4 页）。
  func recommendPage(cursor: String?) async throws -> UnifiedPage {
    var items: [UnifiedPost] = []
    var seen: Set<String> = []
    var next = cursor
    var hasMore = false
    for _ in 0..<4 {
      let page = try await WeiboEntry.recommendPage(cursor: next)
      let kept = await WeiboRecommendFilter.dropFollowed(
        page.items.map(Self.post(from:)))
      for item in kept where seen.insert(item.id.rawID).inserted {
        items.append(item)
      }
      hasMore = page.hasMore
      guard items.count < 8, page.hasMore, let n = page.nextCursor,
        n != next
      else { next = page.nextCursor; break }
      next = n
    }
    return UnifiedPage(items: items, nextCursor: next, hasMore: hasMore)
  }

  func homePage(cursor: String?) async throws -> UnifiedPage {
    let page = try await WeiboEntry.homePage(cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  func searchPage(query: String, cursor: String?) async throws -> UnifiedPage {
    let page = try await WeiboEntry.searchPage(query: query, cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  func detail(id: String, owner: String) async throws -> UnifiedPost {
    Self.post(from: try await WeiboEntry.detail(id: id, owner: owner))
  }

  func commentsPage(statusID: String, authorID: String, cursor: String?, hot: Bool)
    async throws -> (items: [UnifiedComment], nextCursor: String?, hasMore: Bool, total: Int?)
  {
    let page = try await WeiboEntry.commentsPage(
      statusID: statusID, authorID: authorID, cursor: cursor, hot: hot)
    return (page.items.map(Self.comment(from:)), page.nextCursor, page.hasMore, page.total)
  }

  func commentRepliesPage(commentID: String, authorID: String, cursor: String?)
    async throws -> (items: [UnifiedComment], nextCursor: String?, hasMore: Bool)
  {
    let page = try await WeiboEntry.commentRepliesPage(
      commentID: commentID, authorID: authorID, cursor: cursor)
    return (page.items.map(Self.comment(from:)), page.nextCursor, page.hasMore)
  }

  func noticesPage(kind: WeiboNoticeKindDTO, cursor: String?)
    async throws -> (items: [UnifiedNotice], posts: [String: UnifiedPost], nextCursor: String?, hasMore: Bool)
  {
    let page = try await WeiboEntry.noticesPage(kind: kind, cursor: cursor)
    var posts: [String: UnifiedPost] = [:]
    let items = page.items.map { notice -> UnifiedNotice in
      if let target = notice.targetPost {
        posts[notice.id] = Self.post(from: target)
      }
      return UnifiedNotice(
        id: UnifiedPostID(platform: .weibo, rawID: notice.id),
        kind: Self.noticeKind(from: notice.kind),
        actor: UnifiedAuthor(
          id: notice.actorID, name: notice.actorName, avatarURL: notice.actorAvatarURL),
        summary: notice.summary,
        createdAt: notice.date,
        targetPostID: notice.targetPost.map {
          UnifiedPostID(platform: .weibo, rawID: $0.id)
        })
    }
    return (items, posts, page.nextCursor, page.hasMore)
  }

  private static func noticeKind(from kind: WeiboNoticeKindDTO) -> UnifiedNotice.Kind {
    switch kind {
    case .comments: return .comment
    case .mentionStatuses, .mentionComments: return .mention
    case .likes: return .like
    }
  }

  static func post(from dto: WeiboPostDTO) -> UnifiedPost {
    var post = UnifiedPost(
      id: UnifiedPostID(platform: .weibo, rawID: dto.id),
      routeOwner: dto.owner,
      author: UnifiedAuthor(
        id: dto.authorID, name: dto.authorName,
        // 阶段0：删发布位置（region 自带「发布于」再加前缀会重复，
        // 用户也不要展示位置）；只留来源。
        handle: dto.sourceText.map { "来自 \($0)" },
        avatarURL: dto.authorAvatarURL, isVerified: dto.authorVerified),
      createdAt: dto.date,
      body: RichText(parsing: dto.text),
      media: dto.media.map { media in
        UnifiedMedia(
          kind: media.kind == .video ? .video : .image,
          url: media.url, thumbnailURL: media.thumbnailURL,
          width: media.width, height: media.height,
          durationSeconds: media.durationSeconds)
      },
      counts: UnifiedCounts(
        comments: dto.commentsCount, reposts: dto.repostsCount, likes: dto.likesCount),
      viewerState: UnifiedViewerState(
        isLiked: dto.liked, isFollowingAuthor: dto.authorFollowing),
      // 广告/置顶沿用现有微博流处理：打标签不隐藏。
      kindLabel: dto.isAd ? "广告" : (dto.isPinned ? "置顶" : nil))
    if let quoted = dto.quoted {
      post.quoted = UnifiedPostBox(Self.post(from: quoted))
      if post.body.isEmpty {
        post.repostContext = UnifiedRepostContext(author: post.author)
      }
    }
    return post
  }

  static func comment(from dto: WeiboCommentDTO) -> UnifiedComment {
    UnifiedComment(
      id: UnifiedPostID(platform: .weibo, rawID: dto.id),
      author: UnifiedAuthor(
        id: dto.authorID, name: dto.authorName,
        handle: dto.sourceText, avatarURL: dto.authorAvatarURL),
      createdAt: dto.date,
      body: RichText(parsing: dto.text),
      media: dto.imageURLs.map { UnifiedMedia(kind: .image, url: $0) },
      likeCount: dto.likesCount, isLiked: dto.liked,
      children: dto.children.map { UnifiedCommentBox(comment(from: $0)) },
      childCount: dto.childCount)
  }
}

extension String {
  fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - 作者主页适配（第二包 C 组）

extension WeiboUnifiedAdapter {
  /// 作者主页首屏：资料 + 帖子第一页（by uid 或 by screenName）。
  func authorPage(uid: String?, screenName: String?, cursor: String?)
    async throws -> (profile: UnifiedAuthorProfile, page: UnifiedPage)
  {
    let result = try await WeiboEntry.authorPage(
      uid: uid, screenName: screenName, cursor: cursor)
    let dto = result.profile
    let profile = UnifiedAuthorProfile(
      author: UnifiedAuthor(
        id: dto.id, name: dto.name, avatarURL: dto.avatarURL,
        isVerified: dto.verified, badgeText: dto.verifiedReason),
      description: dto.description, location: dto.location,
      coverURL: dto.coverURL, followersCount: dto.followersCount,
      followingCount: dto.friendsCount, postsCount: dto.statusesCount,
      isFollowing: dto.following, followsMe: dto.followsMe,
      isSelf: dto.isSelf)
    return (
      profile,
      UnifiedPage(
        items: result.items.map(Self.post(from:)),
        nextCursor: result.nextCursor, hasMore: result.hasMore))
  }

  func authorPostsPage(uid: String, cursor: String?) async throws -> UnifiedPage {
    let page = try await WeiboEntry.authorPostsPage(uid: uid, cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  /// 发评论 / 回复评论（用户点击触发），返回新评论（接口未回显时 nil）。
  func postComment(statusID: String, text: String, replyToCommentID: String?)
    async throws -> UnifiedComment?
  {
    let created = try await WeiboEntry.postComment(
      statusID: statusID, text: text, replyToCommentID: replyToCommentID)
    return created.map(Self.comment(from:))
  }
}

extension ZhihuUnifiedAdapter {
  func authorProfile(profileKey: String) async throws -> UnifiedAuthorProfile {
    let dto = try await ZhihuEntry.authorProfile(profileKey: profileKey)
    return UnifiedAuthorProfile(
      author: UnifiedAuthor(
        id: dto.profileKey, name: dto.name,
        handle: dto.headline.isEmpty ? nil : dto.headline,
        avatarURL: dto.avatarURL),
      description: dto.description.isEmpty ? nil : dto.description,
      coverURL: dto.coverURL, followersCount: dto.followerCount,
      followingCount: dto.followingCount, answersCount: dto.answerCount,
      articlesCount: dto.articleCount, voteupCount: dto.voteupCount,
      isFollowing: dto.isFollowing, isSelf: dto.isSelf)
  }

  func authorContentPage(profileKey: String, articles: Bool, cursor: String?)
    async throws -> UnifiedPage
  {
    let page = try await ZhihuEntry.authorContentPage(
      profileKey: profileKey, kind: articles ? .articles : .answers, cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }
}

// MARK: - 关注 / 取关与 X、贴吧作者资料（包 D）

extension WeiboUnifiedAdapter {
  /// 关注/取关转发模块真接口，返回确认后状态。
  func setFollowing(uid: String, following: Bool) async throws -> Bool {
    try await WeiboEntry.setFollowing(uid: uid, following: following)
  }
}

extension ZhihuUnifiedAdapter {
  func setFollowing(profileKey: String, following: Bool) async throws {
    try await ZhihuEntry.setFollowing(profileKey: profileKey, following: following)
  }
}

extension XUnifiedAdapter {
  /// X 作者资料真接口（头图/简介/计数/关注态；此前壳层拼空
  /// profile）。authorID 空时按 handle 解析（@提及进主页）。
  func authorProfile(authorID: String, handle: String?, owner: String)
    async throws -> UnifiedAuthorProfile
  {
    let dto = try await WeiboEntry.xAuthorProfile(
      authorID: authorID, handle: handle, owner: owner)
    return Self.profile(from: dto)
  }

  /// 本人资料（我的页 X 头像补全）。
  func ownProfile() async throws -> UnifiedAuthorProfile {
    Self.profile(from: try await WeiboEntry.xOwnProfile())
  }

  static func profile(from dto: XAuthorDTO) -> UnifiedAuthorProfile {
    UnifiedAuthorProfile(
      author: UnifiedAuthor(
        id: dto.id, name: dto.name,
        handle: dto.handle.isEmpty ? nil : "@\(dto.handle)",
        avatarURL: dto.avatarURL, isVerified: dto.verified),
      description: dto.description, location: dto.location,
      coverURL: dto.coverURL, followersCount: dto.followersCount,
      followingCount: dto.followingCount, postsCount: dto.postsCount,
      isFollowing: dto.following, followsMe: dto.followsMe,
      isSelf: dto.isSelf, isRequested: dto.isRequested,
      isProtected: dto.isProtected, portrait: nil)
  }

  /// 关注/取关转发模块真接口，返回 (following, requested)。
  /// 写操作未经真实账号验收，失败如实抛错不重试。
  func setFollowing(authorID: String, owner: String, following: Bool)
    async throws -> (following: Bool, requested: Bool)
  {
    try await WeiboEntry.xSetFollowing(
      authorID: authorID, owner: owner, following: following)
  }
}

extension TiebaUnifiedAdapter {
  /// 贴吧作者主页（包 D 统一骨架）：资料 + 帖子一页。
  func authorPage(userID: String, portrait: String?, name: String?, cursor: String?)
    async throws -> (profile: UnifiedAuthorProfile, page: UnifiedPage)
  {
    let result = try await TiebaEntry.authorPage(
      userID: userID, portrait: portrait, name: name, cursor: cursor)
    let dto = result.profile
    let profile = UnifiedAuthorProfile(
      author: UnifiedAuthor(
        id: dto.id, name: dto.name, avatarURL: dto.avatarURL),
      description: dto.intro, location: dto.location,
      coverURL: dto.coverURL, followersCount: dto.followersCount,
      followingCount: dto.followingCount, postsCount: dto.threadCount,
      isFollowing: dto.isFollowing, isSelf: dto.isSelf,
      portrait: dto.portrait)
    return (
      profile,
      UnifiedPage(
        items: result.items.map(Self.post(from:)),
        nextCursor: result.nextCursor, hasMore: result.hasMore))
  }

  func authorThreadsPage(userID: String, cursor: String?) async throws -> UnifiedPage {
    let page = try await TiebaEntry.authorThreadsPage(userID: userID, cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  func setFollowing(userID: String, portrait: String, name: String?, following: Bool)
    async throws
  {
    try await TiebaEntry.setFollowing(
      userID: userID, portrait: portrait, name: name, following: following)
  }
}

// MARK: - 关注用户列表（包 E 聚合页）
//
// 四平台我关注的用户，各自独立分页/失败（壳层分区隔离）；
// 未登录统一抛 UnifiedFollowingError.notLoggedIn 分区占位，
// 不冒充空列表。只读列表，不做批量取关（写操作不在本包）。

extension WeiboUnifiedAdapter {
  /// 微博 ajax/friendships/friends，page 递增（语义真机未验，
  /// 壳层去重+空页停兜底）。
  func followingUsersPage(cursor: String?) async throws -> UnifiedFollowingUsersPage {
    // WeiboEntry 为 @MainActor，同步登录标志须回主线程读。
    guard await MainActor.run(body: { WeiboEntry.isWeiboLoggedIn }) else {
      throw UnifiedFollowingError.notLoggedIn(.weibo)
    }
    let page = try await WeiboEntry.followingUsersPage(cursor: cursor)
    return UnifiedFollowingUsersPage(
      users: page.items.map { dto in
        UnifiedFollowingUser(
          platform: .weibo, authorID: dto.id, name: dto.name,
          subtitle: dto.description ?? dto.verifiedReason,
          avatarURL: dto.avatarURL, isVerified: dto.verified,
          route: UnifiedAuthorRoute(
            platform: .weibo, authorID: dto.id, screenName: dto.name,
            name: dto.name, avatarURL: dto.avatarURL))
      },
      nextCursor: page.nextCursor, hasMore: page.hasMore,
      totalCount: page.totalCount)
  }

  /// 任意用户关注者/关注了（用户页计数点开），映射同上。
  func relationshipsPage(
    authorID: String, kind: UnifiedRelationshipKind, cursor: String?
  ) async throws -> UnifiedFollowingUsersPage {
    guard await MainActor.run(body: { WeiboEntry.isWeiboLoggedIn }) else {
      throw UnifiedFollowingError.notLoggedIn(.weibo)
    }
    let page = try await WeiboEntry.relationshipsPage(
      uid: authorID, fans: kind == .followers, cursor: cursor)
    return UnifiedFollowingUsersPage(
      users: page.items.map { dto in
        UnifiedFollowingUser(
          platform: .weibo, authorID: dto.id, name: dto.name,
          subtitle: dto.description ?? dto.verifiedReason,
          avatarURL: dto.avatarURL, isVerified: dto.verified,
          route: UnifiedAuthorRoute(
            platform: .weibo, authorID: dto.id, screenName: dto.name,
            name: dto.name, avatarURL: dto.avatarURL))
      },
      nextCursor: page.nextCursor, hasMore: page.hasMore,
      totalCount: page.totalCount)
  }
}

extension ZhihuUnifiedAdapter {
  /// 知乎 members/{token}/followees，paging.next 分页。
  func followingUsersPage(cursor: String?) async throws -> UnifiedFollowingUsersPage {
    let summary = await ZhihuEntry.accountSummary()
    guard summary.isLoggedIn else {
      throw UnifiedFollowingError.notLoggedIn(.zhihu)
    }
    let page = try await ZhihuEntry.followingUsersPage(cursor: cursor)
    return UnifiedFollowingUsersPage(
      users: page.people.map { person in
        let key = person.profileKey ?? person.id
        return UnifiedFollowingUser(
          platform: .zhihu, authorID: key, name: person.name,
          subtitle: person.headline.isEmpty ? nil : person.headline,
          avatarURL: person.avatarURL,
          route: UnifiedAuthorRoute(
            platform: .zhihu, authorID: key, name: person.name,
            handle: person.headline.isEmpty ? nil : person.headline,
            avatarURL: person.avatarURL))
      },
      nextCursor: page.nextCursor, hasMore: page.hasMore,
      totalCount: page.totalCount)
  }

  func relationshipsPage(
    authorID: String, kind: UnifiedRelationshipKind, cursor: String?
  ) async throws -> UnifiedFollowingUsersPage {
    let summary = await ZhihuEntry.accountSummary()
    guard summary.isLoggedIn else {
      throw UnifiedFollowingError.notLoggedIn(.zhihu)
    }
    let page = try await ZhihuEntry.relationshipsPage(
      profileKey: authorID, followers: kind == .followers, cursor: cursor)
    return UnifiedFollowingUsersPage(
      users: page.people.map { person in
        let key = person.profileKey ?? person.id
        return UnifiedFollowingUser(
          platform: .zhihu, authorID: key, name: person.name,
          subtitle: person.headline.isEmpty ? nil : person.headline,
          avatarURL: person.avatarURL,
          route: UnifiedAuthorRoute(
            platform: .zhihu, authorID: key, name: person.name,
            handle: person.headline.isEmpty ? nil : person.headline,
            avatarURL: person.avatarURL))
      },
      nextCursor: page.nextCursor, hasMore: page.hasMore,
      totalCount: page.totalCount)
  }
}

extension TiebaUnifiedAdapter {
  /// 贴吧 followList 现成接口经 TiebaEntry 暴露，pn 页码分页。
  func followingUsersPage(cursor: String?) async throws -> UnifiedFollowingUsersPage {
    let summary = await TiebaEntry.accountSummary()
    guard summary.isLoggedIn else {
      throw UnifiedFollowingError.notLoggedIn(.tieba)
    }
    let page = try await TiebaEntry.followedUsersPage(cursor: cursor)
    return UnifiedFollowingUsersPage(
      users: page.users.map { dto in
        UnifiedFollowingUser(
          platform: .tieba, authorID: dto.id, name: dto.displayName,
          subtitle: dto.name.isEmpty || dto.name == dto.displayName
            ? nil : dto.name,
          avatarURL: dto.avatarURL,
          route: UnifiedAuthorRoute(
            platform: .tieba, authorID: dto.id, name: dto.displayName,
            avatarURL: dto.avatarURL, portrait: dto.portrait))
      },
      nextCursor: page.nextCursor, hasMore: page.hasMore,
      totalCount: page.totalCount)
  }

  func relationshipsPage(
    authorID: String, kind: UnifiedRelationshipKind, cursor: String?
  ) async throws -> UnifiedFollowingUsersPage {
    let summary = await TiebaEntry.accountSummary()
    guard summary.isLoggedIn else {
      throw UnifiedFollowingError.notLoggedIn(.tieba)
    }
    let page = try await TiebaEntry.relationshipsPage(
      userID: authorID, followers: kind == .followers, cursor: cursor)
    return UnifiedFollowingUsersPage(
      users: page.users.map { dto in
        UnifiedFollowingUser(
          platform: .tieba, authorID: dto.id, name: dto.displayName,
          subtitle: dto.name.isEmpty || dto.name == dto.displayName
            ? nil : dto.name,
          avatarURL: dto.avatarURL,
          route: UnifiedAuthorRoute(
            platform: .tieba, authorID: dto.id, name: dto.displayName,
            avatarURL: dto.avatarURL, portrait: dto.portrait))
      },
      nextCursor: page.nextCursor, hasMore: page.hasMore,
      totalCount: page.totalCount)
  }
}

extension XUnifiedAdapter {
  /// X GraphQL Following 新接口（queryId 自愈）；需梯子，
  /// 壳层懒加载点开才拉，失效只占位 X 区。
  func followingUsersPage(cursor: String?) async throws -> UnifiedFollowingUsersPage {
    guard await MainActor.run(body: { WeiboEntry.isXLoggedIn }) else {
      throw UnifiedFollowingError.notLoggedIn(.x)
    }
    let page = try await WeiboEntry.xFollowingUsersPage(cursor: cursor)
    return UnifiedFollowingUsersPage(
      users: page.items.map { dto in
        UnifiedFollowingUser(
          platform: .x, authorID: dto.id, name: dto.name,
          subtitle: dto.description.map { "@\(dto.handle) · \($0)" }
            ?? "@\(dto.handle)",
          avatarURL: dto.avatarURL, isVerified: dto.verified,
          route: UnifiedAuthorRoute(
            platform: .x, authorID: dto.id, screenName: dto.handle,
            name: dto.name, handle: "@\(dto.handle)",
            avatarURL: dto.avatarURL, owner: page.owner))
      },
      nextCursor: page.nextCursor, hasMore: page.hasMore,
      totalCount: nil)
  }

  func relationshipsPage(
    authorID: String, kind: UnifiedRelationshipKind, owner: String,
    cursor: String?
  ) async throws -> UnifiedFollowingUsersPage {
    guard await MainActor.run(body: { WeiboEntry.isXLoggedIn }) else {
      throw UnifiedFollowingError.notLoggedIn(.x)
    }
    let page = try await WeiboEntry.xRelationshipsPage(
      authorID: authorID, followers: kind == .followers,
      owner: owner, cursor: cursor)
    return UnifiedFollowingUsersPage(
      users: page.items.map { dto in
        UnifiedFollowingUser(
          platform: .x, authorID: dto.id, name: dto.name,
          subtitle: dto.description.map { "@\(dto.handle) · \($0)" }
            ?? "@\(dto.handle)",
          avatarURL: dto.avatarURL, isVerified: dto.verified,
          route: UnifiedAuthorRoute(
            platform: .x, authorID: dto.id, screenName: dto.handle,
            name: dto.name, handle: "@\(dto.handle)",
            avatarURL: dto.avatarURL, owner: page.owner))
      },
      nextCursor: page.nextCursor, hasMore: page.nextCursor != nil,
      totalCount: nil)
  }
}

// MARK: - 热榜词（适配器协议一份分发）

extension WeiboUnifiedAdapter {
  func hotWords() async throws -> [String] {
    try await WeiboEntry.hotSearchWords()
  }
}

extension TiebaUnifiedAdapter {
  func hotWords() async throws -> [String] {
    try await TiebaEntry.hotThreadTitles()
  }
}

extension ZhihuUnifiedAdapter {
  func hotWords() async throws -> [String] {
    try await ZhihuEntry.hotSearchWords()
  }
}

extension XUnifiedAdapter {
  func hotWords() async throws -> [String] {
    // 1.1 trends/place 已被 X 关闭时请求失败（2026-12-23
    // 真机）：兜底从为你时间线提取话题标签，不编造趋势，
    // 至少搜索落地有可点话题；时间线也失败才抛错。
    if let words = try? await WeiboEntry.xTrendWords(), !words.isEmpty {
      return words
    }
    let page = try await forYouPage(cursor: nil)
    var seen: Set<String> = []
    var words: [String] = []
    for post in page.items {
      for segment in post.body.segments {
        if case .topic(let tag) = segment {
          let word = tag.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
          if !word.isEmpty, seen.insert(word).inserted { words.append(word) }
        }
      }
    }
    return Array(words.prefix(20))
  }
}

// MARK: - 本地收藏夹（微博 / X 无收藏真接口）

/// 微博模块/API 无 favorites create/destroy、X 无 bookmark 接口
/// （第二包 C 组核查），收藏走本地持久化：UserDefaults 存
/// UnifiedPost 快照（Codable），按 platform:rawID 索引。
/// UI 必须标注「本地收藏」，不冒充平台收藏；知乎/贴吧走真接口不用此店。
enum LocalCollectionStore {
  private static let key = UnifiedSettings.localCollectionsKey

  static func isCollected(_ post: UnifiedPost) -> Bool {
    load()[post.id.key] != nil
  }

  /// 切换收藏，返回切换后的状态。存快照而非仅 id，
  /// 后续本地收藏夹列表可直接渲染卡片。
  @discardableResult
  static func toggle(_ post: UnifiedPost) -> Bool {
    var all = load()
    if all[post.id.key] != nil {
      all.removeValue(forKey: post.id.key)
      save(all)
      return false
    }
    all[post.id.key] = post
    save(all)
    return true
  }

  /// 按外部收藏态同步快照（知乎真接口收藏后记一份，
  /// 「我的收藏」同列；取消收藏同步移除）。
  static func set(_ post: UnifiedPost, collected: Bool) {
    var all = load()
    if collected {
      var snapshot = post
      snapshot.pushID = nil
      all[post.id.key] = snapshot
    } else {
      all.removeValue(forKey: post.id.key)
    }
    save(all)
  }

  static func all() -> [UnifiedPost] {
    load().values.sorted {
      ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
    }
  }

  private static func load() -> [String: UnifiedPost] {
    DefaultsJSONStore.load([String: UnifiedPost].self, key: key) ?? [:]
  }

  private static func save(_ all: [String: UnifiedPost]) {
    if all.isEmpty {
      DefaultsJSONStore.remove(key: key)
    } else {
      DefaultsJSONStore.save(all, key: key)
    }
  }
}

// MARK: - 推荐流评论预取缓存（2026-12-23 用户定，仅推荐流）
//
// 预存批次（聚合 50 条/单平台 20 条）连同评论一起提前存：微博/知乎
// 各拉评论首屏（微博按热度，与详情默认一致），详情打开
// 直接命中、零等待。贴吧详情走原生模块、壳层无统一评论
// 接口，不预取；X 不在聚合推荐内，同样不预取。
// 成本：一批约 20 条微博/知乎（各约 10 条），即约 20 个
// 评论请求，并发上限 3、跳过零评论帖；落盘 Caches 目录
// JSON（上限 60 帖 × 20 条评论，约 0.4–1 MB，系统可清），
// 不进 UserDefaults。条目 2 小时过期，详情命中即消费
// （重试/切排序/发评论后回读都走网络拿最新）。
@MainActor
@Observable
final class CommentPrefetchCache {
  static let shared = CommentPrefetchCache()

  struct Entry: Codable, Sendable {
    var items: [UnifiedComment]
    var nextCursor: String?
    var hasMore: Bool
    var fetchedAt: Date
  }

  private var entries: [String: Entry] = [:]
  private var inFlight: Set<String> = []
  private let ttl: TimeInterval = 2 * 60 * 60
  // 聚合批次升 50 + 单平台 20 后，60 会互相挤掉；升到 100。
  private let maxPosts = 100
  private let maxCommentsPerPost = 20

  private init() {
    entries = Self.loadFromDisk()
    prune()
  }

  /// 详情命中：新鲜条目整页返回并消费删除，无命中返回 nil
  /// 走原网络拉取。只供评论首屏（reset + 无游标）调用。
  func take(postID: UnifiedPostID) -> Entry? {
    guard let entry = entries[postID.key],
      Date().timeIntervalSince(entry.fetchedAt) < ttl
    else {
      entries[postID.key] = nil
      return nil
    }
    entries[postID.key] = nil
    persist()
    return entry
  }

  /// 信息流热评 peek：不消费条目，取点赞最高一条展示
  /// （2026-12-23 信息流操作栏统一：一条热评+三键）。
  func peekHotComment(postID: UnifiedPostID) -> UnifiedComment? {
    guard let entry = entries[postID.key],
      Date().timeIntervalSince(entry.fetchedAt) < ttl
    else { return nil }
    return entry.items.max { ($0.likeCount ?? 0) < ($1.likeCount ?? 0) }
  }

  /// 后台预取一批帖子的评论首屏。已缓存新鲜/在途/零评论/
  /// 非微博知乎直接跳过；失败不重试、不报错（详情照常拉）。
  func prefetch(posts: [UnifiedPost]) {
    let targets = posts.filter { post in
      (post.id.platform == .weibo || post.id.platform == .zhihu)
        && (post.counts.comments ?? 1) > 0
        && !inFlight.contains(post.id.key)
        && (entries[post.id.key].map {
          Date().timeIntervalSince($0.fetchedAt) >= ttl
        } ?? true)
    }
    guard !targets.isEmpty else { return }
    for post in targets { inFlight.insert(post.id.key) }
    Task { [weak self] in
      // 并发上限 3：分片并行，避免一批 20 请求同时打出去。
      for chunkStart in stride(from: 0, to: targets.count, by: 3) {
        let chunk = Array(targets[chunkStart..<min(chunkStart + 3, targets.count)])
        await withTaskGroup(
          of: (String, Entry?).self
        ) { group in
          for post in chunk {
            group.addTask {
              (post.id.key, await Self.fetchFirstPage(post))
            }
          }
          for await (key, entry) in group {
            guard let self else { return }
            self.inFlight.remove(key)
            if let entry { self.entries[key] = entry }
          }
        }
      }
      guard let self else { return }
      self.prune()
      self.persist()
    }
  }

  private nonisolated static func fetchFirstPage(
    _ post: UnifiedPost
  ) async -> Entry? {
    do {
      switch post.id.platform {
      case .weibo:
        let page = try await WeiboUnifiedAdapter().commentsPage(
          statusID: post.id.rawID, authorID: post.author.id,
          cursor: nil, hot: true)
        return Entry(
          items: Array(page.items.prefix(20)),
          nextCursor: page.nextCursor, hasMore: page.hasMore,
          fetchedAt: Date())
      case .zhihu:
        let page = try await ZhihuUnifiedAdapter().commentsPage(
          id: post.id.rawID, cursor: nil)
        return Entry(
          items: Array(page.items.prefix(20)),
          nextCursor: page.nextCursor, hasMore: page.hasMore,
          fetchedAt: Date())
      case .tieba, .x:
        return nil
      }
    } catch {
      return nil
    }
  }

  private func prune() {
    let now = Date()
    entries = entries.filter { now.timeIntervalSince($0.value.fetchedAt) < ttl }
    if entries.count > maxPosts {
      let sorted = entries.sorted { $0.value.fetchedAt > $1.value.fetchedAt }
      entries = Dictionary(uniqueKeysWithValues: Array(sorted.prefix(maxPosts)))
    }
    for key in Array(entries.keys) {
      guard var entry = entries[key], entry.items.count > maxCommentsPerPost else { continue }
      entry.items = Array(entry.items.prefix(maxCommentsPerPost))
      entries[key] = entry
    }
  }

  private static var fileURL: URL? {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
      .first?.appendingPathComponent("comment-prefetch.json")
  }

  private static func loadFromDisk() -> [String: Entry] {
    guard let url = fileURL, let data = try? Data(contentsOf: url),
      let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
    else { return [:] }
    return decoded
  }

  private func persist() {
    guard let url = Self.fileURL else { return }
    let snapshot = entries
    Task.detached(priority: .utility) {
      if let data = try? JSONEncoder().encode(snapshot) {
        try? data.write(to: url, options: .atomic)
      }
    }
  }
}
