// 微博统一页（统一架构第 4 步：微博拆）。
//
// 首页关注流 / 搜索（热搜+发现）/ 消息通知 / 详情 / 评论全部走
// 统一模型 + 统一卡片（贴吧 UI），微博模块只提供内容接口 DTO 与
// 登录/账号/发布宿主。X 独立页本步不动（仍走模块 RootView）。
// 用户纯看不发言但评论/收藏可用（第二包 C 组）：评论可写可发可回复
// （模块 postComment 真接口，用户点击触发）；微博无收藏真接口，
// 收藏走本地收藏夹持久化并标注「本地收藏」。话题进 combined 话题页，
// 作者进统一作者主页（by uid / @提及 by screenName）。
import AVKit
import SwiftUI
import WeiboModule

/// 微博每页签根：统一 PlatformTabView 骨架 + 微博内容槽。
struct WeiboUnifiedTabView: View {
  let controller: WeiboShellController
  let model: PlatformTabModel
  let tab: ShellTab
  var isActive = true
  var feedMode: FeedMode = .recommend
  var onFeedModeChange: (FeedMode) -> Void = { _ in }

  var body: some View {
    PlatformTabView(
      model: model, tab: tab, isActive: isActive,
      feedMode: feedMode, onFeedModeChange: onFeedModeChange,
      onDetailVisibilityChanged: { controller.onDetailVisibilityChanged?($0) },
      onAppearExtra: { WeiboEntry.refreshUnread() }
    ) { mode, active, push in
      WeiboFeedListView(
        mode: mode, scrollToken: model.homeScrollToken,
        isActive: active, onOpen: push)
    } mine: {
      PlatformMineView(
        platformLabel: "微博", isLoggedIn: WeiboEntry.isWeiboLoggedIn,
        loginHint: "登录后可看关注流与消息。",
        onLogin: { model.showingLogin = true })
    }
  }
}

// MARK: - 首页关注流

struct WeiboFeedListView: View {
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
    let adapter = WeiboUnifiedAdapter()
    _model = State(initialValue: UnifiedFeedModel(
      cacheName: mode == .recommend ? "weibo.recommend" : "weibo.home",
      // 单平台推荐页同开 20 条预缓存，切入立刻续拉补齐
      // （聚合份额少易到底，2026-12-23 用户定）；关注不预缓存。
      prefetchEnabled: mode == .recommend,
      prefetchBatchSize: 20,
      fetch: { cursor in
        UnifiedFeedFetchResult(page: mode == .recommend
          ? try await adapter.recommendPage(cursor: cursor)
          : try await adapter.homePage(cursor: cursor))
      }))
  }

  var body: some View {
    UnifiedFeedListView(
      model: model, topID: "weibo-feed-top",
      errorTitle: "微博加载失败", emptyIcon: "eye", onOpen: onOpen,
      onRefreshExtra: { WeiboEntry.refreshUnread() },
      scrollToken: scrollToken, isActive: isActive)
  }
}

// MARK: - 消息通知（四类）

struct WeiboNoticesView: View {
  var topPadding: CGFloat = 60
  let onLogin: () -> Void
  let onOpen: (UnifiedPost) -> Void

  @State private var kind: WeiboNoticeKindDTO = .comments
  @State private var items: [UnifiedNotice] = []
  @State private var posts: [String: UnifiedPost] = [:]
  @State private var cursor: String?
  @State private var hasMore = false
  @State private var loading = false
  @State private var loadedKinds: Set<WeiboNoticeKindDTO> = []
  @State private var error: String?

