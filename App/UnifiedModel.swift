// 统一内容模型（统一架构第 1 步：模型骨架，聚合先切）。
//
// 终局形态（用户 2026-12-22 定）：贴吧为底，微博/X/知乎只提供
// 内容接口，UI 全由贴吧实现；平台差异进字段、不进界面。
// 本文件零平台依赖：UI 只认这里的类型，永不 import 平台模块类型；
// 平台数据经 App/UnifiedAdapters.swift 的适配器转成 UnifiedPost。
import Foundation

// MARK: - 平台与标识

/// 产生内容的平台。聚合不是平台，只是混排视图，不产生内容。
enum UnifiedPlatform: String, CaseIterable, Hashable, Sendable, Codable {
  case weibo = "微博"
  case tieba = "贴吧"
  case zhihu = "知乎"
  case x = "X"
}

/// 首页双态（包 B，2026-12-22 用户想法）：推荐 / 关注。
/// 顶栏胶囊与展开条目标签带双态，首页根页左滑切关注、右滑回推荐；
/// 各平台双态数据源见 UnifiedAdapters.aggregate(mode:) 与各独立页。
/// 聚合不含 X，X 双态只在 X 独立页。
enum FeedMode: String, CaseIterable, Hashable, Sendable {
  case recommend
  case following

  var label: String { self == .recommend ? "推荐" : "关注" }
}

struct UnifiedPostID: Hashable, Sendable, Codable {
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

// 启动缓存需要 Codable；关联值枚举手写编解码（kind + text/url）。
extension RichTextSegment: Codable {
  enum CodingKeys: String, CodingKey { case kind, text, url }
  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .plain(let text):
      try container.encode("plain", forKey: .kind); try container.encode(text, forKey: .text)
    case .link(let text, let url):
      try container.encode("link", forKey: .kind); try container.encode(text, forKey: .text)
      try container.encodeIfPresent(url, forKey: .url)
    case .mention(let text):
      try container.encode("mention", forKey: .kind); try container.encode(text, forKey: .text)
    case .topic(let text):
      try container.encode("topic", forKey: .kind); try container.encode(text, forKey: .text)
    case .emoticon(let text):
      try container.encode("emoticon", forKey: .kind); try container.encode(text, forKey: .text)
    }
  }
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let text = try container.decode(String.self, forKey: .text)
    switch try container.decode(String.self, forKey: .kind) {
    case "link": self = .link(text: text, url: try container.decodeIfPresent(URL.self, forKey: .url))
    case "mention": self = .mention(text)
    case "topic": self = .topic(text)
    case "emoticon": self = .emoticon(text)
    default: self = .plain(text)
    }
  }
}

