// 统一内容模型（统一架构第 1 步：模型骨架，聚合先切）。
//
// 终局形态（用户 2026-12-22 定）：贴吧为底，微博/X/知乎只提供
// 内容接口，UI 全由贴吧实现；平台差异进字段、不进界面。
// 本文件零平台依赖：UI 只认这里的类型，永不 import 平台模块类型；
// 平台数据经 App/UnifiedAdapters.swift 的适配器转成 UnifiedPost。
import Foundation

// MARK: - 平台与标识

/// 产生内容的平台。聚合不是平台，只是混排视图，不产生内容。
enum UnifiedPlatform: String, CaseIterable, Hashable, Sendable {
  case weibo = "微博"
  case tieba = "贴吧"
  case zhihu = "知乎"
  case x = "X"
}

struct UnifiedPostID: Hashable, Sendable {
  let platform: UnifiedPlatform
  let rawID: String
  var key: String { "\(platform.rawValue):\(rawID)" }
}

// MARK: - 富文本

/// 正文分段：纯文本 / 链接 / @提及 / #话题# / 表情占位。
/// 适配器可直接给分段；只给纯文本时用 `RichText(parsing:)` 轻量切分。
enum RichTextSegment: Hashable, Sendable {
  case plain(String)
  case link(text: String, url: URL?)
  case mention(String)
  case topic(String)
  case emoticon(String)

  var text: String {
    switch self {
    case .plain(let text), .mention(let text), .topic(let text), .emoticon(let text):
      return text
    case .link(let text, _):
      return text
    }
  }
}

struct RichText: Hashable, Sendable {
  var segments: [RichTextSegment]
  var plainText: String { segments.map(\.text).joined() }
  var isEmpty: Bool { plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  init(segments: [RichTextSegment]) { self.segments = segments }
  init(plain text: String) { segments = text.isEmpty ? [] : [.plain(text)] }

  /// 轻量切分 http(s) 链接、@提及、#话题#；其余保持纯文本。
  /// 平台特有标记（微博表情图、知乎公式等）由适配器预处理，不在此猜。
  init(parsing text: String) {
    guard !text.isEmpty else { segments = []; return }
    // 微博 #话题# 与 X #hashtag（无闭合 #）都切话题段。
    let pattern = #"(https?://[^\s]+)|(@[^\s@#：:，。；;、]+)|(#[^#\s]+#)|(#[A-Za-z0-9_\u4e00-\u9fff]+)"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else {
      segments = [.plain(text)]
      return
    }
    var result: [RichTextSegment] = []
    var cursor = text.startIndex
    for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
      guard let range = Range(match.range, in: text) else { continue }
      if cursor < range.lowerBound {
        result.append(.plain(String(text[cursor..<range.lowerBound])))
      }
      let token = String(text[range])
      if token.hasPrefix("http") {
        result.append(.link(text: token, url: URL(string: token)))
      } else if token.hasPrefix("@") {
        result.append(.mention(token))
      } else {
        result.append(.topic(token))
      }
      cursor = range.upperBound
    }
    if cursor < text.endIndex {
      result.append(.plain(String(text[cursor...])))
    }
    segments = result.isEmpty ? [.plain(text)] : result
  }
}

// MARK: - 作者 / 媒体 / 计数 / 来源

struct UnifiedAuthor: Hashable, Sendable {
  var id: String = ""
  var name: String = ""
  /// @handle（微博/X）、知乎 headline、贴吧等级名等副标题位。
  var handle: String? = nil
  var avatarURL: URL? = nil
  var isVerified: Bool = false
  /// 认证/等级文案（贴吧等级、知乎徽章说明），无则 nil 不占位。
  var badgeText: String? = nil
}

struct UnifiedMedia: Hashable, Sendable, Identifiable {
  enum Kind: Hashable, Sendable { case image, video, livePhoto }
  var kind: Kind = .image
  var url: URL
  var thumbnailURL: URL? = nil
  var width: Int? = nil
  var height: Int? = nil
  /// 平台标记为敏感内容（X possibly_sensitive 等）；默认遮罩，
  /// 由统一设置全局开关决定是否直接显示，逐条点显始终保留。
  var isSensitive: Bool = false
  var durationSeconds: Int? = nil

  var id: String { url.absoluteString }
  var aspectRatio: Double? {
    guard let width, let height, width > 0, height > 0 else { return nil }
    return Double(width) / Double(height)
  }
  var displayURL: URL { thumbnailURL ?? url }
}

struct UnifiedCounts: Hashable, Sendable {
  var comments: Int? = nil
  var reposts: Int? = nil
  var likes: Int? = nil
  /// 知乎赞同（与 likes 分开，避免语义混淆；卡片同位展示）。
  var upvotes: Int? = nil
  var views: Int? = nil
  var answers: Int? = nil
  var followers: Int? = nil
  /// 知乎收藏数（favlists_count）。
  var favorites: Int? = nil
}

struct UnifiedViewerState: Hashable, Sendable {
  var isLiked: Bool = false
  var isReposted: Bool = false
  var vote: Int = 0  // 知乎赞同 1 / 反对 -1 / 未表态 0
  var isFollowingAuthor: Bool = false
  /// 是否已收藏（知乎真接口；X 无 bookmark 接口恒 false 本地形态）。
  var isCollected: Bool = false
}

/// 内容来源容器：吧 / 话题 / 问题 / 专栏等，点进统一主页骨架用。
struct UnifiedSourceRef: Hashable, Sendable {
  var name: String
  var rawID: String? = nil
  var avatarURL: URL? = nil
}