  var body: some View {
    VStack(spacing: 0) {
      Picker("消息", selection: $kind) {
        ForEach(WeiboNoticeKindDTO.allCases, id: \.self) { kind in
          Text(kind.label).tag(kind)
        }
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, 16)
      .padding(.top, 60)
      .padding(.bottom, 8)

      if !WeiboEntry.isWeiboLoggedIn {
        ContentUnavailableView {
          Label("未登录微博", systemImage: "bell.slash")
        } description: {
          Text("登录后可查看评论、@ 与赞。")
        } actions: {
          Button("登录微博") { onLogin() }
            .buttonStyle(.glassProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 84)
      } else {
        ScrollView {
          LazyVStack(spacing: 12) {
            if let error {
              InlineErrorBar(message: "消息加载失败：\(error)") {
                Task { await load(reset: true) }
              }
            }
            ForEach(items) { notice in
              Button {
                if let post = posts[notice.id.rawID] { onOpen(post) }
              } label: {
                noticeRow(notice)
              }
              .buttonStyle(.plain)
              .disabled(posts[notice.id.rawID] == nil)
              .onAppear {
                if notice.id.key == items.last?.id.key, hasMore {
                  Task { await load(reset: false) }
                }
              }
            }
            if loading {
              ProgressView().padding(.vertical, 16)
            } else if loadedKinds.contains(kind), items.isEmpty, error == nil {
              ContentUnavailableView("暂无\(kind.label)", systemImage: "bell")
                .padding(.top, 40)
            }
          }
          .padding(.horizontal, 16)
          .padding(.bottom, 96)
        }
                .refreshable { await load(reset: true) }
      }
    }
    .task(id: kind) {
      if !loadedKinds.contains(kind) { await load(reset: true) }
    }
  }

  private func noticeRow(_ notice: UnifiedNotice) -> some View {
    HStack(alignment: .top, spacing: 10) {
      AvatarView(url: notice.actor?.avatarURL, size: 36)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(notice.actor?.name ?? "")
            .font(.subheadline.weight(.semibold)).lineLimit(1)
          if let date = notice.createdAt {
            Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          PlatformBadge(platform: .weibo, label: kind.label)
        }
        Text(notice.summary)
          .font(.subheadline)
          .foregroundStyle(.primary.opacity(0.88))
          .lineLimit(3)
          .multilineTextAlignment(.leading)
      }
    }
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .bottom) { Divider() }
  }

  private func load(reset: Bool) async {
    guard !loading, WeiboEntry.isWeiboLoggedIn else { return }
    loading = true
    defer { loading = false }
    let currentKind = kind
    do {
      let page = try await WeiboUnifiedAdapter().noticesPage(
        kind: currentKind, cursor: reset ? nil : cursor)
      guard currentKind == kind else { return }
      if reset {
        items = page.items
        posts = page.posts
      } else {
        var seen = Set(items.map(\.id.key))
        items += page.items.filter { seen.insert($0.id.key).inserted }
        posts.merge(page.posts) { _, new in new }
      }
      cursor = page.nextCursor
      hasMore = page.hasMore
      loadedKinds.insert(currentKind)
      error = nil
    } catch {
      self.error = error.localizedDescription
      hasMore = false
    }
  }
}

// MARK: - 统一详情（正文 / 转发链 / 图片视频 / 评论）

struct UnifiedWeiboDetailView: View {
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
  @State private var loadError: String?
  @State private var liked = false
  @State private var likeCount = 0
  @State private var actionError: String?
  @State private var thread = CommentThreadModel()
  @State private var commentSort: UnifiedReplySort = .hot
  private var hotOrder: Bool { commentSort == .hot }
  @State private var playingVideo: URL?
  @State private var topicRoute: UnifiedTopicRoute?
  @State private var authorRoute: UnifiedAuthorRoute?
  @State private var composerText = ""
  @State private var replyTarget: UnifiedComment?
  @State private var showingComposer = false
  @State private var postedCommentDelta = 0
  @State private var localCollected = false

  private var shown: UnifiedPost { detail ?? post }

