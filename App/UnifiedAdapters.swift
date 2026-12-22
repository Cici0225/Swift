// 平台适配器：平台 DTO → UnifiedPost（统一架构第 1 步）。
//
// 这是壳层唯一 import 平台模块做数据转换的地方；UI 只认统一模型。
// 各平台独立页 UI 后续逐个拆时，详情/评论/通知适配也加在这里，
// 直到模块只剩内容接口。X 先预留接口，拆 X 时实现（敏感标记
// 数据层 possibly_sensitive 已解析，届时映射到 UnifiedMedia.isSensitive）。
import Foundation
import TiebaModule
import WeiboModule
import ZhihuModule

struct WeiboUnifiedAdapter: UnifiedPlatformAdapter {
  let platform: UnifiedPlatform = .weibo
  func page(cursor: String?) async throws -> UnifiedPage {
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
      viewerState: UnifiedViewerState(isLiked: item.liked))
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

struct TiebaUnifiedAdapter: UnifiedPlatformAdapter {
  let platform: UnifiedPlatform = .tieba
  func page(cursor: String?) async throws -> UnifiedPage {
    let page = try await TiebaEntry.aggregatePage(cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  static func post(from item: TiebaAggregateItem) -> UnifiedPost {
    UnifiedPost(
      id: UnifiedPostID(platform: .tieba, rawID: item.id),
      author: UnifiedAuthor(
        name: item.authorName, avatarURL: item.avatarURL,
        badgeText: item.authorLevelName),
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
  func page(cursor: String?) async throws -> UnifiedPage {
    let page = try await ZhihuEntry.aggregatePage(cursor: cursor)
    return UnifiedPage(
      items: page.items.map(Self.post(from:)),
      nextCursor: page.nextCursor, hasMore: page.hasMore)
  }

  static func post(from item: ZhihuAggregateItem) -> UnifiedPost {
    UnifiedPost(
      id: UnifiedPostID(platform: .zhihu, rawID: item.id),
      author: UnifiedAuthor(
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
      actionText: item.actionText)
  }
}

/// X 预留：拆 X 时实现（timeline → UnifiedPost，敏感标记映射
/// isSensitive）；聚合流不含 X，本适配器暂不参与混排。
struct XUnifiedAdapter: UnifiedPlatformAdapter {
  let platform: UnifiedPlatform = .x
  func page(cursor: String?) async throws -> UnifiedPage {
    throw UnifiedAdapterError.notYetIntegrated(.x)
  }
}

/// 聚合混排的适配器集合（微博/贴吧/知乎，不含 X）。
enum UnifiedAdapters {
  static let aggregate: [any UnifiedPlatformAdapter] = [
    WeiboUnifiedAdapter(), TiebaUnifiedAdapter(), ZhihuUnifiedAdapter(),
  ]
}
