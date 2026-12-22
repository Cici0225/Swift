// 统一作者主页（第二包 C 组；包 D 四平台同骨架 + 关注钮）。
//
// 头图/头像/昵称/简介/计数/关注钮/内容流四平台一致。
// 微博：fetchProfile + fetchUserStatuses，@提及按 screenName 解析。
// 知乎：people + memberContent，profileKey=url_token；只有名字时
// 经搜索 people 精确同名解析。X：UserByRestId/UserByScreenName
// 资料真接口（头图/简介/计数）+ UserTweets，@handle 可解析。
// 贴吧：userProfile + userThreads（portrait 为关注标识）。
// 关注/取关四平台均接模块真接口（用户点击触发、单发不重试、
// 取关二次确认、isSelf 不显示钮、未登录提示）；X 受保护账号
// 关注后为「已请求」态，X 写操作未经真实账号验收。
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
  /// 贴吧 portrait（关注/取关必填标识），其余平台 nil。
  var portrait: String? = nil

  var id: String {
    "\(platform.rawValue):\(authorID):\(screenName ?? ""):\(owner)"
  }

  init(
    platform: UnifiedPlatform, authorID: String = "", screenName: String? = nil,
    name: String = "", handle: String? = nil, avatarURL: URL? = nil, owner: String = "",
    portrait: String? = nil
  ) {
    self.platform = platform
    self.authorID = authorID
    self.screenName = screenName
    self.name = name
    self.handle = handle
    self.avatarURL = avatarURL
    self.owner = owner
    self.portrait = portrait
  }

  /// 从帖子作者构造（详情左胶囊/评论作者）。
  init(post: UnifiedPost) {
    self.init(
      platform: post.id.platform, authorID: post.author.id,
      screenName: post.id.platform == .weibo ? post.author.name : nil,
      name: post.author.name, handle: post.author.handle,
      avatarURL: post.author.avatarURL, owner: post.routeOwner,
      portrait: post.author.portrait)
  }

  init(platform: UnifiedPlatform, author: UnifiedAuthor, owner: String = "") {
    self.init(
      platform: platform, authorID: author.id,
      screenName: platform == .weibo ? author.name : nil,
      name: author.name, handle: author.handle,
      avatarURL: author.avatarURL, owner: owner,
      portrait: author.portrait)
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
  /// 本人主页不显示关注钮。
  var isSelf: Bool = false
  /// X 受保护账号关注请求待确认（「已请求」态）。
  var isRequested: Bool = false
  var isProtected: Bool = false
  /// 贴吧 portrait（关注标识），其余平台 nil。
  var portrait: String? = nil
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
      if selectedPost?.id.key != post.id.key {
        selectedPost = post.freshPushCopy()
      }
    }
    .navigationDestination(item: $selectedPost) { post in
      UnifiedDetailDestination(
        post: post,
        onOpenRelated: { if selectedPost?.id.key != $0.id.key { selectedPost = $0.freshPushCopy() } },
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
      if selectedPost?.id.key != post.id.key {
        selectedPost = post.freshPushCopy()
      }
    }
    .navigationDestination(item: $selectedPost) { post in
      UnifiedDetailDestination(
        post: post,
        onOpenRelated: { if selectedPost?.id.key != $0.id.key { selectedPost = $0.freshPushCopy() } },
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
  /// 关注写操作进行中（防连点，单发不重试）。
  @State private var followBusy = false
  @State private var confirmingUnfollow = false
  @State private var followError: String?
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
          UnifiedPostCard(
            post: item, onOpen: { onOpenPost(item) },
            onTopic: {
                topicRoute = UnifiedTopicRoute(
                  name: $0, scope: route.platform == .x ? .x : .combined)
              },
              onMention: {
                mentionRoute = .mention(
                  platform: route.platform, name: $0, owner: route.owner)
              })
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
    .confirmationDialog(
      unfollowTitle, isPresented: $confirmingUnfollow, titleVisibility: .visible
    ) {
      Button(profile?.isRequested == true ? "取消请求" : "取消关注", role: .destructive) {
        Task { await setFollowing(false) }
      }
      Button("再想想", role: .cancel) {}
    } message: {
      Text("取消后将不再看到对方的新内容（聚合关注流同步变化）。")
    }
    .alert("操作失败", isPresented: Binding(
      get: { followError != nil },
      set: { if !$0 { followError = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: {
      Text(followError ?? "")
    }
    .onChange(of: zhihuArticles) { _, _ in
      Task { await load(reset: true) }
    }
  }

  private var displayName: String {
    let name = profile?.author.name ?? route.name
    return name.isEmpty ? "\(route.platform.rawValue)用户" : name
  }

  /// 统一页头骨架（包 D 四平台一致）：头图（无头图用平台色
  /// 渐变占位）/ 头像 / 昵称+认证 / handle / 平台徽标 /
  /// 关注钮 / 简介 / 位置 / 计数行。
  private var header: some View {
    VStack(alignment: .leading, spacing: 10) {
      ZStack(alignment: .bottomLeading) {
        if let cover = profile?.coverURL {
          CachedRemoteImage(url: cover) { image in
            image.resizable().scaledToFill()
          } placeholder: {
            coverPlaceholder
          }
        } else {
          coverPlaceholder
        }
      }
      .frame(maxWidth: .infinity)
      .frame(height: 120)
      .clipShape(RoundedRectangle(cornerRadius: 16))
      .clipped()

      HStack(alignment: .top, spacing: 12) {
        CachedRemoteImage(url: profile?.author.avatarURL ?? route.avatarURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Image(systemName: "person.crop.circle.fill")
            .resizable().scaledToFit().foregroundStyle(.secondary)
            .padding(8)
            .background(Color(.tertiarySystemFill), in: Circle())
        }
        .frame(width: 56, height: 56)
        .clipShape(Circle())
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 4) {
            Text(displayName).font(.headline).lineLimit(1)
            if profile?.author.isVerified == true {
              Image(systemName: "checkmark.seal.fill")
                .font(.caption).foregroundStyle(.blue)
            }
            if profile?.isProtected == true {
              Image(systemName: "lock.fill")
                .font(.caption2).foregroundStyle(.secondary)
            }
          }
          if let handle = profile?.author.handle ?? route.handle, !handle.isEmpty {
            Text(handle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
          }
          HStack(spacing: 6) {
            Text(route.platform.rawValue)
              .font(.caption2.weight(.semibold))
              .padding(.horizontal, 8).padding(.vertical, 3)
              .background(route.platform.tint.opacity(0.14), in: Capsule())
              .foregroundStyle(route.platform.tint)
            if profile?.followsMe == true, profile?.isFollowing != true {
              Text("关注了你").font(.caption2).foregroundStyle(.secondary)
            }
          }
        }
        Spacer(minLength: 8)
        followButton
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

  private var coverPlaceholder: some View {
    LinearGradient(
      colors: [
        route.platform.tint.opacity(0.35),
        route.platform.tint.opacity(0.10),
      ],
      startPoint: .topLeading, endPoint: .bottomTrailing)
  }

  private var unfollowTitle: String {
    profile?.isRequested == true
      ? "取消关注请求？" : "取消关注「\(displayName)」？"
  }

  /// 关注钮（包 D）：本人不显示；未关注=「关注」实心，
  /// 已关注/互相关注/已请求=描边态，点击取关需二次确认；
  /// 资料未加载完不显示（状态未知不猜）。
  @ViewBuilder
  private var followButton: some View {
    if let profile, !profile.isSelf {
      let active = profile.isFollowing || profile.isRequested
      Button {
        if active {
          confirmingUnfollow = true
        } else {
          Task { await setFollowing(true) }
        }
      } label: {
        Group {
          if followBusy {
            ProgressView().controlSize(.small)
          } else {
            Text(followButtonTitle(profile))
              .font(.subheadline.weight(.semibold))
          }
        }
        .frame(minWidth: 72)
        .padding(.horizontal, 14)
        .frame(height: 36)
        .foregroundStyle(active ? Color.primary : Color.white)
        .background(
          active ? Color(.tertiarySystemFill) : Color.accentColor,
          in: Capsule())
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .disabled(followBusy)
      .accessibilityLabel(followButtonTitle(profile))
    } else if profile?.isSelf == true {
      Text("我的主页")
        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 10).frame(height: 32)
        .background(Color(.tertiarySystemFill), in: Capsule())
    }
  }

  private func followButtonTitle(_ profile: UnifiedAuthorProfile) -> String {
    if profile.isRequested { return "已请求" }
    if profile.isFollowing { return profile.followsMe ? "互相关注" : "已关注" }
    return "关注"
  }

  /// 关注/取关执行（用户点击触发、单发不重试）：成功后翻转
  /// 本地状态并调整关注者计数，失败如实报错不翻转。
  private func setFollowing(_ following: Bool) async {
    guard var current = profile, !followBusy, !current.isSelf else { return }
    followBusy = true
    defer { followBusy = false }
    do {
      switch route.platform {
      case .weibo:
        current.isFollowing = try await WeiboUnifiedAdapter()
          .setFollowing(uid: current.author.id, following: following)
      case .zhihu:
        try await ZhihuUnifiedAdapter()
          .setFollowing(profileKey: current.author.id, following: following)
        current.isFollowing = following
      case .x:
        let result = try await XUnifiedAdapter().setFollowing(
          authorID: current.author.id, owner: route.owner, following: following)
        current.isFollowing = result.following
        current.isRequested = result.requested
      case .tieba:
        guard let portrait = current.portrait ?? route.portrait, !portrait.isEmpty
        else {
          throw UnifiedAuthorError.message("缺少作者标识，无法关注")
        }
        try await TiebaUnifiedAdapter().setFollowing(
          userID: current.author.id, portrait: portrait,
          name: current.author.name, following: following)
        current.isFollowing = following
      }
      if following, current.isFollowing,
        let count = current.followersCount
      {
        current.followersCount = count + 1
      } else if !following, profile?.isFollowing == true,
        let count = current.followersCount
      {
        current.followersCount = max(0, count - 1)
      }
      profile = current
    } catch {
      followError = error.localizedDescription
    }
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
        try await loadTieba(reset: reset)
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

  /// X（包 D）：资料真接口（头图/简介/计数/关注态）+ 帖子流；
  /// authorID 空时按 @handle 解析。资料失败不挡帖子（帖子可
  /// 独立降级），但两边都失败时如实报错。
  private func loadX(reset: Bool) async throws {
    let adapter = XUnifiedAdapter()
    var profileError: Error?
    if profile == nil {
      do {
        profile = try await adapter.authorProfile(
          authorID: route.authorID,
          handle: route.handle ?? route.screenName, owner: route.owner)
      } catch {
        // 资料拉不到时 profile 保持 nil：页头用路由携带的
        // 昵称/头像，关注钮不显示（状态未知不猜），帖子照常加载。
        profileError = error
      }
    }
    let authorID = profile?.author.id ?? route.authorID
    guard !authorID.isEmpty else {
      throw profileError ?? UnifiedAuthorError.message(
        "该作者没有可打开的主页（缺少标识）")
    }
    do {
      let page = try await adapter.authorPostsPage(
        authorID: authorID, owner: route.owner, cursor: reset ? nil : cursor)
      append(page, reset: reset)
    } catch {
      // 资料已到但帖子失败：保留页头，错误如实呈现。
      throw error
    }
  }

  /// 贴吧（包 D 统一骨架）：userProfile + userThreads。
  private func loadTieba(reset: Bool) async throws {
    let adapter = TiebaUnifiedAdapter()
    if reset || profile == nil {
      let result = try await adapter.authorPage(
        userID: route.authorID, portrait: route.portrait,
        name: route.name.isEmpty ? route.screenName : route.name,
        cursor: nil)
      profile = result.profile
      append(result.page, reset: true)
    } else if let uid = profile?.author.id, !uid.isEmpty {
      append(
        try await adapter.authorThreadsPage(userID: uid, cursor: cursor),
        reset: false)
    }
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
