// 统一作者主页（第二包 C 组）。
//
// 微博：模块 fetchProfile(uid/screenName) + fetchUserStatuses 真接入，
// @提及按 screenName 解析。知乎：people + memberContent（回答/文章）
// 真接入，profileKey=url_token；只有名字时（正文 @）经搜索 people
// 精确同名解析，找不到如实报错。X：已有 UserTweets 作者帖子接口，
// 资料只有帖子携带的 name/handle/头像（无独立 profile DTO 暴露）。
// 贴吧作者页仍是模块原生 UserProfileView（详情内路由），不在此重做。
import SwiftUI

/// A 组 UnifiedTopicRoute 只声明 Hashable；详情话题路由走
/// navigationDestination(item:) 需要 Identifiable，在此同模块补齐
/// （不改 A 组文件）。
extension UnifiedTopicRoute: Identifiable {
  var id: String { "\(scope == .x ? "x" : "combined"):\(name)" }
}

/// 作者主页路由（navigationDestination(item:) 用）。
struct UnifiedAuthorRoute: Hashable, Identifiable {
  let platform: UnifiedPlatform
  /// 平台作者 id：微博 uid / 知乎 profileKey(url_token) / X authorID。
  var authorID: String = ""
  /// 只有名字时的解析键：微博 screenName / 知乎名字 / X handle。
  var screenName: String? = nil
  var name: String = ""
  var handle: String? = nil
  var avatarURL: URL? = nil
  /// 来源账号（X/微博多账号路由），无则空。
  var owner: String = ""

  var id: String {
    "\(platform.rawValue):\(authorID):\(screenName ?? ""):\(owner)"
  }

  init(
    platform: UnifiedPlatform, authorID: String = "", screenName: String? = nil,
    name: String = "", handle: String? = nil, avatarURL: URL? = nil, owner: String = ""
  ) {
    self.platform = platform
    self.authorID = authorID
    self.screenName = screenName
    self.name = name
    self.handle = handle
    self.avatarURL = avatarURL
    self.owner = owner
  }

  /// 从帖子作者构造（详情左胶囊/评论作者）。
  init(post: UnifiedPost) {
    self.init(
      platform: post.id.platform, authorID: post.author.id,
      screenName: post.id.platform == .weibo ? post.author.name : nil,
      name: post.author.name, handle: post.author.handle,
      avatarURL: post.author.avatarURL, owner: post.routeOwner)
  }

  init(platform: UnifiedPlatform, author: UnifiedAuthor, owner: String = "") {
    self.init(
      platform: platform, authorID: author.id,
      screenName: platform == .weibo ? author.name : nil,
      name: author.name, handle: author.handle,
      avatarURL: author.avatarURL, owner: owner)
  }

  /// 正文 @提及构造（只有名字/handle）。
  static func mention(platform: UnifiedPlatform, name: String, owner: String = "")
    -> UnifiedAuthorRoute
  {
    let clean = name.trimmingCharacters(in: CharacterSet(charactersIn: "@ \t\n"))
    return UnifiedAuthorRoute(
      platform: platform, screenName: clean, name: clean, owner: owner)
  }
}

/// 作者资料统一投影（各平台字段缺失为 nil，不编造）。
struct UnifiedAuthorProfile: Sendable {
  var author: UnifiedAuthor
  var description: String? = nil
  var location: String? = nil
  var coverURL: URL? = nil
  var followersCount: Int? = nil
  var followingCount: Int? = nil
  var postsCount: Int? = nil
  var answersCount: Int? = nil
  var articlesCount: Int? = nil
  var voteupCount: Int? = nil
  var isFollowing: Bool = false
  var followsMe: Bool = false
}

// MARK: - 可点富文本（正文话题 / @提及）

/// 详情正文富文本：#话题# 与 @提及可点，其余纯文本。
/// 用 AttributedString link + 自定义 scheme，经 openURL 拦截回调，
/// 不走系统浏览器。话题名去掉 #、提及去掉 @ 后回调。
struct UnifiedRichTextView: View {
  let rich: RichText
  var onTopic: ((String) -> Void)? = nil
  var onMention: ((String) -> Void)? = nil

