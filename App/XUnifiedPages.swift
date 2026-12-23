// X 统一页（统一架构第 7 步：X 拆）。
//
// 首页双态时间线 / 详情（祖先链+引用帖+回复串）/ 作者主页全部走
// 统一模型 + 统一卡片 + 统一详情控件；模块只提供内容接口 DTO 与
// 登录/账号宿主，原生 UI 退出 X 用户路径（文件保留待收尾）。
// 接口实况（包 B）：推荐 = 为你 HomeTimeline、关注 =
// HomeLatestTimeline，均真接口；通知/私信/关注话题/收藏无接口，
// 关注页如实占位，不借微博会话。聚合不含 X，双态只在 X 独立页。
// 敏感媒体接统一设置全局开关 + 逐条点显（卡片与详情同语义）。
// 用户纯看不发言：阅读优先，回复/引用入口不做（点赞/转发保留）。
import AVKit
import SwiftUI
import WeiboModule

/// X 每页签根：统一 PlatformTabView 骨架 + X 内容槽。
struct XUnifiedTabView: View {
  let model: PlatformTabModel
  let tab: ShellTab
  var isActive = true
  var feedMode: FeedMode = .recommend
  var onFeedModeChange: (FeedMode) -> Void = { _ in }
  var onDetailVisibilityChanged: (Bool) -> Void = { _ in }

  var body: some View {
    PlatformTabView(
      model: model, tab: tab, isActive: isActive,
      feedMode: feedMode, onFeedModeChange: onFeedModeChange,
      onDetailVisibilityChanged: onDetailVisibilityChanged
    ) { mode, active, push in
      XFeedListView(
        mode: mode, scrollToken: model.homeScrollToken,
        isActive: active, onOpen: push)
    } mine: {
      PlatformMineView(
        platformLabel: "X", isLoggedIn: WeiboEntry.isXLoggedIn,
        loginHint: "登录后可看为你与关注时间线。X 需梯子，聚合流不含 X。",
        onLogin: { model.showingLogin = true })
    }
  }
}

// MARK: - 首页双态时间线（推荐=为你 / 关注）

struct XFeedListView: View {
  let mode: FeedMode
  var scrollToken = 0
  /// 双态保活时只有当前可见实例响应双击刷新。
  var isActive = true
  let onOpen: (UnifiedPost) -> Void
  @State private var model: UnifiedFeedModel

  init(
    mode: FeedMode, scrollToken: Int = 0, isActive: Bool = true,
    onOpen: @escaping (UnifiedPost) -> Void
  ) {
    self.mode = mode
    self.scrollToken = scrollToken
    self.isActive = isActive
    self.onOpen = onOpen
    let adapter = XUnifiedAdapter()
    _model = State(initialValue: UnifiedFeedModel(
      cacheName: mode == .recommend ? "x.forYou" : "x.home",
      // 单平台推荐（为你）同开 20 条预缓存，切入立刻续拉
      // 补齐（2026-12-23 用户定）；关注时间线不预缓存。
      prefetchEnabled: mode == .recommend,
      prefetchBatchSize: 20,
      fetch: { cursor in
        UnifiedFeedFetchResult(page: mode == .recommend
          ? try await adapter.forYouPage(cursor: cursor)
          : try await adapter.page(cursor: cursor))
      }))
  }

  var body: some View {
    UnifiedFeedListView(
      model: model, topID: "x-feed-top",
      errorTitle: "X 加载失败", emptyIcon: "xmark",
      emptyDescription: "下拉刷新试试（X 需梯子）", onOpen: onOpen,
      scrollToken: scrollToken, isActive: isActive) {
      HStack {
        Text(mode == .recommend ? "为你" : "关注").font(.headline)
        Spacer()
      }
    } errorAccessory: {
      EmptyView()
    }
  }
}

// MARK: - 详情（祖先链 + 焦点帖 + 回复串）

struct UnifiedXDetailView: View {
  @AppStorage(UnifiedSettings.readingFontFamilyKey)
  private var readingFontFamily = "system"
  @AppStorage(UnifiedSettings.readingFontSizeKey)
  private var readingFontSize = "standard"
  @AppStorage(UnifiedSettings.readingLineSpacingKey)
  private var readingLineSpacing = "standard"
  let post: UnifiedPost
  var onClose: (() -> Void)?
  let onOpenRelated: (UnifiedPost) -> Void

