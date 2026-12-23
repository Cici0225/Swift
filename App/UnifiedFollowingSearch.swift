// 强制统合页（第 6 步）：关注 / 搜索不随平台切换，一套界面装四平台。
// 关注：标题居中 + 页内搜索框（弹框过滤关注吧/本地话题）+ 私信右上
// 胶囊（用户 2026-12-22 12:16 纠正）+ 贴吧关注吧双列网格 +
// 列表下方一键签到整行（2026-12-23 移到列表下面）+
// 本地关注话题一列（LocalTopicStore，不按平台区分，点进综合
// 话题页）；通知区已删（通知走底栏角标/各平台消息入口）。
// 搜索：自带可见搜索框 + 右侧筛选四平台勾选（默认微博/贴吧/知乎开、
// X 关并记忆）+ 热榜（点词进话题页）/话题（本日各平台最热门
// 讨论话题/吧，勾选平台切换，点行进话题页/吧页）落地 +
// 手动提交勾选混排。
import SwiftUI
import TiebaModule
import WeiboModule
import ZhihuModule

// MARK: - 统一详情目的地（push 右向左进 / pop 左向右退）

/// 聚合/搜索/关注点开详情统一走导航栈 push，不再全屏 cover 上浮。
/// 微博/知乎/X 详情不藏导航栏，返回用系统 interactive pop
/// （藏栏会杀掉系统 pop 手势，见 UnifiedDetailChrome）。
/// 贴吧详情/进吧是纯 SwiftUI 目的地直接进外层栈（2026-12-23
/// 删 VC 宿主+内层导航栈，关注吧点不进/帖子进不去的根因），
/// 帖内进吧/作者/搜索的 destination 注册在页面自身。
// 进吧路由（阶段0）：关注页当前导航栈 push 贴吧吧页，
// per-push identity 防复用旧宿主 VC。
struct TiebaForumRoute: Hashable, Identifiable {
  let pushID = UUID()
  let name: String
  let forumID: Int64
  var id: UUID { pushID }
}

struct UnifiedDetailDestination: View {
  let post: UnifiedPost
  let onOpenRelated: (UnifiedPost) -> Void
  let onClose: () -> Void

  var body: some View {
    Group {
      switch post.id.platform {
      case .zhihu:
        UnifiedZhihuDetailView(post: post, onClose: onClose, onOpenRelated: onOpenRelated)
      case .weibo:
        UnifiedWeiboDetailView(post: post, onClose: onClose, onOpenRelated: onOpenRelated)
      case .tieba:
        if let id = Int64(post.id.rawID) {
          // 纯 SwiftUI 目的地直接进外层栈（2026-12-23）：不再套
          // VC 宿主+内层导航栈，导航栏由详情统一 chrome 自管。
          TiebaEntry.ThreadDetailHostView(
            id: id, onClose: { onClose() },
            authorName: post.author.name,
            authorAvatarURL: post.author.avatarURL,
            forumName: post.source?.name,
            // 预缓存种子秒开（2026-12-23）：信息流已有标题/
            // 正文/配图直接渲染主楼，砍全屏加载动画。
            seed: TiebaThreadSeed(
              title: post.title, text: post.body.plainText,
              imageURLs: post.media.filter { $0.kind == .image }.map(\.url),
              authorID: Int64(post.author.id) ?? 0,
              authorName: post.author.name,
              authorPortrait: post.author.portrait,
              createdAt: post.createdAt,
              likeCount: post.counts.likes ?? 0,
              isLiked: post.viewerState.isLiked))
        } else {
          ContentUnavailableView("无法打开详情", systemImage: "exclamationmark.triangle")
        }
      case .x:
        UnifiedXDetailView(post: post, onClose: onClose, onOpenRelated: onOpenRelated)
      }
    }
    .onAppear { BrowsingHistoryStore.record(post) }
    .hidesShellChrome()
    // per-push identity：同一帖子再打开也是全新目的地视图，
    // 不复用旧宿主 VC/closing 残留态（阶段0）。
    .id(post.pushID ?? post.id.key)
  }
}

// MARK: - 关注吧预加载仓

/// 关注吧单例仓（2026-12-23）：启动即预载、落盘缓存冷启动秒显，
/// 进关注页无感（不再现场加载）；吧页新关注/取消经
/// TiebaEntry 变更通知即时增删并后台对账，账号切换清缓存重拉。
@MainActor
@Observable
final class FollowedForumsStore {
  static let shared = FollowedForumsStore()
  private(set) var forums: [TiebaForumSummary] = []
  private(set) var error: String?
  /// 是否完成过一次网络拉取（未完成且无缓存时关注页不闪空态文案）。
  private(set) var hasLoaded = false
  private var isLoading = false
  private var generation = 0
  private var observerID: UUID?

  private struct CachedForum: Codable {
    let id: Int64
    let name: String
    let avatar: String?
  }
  private static let cacheKey = "shell.followedForums.cache.v1"

  private init() {
    forums = Self.loadCache()
    observerID = TiebaEntry.addFollowedForumsObserver { [weak self] forum, isFollowed in
      guard let self else { return }
      guard let forum else {
        // 账号切换/登出：清缓存马上重拉，不留上一账号的吧。
        forums = []
        error = nil
        hasLoaded = false
        Self.saveCache([])
        Task { await self.refresh() }
        return
      }
      if isFollowed {
        if !forums.contains(where: { $0.id == forum.id }) {
          forums.insert(forum, at: 0)
          Self.saveCache(forums)
        }
      } else {
        forums.removeAll { $0.id == forum.id }
        Self.saveCache(forums)
      }
      // 后台对账：顺序/头像以服务端列表为准，不打断当前显示。
      Task { await self.refresh() }
    }
  }

  /// 启动预载（ShellModel 初始化时调）：有缓存先显，后台刷新。
  func preload() {
    Task { await refresh() }
  }