struct RichText: Hashable, Sendable, Codable {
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

struct UnifiedAuthor: Hashable, Sendable, Codable {
  var id: String = ""
  var name: String = ""
  /// @handle（微博/X）、知乎 headline、贴吧等级名等副标题位。
  var handle: String? = nil
  var avatarURL: URL? = nil
  var isVerified: Bool = false
  /// 认证/等级文案（贴吧等级、知乎徽章说明），无则 nil 不占位。
  var badgeText: String? = nil
  /// 贴吧 portrait（统一用户页关注/取关必填标识），其余平台 nil。
  var portrait: String? = nil
}

struct UnifiedMedia: Hashable, Sendable, Identifiable, Codable {
  enum Kind: String, Hashable, Sendable, Codable { case image, video, livePhoto }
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

/// 正文图文块（知乎长文重排版）：图片留在对应段落下面，
/// 详情按块顺序渲染；无块时回退 body 全文 + media 堆文末。
struct UnifiedBodyBlock: Hashable, Sendable, Codable {
  enum Kind: String, Hashable, Sendable, Codable { case text, image }
  var kind: Kind
  var text: String? = nil
  var media: UnifiedMedia? = nil
}

struct UnifiedCounts: Hashable, Sendable, Codable {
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

struct UnifiedViewerState: Hashable, Sendable, Codable {
  var isLiked: Bool = false
  var isReposted: Bool = false
  var vote: Int = 0  // 知乎赞同 1 / 反对 -1 / 未表态 0
  var isFollowingAuthor: Bool = false
  /// 是否已收藏（知乎真接口；X 无 bookmark 接口恒 false 本地形态）。
  var isCollected: Bool = false
}

/// 内容来源容器：吧 / 话题 / 问题 / 专栏等，点进统一主页骨架用。
struct UnifiedSourceRef: Hashable, Sendable, Codable {
  var name: String
  var rawID: String? = nil
  var avatarURL: URL? = nil
}

/// 转发上下文：谁转发、转发语。被转原文走 UnifiedPost.quoted。
struct UnifiedRepostContext: Hashable, Sendable, Codable {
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

// 递归引用盒的 Codable：单值容器直接编解码内层 UnifiedPost。
extension UnifiedPostBox: Codable {
  convenience init(from decoder: Decoder) throws {
    self.init(try decoder.singleValueContainer().decode(UnifiedPost.self))
  }
  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(post)
  }
}

struct UnifiedPost: Identifiable, Hashable, Sendable, Codable {
  let id: UnifiedPostID
  /// 路由附加信息（如微博多账号 owner），UI 不展示。
  var routeOwner: String = ""
  var author: UnifiedAuthor
  var createdAt: Date? = nil
  /// 贴吧帖标题 / 知乎问题标题；微博/X 为 nil。
  var title: String? = nil
  var body: RichText
  var media: [UnifiedMedia] = []
  /// 图文混排块（知乎详情）；其余平台为空走旧渲染。
  /// 可选：旧版落盘缓存无此键，合成 Decodable 对非可选新字段
  /// 会整批解码失败、首页缓存全丢（run #101 首页黑空白根因之一）。
  var bodyBlocks: [UnifiedBodyBlock]? = nil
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
  /// 阶段0：每次 push 的唯一标识（per-push identity）。
  /// 同一帖子重复打开时目的地视图身份必须全新，避免复用旧
  /// VC/closing 残留态；不参与内容语义，缓存里可为 nil。
  var pushID: String? = nil

  /// 带全新 pushID 的副本，push 进导航栈前调用。
  func freshPushCopy() -> UnifiedPost {
    var copy = self
    copy.pushID = UUID().uuidString
    return copy
  }
}

// MARK: - 旧缓存容错解码（run #110 首页黑屏）
//
// 合成 Decodable 不认属性默认值：后来新增的非可选字段
// （isCollected/isFollowingAuthor/isSensitive 等）在旧落盘
// 缓存里没有键，整批解码失败、缓存全丢，首页只能等网络，
// 单源一慢就整页空白。以下手写 decode 全部 decodeIfPresent
// + 默认值，旧缓存永远能读；encode 仍走合成。

extension UnifiedAuthor {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
    name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    handle = try c.decodeIfPresent(String.self, forKey: .handle)
    avatarURL = try c.decodeIfPresent(URL.self, forKey: .avatarURL)
    isVerified = try c.decodeIfPresent(Bool.self, forKey: .isVerified) ?? false
    badgeText = try c.decodeIfPresent(String.self, forKey: .badgeText)
    portrait = try c.decodeIfPresent(String.self, forKey: .portrait)
  }
  enum CodingKeys: String, CodingKey {
    case id, name, handle, avatarURL, isVerified, badgeText, portrait
  }
}

extension UnifiedMedia {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .image
    url = try c.decode(URL.self, forKey: .url)
    thumbnailURL = try c.decodeIfPresent(URL.self, forKey: .thumbnailURL)
    width = try c.decodeIfPresent(Int.self, forKey: .width)
    height = try c.decodeIfPresent(Int.self, forKey: .height)
    isSensitive = try c.decodeIfPresent(Bool.self, forKey: .isSensitive) ?? false
    durationSeconds = try c.decodeIfPresent(Int.self, forKey: .durationSeconds)
  }
  enum CodingKeys: String, CodingKey {
    case kind, url, thumbnailURL, width, height, isSensitive, durationSeconds
  }
}

extension UnifiedViewerState {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    isLiked = try c.decodeIfPresent(Bool.self, forKey: .isLiked) ?? false
    isReposted = try c.decodeIfPresent(Bool.self, forKey: .isReposted) ?? false
    vote = try c.decodeIfPresent(Int.self, forKey: .vote) ?? 0
    isFollowingAuthor =
      try c.decodeIfPresent(Bool.self, forKey: .isFollowingAuthor) ?? false
    isCollected = try c.decodeIfPresent(Bool.self, forKey: .isCollected) ?? false
  }
  enum CodingKeys: String, CodingKey {
    case isLiked, isReposted, vote, isFollowingAuthor, isCollected
  }
}