  @State private var detail: UnifiedPost?
  @State private var ancestors: [UnifiedPost] = []
  @State private var replies: [UnifiedPost] = []
  @State private var repliesCursor: String?
  @State private var repliesHasMore = false
  @State private var loadError: String?
  @State private var loaded = false
  @State private var liked = false
  @State private var likeCount = 0
  @State private var reposted = false
  @State private var repostCount = 0
  @State private var actionError: String?
  @State private var playingVideo: URL?
  @State private var topicRoute: UnifiedTopicRoute?
  @State private var authorRoute: UnifiedAuthorRoute?
  @State private var localCollected = false
  @State private var onlyAuthor = false
  @State private var replySort: UnifiedReplySort = .hot

  /// 评论区头与全平台统一（全部回复/只看作者 + 热门/正序/倒序）；
  /// X 无回复排序接口，本地排：热门按点赞，正序/倒序按时间。
  private var displayedReplies: [UnifiedPost] {
    var items = replies
    if onlyAuthor {
      items = items.filter { $0.author.id == shown.author.id }
    }
    switch replySort {
    case .hot:
      return items.sorted { ($0.counts.likes ?? 0) > ($1.counts.likes ?? 0) }
    case .ascending:
      return items.sorted {
        ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast)
      }
    case .descending:
      return items.sorted {
        ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
      }
    }
  }

  private var shown: UnifiedPost { detail ?? post }

  var body: some View {
    UnifiedDetailScaffold(
      author: shown.author, platformLabel: "X",
      rightTitle: shown.topics.first, rightTopics: shown.topics,
      onAuthor: {
        if shown.author.id.isEmpty {
          actionError = "作者主页接口缺少作者 id"
        } else {
          authorRoute = UnifiedAuthorRoute(post: shown)
        }
      },
      onRight: { topicRoute = UnifiedTopicRoute(name: $0, scope: .x) },
      topicRoute: $topicRoute, authorRoute: $authorRoute,
      actionError: $actionError, playingVideo: $playingVideo,
      load: { await load() }, menuPost: shown,
      onAppearExtra: { localCollected = LocalCollectionStore.isCollected(post) }
    ) { _ in
      if !ancestors.isEmpty {
        Text("回复链").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        ForEach(ancestors) { ancestor in
          UnifiedPostCard(
            post: ancestor, onOpen: { onOpenRelated(ancestor) },
            onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .x) },
            onMention: { openMention($0) })
        }
        Divider()
      }
      if let action = shown.actionText, !action.isEmpty {
        Text(action).font(.caption).foregroundStyle(.secondary)
      }
      // 参考视频布局（2026-12-23）：图大图置顶满宽，正文在图下。
      UnifiedMediaSection(media: shown.media, layout: .stack, maxCount: 99) {
        playingVideo = $0
      }
      .padding(.horizontal, -16)
      .padding(.top, ancestors.isEmpty ? -12 : 0)
      if !shown.body.isEmpty {
        UnifiedRichTextView(
          rich: shown.body,
          onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .x) },
          onMention: { openMention($0) })
          .font(UnifiedReadingStyle.font(
            family: readingFontFamily,
            size: UnifiedReadingStyle.bodyFontSize(level: readingFontSize)))
          .lineSpacing(UnifiedReadingStyle.lineSpacing(level: readingLineSpacing))
          .textSelection(.enabled)
      }
      if let quoted = shown.quoted?.post {
        UnifiedPostCard(
          post: quoted, onOpen: { onOpenRelated(quoted) },
          onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .x) },
          onMention: { openMention($0) })
          .overlay(
            RoundedRectangle(cornerRadius: 16)
              .stroke(Color(.separator), lineWidth: 0.5))
      }
      // 正文下独有区：转发（X 独有动作）+ 计数，统一计数条版式。
      UnifiedDetailCountsBar(items: [
        DetailCountItem(
          id: "repost", icon: "arrow.2.squarepath",
          text: UnifiedPostCard.format(repostCount),
          activeColor: reposted ? .green : nil,
          action: { Task { await toggleRepost() } }),
        DetailCountItem(
          id: "comments", icon: "bubble.right",
          text: UnifiedPostCard.format(shown.counts.comments ?? replies.count)),
      ]) {
        if let date = shown.createdAt {
          Text(date, style: .relative)
        }
      }
      if !loaded, loadError == nil {
        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
      }
      if let loadError {
        DetailLoadErrorRow(message: loadError) { Task { await load() } }
      }
      repliesSection.id("comments")
    } bottom: { proxy in
      UnifiedDetailBottomBar(
        commentCount: shown.counts.comments ?? replies.count,
        likeCount: likeCount, liked: liked,
        onComment: {},
        onLike: { Task { await toggleLike() } },
        onShowComments: { withAnimation { proxy.scrollTo("comments", anchor: .top) } },
        collected: localCollected,
        onCollect: { localCollected = LocalCollectionStore.toggle(shown) })
    }
  }

  private var repliesSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Divider()
      UnifiedReplyControlBar(onlyAuthor: $onlyAuthor, sort: $replySort)
      if loaded, displayedReplies.isEmpty, loadError == nil {
        Text(onlyAuthor ? "作者还没有回复" : "暂无回复")
          .font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(displayedReplies) { reply in
        UnifiedPostCard(
          post: reply, onOpen: { onOpenRelated(reply) },
          onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .x) },
          onMention: { openMention($0) })
          .onAppear {
            if reply.id.key == displayedReplies.last?.id.key
              || reply.id.key == replies.last?.id.key {
              Task { await loadMoreReplies() }
            }
          }
      }
      if repliesHasMore {
        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
      }
    }
  }

  /// 正文 @提及：与已知作者（焦点帖/引用/祖先/回复）handle 匹配时
  /// 进其主页；X 接口未暴露按 handle 查作者，其余如实提示不猜。
  private func openMention(_ rawName: String) {
    let handle = rawName.trimmingCharacters(in: CharacterSet(charactersIn: "@"))
    let candidates = [shown, shown.quoted?.post].compactMap { $0 } + ancestors + replies
    if let match = candidates.first(where: {
      ($0.author.handle ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        .caseInsensitiveCompare(handle) == .orderedSame && !$0.author.id.isEmpty
    }) {
      authorRoute = UnifiedAuthorRoute(post: match)
    } else {
      actionError = "X @\(handle) 主页需要作者 id，按 handle 查询的接口未暴露"
    }
  }

  private func load() async {
    // 与微博/知乎统一：已加载成功不重拉（防乐观态被旧 post 覆盖）；
    // 失败时 loaded 仍 true 但 loadError 非空，允许重试。
    guard !loaded || loadError != nil else { return }
    liked = post.viewerState.isLiked
    likeCount = post.counts.likes ?? 0
    reposted = post.viewerState.isReposted
    repostCount = post.counts.reposts ?? 0
    do {
      let result = try await XUnifiedAdapter().detail(
        id: post.id.rawID, owner: post.routeOwner)
      if let fetched = result.post {
        detail = fetched
        liked = fetched.viewerState.isLiked
        likeCount = fetched.counts.likes ?? likeCount
        reposted = fetched.viewerState.isReposted
        repostCount = fetched.counts.reposts ?? repostCount
      }
      ancestors = result.ancestors
      replies = result.replies
      repliesCursor = result.nextCursor
      repliesHasMore = result.hasMore
      loadError = nil
    } catch {
      loadError = error.localizedDescription
    }
    loaded = true
  }

  private func loadMoreReplies() async {
    guard repliesHasMore, let cursor = repliesCursor else { return }
    do {
      let page = try await XUnifiedAdapter().repliesPage(
        id: post.id.rawID, owner: post.routeOwner, cursor: cursor)
      var seen = Set(replies.map(\.id.key))
      replies += page.items.filter { seen.insert($0.id.key).inserted }
      repliesCursor = page.nextCursor
      repliesHasMore = page.hasMore
    } catch {
      repliesHasMore = false
    }
  }

  private func toggleLike() async {
    let target = !liked
    do {
      try await WeiboEntry.xLike(id: shown.id.rawID, owner: shown.routeOwner, liked: target)
      liked = target
      likeCount = max(0, likeCount + (target ? 1 : -1))
    } catch {
      actionError = error.localizedDescription
    }
  }

  private func toggleRepost() async {
    let target = !reposted
    do {
      try await WeiboEntry.xRepost(
        id: shown.id.rawID, owner: shown.routeOwner, reposted: target)
      reposted = target
      repostCount = max(0, repostCount + (target ? 1 : -1))
    } catch {
      actionError = error.localizedDescription
    }
  }
}

// MARK: - 发帖（右上 +，纯看不发言入口接现有接口）

struct XComposeView: View {
  @State private var text = ""
  @State private var isPresented = true
  @State private var error: String?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    UnifiedComposerSheet(
      placeholder: "有什么新鲜事？", title: "发帖子",
      text: $text, isPresented: $isPresented
    ) {
      do {
        try await WeiboEntry.xPublish(text: text)
        return true
      } catch {
        self.error = error.localizedDescription
        return false
      }
    }
    .errorAlert($error)
    .onChange(of: isPresented) { _, presented in
      if !presented { dismiss() }
    }
  }
}