/// 转发上下文：谁转发、转发语。被转原文走 UnifiedPost.quoted。
struct UnifiedRepostContext: Hashable, Sendable {
  var author: UnifiedAuthor
  var text: RichText? = nil
  var createdAt: Date? = nil
}

// MARK: - 统一帖子

/// 递归引用盒（转发原文 / 引用帖与本体同模型）。
final class UnifiedPostBox: @unchecked Sendable, Hashable {
  let post: UnifiedPost
  init(_ post: UnifiedPost) { self.post = post }
  static func == (lhs: UnifiedPostBox, rhs: UnifiedPostBox) -> Bool { lhs.post == rhs.post }
  func hash(into hasher: inout Hasher) { hasher.combine(post.id) }
}

struct UnifiedPost: Identifiable, Hashable, Sendable {
  let id: UnifiedPostID
  /// 路由附加信息（如微博多账号 owner），UI 不展示。
  var routeOwner: String = ""
  var author: UnifiedAuthor
  var createdAt: Date? = nil
  /// 贴吧帖标题 / 知乎问题标题；微博/X 为 nil。
  var title: String? = nil
  var body: RichText
  var media: [UnifiedMedia] = []
  /// 转发原文 / 引用帖，递归同模型（微博/X 同构）。
  var quoted: UnifiedPostBox? = nil
  var repostContext: UnifiedRepostContext? = nil
  var counts = UnifiedCounts()
  var viewerState = UnifiedViewerState()
  var source: UnifiedSourceRef? = nil
  /// 内容形态标记（知乎回答/文章/想法、贴吧精华/置顶等），卡片小字展示。
  var kindLabel: String? = nil
  /// 来源说明（知乎“XXX 赞同了回答”等），无则 nil。
  var actionText: String? = nil
  var isSensitive: Bool { media.contains(where: \.isSensitive) }
  /// 拉取顺序，时间缺失时保持稳定排序（聚合混排用）。
  var seq: Int = 0
}

// MARK: - 统一评论 / 消息（骨架，后续拆详情/消息页时填充适配）

final class UnifiedCommentBox: @unchecked Sendable, Hashable {
  let comment: UnifiedComment
  init(_ comment: UnifiedComment) { self.comment = comment }
  static func == (lhs: UnifiedCommentBox, rhs: UnifiedCommentBox) -> Bool {
    lhs.comment == rhs.comment
  }
  func hash(into hasher: inout Hasher) { hasher.combine(comment.id) }
}

/// 贴吧楼层/楼中楼、微博评论/回复、知乎评论/子评论、X 回复串同构。
struct UnifiedComment: Identifiable, Hashable, Sendable {
  let id: UnifiedPostID
  var author: UnifiedAuthor
  var createdAt: Date? = nil
  var body: RichText
  var media: [UnifiedMedia] = []
  var likeCount: Int? = nil
  var isLiked: Bool = false
  /// 楼中楼 / 子评论，递归同模型。
  var children: [UnifiedCommentBox] = []
  var replyToAuthorName: String? = nil
  /// 子评论总数（知乎 child_comment_count 等），children 可能只含预览。
  var childCount: Int = 0
}

/// 统一消息：底栏消息角标汇总与消息页列表共用。
struct UnifiedNotice: Identifiable, Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case comment, mention, like, repost, follow, system, other
  }
  let id: UnifiedPostID
  var kind: Kind = .other
  var actor: UnifiedAuthor? = nil
  var summary: String
  var createdAt: Date? = nil
  var isUnread: Bool = false
  /// 点开目标帖（统一详情骨架路由用），无则 nil。
  var targetPostID: UnifiedPostID? = nil
}

// MARK: - 适配层协议

struct UnifiedPage: Sendable {
  var items: [UnifiedPost]
  var nextCursor: String?
  var hasMore: Bool
}

enum UnifiedAdapterError: Error, LocalizedError {
  case notYetIntegrated(UnifiedPlatform)
  var errorDescription: String? {
    switch self {
    case .notYetIntegrated(let platform): return "\(platform.rawValue)统一适配尚未接入"
    }
  }
}

/// 每平台一个适配器：平台数据 → UnifiedPost，动作转发后续在此扩展。
/// UI 层只依赖本协议与统一模型，永不 import 平台模块类型。
protocol UnifiedPlatformAdapter: Sendable {
  var platform: UnifiedPlatform { get }
  func page(cursor: String?) async throws -> UnifiedPage
}

// MARK: - 统一设置（模型层开关）

enum UnifiedSettings {
  /// “显示被标记为敏感内容的媒体”全局开关（统一设置页控制）。
  static let showSensitiveMediaKey = "shell.showSensitiveMedia"
  static var showSensitiveMedia: Bool {
    UserDefaults.standard.bool(forKey: showSensitiveMediaKey)
  }

  /// 统一搜索是否包含 X（搜索页「包含 X（需梯子）」开关控制）。
  /// 默认关：键不存在时 bool(forKey:) 为 false，scopes 不含 X、
  /// 混排不请求 X 搜索、落地不请求 X 趋势，避免无梯子拖慢；
  /// 用户手动开启后 @AppStorage 记忆，开启才发 X 请求。
  static let searchIncludeXKey = "shell.searchIncludeX"
  static var searchIncludeX: Bool {
    UserDefaults.standard.bool(forKey: searchIncludeXKey)
  }
}