extension UnifiedPost {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UnifiedPostID.self, forKey: .id)
    routeOwner = try c.decodeIfPresent(String.self, forKey: .routeOwner) ?? ""
    author = try c.decodeIfPresent(UnifiedAuthor.self, forKey: .author)
      ?? UnifiedAuthor()
    createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    body = try c.decodeIfPresent(RichText.self, forKey: .body)
      ?? RichText(plain: "")
    media = try c.decodeIfPresent([UnifiedMedia].self, forKey: .media) ?? []
    bodyBlocks = try c.decodeIfPresent([UnifiedBodyBlock].self, forKey: .bodyBlocks)
    quoted = try c.decodeIfPresent(UnifiedPostBox.self, forKey: .quoted)
    repostContext = try c.decodeIfPresent(
      UnifiedRepostContext.self, forKey: .repostContext)
    counts = try c.decodeIfPresent(UnifiedCounts.self, forKey: .counts)
      ?? UnifiedCounts()
    viewerState = try c.decodeIfPresent(
      UnifiedViewerState.self, forKey: .viewerState) ?? UnifiedViewerState()
    source = try c.decodeIfPresent(UnifiedSourceRef.self, forKey: .source)
    kindLabel = try c.decodeIfPresent(String.self, forKey: .kindLabel)
    actionText = try c.decodeIfPresent(String.self, forKey: .actionText)
    seq = try c.decodeIfPresent(Int.self, forKey: .seq) ?? 0
    pushID = try c.decodeIfPresent(String.self, forKey: .pushID)
  }
  enum CodingKeys: String, CodingKey {
    case id, routeOwner, author, createdAt, title, body, media, bodyBlocks
    case quoted, repostContext, counts, viewerState, source, kindLabel
    case actionText, seq, pushID
  }
}

extension Array where Element == UnifiedPost {
  /// append 防重（阶段0）：栈顶已是同一帖子时忽略（连点/徽标
  /// 误触重复 push），其余带全新 pushID 入栈。
  mutating func appendPush(_ post: UnifiedPost) {
    guard last?.id.key != post.id.key else { return }
    append(post.freshPushCopy())
  }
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

extension UnifiedCommentBox: Codable {
  convenience init(from decoder: Decoder) throws {
    self.init(try decoder.singleValueContainer().decode(UnifiedComment.self))
  }
  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(comment)
  }
}