  private var pendingRefresh = false

  func refresh() async {
    guard !isLoading else {
      // 在途期间的关注变化对账不丢：本轮结束后补拉一次。
      pendingRefresh = true
      return
    }
    isLoading = true
    generation += 1
    let gen = generation
    defer {
      isLoading = false
      if pendingRefresh {
        pendingRefresh = false
        Task { await self.refresh() }
      }
    }
    do {
      let loaded = try await TiebaEntry.followedForums()
      guard gen == generation else { return }
      forums = loaded
      error = nil
      hasLoaded = true
      Self.saveCache(loaded)
    } catch {
      guard gen == generation else { return }
      hasLoaded = true
      // 有缓存/已显示时静默保留，不拿错误横幅盖住可用列表。
      if forums.isEmpty { self.error = error.localizedDescription }
    }
  }

  private static func loadCache() -> [TiebaForumSummary] {
    guard let data = UserDefaults.standard.data(forKey: cacheKey),
      let cached = try? JSONDecoder().decode([CachedForum].self, from: data)
    else { return [] }
    return cached.map {
      TiebaForumSummary(
        id: $0.id, name: $0.name,
        avatarURL: $0.avatar.flatMap(URL.init(string:)),
        levelName: "", isSign: false)
    }
  }

  private static func saveCache(_ forums: [TiebaForumSummary]) {
    let cached = forums.map {
      CachedForum(id: $0.id, name: $0.name, avatar: $0.avatarURL?.absoluteString)
    }
    if let data = try? JSONEncoder().encode(cached) {
      UserDefaults.standard.set(data, forKey: cacheKey)
    }
  }
}

// MARK: - 关注页（强制统合）

struct UnifiedFollowingView: View {
  let model: ShellModel
  /// 异构导航栈：话题页（UnifiedTopicRoute）与详情（UnifiedPost）
  /// 同栈 push/pop，话题页内点帖子 append 详情走统一目的地。
  @State private var path = NavigationPath()
  /// 关注吧读预加载仓（启动预载+缓存秒显+变更推送），进页无感。
  private var forums: [TiebaForumSummary] { FollowedForumsStore.shared.forums }
  private var forumsError: String? { FollowedForumsStore.shared.error }
  @State private var showingPrivateMessages = false
  @State private var showingLocalSearch = false
  /// 本地关注话题（不按平台区分）：话题页关注/取消经通知刷新。
  private var topics: [String] { LocalTopicStore.shared.topics }
  /// 页内搜索弹框关闭后要执行的跳转（关框动画与 push 不打架）。
  @State private var pendingTopic: String?
  @State private var pendingForum: TiebaForumSummary?
  /// append 防重记录（异构 NavigationPath 无法读栈顶，自记）：
  /// 只认 0.8 秒内同帖连点，pop 后再点同一帖不被旧记录吞掉。
  @State private var deduper = PushDeduper()

  /// push 详情：连点同帖忽略，带 per-push identity。
  private func pushPost(_ post: UnifiedPost) {
    guard deduper.shouldPush(post) else { return }
    path.append(post.freshPushCopy())
  }