  init(
    rich: RichText, onTopic: ((String) -> Void)? = nil,
    onMention: ((String) -> Void)? = nil
  ) {
    self.rich = rich
    self.onTopic = onTopic
    self.onMention = onMention
  }

  init(
    parsing text: String, onTopic: ((String) -> Void)? = nil,
    onMention: ((String) -> Void)? = nil
  ) {
    self.init(rich: RichText(parsing: text), onTopic: onTopic, onMention: onMention)
  }

  var body: some View {
    Text(attributed)
      .environment(\.openURL, OpenURLAction { url in
        handle(url) ? .handled : .systemAction
      })
  }

  private var attributed: AttributedString {
    var result = AttributedString()
    for segment in rich.segments {
      var piece = AttributedString(segment.text)
      switch segment {
      case .topic where onTopic != nil:
        let name = segment.text.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        piece.link = Self.link(scheme: "swift-topic", value: name)
        piece.foregroundColor = .accentColor
      case .mention where onMention != nil:
        let name = segment.text.trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        piece.link = Self.link(scheme: "swift-mention", value: name)
        piece.foregroundColor = .accentColor
      case .link(_, let url):
        if let url {
          piece.link = url
          piece.foregroundColor = .accentColor
        }
      case .mention, .topic, .plain, .emoticon:
        break
      }
      result += piece
    }
    return result
  }

  private func handle(_ url: URL) -> Bool {
    guard let value = Self.value(from: url), !value.isEmpty else { return false }
    switch url.scheme {
    case "swift-topic":
      guard let onTopic else { return false }
      onTopic(value)
      return true
    case "swift-mention":
      guard let onMention else { return false }
      onMention(value)
      return true
    default:
      return false
    }
  }

  private static func link(scheme: String, value: String) -> URL? {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
    guard let encoded = value.addingPercentEncoding(withAllowedCharacters: allowed)
    else { return nil }
    return URL(string: "\(scheme)://x/\(encoded)")
  }

  private static func value(from url: URL) -> String? {
    let raw = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return raw.removingPercentEncoding ?? raw
  }
}

// MARK: - 目的地容器（话题 / 作者 → 帖子详情）

/// A 组话题页容器：UnifiedTopicView 点帖后在本层 push 统一详情，
/// 不动外层 NavigationStack(path:[UnifiedPost])，避免 path 与
/// navigationDestination(item:) 互相打架。详情内再点相关帖替换当前
/// 详情（返回仍回话题页），话题/作者路由由详情自身继续 push。
struct UnifiedTopicDestinationView: View {
  let route: UnifiedTopicRoute
  @State private var selectedPost: UnifiedPost?

  var body: some View {
    UnifiedTopicView(route: route) { post in
      selectedPost = post
    }
    .navigationDestination(item: $selectedPost) { post in
      UnifiedDetailDestination(
        post: post,
        onOpenRelated: { selectedPost = $0 },
        onClose: { selectedPost = nil })
    }
  }
}

/// 作者主页容器：同上，点帖在本层 push 统一详情。
struct UnifiedAuthorDestinationView: View {
  let route: UnifiedAuthorRoute
  @State private var selectedPost: UnifiedPost?

  var body: some View {
    UnifiedAuthorView(route: route) { post in
      selectedPost = post
    }
    .navigationDestination(item: $selectedPost) { post in
      UnifiedDetailDestination(
        post: post,
        onOpenRelated: { selectedPost = $0 },
        onClose: { selectedPost = nil })
    }
  }
}

// MARK: - 作者主页

struct UnifiedAuthorView: View {
  let route: UnifiedAuthorRoute
  let onOpenPost: (UnifiedPost) -> Void