  var body: some View {
    UnifiedDetailScaffold(
      author: shown.author, platformLabel: "微博",
      rightTitle: shown.topics.first, rightTopics: shown.topics,
      onAuthor: { authorRoute = UnifiedAuthorRoute(post: shown) },
      onRight: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
      topicRoute: $topicRoute, authorRoute: $authorRoute,
      actionError: $actionError, playingVideo: $playingVideo,
      load: { await load() }, menuPost: shown,
      onAppearExtra: { localCollected = LocalCollectionStore.isCollected(post) }
    ) { _ in
      // 参考视频布局（2026-12-23）：图大图置顶满宽，正文在图下。
      UnifiedMediaSection(media: shown.media, layout: .stack, maxCount: 99) {
        playingVideo = $0
      }
      .padding(.horizontal, -16)
      .padding(.top, -12)
      if !shown.body.isEmpty {
        UnifiedRichTextView(
          rich: shown.body,
          onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
          onMention: {
            authorRoute = .mention(platform: .weibo, name: $0, owner: shown.routeOwner)
          })
          .font(UnifiedReadingStyle.font(
            family: readingFontFamily,
            size: UnifiedReadingStyle.bodyFontSize(level: readingFontSize)))
          .lineSpacing(UnifiedReadingStyle.lineSpacing(level: readingLineSpacing))
          .textSelection(.enabled)
      }
      if let quoted = shown.quoted?.post {
        quotedSection(quoted)
      }
      countsBar(shown)
      if detail == nil, loadError == nil {
        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
      }
      if let loadError {
        DetailLoadErrorRow(message: loadError) { Task { await load() } }
      }
      commentsSection.id("comments")
    } bottom: { proxy in
      UnifiedDetailBottomBar(
        commentCount: (shown.counts.comments ?? thread.comments.count) + postedCommentDelta,
        likeCount: likeCount, liked: liked,
        commentEnabled: true,  // 未登录点按走守卫报错，不静默禁用
        onComment: {
          if WeiboEntry.isWeiboLoggedIn {
            replyTarget = nil
            showingComposer = true
          } else {
            actionError = "登录微博后可评论"
          }
        },
        onLike: { Task { await toggleLike() } },
        onShowComments: { withAnimation { proxy.scrollTo("comments", anchor: .top) } },
        collected: localCollected,
        onCollect: { localCollected = LocalCollectionStore.toggle(shown) })
    }
    .sheet(isPresented: $showingComposer) {
      UnifiedComposerSheet(
        placeholder: replyTarget.map { "回复 @\($0.author.name)" } ?? "写评论…",
        title: replyTarget == nil ? "写评论" : "回复评论",
        text: $composerText, isPresented: $showingComposer
      ) { await sendComment() }
    }
  }