  var body: some View {
    NavigationStack(path: $path) {
      List {
        Section {
          if let forumsError {
            Text("关注的吧加载失败：\(forumsError)")
              .font(.footnote).foregroundStyle(.secondary)
          }
          if forums.isEmpty, forumsError == nil, FollowedForumsStore.shared.hasLoaded {
            Text("登录贴吧后，这里显示关注的吧").font(.footnote).foregroundStyle(.secondary)
          } else if !forums.isEmpty {
            LazyVGrid(
              columns: [
                GridItem(.flexible(), spacing: 12),
                GridItem(.flexible(), spacing: 12),
              ], spacing: 12
            ) {
              ForEach(forums) { forum in
                forumCell(forum)
              }
            }
            .padding(.vertical, 4)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
          }
          // 一键签到放贴吧列表下面（2026-12-23 用户要求），
          // 原生胶囊控件（.glass 液态玻璃按钮，不手搓形状）。
          Button { model.signAllTieba() } label: {
            HStack(spacing: 12) {
              Image(systemName: "checkmark.seal")
                .foregroundStyle(.blue)
              VStack(alignment: .leading, spacing: 2) {
                Text("一键签到").foregroundStyle(.primary)
                Text(ShellTiebaSignState.shared.text ?? "签到全部关注的吧")
                  .font(.footnote).foregroundStyle(.secondary)
              }
              Spacer()
              if ShellTiebaSignState.shared.isSigning { ProgressView() }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Capsule())
          }
          .buttonStyle(.glass)
          .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
          .listRowBackground(Color.clear)
          .listRowSeparator(.hidden)
        } header: {
          Text("贴吧 · 关注的吧")
        }

        Section {
          if topics.isEmpty {
            Text("还没有关注的话题。在话题页点「关注」后，话题会出现在这里。")
              .font(.footnote).foregroundStyle(.secondary)
          }
          ForEach(topics, id: \.self) { topic in
            NavigationLink(value: UnifiedTopicRoute(name: topic, scope: .combined)) {
              HStack(spacing: 12) {
                Image(systemName: "number")
                  .frame(width: 32, height: 32)
                  .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                  .foregroundStyle(Color.accentColor)
                Text(topic).foregroundStyle(.primary).lineLimit(1)
              }
            }
            .swipeActions(edge: .trailing) {
              Button("取消关注", role: .destructive) { unfollow(topic) }
            }
            .contextMenu {
              Button("取消关注", role: .destructive) { unfollow(topic) }
            }
          }
        } header: {
          Text("关注的话题")
        } footer: {
          if !topics.isEmpty {
            Text("左滑或长按可取消关注。")
          }
        }
      }
      .toolbar(.hidden, for: .navigationBar)
      .safeAreaInset(edge: .top, spacing: 0) {
        // 关注页顶栏三段式（包 D）：左「关注」/ 中页内搜索栏
        // （点开弹框过滤吧/话题，现有逻辑不变）/ 右私信胶囊。
        ShellTopBar(title: "关注") {
          localSearchEntry
        } trailing: {
          Button { showingPrivateMessages = true } label: {
            ShellTopBarCircleIcon(systemName: "envelope")
          }
          .accessibilityLabel("私信")
        }
        .shellTopBarCollapse(collapsed: model.tab != .following)
      }
      .navigationDestination(for: UnifiedTopicRoute.self) { route in
        UnifiedTopicView(route: route) { post in
          pushPost(post)
        }
      }
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedDetailDestination(
          post: post,
          onOpenRelated: { pushPost($0) },
          onClose: { if !path.isEmpty { path.removeLast() } })
      }
      .navigationDestination(for: TiebaForumRoute.self) { route in
        // 进吧纯 SwiftUI 目的地直接 push（2026-12-23）：不再套
        // VC 宿主+内层导航栈；系统 back button + interactive
        // pop 返回，底栏隐藏与详情一致。
        TiebaEntry.ForumHostView(
          name: route.name, id: route.forumID,
          onClose: { if !path.isEmpty { path.removeLast() } })
        .toolbar(.hidden, for: .tabBar)
        .id(route.pushID)
      }
    }
    .sheet(isPresented: $showingPrivateMessages) {
      PrivateMessagesSheet(model: model)
    }
    .sheet(isPresented: $showingLocalSearch, onDismiss: runPendingLocalSearchAction) {
      FollowingLocalSearchSheet(
        forums: forums, topics: topics,
        onOpenForum: { forum in
          pendingForum = forum
          showingLocalSearch = false
        },
        onOpenTopic: { topic in
          pendingTopic = topic
          showingLocalSearch = false
        })
    }
    .refreshable { await FollowedForumsStore.shared.refresh() }
    .onAppear {
      ShellTiebaSignState.shared.refresh()
    }
  }

  /// 页内搜索入口：长得像搜索框，点开弹框带键盘过滤关注吧与
  /// 本地话题，不跳搜索 tab。
  private var localSearchEntry: some View {
    ShellTopBarSearchEntry(placeholder: "搜索吧和话题") {
      showingLocalSearch = true
    }
    .accessibilityLabel("搜索关注的吧和话题")
  }

  private func forumCell(_ forum: TiebaForumSummary) -> some View {
    Button { path.append(TiebaForumRoute(name: forum.name, forumID: forum.id)) } label: {
      HStack(spacing: 10) {
        ForumAvatarView(url: forum.avatarURL, size: 40)
        VStack(alignment: .leading, spacing: 2) {
          Text(forum.name.hasSuffix("吧") ? forum.name : forum.name + "吧")
            .foregroundStyle(.primary).lineLimit(1)
          HStack(spacing: 6) {
            if !forum.levelName.isEmpty {
              Text(forum.levelName)
            }
            if forum.isSign {
              Text("已签到")
            }
          }
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        Color(.secondarySystemBackground),
        in: RoundedRectangle(cornerRadius: 14))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func unfollow(_ topic: String) {
    LocalTopicStore.shared.toggle(topic)
  }

  private func runPendingLocalSearchAction() {
    if let pendingTopic {
      self.pendingTopic = nil
      path.append(UnifiedTopicRoute(name: pendingTopic, scope: .combined))
    } else if let pendingForum {
      self.pendingForum = nil
      path.append(
        TiebaForumRoute(name: pendingForum.name, forumID: pendingForum.id))
    }
  }

}

/// 关注页内搜索弹框：打开即弹键盘，实时过滤吧名与本地话题名；
/// 点吧进吧、点话题进综合话题页（跳转在弹框关闭后执行）。
private struct FollowingLocalSearchSheet: View {
  let forums: [TiebaForumSummary]
  let topics: [String]
  let onOpenForum: (TiebaForumSummary) -> Void
  let onOpenTopic: (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @FocusState private var focused: Bool

  private var keyword: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var matchedForums: [TiebaForumSummary] {
    guard !keyword.isEmpty else { return forums }
    return forums.filter { $0.name.localizedCaseInsensitiveContains(keyword) }
  }

  private var matchedTopics: [String] {
    guard !keyword.isEmpty else { return topics }
    return topics.filter { $0.localizedCaseInsensitiveContains(keyword) }
  }

  var body: some View {
    NavigationStack {
      List {
        if !matchedTopics.isEmpty {
          Section("关注的话题") {
            ForEach(matchedTopics, id: \.self) { topic in
              Button { onOpenTopic(topic) } label: {
                HStack(spacing: 12) {
                  Image(systemName: "number").foregroundStyle(Color.accentColor)
                  Text(topic).foregroundStyle(.primary).lineLimit(1)
                  Spacer()
                  Image(systemName: "chevron.right")
                    .font(.footnote).foregroundStyle(.tertiary)
                }
              }
            }
          }
        }
        if !matchedForums.isEmpty {
          Section("关注的吧") {
            ForEach(matchedForums) { forum in
              Button { onOpenForum(forum) } label: {
                HStack(spacing: 12) {
                  ForumAvatarView(url: forum.avatarURL, size: 32)
                  Text(forum.name.hasSuffix("吧") ? forum.name : forum.name + "吧")
                    .foregroundStyle(.primary).lineLimit(1)
                  Spacer()
                  if forum.isSign {
                    Text("已签到").font(.caption).foregroundStyle(.secondary)
                  }
                }
              }
            }
          }
        }
        if matchedTopics.isEmpty, matchedForums.isEmpty {
          ContentUnavailableView(
            keyword.isEmpty ? "暂无可搜索内容" : "无匹配结果",
            systemImage: "magnifyingglass",
            description: Text(
              keyword.isEmpty
                ? "关注贴吧或在话题页关注话题后，可在这里快速查找。"
                : "换个关键词试试。"))
        }
      }
      .navigationTitle("搜索关注")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }
        }
      }
      .safeAreaInset(edge: .top) {
        ShellTopBarSearchField(
          placeholder: "搜索吧名或话题", text: $query, focused: $focused)
          .padding(.horizontal, 16)
          .padding(.vertical, 8)
          .background(Color(.systemBackground))
      }
    }
    .presentationDetents([.medium, .large])
    .onAppear {
      // 等弹框动画落定再弹键盘，避免焦点被转场吞掉。
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
        focused = true
      }
    }
  }
}