  @State private var profile: UnifiedAuthorProfile?
  @State private var items: [UnifiedPost] = []
  @State private var cursor: String?
  @State private var hasMore = true
  @State private var loaded = false
  @State private var loading = false
  @State private var error: String?
  /// 知乎内容面：false 回答 / true 文章。
  @State private var zhihuArticles = false
  /// 已解析的知乎 profileKey（只有名字时搜索解析后填入）。
  @State private var resolvedKey: String?
  @State private var topicRoute: UnifiedTopicRoute?
  @State private var mentionRoute: UnifiedAuthorRoute?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        header
        if route.platform == .zhihu {
          Picker("内容", selection: $zhihuArticles) {
            Text("回答").tag(false)
            Text("文章").tag(true)
          }
          .pickerStyle(.segmented)
        }
        if let error {
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text(error).font(.footnote).lineLimit(3)
            Spacer()
            Button("重试") { Task { await load(reset: true) } }
              .font(.footnote.weight(.semibold))
          }
          .padding(12)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        ForEach(items) { item in
          Button { onOpenPost(item) } label: {
            UnifiedPostCard(
              post: item,
              onTopic: {
                topicRoute = UnifiedTopicRoute(
                  name: $0, scope: route.platform == .x ? .x : .combined)
              },
              onMention: {
                mentionRoute = .mention(
                  platform: route.platform, name: $0, owner: route.owner)
              })
          }
            .buttonStyle(.plain)
            .onAppear {
              if item.id.key == items.last?.id.key, hasMore, !loading {
                Task { await load(reset: false) }
              }
            }
        }
        if loading {
          ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
        } else if loaded, items.isEmpty, error == nil {
          ContentUnavailableView("暂无内容", systemImage: "person.crop.circle")
            .padding(.top, 24)
        } else if loaded, !hasMore, !items.isEmpty {
          Text("没有更多了").font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).padding(.vertical, 8)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
    }
    .background(Color(.systemBackground))
    .navigationTitle(displayName)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .tabBar)
    .navigationDestination(item: $topicRoute) { route in
      UnifiedTopicDestinationView(route: route)
    }
    .navigationDestination(item: $mentionRoute) { route in
      UnifiedAuthorDestinationView(route: route)
    }
    .refreshable { await load(reset: true) }
    .task { await load(reset: true) }
    .onChange(of: zhihuArticles) { _, _ in
      Task { await load(reset: true) }
    }
  }

  private var displayName: String {
    let name = profile?.author.name ?? route.name
    return name.isEmpty ? "\(route.platform.rawValue)用户" : name
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let cover = profile?.coverURL {
        AsyncImage(url: cover) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Color(.tertiarySystemFill)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 120)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .clipped()
      }
      HStack(spacing: 12) {
        AsyncImage(url: profile?.author.avatarURL ?? route.avatarURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
        }
        .frame(width: 56, height: 56)
        .clipShape(Circle())
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            Text(displayName).font(.headline).lineLimit(1)
            if profile?.author.isVerified == true {
              Image(systemName: "checkmark.seal.fill")
                .font(.caption).foregroundStyle(.blue)
            }
          }
          if let handle = profile?.author.handle ?? route.handle, !handle.isEmpty {
            Text(handle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
          }
          Text(route.platform.rawValue)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(route.platform.tint.opacity(0.14), in: Capsule())
            .foregroundStyle(route.platform.tint)
        }
        Spacer()
        if profile?.isFollowing == true {
          Text("已关注").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
      }
      if let description = profile?.description, !description.isEmpty {
        Text(description).font(.subheadline).foregroundStyle(.primary.opacity(0.88))
      }
      if let location = profile?.location, !location.isEmpty {
        Label(location, systemImage: "mappin.and.ellipse")
          .font(.caption).foregroundStyle(.secondary)
      }
      statsRow
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
  }

  @ViewBuilder
  private var statsRow: some View {
    let stats = statItems
    if !stats.isEmpty {
      HStack(spacing: 0) {
        ForEach(stats, id: \.label) { stat in
          VStack(spacing: 2) {
            Text(UnifiedPostCard.format(stat.value)).font(.headline)
            Text(stat.label).font(.caption).foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity)
        }
      }
    }
  }

  private var statItems: [(label: String, value: Int)] {
    guard let profile else { return [] }
    var stats: [(String, Int)] = []
    if let value = profile.followersCount { stats.append(("关注者", value)) }
    if let value = profile.followingCount { stats.append(("关注了", value)) }
    if let value = profile.postsCount { stats.append(("帖子", value)) }
    if let value = profile.answersCount { stats.append(("回答", value)) }
    if let value = profile.articlesCount { stats.append(("文章", value)) }
    if let value = profile.voteupCount { stats.append(("赞同", value)) }
    return stats
  }

  // MARK: 加载

  private func load(reset: Bool) async {
    guard !loading else { return }
    if reset {
      cursor = nil
      hasMore = true
    }
    guard hasMore else { return }
    loading = true
    defer {
      loading = false
      loaded = true
    }
    do {
      switch route.platform {
      case .weibo:
        try await loadWeibo(reset: reset)
      case .zhihu:
        try await loadZhihu(reset: reset)
      case .x:
        try await loadX(reset: reset)
      case .tieba:
        throw UnifiedAuthorError.message(
          "贴吧作者主页在贴吧详情内打开（模块原生用户页），统一作者页暂不承载")
      }
      error = nil
    } catch {
      self.error = error.localizedDescription
      hasMore = false
    }
  }

  private func append(_ page: UnifiedPage, reset: Bool) {
    if reset {
      items = page.items
    } else {
      var seen = Set(items.map(\.id.key))
      items += page.items.filter { seen.insert($0.id.key).inserted }
    }
    cursor = page.nextCursor
    hasMore = page.hasMore
  }

  private func loadWeibo(reset: Bool) async throws {
    let adapter = WeiboUnifiedAdapter()
    if reset || profile == nil {
      let result = try await adapter.authorPage(
        uid: route.authorID.isEmpty ? nil : route.authorID,
        screenName: route.screenName, cursor: nil)
      profile = result.profile
      append(result.page, reset: true)
    } else if let uid = profile?.author.id, !uid.isEmpty {
      append(try await adapter.authorPostsPage(uid: uid, cursor: cursor), reset: false)
    }
  }

  private func loadZhihu(reset: Bool) async throws {
    let adapter = ZhihuUnifiedAdapter()
    let key: String
    if !route.authorID.isEmpty {
      key = route.authorID
    } else if let resolvedKey {
      key = resolvedKey
    } else if let name = route.screenName, !name.isEmpty {
      // 正文 @只有名字：经知乎搜索 people 精确同名解析；
      // 无精确同名不猜，报错如实呈现。
      let page = try await adapter.searchPage(query: name, cursor: nil)
      guard let match = page.people.first(where: { $0.name == name }),
        let profileKey = match.profileKey, !profileKey.isEmpty
      else {
        throw UnifiedAuthorError.message("知乎搜索未找到名为「\(name)」的用户主页")
      }
      resolvedKey = profileKey
      key = profileKey
    } else {
      throw UnifiedAuthorError.message("该作者没有可打开的主页（匿名或缺少标识）")
    }
    if profile == nil {
      profile = try await adapter.authorProfile(profileKey: key)
    }
    let page = try await adapter.authorContentPage(
      profileKey: key, articles: zhihuArticles, cursor: reset ? nil : cursor)
    append(page, reset: reset)
  }

  private func loadX(reset: Bool) async throws {
    guard !route.authorID.isEmpty else {
      throw UnifiedAuthorError.message(
        "X 作者主页接口需要作者 id，按 @handle 查询的接口未暴露")
    }
    if profile == nil {
      profile = UnifiedAuthorProfile(
        author: UnifiedAuthor(
          id: route.authorID, name: route.name, handle: route.handle,
          avatarURL: route.avatarURL))
    }
    let page = try await XUnifiedAdapter().authorPostsPage(
      authorID: route.authorID, owner: route.owner, cursor: reset ? nil : cursor)
    append(page, reset: reset)
  }
}

enum UnifiedAuthorError: Error, LocalizedError {
  case message(String)
  var errorDescription: String? {
    switch self {
    case .message(let text): return text
    }
  }
}