  private func quotedSection(_ quoted: UnifiedPost) -> some View {
    Button { onOpenRelated(quoted) } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          Text("@\(quoted.author.name)")
            .font(.subheadline.weight(.semibold)).lineLimit(1)
          if let date = quoted.createdAt {
            Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        if !quoted.body.isEmpty {
          Text(quoted.body.plainText)
            .font(.subheadline)
            .foregroundStyle(.primary.opacity(0.88))
            .multilineTextAlignment(.leading)
        }
        UnifiedMediaSection(media: quoted.media) { playingVideo = $0 }
        if let nested = quoted.quoted?.post {
          Text("转发 @\(nested.author.name)：\(nested.body.plainText)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .multilineTextAlignment(.leading)
        }
        HStack(spacing: 16) {
          if let value = quoted.counts.reposts {
            Label(UnifiedPostCard.format(value), systemImage: "arrow.2.squarepath")
          }
          if let value = quoted.counts.comments {
            Label(UnifiedPostCard.format(value), systemImage: "bubble.right")
          }
          if let value = quoted.counts.likes {
            Label(UnifiedPostCard.format(value), systemImage: "heart")
          }
        }
        .font(.caption).foregroundStyle(.secondary)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }
    .buttonStyle(.plain)
  }

  private func countsBar(_ post: UnifiedPost) -> some View {
    UnifiedDetailCountsBar(items: [
      post.counts.reposts.map {
        DetailCountItem(
          id: "reposts", icon: "arrow.2.squarepath",
          text: UnifiedPostCard.format($0))
      }
    ].compactMap { $0 }) {
      if let date = post.createdAt {
        Text(date, style: .relative)
      }
    }
  }

  // MARK: 评论区

  private var commentsSection: some View {
    UnifiedCommentsSection(
      thread: thread,
      isLoggedIn: WeiboEntry.isWeiboLoggedIn,
      authorID: shown.author.id,
      onRetry: { Task { await loadComments(reset: true) } },
      onLoadMore: { Task { await loadComments(reset: false) } },
      onLike: { target in Task { await toggleCommentLike(target) } },
      onReply: { target in
        replyTarget = target
        showingComposer = true
      },
      loadChildren: { target, cursor in
        try await WeiboUnifiedAdapter().commentRepliesPage(
          commentID: target.id.rawID, authorID: shown.author.id,
          cursor: cursor)
      },
      onAuthor: { target in
        authorRoute = UnifiedAuthorRoute(
          platform: .weibo, author: target.author, owner: shown.routeOwner)
      },
      onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
      onMention: {
        authorRoute = .mention(platform: .weibo, name: $0, owner: shown.routeOwner)
      },
      onSortChange: { newSort in
        // 热门走服务端热度序，正序/倒序走时间序重拉、本地排方向。
        let wasHot = hotOrder
        commentSort = newSort
        if wasHot != (newSort == .hot) {
          Task { await loadComments(reset: true) }
        }
      }
    )
  }

  // MARK: 动作

  private func load() async {
    guard detail == nil else { return }
    liked = post.viewerState.isLiked
    likeCount = post.counts.likes ?? 0
    do {
      let result = try await WeiboUnifiedAdapter().detail(
        id: post.id.rawID, owner: post.routeOwner)
      detail = result
      liked = result.viewerState.isLiked
      likeCount = result.counts.likes ?? likeCount
      loadError = nil
      await loadComments(reset: true)
    } catch {
      loadError = error.localizedDescription
      await loadComments(reset: true)
    }
  }

  private func loadComments(reset: Bool) async {
    await thread.load(reset: reset) { cursor in
      // 推荐流预取命中：评论首屏（按热度）直接用预存的，
      // 零等待；命中即消费，重试/切排序走网络拿最新。
      if reset, cursor == nil, hotOrder,
        let entry = CommentPrefetchCache.shared.take(postID: post.id)
      {
        return (entry.items, entry.nextCursor, entry.hasMore)
      }
      let page = try await WeiboUnifiedAdapter().commentsPage(
        statusID: post.id.rawID, authorID: shown.author.id,
        cursor: cursor, hot: hotOrder)
      return (page.items, page.nextCursor, page.hasMore)
    }
  }

  /// 发评论 / 回复（用户点击发送触发；失败如实报错且保留输入）。
  private func sendComment() async -> Bool {
    let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return false }
    guard WeiboEntry.isWeiboLoggedIn else {
      actionError = "登录微博后可评论"
      return false
    }
    do {
      let created = try await WeiboUnifiedAdapter().postComment(
        statusID: post.id.rawID, text: text,
        replyToCommentID: replyTarget?.id.rawID)
      postedCommentDelta += 1
      if let created {
        if !thread.insertCreated(created, replyTo: replyTarget) {
          // 回复的是楼中楼子评论：父级不在顶层列表时刷新评论区回读。
          await loadComments(reset: true)
        }
      } else {
        // 接口成功但未回显新评论：刷新回读，不编造本地条目。
        await loadComments(reset: true)
      }
      composerText = ""
      replyTarget = nil
      return true
    } catch {
      actionError = error.localizedDescription
      return false
    }
  }

  private func toggleLike() async {
    guard WeiboEntry.isWeiboLoggedIn else {
      actionError = "请先登录"
      return
    }
    let next = !liked
    liked = next
    likeCount = max(0, likeCount + (next ? 1 : -1))
    do {
      try await WeiboEntry.likeStatus(id: post.id.rawID, liked: next)
    } catch {
      liked = !next
      likeCount = max(0, likeCount + (next ? -1 : 1))
      actionError = error.localizedDescription
    }
  }

  private func toggleCommentLike(_ comment: UnifiedComment) async {
    guard WeiboEntry.isWeiboLoggedIn else {
      actionError = "请先登录"
      return
    }
    let next = !comment.isLiked
    thread.update(comment.id) {
      $0.isLiked = next
      $0.likeCount = max(0, ($0.likeCount ?? 0) + (next ? 1 : -1))
    }
    do {
      try await WeiboEntry.likeComment(id: comment.id.rawID, liked: next)
    } catch {
      thread.update(comment.id) {
        $0.isLiked = comment.isLiked
        $0.likeCount = comment.likeCount
      }
      actionError = error.localizedDescription
    }
  }

}