/// 私信入口汇总：各平台私信接口实况如实占位，不编造。
private struct PrivateMessagesSheet: View {
  let model: ShellModel
  @Environment(\.dismiss) private var dismiss
  @State private var showingTieba = false
  @State private var showingWeiboNotices = false
  @State private var showingWeiboLogin = false
  @State private var selectedPost: UnifiedPost?

  var body: some View {
    NavigationStack {
      List {
        Button { showingTieba = true } label: {
          HStack(spacing: 12) {
            Image(systemName: "text.bubble")
              .frame(width: 32, height: 32)
              .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
              .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
              Text("贴吧消息").foregroundStyle(.primary)
              Text("回复 / @ / 私信（模块页）").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
          }
        }
        Button { showingWeiboNotices = true } label: {
          HStack(spacing: 12) {
            Image(systemName: "bell")
              .frame(width: 32, height: 32)
              .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
              .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
              Text("微博通知").foregroundStyle(.primary)
              Text("评论 / @ / 赞").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if model.weiboUnreadCount > 0 {
              Text("\(model.weiboUnreadCount)")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Color.red, in: Capsule())
                .foregroundStyle(.white)
            }
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
          }
        }
        placeholder("微博私信", note: "微博私信暂无内容接口")
        placeholder("知乎私信", note: "知乎私信暂无内容接口")
        placeholder("X 私信", note: "X 私信暂无内容接口")
      }
      .navigationTitle("私信")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
        }
      }
      .navigationDestination(isPresented: $showingWeiboNotices) {
        WeiboNoticesView(
          topPadding: 8,
          onLogin: { showingWeiboLogin = true },
          onOpen: { selectedPost = $0.freshPushCopy() })
          .navigationTitle("微博通知")
          .navigationBarTitleDisplayMode(.inline)
          .navigationDestination(item: $selectedPost) { post in
            UnifiedDetailDestination(
              post: post,
              onOpenRelated: { selectedPost = $0.freshPushCopy() },
              onClose: { selectedPost = nil })
          }
      }
      .navigationDestination(isPresented: $showingTieba) {
        HostedShellViewController(
          viewController: model.rootViewController(
            for: ShellContentKey(platform: .tieba, tab: .following)))
          .ignoresSafeArea(.container, edges: .bottom)
          .navigationTitle("贴吧消息")
          .navigationBarTitleDisplayMode(.inline)
      }
    }
    .sheet(isPresented: $showingWeiboLogin) {
      LoginSheet(platform: .weibo)
    }
  }

  private func placeholder(_ title: String, note: String) -> some View {
    HStack(spacing: 12) {
      Image(systemName: "envelope")
        .frame(width: 32, height: 32)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
        Text(note).font(.footnote).foregroundStyle(.secondary)
      }
      Spacer()
      Text("待接入").font(.caption).foregroundStyle(.tertiary)
    }
  }
}

// MARK: - 统一搜索（强制统合）


struct UnifiedSearchView: View {
  let model: ShellModel
  /// 四平台勾选（多选，@AppStorage 记忆）：微博/贴吧/知乎默认开，
  /// X 默认关（需梯子，复用原「包含 X」key 保留既有记忆）。
  /// 只请求勾选平台：未勾选不发搜索/热榜请求，X 未勾选时
  /// 落地页不显示 X 趋势段。
  @AppStorage(UnifiedSettings.searchIncludeWeiboKey) private var includeWeibo = true
  @AppStorage(UnifiedSettings.searchIncludeTiebaKey) private var includeTieba = true
  @AppStorage(UnifiedSettings.searchIncludeZhihuKey) private var includeZhihu = true
  @AppStorage(UnifiedSettings.searchIncludeXKey)
  private var includeXInSearch = false

  /// 异构导航栈：话题页（UnifiedTopicRoute）与详情（UnifiedPost）同栈。
  @State private var path = NavigationPath()
  /// 自带可见搜索框文本（不再依赖系统 searchable，键盘弹起时
  /// 搜索框仍固定在顶部可见）。
  @State private var queryText = ""
  @AppStorage(UnifiedSettings.searchHistoryKey)
  private var searchHistoryData = Data()
  @FocusState private var searchFocused: Bool
  @State private var showingPlatformFilter = false
  @State private var submitted = ""
  @State private var results: [UnifiedPost] = []
  @State private var errors: [UnifiedPlatform: String] = [:]
  /// 当前 submitted 已请求（或正在请求）过的平台：勾选新平台时
  /// 据此判断是否需要补搜；搜索失败的平台会移出，重新勾选可重试。
  @State private var searchedPlatforms: Set<UnifiedPlatform> = []
  @State private var activeSearchCount = 0
  @State private var hotWords: [UnifiedPlatform: [String]] = [:]
  @State private var hotLoadedPlatforms: Set<UnifiedPlatform> = []
  @State private var hotLoadingPlatforms: Set<UnifiedPlatform> = []
  @State private var showingTiebaSearch = false
  @State private var landingSegment = 0
  /// 话题段当前平台（只在微博/贴吧/知乎里选，X 不进话题）；
  /// 默认微博，未勾选时自动切到已勾选平台。
  @State private var topicPlatform: UnifiedPlatform = .weibo
  /// 话题段各平台本日热门（微博热搜话题/贴吧热门吧/知乎热榜
  /// 问题），拉过缓存不重拉；取消勾选即移除、不请求。
  @State private var topicItems: [UnifiedPlatform: [TopicLandingItem]] = [:]
  @State private var topicLoading: Set<UnifiedPlatform> = []
  @State private var topicErrors: [UnifiedPlatform: String] = [:]
  /// 搜索代次：新搜索/清空后，旧搜索的迟到结果不再回填。
  @State private var submitGeneration = 0
  /// 已处理过的外部打开搜索 token，避免页签重现时重复提交。
  @State private var lastHandledSubmitToken = -1
  /// append 防重记录（同关注页，只认 0.8 秒内连点）。
  @State private var deduper = PushDeduper()