/// 贴吧楼层/楼中楼、微博评论/回复、知乎评论/子评论、X 回复串同构。
struct UnifiedComment: Identifiable, Hashable, Sendable, Codable {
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
struct UnifiedNotice: Identifiable, Hashable, Sendable, Codable {
  enum Kind: String, Hashable, Sendable, Codable {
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
  func searchPage(query: String, cursor: String?) async throws -> UnifiedPage
  func followingUsersPage(cursor: String?) async throws
    -> UnifiedFollowingUsersPage
  func hotWords() async throws -> [String]
}

// MARK: - 关注用户（包 E 聚合页）

/// 我关注的一个用户（四平台统一行形态）：头像/昵称/副标题/
/// 认证，点行经 route 进包 D 统一用户页。subtitle 为 handle
/// 或简介/headline（平台有什么显什么，无则 nil 不占位）。
struct UnifiedFollowingUser: Identifiable, Hashable, Sendable {
  let platform: UnifiedPlatform
  /// 平台作者 id（微博 uid / 知乎 profileKey / 贴吧 uid / X id）。
  let authorID: String
  var name: String
  var subtitle: String? = nil
  var avatarURL: URL? = nil
  var isVerified: Bool = false
  /// 统一用户页路由（包 D 骨架，含贴吧 portrait / X owner）。
  var route: UnifiedAuthorRoute

  var id: String { "\(platform.rawValue):\(authorID)" }
}

/// 关注用户一页：cursor 不透明（微博/贴吧页码、知乎 paging.next、
/// X Bottom cursor），totalCount 拿不到为 nil（X 恒 nil，
/// 只显已加载数，不编造总数）。
struct UnifiedFollowingUsersPage: Sendable {
  var users: [UnifiedFollowingUser]
  var nextCursor: String?
  var hasMore: Bool
  var totalCount: Int? = nil
}

/// 用户页计数点开的关系列表种类（四平台同口径）。
enum UnifiedRelationshipKind: String, Hashable, Sendable {
  case followers
  case following
  var title: String { self == .followers ? "关注者" : "关注了" }
}

/// 未登录与加载失败分开：分区占位提示登录，不冒充空列表，
/// 也不与网络/接口错误混为一谈。
enum UnifiedFollowingError: Error, LocalizedError {
  case notLoggedIn(UnifiedPlatform)
  var errorDescription: String? {
    switch self {
    case .notLoggedIn(let platform):
      return "未登录\(platform.rawValue)，登录后可看关注用户"
    }
  }
}

// MARK: - 统一设置（模型层开关）

enum UnifiedSettings {
  /// 存储键一份定义（字符串值不变，改名只改常量名不丢用户数据）。
  static let themeModeKey = "shell.themeMode"
  static let searchIncludeWeiboKey = "shell.searchIncludeWeibo"
  static let searchHistoryKey = "shell.searchHistory"
  static let searchIncludeTiebaKey = "shell.searchIncludeTieba"
  static let searchIncludeZhihuKey = "shell.searchIncludeZhihu"
  static let myAccountsCacheKey = "shell.myAccountsCache.v1"
  static let localCollectionsKey = "shell.localCollections.v1"
  /// 主题色（设置·外观）：预设名 + 自定义 hex。
  static let themeColorKey = "shell.themeColor"
  static let themeColorCustomKey = "shell.themeColorCustom"
  /// 浏览历史 / 离线缓存全平台快照（我的页重构）。
  static let browsingHistoryKey = "shell.browsingHistory.v1"
  static let offlineCacheKey = "shell.offlineCache.v1"
  static let localFollowedTopicsKey = "shell.localFollowedTopics.v1"
  static func feedCacheKey(_ feed: String) -> String {
    "shell.feedCache.v1.\(feed)"
  }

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

  /// 「进入应用立刻刷新」开关（统一设置页控制）。默认关 = 缓存优先：
  /// 启动先展示上次时间线顶部、不自动网络刷新，双击首页 tab /
  /// 下拉 / 滑到底才刷新；开启则每次进入照常立刻刷新。
  /// 键不存在时 bool(forKey:) 为 false，正好是默认关。
  static let refreshOnLaunchKey = "shell.refreshOnLaunch"
  static var refreshOnLaunch: Bool {
    UserDefaults.standard.bool(forKey: refreshOnLaunchKey)
  }

  /// 全局阅读设置（2026-12-23 由贴吧阅读设置升全局）：字体/
  /// 正文字号/行距/媒体加载一份口径，壳层卡片/评论/详情正文
  /// 与贴吧原生页同读；设置页改动同步写贴吧 store 与此键。
  static let readingFontFamilyKey = "shell.readingFontFamily"
  static let readingFontSizeKey = "shell.readingFontSize"
  static let readingLineSpacingKey = "shell.readingLineSpacing"
  static let readingMediaLoadingKey = "shell.readingMediaLoading"

  /// 检测更新自动检测开关（设置「检测更新」组，默认开：
  /// 打开设置即自动查一次最新成功构建）。
  static let autoCheckUpdateKey = "shell.autoCheckUpdate"

  /// 图片缓存上限（MB）：设置 Picker 一份口径，同步四平台与
  /// 壳层 UnifiedImageCache/URLCache。默认 300。
  static let imageCacheLimitMBKey = "shell.imageCacheLimitMB"
  static var imageCacheLimitMB: Int {
    let value = UserDefaults.standard.integer(forKey: imageCacheLimitMBKey)
    return value > 0 ? value : 300
  }
}

// MARK: - 启动缓存（上次时间线顶部）

/// 各首页时间线首屏缓存：UserDefaults 存 JSON，按 feed 名分键，
/// 默认存前 30 条（聚合 50，见 save 的 limit）。refresh 成功
/// 后写、启动缓存优先时读；
/// 解码失败（模型变更等）按无缓存处理，照常网络刷新。
/// UserDefaults JSON 一份读写（Feed 缓存/账号摘要/本地收藏共用）。
enum DefaultsJSONStore {
  static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
    guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }

  static func save<T: Encodable>(_ value: T, key: String) {
    if let data = try? JSONEncoder().encode(value) {
      UserDefaults.standard.set(data, forKey: key)
    }
  }

  static func remove(key: String) {
    UserDefaults.standard.removeObject(forKey: key)
  }
}

enum FeedCache {
  private static func key(_ feed: String) -> String {
    UnifiedSettings.feedCacheKey(feed)
  }

  static func load(_ feed: String) -> [UnifiedPost] {
    DefaultsJSONStore.load([UnifiedPost].self, key: key(feed)) ?? []
  }

  /// 只在 refresh 成功后调用；成功但为空则清掉旧缓存，避免展示已不存在的内容。
  /// limit 为落盘容量：默认 30，聚合首屏/预存批次 50、单平台预存 20。
  static func save(_ feed: String, _ posts: [UnifiedPost], limit: Int = 30) {
    guard !posts.isEmpty else {
      DefaultsJSONStore.remove(key: key(feed))
      return
    }
    DefaultsJSONStore.save(Array(posts.prefix(limit)), key: key(feed))
  }

  /// 缓存优先判定：开关关且有缓存才返回缓存，否则 nil（照常刷新）。
  static func cachedIfCacheFirst(_ feed: String) -> [UnifiedPost]? {
    guard !UnifiedSettings.refreshOnLaunch else { return nil }
    let cached = load(feed)
    return cached.isEmpty ? nil : cached
  }

  // MARK: 推荐流预缓存批次（2026-12-23 用户定，仅推荐流）

  /// 预存的下一批推荐（聚合 50 条/单平台 20 条）：与首屏
  /// 缓存分键，刷新/滑到底时整批秒开，随即后台再预存一批。
  /// 关注流按时间线不提前缓存，不走这里。
  static func loadPrefetch(_ feed: String) -> [UnifiedPost] {
    load(feed + ".prefetch")
  }

  static func savePrefetch(
    _ feed: String, _ posts: [UnifiedPost], limit: Int = 30
  ) {
    save(feed + ".prefetch", posts, limit: limit)
  }

  static func clearPrefetch(_ feed: String) {
    DefaultsJSONStore.remove(key: key(feed + ".prefetch"))
  }
}