  private func pushPost(_ post: UnifiedPost) {
    guard deduper.shouldPush(post) else { return }
    path.append(post.freshPushCopy())
  }

  private var searching: Bool { activeSearchCount > 0 }

  private var selectedPlatforms: Set<UnifiedPlatform> {
    Set(UnifiedPlatform.allCases.filter { isSelected($0) })
  }

  private var isDefaultSelection: Bool {
    includeWeibo && includeTieba && includeZhihu && !includeXInSearch
  }

  /// 结果按当前勾选过滤：取消勾选立即隐藏该平台结果（缓存保留，
  /// 重新勾选直接显示，不必重搜）。
  private var visibleResults: [UnifiedPost] {
    results.filter { selectedPlatforms.contains($0.id.platform) }
  }

  private var visibleErrorPlatforms: [UnifiedPlatform] {
    UnifiedPlatform.allCases.filter {
      errors[$0] != nil && selectedPlatforms.contains($0)
    }
  }

  var body: some View {
    NavigationStack(path: $path) {
      Group {
        if submitted.isEmpty {
          landing
        } else {
          resultsList
        }
      }
      .background(Color(.systemBackground))
      .toolbar(.hidden, for: .navigationBar)
      .safeAreaInset(edge: .top, spacing: 0) {
        // 搜索页顶栏三段式（包 D）：左「搜索」/ 中搜索框 /
        // 右筛选图标（四平台勾选现有逻辑不变）。
        // 搜索框改单一全局 searchable（挂 TabView，字段
        // 取代底栏），搜索页顶栏只留标题+平台筛选。
        ShellTopBar(title: "搜索") {
          EmptyView()
        } trailing: {
          filterButton
        }
        .shellTopBarCollapse(collapsed: model.tab != .search)
      }
      .navigationDestination(for: UnifiedTopicRoute.self) { route in
        UnifiedTopicView(route: route) { post in
          pushPost(post)
        }
      }
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedDetailDestination(
          post: post,
          onOpenRelated: { pushPost($0) },
          onClose: { if !path.isEmpty { path.removeLast() } })
      }
      .navigationDestination(for: TiebaForumRoute.self) { route in
        // 话题段点热门吧进吧页：与关注页同一纯 SwiftUI 目的地。
        TiebaEntry.ForumHostView(
          name: route.name, id: route.forumID,
          onClose: { if !path.isEmpty { path.removeLast() } })
        .toolbar(.hidden, for: .tabBar)
        .id(route.pushID)
      }
      .navigationDestination(isPresented: $showingTiebaSearch) {
        HostedShellViewController(
          viewController: model.rootViewController(
            for: ShellContentKey(platform: .tieba, tab: .search)))
          .ignoresSafeArea(.container, edges: .bottom)
          .navigationTitle("贴吧搜索")
          .navigationBarTitleDisplayMode(.inline)
      }
    }
    .sheet(isPresented: $showingPlatformFilter) {
      platformFilterSheet
    }
    .onAppear { handleExternalSubmitIfNeeded() }
    .onChange(of: model.searchSubmitToken) { _, _ in
      handleExternalSubmitIfNeeded()
    }
    .onChange(of: model.searchQuery) { _, newValue in
      if queryText != newValue { queryText = newValue }
    }
    .onChange(of: queryText) { _, newValue in
      if model.searchQuery != newValue {
        model.searchQuery = newValue
      }
      // 删空/清空搜索框即回到热榜落地，迟到结果作废。
      if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !submitted.isEmpty
      {
        resetResults()
      }
    }
    .onChange(of: includeWeibo) { _, enabled in
      selectionChanged(.weibo, enabled: enabled)
    }
    .onChange(of: includeTieba) { _, enabled in
      selectionChanged(.tieba, enabled: enabled)
    }
    .onChange(of: includeZhihu) { _, enabled in
      selectionChanged(.zhihu, enabled: enabled)
    }
    .onChange(of: includeXInSearch) { _, enabled in
      selectionChanged(.x, enabled: enabled)
    }
    .task {
      // 只拉勾选平台的热榜；X 未勾选零请求（loadHot 内守卫）。
      async let weibo: Void = loadHot(.weibo)
      async let zhihu: Void = loadHot(.zhihu)
      async let tieba: Void = loadHot(.tieba)
      async let x: Void = loadHot(.x)
      await weibo
      await zhihu
      await tieba
      await x
    }
  }

  // MARK: 搜索框 + 平台筛选

  /// 顶栏右筛选图标：点开四平台勾选（sheet 内多选不自动
  /// 关闭，状态记忆）；数字为已勾选平台数。
  private var filterButton: some View {
    Button {
      searchFocused = false
      showingPlatformFilter = true
    } label: {
      HStack(spacing: 4) {
        Image(systemName: "line.3.horizontal.decrease.circle")
        Text("\(selectedPlatforms.count)")
          .font(.subheadline.weight(.semibold))
      }
      .foregroundStyle(isDefaultSelection ? Color.secondary : Color.accentColor)
      .padding(.horizontal, 10)
      .frame(height: ShellTopBarMetrics.controlHeight)
      .background(Color(.secondarySystemBackground), in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("筛选搜索平台，已勾选 \(selectedPlatforms.count) 个")
  }

  private var platformFilterSheet: some View {
    NavigationStack {
      List {
        Section {
          ForEach(UnifiedPlatform.allCases, id: \.self) { platform in
            Toggle(
              isOn: Binding(
                get: { isSelected(platform) },
                set: { setSelected(platform, $0) })
            ) {
              VStack(alignment: .leading, spacing: 2) {
                Text(platform == .x ? "X（需梯子）" : platform.rawValue)
                if platform == .x {
                  Text("默认关闭，勾选后才请求 X")
                    .font(.footnote).foregroundStyle(.secondary)
                }
              }
            }
          }
        } header: {
          Text("搜索平台")
        } footer: {
          Text("只搜索勾选的平台，结果按勾选混排；取消勾选立即隐藏该平台结果，新勾选的平台会自动补搜。勾选状态会记住。")
        }
      }
      .navigationTitle("筛选")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { showingPlatformFilter = false }
        }
      }
    }
    .presentationDetents([.medium])
  }

  private func isSelected(_ platform: UnifiedPlatform) -> Bool {
    switch platform {
    case .weibo: return includeWeibo
    case .tieba: return includeTieba
    case .zhihu: return includeZhihu
    case .x: return includeXInSearch
    }
  }

  private func setSelected(_ platform: UnifiedPlatform, _ enabled: Bool) {
    switch platform {
    case .weibo: includeWeibo = enabled
    case .tieba: includeTieba = enabled
    case .zhihu: includeZhihu = enabled
    case .x: includeXInSearch = enabled
    }
  }

  /// 勾选变化副作用（经 onChange 触发，含外部改动同一存储键）：
  /// 新勾选平台补拉热榜；已有搜索词且该平台没搜过则补搜该平台
  /// （结果并入混排）；取消勾选只靠 visibleResults 过滤隐藏。
  private func selectionChanged(_ platform: UnifiedPlatform, enabled: Bool) {
    if enabled {
      Task { await loadHot(platform) }
      if !submitted.isEmpty, !searchedPlatforms.contains(platform) {
        launchSearch(platform: platform, query: submitted, generation: submitGeneration)
      }
    } else {
      // 取消勾选：话题段移除该平台（不显示、不请求）；当前话题
      // 平台被取消时切到其余已勾选平台，没有则回热榜段。
      topicItems.removeValue(forKey: platform)
      topicErrors.removeValue(forKey: platform)
      if topicPlatform == platform {
        if let fallback = topicPlatforms.first {
          topicPlatform = fallback
        } else {
          landingSegment = 0
        }
      }
    }
  }

  // MARK: 落地（热榜 / 话题）

  /// 话题段可选平台：勾选中的微博/贴吧/知乎（X 不进话题，
  /// 未勾选不显示、不请求）。
  private var topicPlatforms: [UnifiedPlatform] {
    [.weibo, .tieba, .zhihu].filter { isSelected($0) }
  }

  private var searchHistory: [String] {
    (try? JSONDecoder().decode([String].self, from: searchHistoryData)) ?? []
  }
  private func recordSearchHistory(_ query: String) {
    var history = searchHistory.filter { $0 != query }
    history.insert(query, at: 0)
    searchHistoryData =
      (try? JSONEncoder().encode(Array(history.prefix(20)))) ?? Data()
  }
  /// 历史标签（参考视频：展开搜索页先见历史/热门标签）。
  @ViewBuilder
  private var historySection: some View {
    if !searchHistory.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("搜索历史").font(.headline)
          Spacer()
          Button("清空") { searchHistoryData = Data() }
            .font(.subheadline).foregroundStyle(.secondary)
        }
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 88), spacing: 8)],
          alignment: .leading, spacing: 8
        ) {
          ForEach(searchHistory, id: \.self) { word in
            Button { submit(word) } label: {
              Text(word).font(.subheadline).lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
          }
        }
      }
    }
  }

  private var landing: some View {
    VStack(spacing: 0) {
      if !topicPlatforms.isEmpty {
        Picker("搜索落地", selection: $landingSegment) {
          Text("热榜").tag(0)
          Text("话题").tag(1)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
      }
      if landingSegment == 0 || topicPlatforms.isEmpty {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 20) {
            historySection
            if selectedPlatforms.isEmpty {
              ContentUnavailableView(
                "未勾选平台", systemImage: "line.3.horizontal.decrease.circle",
                description: Text("点搜索框右侧筛选图标勾选要搜索的平台。"))
                .padding(.top, 40)
            }
            if includeWeibo {
              hotSection(
                "微博热搜", words: hotWords[.weibo] ?? [], emptyNote: hotEmptyNote(.weibo),
                makeRoute: { UnifiedTopicRoute(name: $0, scope: .combined) })
            }
            if includeZhihu {
              hotSection(
                "知乎热搜", words: hotWords[.zhihu] ?? [], emptyNote: hotEmptyNote(.zhihu),
                makeRoute: { UnifiedTopicRoute(name: $0, scope: .combined) })
            }
            if includeTieba {
              hotSection(
                "贴吧热门", words: hotWords[.tieba] ?? [], emptyNote: hotEmptyNote(.tieba),
                makeRoute: { UnifiedTopicRoute(name: $0, scope: .combined) })
            }
            // X 未勾选时趋势段整个不显示（且不发请求）。
            if includeXInSearch {
              hotSection(
                "X 趋势", words: hotWords[.x] ?? [], emptyNote: hotEmptyNote(.x),
                makeRoute: { UnifiedTopicRoute(name: $0, scope: .x) })
            }
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 12)
          .padding(.bottom, 84)
        }
        .scrollDismissesKeyboard(.interactively)
      } else {
        topicContent
      }
    }
    .onAppear { normalizeTopicPlatform() }
    .onChange(of: landingSegment) { _, segment in
      if segment == 1 {
        normalizeTopicPlatform()
        Task { await loadTopics(topicPlatform) }
      }
    }
    .onChange(of: topicPlatform) { _, platform in
      if landingSegment == 1 {
        Task { await loadTopics(platform) }
      }
    }
  }

  /// 话题段：本日当平台最热门讨论话题/吧。微博=热搜话题
  /// （带热度，点进综合话题页）；贴吧=热门吧（今日推荐流按吧
  /// 聚合热度，点进吧页）；知乎=热榜问题（点进综合话题页）。
  /// 只拉当前选中平台，拉过缓存；未勾选不显示、不请求。
  private var topicContent: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 20) {
        ForEach(topicPlatforms, id: \.self) { platform in
          topicSection(platform)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .padding(.bottom, 84)
    }
    .scrollDismissesKeyboard(.interactively)
    .refreshable {
      for platform in topicPlatforms { await loadTopics(platform, force: true) }
    }
    .task {
      for platform in topicPlatforms { await loadTopics(platform) }
    }
  }

  /// 热搜式分组排名：组标题 + 排名徽标列表，热度右对齐。
  @ViewBuilder
  private func topicSection(_ platform: UnifiedPlatform) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(topicSubtitle(platform)).font(.headline)
      if let error = topicErrors[platform] {
        InlineErrorBar(message: error) {
          Task { await loadTopics(platform, force: true) }
        } accessory: { EmptyView() }
      }
      let items = topicItems[platform] ?? []
      if items.isEmpty, topicErrors[platform] == nil {
        Text(topicLoading.contains(platform) ? "加载中…" : "暂无热门话题")
          .font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(Array(items.prefix(20).enumerated()), id: \.element.id) { index, item in
        Button {
          searchFocused = false
          openTopicItem(item)
        } label: {
          HStack(spacing: 12) {
            RankBadge(rank: index + 1)
            Text(item.title)
              .foregroundStyle(.primary).lineLimit(1)
              .multilineTextAlignment(.leading)
            Spacer()
            if let detail = item.detail {
              Text(detail).font(.footnote).foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }
          .padding(.vertical, 4)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
  }

  private func topicSubtitle(_ platform: UnifiedPlatform) -> String {
    switch platform {
    case .weibo: return "微博热门话题"
    case .tieba: return "贴吧热议话题"
    case .zhihu: return "知乎热榜"
    case .x: return ""
    }
  }

  /// 话题行点击：微博/知乎进综合话题页，贴吧进吧页。
  private func openTopicItem(_ item: TopicLandingItem) {
    switch item.destination {
    case .topic(let name):
      path.append(UnifiedTopicRoute(name: name, scope: .combined))
    case .forum(let name, let forumID):
      path.append(TiebaForumRoute(name: name, forumID: forumID))
    }
  }

  /// 拉单个平台本日热门话题/吧：未勾选不发请求；已拉缓存
  /// 不重拉（force 除外）；拉取期间被取消勾选则丢弃结果。
  private func loadTopics(_ platform: UnifiedPlatform, force: Bool = false) async {
    guard isSelected(platform), platform != .x,
      force || topicItems[platform] == nil,
      !topicLoading.contains(platform)
    else { return }
    topicLoading.insert(platform)
    defer { topicLoading.remove(platform) }
    do {
      let items: [TopicLandingItem]
      switch platform {
      case .weibo:
        items = try await WeiboEntry.hotSearchItems()
          .filter { !$0.isPinned }
          .prefix(30)
          .map { hot in
            TopicLandingItem(
              id: "weibo:\(hot.query)", title: hot.word,
              detail: [hot.badge, hot.heat.map { "热度 \($0)" }]
                .compactMap { $0 }.joined(separator: " · ")
                .nilIfEmpty,
              avatarURL: nil, destination: .topic(hot.query))
          }
      case .tieba:
        items = try await TiebaEntry.hotTopics().prefix(30).map { topic in
          TopicLandingItem(
            id: "tieba:\(topic.id)",
            title: topic.name,
            detail: topic.discussNum > 0 ? "\(topic.discussNum) 讨论" : nil,
            avatarURL: nil, destination: .topic(topic.name))
        }
      case .zhihu:
        let page = try await ZhihuUnifiedAdapter()
          .feedPage(surface: .hot, cursor: nil)
        items = page.items.prefix(30).compactMap { post in
          guard let title = post.title, !title.isEmpty else { return nil }
          return TopicLandingItem(
            id: "zhihu:\(post.id.key)", title: title,
            detail: post.counts.comments.map { "\($0) 评论" },
            avatarURL: nil, destination: .topic(title))
        }
      case .x:
        items = []
      }
      guard isSelected(platform) else { return }
      topicItems[platform] = items
      topicErrors.removeValue(forKey: platform)
    } catch {
      guard isSelected(platform), !isCancellationError(error) else { return }
      topicErrors[platform] =
        "\(platform.rawValue)话题加载失败：\(error.localizedDescription)"
    }
  }

  /// 当前话题平台未勾选时切到已勾选的第一个，避免话题段
  /// 空白/选择器无选中项。
  private func normalizeTopicPlatform() {
    if !topicPlatforms.contains(topicPlatform),
      let first = topicPlatforms.first
    {
      topicPlatform = first
    }
  }

  private func hotEmptyNote(_ platform: UnifiedPlatform) -> String {
    guard hotLoadedPlatforms.contains(platform) else { return "加载中…" }
    return platform == .x ? "X 趋势暂不可用（需登录/梯子）" : "暂无热门"
  }

  /// 拉单个平台热榜：未勾选不发请求；已拉/正在拉不重复；
  /// 拉取期间被取消勾选则丢弃结果、不标记已拉（重新勾选再拉）。
  private func loadHot(_ platform: UnifiedPlatform) async {
    guard isSelected(platform),
      !hotLoadedPlatforms.contains(platform),
      !hotLoadingPlatforms.contains(platform)
    else { return }
    hotLoadingPlatforms.insert(platform)
    defer { hotLoadingPlatforms.remove(platform) }
    let words =
      (try? await UnifiedAdapters.adapter(for: platform).hotWords()) ?? []
    guard isSelected(platform) else { return }
    hotWords[platform] = words
    hotLoadedPlatforms.insert(platform)
  }

  /// 热榜词点击进话题页（不再 submit 混排搜索）：微博/知乎/贴吧
  /// 热词进综合话题，X 趋势进 X 话题。手动提交搜索框仍走混排。
  @ViewBuilder
  private func hotSection(
    _ title: String, words: [String], emptyNote: String = "加载中…",
    makeRoute: @escaping (String) -> UnifiedTopicRoute
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.headline)
      if words.isEmpty {
        Text(emptyNote).font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(Array(words.prefix(10).enumerated()), id: \.offset) { index, word in
        Button {
          searchFocused = false
          path.append(makeRoute(word))
        } label: {
          HStack(spacing: 12) {
            RankBadge(rank: index + 1)
            Text(word).foregroundStyle(.primary).lineLimit(1)
            Spacer()
          }
          .padding(.vertical, 3)
        }
        .buttonStyle(.plain)
      }
    }
  }

  // MARK: 结果

  private var resultsList: some View {
    UnifiedPostListView(
      items: visibleResults, isLoading: searching,
      hasLoaded: !searching, hasMore: false,
      topID: "search-top", topPadding: 12, bottomPadding: 84,
      emptyTitle: "无结果", emptyIcon: "magnifyingglass",
      emptyDescription: selectedPlatforms.isEmpty
        ? "未勾选任何平台，点搜索框右侧筛选图标勾选后再搜。"
        : "换个关键词，或调整搜索框右侧的平台勾选。",
      onOpen: { pushPost($0) }
    ) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(visibleErrorPlatforms, id: \.self) { platform in
          InlineErrorBar(message: errors[platform] ?? "") {
            launchSearch(
              platform: platform, query: submitted,
              generation: submitGeneration)
          } accessory: {
            if platform == .tieba {
              Button("去贴吧搜") {
                model.prepareTiebaSearch(keyword: submitted)
                showingTiebaSearch = true
              }
              .font(.footnote.weight(.semibold))
            }
          }
        }
      }
    } errorAccessory: {
      EmptyView()
    }
    .scrollDismissesKeyboard(.interactively)
  }

  // MARK: 搜索执行

  /// 详情话题位等外部打开搜索（openUnifiedSearch 设置
  /// model.searchQuery + searchSubmitToken 并切到搜索页签）：
  /// 同步到自带搜索框并提交。页签首次创建时 onChange 不触发，
  /// 故 onAppear 也走这里，token 去重防重复提交。
  private func handleExternalSubmitIfNeeded() {
    guard model.searchSubmitToken != lastHandledSubmitToken else { return }
    lastHandledSubmitToken = model.searchSubmitToken
    let query = model.searchQuery
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    queryText = query
    submit(query)
  }

  private func submit(_ raw: String) {
    let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    if queryText != query { queryText = query }
    if model.searchQuery != query { model.searchQuery = query }
    searchFocused = false
    recordSearchHistory(query)
    submitted = query
    results = []
    errors = [:]
    searchedPlatforms = []
    submitGeneration += 1
    let generation = submitGeneration
    // 只请求勾选平台（X 未勾选零请求）；逐平台并行、逐个落结果，
    // 慢/失败的平台不拖住其余混排。
    for platform in UnifiedPlatform.allCases where isSelected(platform) {
      launchSearch(platform: platform, query: query, generation: generation)
    }
  }

  private func resetResults() {
    submitted = ""
    results = []
    errors = [:]
    searchedPlatforms = []
    submitGeneration += 1
  }

  /// 单平台搜索（全量提交与勾选补搜共用）：结果并入混排按时间排序；
  /// 代次/搜索词已变化的迟到结果丢弃。失败移出已搜集合，
  /// 取消再勾选可重试。
  private func launchSearch(
    platform: UnifiedPlatform, query: String, generation: Int
  ) {
    searchedPlatforms.insert(platform)
    activeSearchCount += 1
    Task {
      let result = await search(platform: platform, query: query)
      activeSearchCount = max(0, activeSearchCount - 1)
      guard generation == submitGeneration, submitted == query else { return }
      switch result {
      case .success(let items):
        results.removeAll { $0.id.platform == platform }
        results += items.unifiedFiltered
        var seq = results.map(\.seq).max() ?? 0
        results = UnifiedPost.mergedByTime(results, seq: &seq)
        errors.removeValue(forKey: platform)
      case .failure(let error):
        // 取消不算搜索失败，不显横幅（全平台统一口径）。
        if !isCancellationError(error) {
          errors[platform] = "\(platform.rawValue)搜索失败：\(error.localizedDescription)"
        }
        searchedPlatforms.remove(platform)
      }
    }
  }

  private func search(
    platform: UnifiedPlatform, query: String
  ) async -> Result<[UnifiedPost], Error> {
    do {
      let page = try await UnifiedAdapters.adapter(for: platform)
        .searchPage(query: query, cursor: nil)
      return .success(page.items)
    } catch {
      return .failure(error)
    }
  }
}

/// 话题段一行：本日热门话题/吧，点行进话题页或吧页。
private struct TopicLandingItem: Identifiable {
  enum Destination {
    case topic(String)
    case forum(name: String, forumID: Int64)
  }

  let id: String
  let title: String
  let detail: String?
  let avatarURL: URL?
  let destination: Destination
}

private extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
}
