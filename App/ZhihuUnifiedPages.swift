// 知乎统一页（统一架构第 2 步：知乎拆）。
//
// 首页推荐单流 / 搜索（热榜+发现精选+搜索）/ 详情 / 评论全部走
// 统一模型 + 统一卡片（贴吧 UI），知乎模块只提供内容接口 DTO。
// 消息页保持通知接口缺席占位；账号页仍用模块账号宿主（登录/收藏）。
import SwiftUI
import ZhihuModule

/// 知乎每页签根：统一 PlatformTabView 骨架 + 知乎内容槽。
struct ZhihuUnifiedTabView: View {
  let controller: ZhihuShellController
  let model: PlatformTabModel
  let tab: ShellTab
  var isActive = true
  var feedMode: FeedMode = .recommend
  var onFeedModeChange: (FeedMode) -> Void = { _ in }

  var body: some View {
    PlatformTabView(
      model: model, tab: tab, isActive: isActive,
      feedMode: feedMode, onFeedModeChange: onFeedModeChange,
      onDetailVisibilityChanged: { controller.onDetailVisibilityChanged?($0) }
    ) { mode, active, push in
      ZhihuFeedListView(
        surface: mode == .recommend ? .home : .following,
        scrollToken: model.homeScrollToken, isActive: active, onOpen: push)
    } mine: {
      CachedHostedViewController(make: { ZhihuEntry.makeAccountViewController() })
        .padding(.top, 52)
    }
  }
}

// MARK: - 统一 feed 列表（首页 / 发现 / 热榜共用）

struct ZhihuFeedListView: View {
  let surface: ZhihuFeedSurface
  var scrollToken = 0
  var topPadding: CGFloat = 64
  /// 双态保活时只有当前可见实例响应双击刷新。
  var isActive = true
  let onOpen: (UnifiedPost) -> Void
  @State private var model: UnifiedFeedModel
  @State private var showingVerification = false

  init(
    surface: ZhihuFeedSurface, scrollToken: Int = 0, topPadding: CGFloat = 64,
    isActive: Bool = true,
    onOpen: @escaping (UnifiedPost) -> Void
  ) {
    self.surface = surface
    self.scrollToken = scrollToken
    self.topPadding = topPadding
    self.isActive = isActive
    self.onOpen = onOpen
    let adapter = ZhihuUnifiedAdapter()
    let cacheName: String? = switch surface {
    case .home: "zhihu.home"
    case .following: "zhihu.following"
    case .discover, .hot: nil
    }
    _model = State(initialValue: UnifiedFeedModel(
      cacheName: cacheName,
      // 单平台推荐（home）同开 20 条预缓存，切入立刻续拉
      // 补齐（聚合里知乎份额少刷几条就到底，2026-12-23
      // 用户定）；关注/发现/热榜不预缓存。
      prefetchEnabled: surface == .home,
      prefetchBatchSize: 20,
      fetch: { cursor in
        UnifiedFeedFetchResult(
          page: try await adapter.feedPage(surface: surface, cursor: cursor))
      }))
  }

  var body: some View {
    // 重选刷新只在首页双态面生效，发现/热榜面 token 恒 0。
    UnifiedFeedListView(
      model: model, topID: "zhihu-feed-top", topPadding: topPadding,
      errorTitle: "知乎加载失败", emptyIcon: "questionmark.bubble",
      emptyDescription: surface == .following
        ? "关注的人暂无新动态，下拉刷新试试（关注流需登录知乎）"
        : "下拉刷新试试",
      ranked: surface == .hot, onOpen: onOpen,
      scrollToken: (surface == .home || surface == .following) ? scrollToken : 0,
      isActive: isActive) {
      EmptyView()
    } errorAccessory: {
      if ZhihuEntry.pendingVerificationURL != nil {
        Button("去验证") { showingVerification = true }
          .font(.footnote.weight(.semibold))
      }
    }
    .sheet(isPresented: $showingVerification, onDismiss: {
      Task { await model.refresh() }
    }) {
      if let controller = ZhihuEntry.makeVerificationViewController() {
        HostedShellViewController(viewController: controller).ignoresSafeArea()
      }
    }
  }
}

// MARK: - 统一详情（回答 / 文章 / 想法 / 问题）

struct UnifiedZhihuDetailView: View {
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
  @State private var related: [UnifiedPost] = []
  @State private var raw: ZhihuDetailItem?
  @State private var loadError: String?
  @State private var voteState = 0
  @State private var voteupCount = 0
  @State private var actionError: String?
  @State private var thread = CommentThreadModel()
  @State private var commentSort: UnifiedReplySort = .hot
  @State private var composerText = ""
  @State private var replyTarget: UnifiedComment?
  @State private var showingComposer = false
  @State private var collected = false
  @State private var showingFavorites = false
  @State private var topicRoute: UnifiedTopicRoute?
  @State private var authorRoute: UnifiedAuthorRoute?
  @State private var playingVideo: URL?
  /// 右上话题胶囊收藏态（本地关注话题，与话题页星标同仓）。
  @State private var topicCollected = false


  /// 右胶囊：真话题（问题详情 topics）优先；回答无话题时显示问题
  /// 标题、点进问题详情（不冒充话题）；文章/想法无话题无问题则不显示。
  private var rightCapsuleTitle: String? {
    if let topic = raw?.topics.first, !topic.isEmpty { return topic }
    if raw?.questionID != nil {
      let title = (detail ?? post).title
      return title?.isEmpty == false ? title : nil
    }
    return nil
  }

  var body: some View {
    UnifiedDetailScaffold(
      author: (detail ?? post).author, platformLabel: "知乎",
      rightTitle: rightCapsuleTitle, rightTopics: raw?.topics ?? [],
      onAuthor: { openAuthor() },
      onRight: { name in
        if raw?.topics.contains(name) == true {
          topicRoute = UnifiedTopicRoute(name: name, scope: .combined)
        } else if let questionID = raw?.questionID {
          // 问题标题不是话题：点进问题详情（相关回答在该页）。
          onOpenRelated(UnifiedPost(
            id: UnifiedPostID(platform: .zhihu, rawID: "question:\(questionID)"),
            author: (detail ?? post).author,
            title: (detail ?? post).title,
            body: RichText(plain: "")))
        }
      },
      topicRoute: $topicRoute, authorRoute: $authorRoute,
      actionError: $actionError, playingVideo: $playingVideo,
      load: { await load() }, menuPost: detail ?? post,
      // 话题胶囊补收藏（2026-12-23 用户）：仅真话题时显星钮，
      // 问题标题胶囊不冒充话题收藏；本地关注不回写知乎。
      rightCollected: (raw?.topics.first?.isEmpty == false)
        ? topicCollected : nil,
      onToggleRightCollect: {
        guard let topic = raw?.topics.first, !topic.isEmpty else { return }
        topicCollected = LocalTopicStore.shared.toggle(topic)
      },
      content: { _ in
      if let detail {
        if let title = detail.title, !title.isEmpty {
          Text(title).font(.title3.weight(.bold))
        }
        // 知乎重排版（2026-12-23 用户）：长文配图留在原位置，
        // 按图文块顺序渲染，图片在对应段落行下面；无块（旧
        // 快照/接口无图）回退全文 + 图片堆文末。
        if detail.bodyBlocks?.isEmpty != false {
          ForEach(Array(paragraphs(detail.body.plainText).enumerated()), id: \.offset) { _, paragraph in
            paragraphView(paragraph)
          }
          UnifiedMediaSection(media: detail.media, layout: .stack, maxCount: 99) {
            playingVideo = $0
          }
        } else {
          ForEach(Array((detail.bodyBlocks ?? []).enumerated()), id: \.offset) { _, block in
            switch block.kind {
            case .text:
              if let text = block.text, !text.isEmpty {
                paragraphView(text)
              }
            case .image:
              if let media = block.media {
                UnifiedMediaSection(
                  media: [media], layout: .stack, maxCount: 1,
                  onPlayVideo: { playingVideo = $0 },
                  viewerPool: detail.media)
              }
            }
          }
        }
        countsBar(detail)
        if !related.isEmpty {
          Text("全部回答").font(.headline).padding(.top, 8)
          ForEach(related) { item in
            UnifiedPostCard(
              post: item, onOpen: { onOpenRelated(item) },
              onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
              onMention: { authorRoute = .mention(platform: .zhihu, name: $0) })
          }
        }
        commentsSection.id("comments")
      } else if let loadError {
        ContentUnavailableView {
          Label("加载失败", systemImage: "exclamationmark.triangle")
        } description: {
          Text(loadError)
        } actions: {
          Button("重试") { Task { await load() } }
        }
        .padding(.top, 80)
      } else {
        // 先用列表卡片数据占位，详情到达后替换正文。
        UnifiedPostCard(post: post)
        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
      }
      },
      bottom: { proxy in
      UnifiedDetailBottomBar(
        commentCount: detail?.counts.comments ?? thread.comments.count,
        likeCount: voteupCount, liked: voteState == 1,
        commentEnabled: raw?.isLoggedIn == true,
        onComment: { replyTarget = nil; showingComposer = true },
        onLike: { Task { await setVote(voteState == 1 ? 0 : 1) } },
        onShowComments: { withAnimation { proxy.scrollTo("comments", anchor: .top) } },
        collected: collected,
        onCollect: {
          if raw?.isLoggedIn == true {
            showingFavorites = true
          } else {
            actionError = "登录知乎后可收藏"
          }
        })
      })
    .sheet(isPresented: $showingComposer) {
      UnifiedComposerSheet(
        placeholder: replyTarget.map { "回复 \($0.author.name)" } ?? "友善评论，理性发言",
        title: replyTarget == nil ? "写评论" : "回复",
        text: $composerText, isPresented: $showingComposer
      ) { await sendComment() }
    }
    .sheet(isPresented: $showingFavorites) {
      ZhihuFavoritesSheet(postID: post.id.rawID) { isCollected in
        collected = isCollected
        // 同步快照到「我的收藏」同列（真接口仍是收藏事实源）。
        LocalCollectionStore.set(detail ?? post, collected: isCollected)
      }
      .presentationDetents([.medium, .large])
    }
    .onChange(of: LocalTopicStore.shared.topics) { _, _ in
      // 话题页里改了收藏，退回详情星钮同步。
      if let topic = raw?.topics.first {
        topicCollected = LocalTopicStore.shared.isFollowing(topic)
      }
    }
  }

  private func openAuthor() {
    let author = (detail ?? post).author
    if !author.id.isEmpty, author.id != "0" {
      authorRoute = UnifiedAuthorRoute(platform: .zhihu, author: author)
    } else if !author.name.isEmpty, author.name != "知乎用户" {
      authorRoute = .mention(platform: .zhihu, name: author.name)
    } else {
      actionError = "该作者为匿名用户，没有可打开的主页"
    }
  }

  private func paragraphView(_ paragraph: String) -> some View {
    UnifiedRichTextView(
      parsing: paragraph,
      onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
      onMention: { authorRoute = .mention(platform: .zhihu, name: $0) })
      .font(UnifiedReadingStyle.font(
        family: readingFontFamily,
        size: UnifiedReadingStyle.bodyFontSize(level: readingFontSize)))
      .lineSpacing(UnifiedReadingStyle.lineSpacing(level: readingLineSpacing))
      .textSelection(.enabled)
  }

  private func paragraphs(_ text: String) -> [String] {
    text.components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }


  private func countsBar(_ detail: UnifiedPost) -> some View {
    UnifiedDetailCountsBar(items: [
      detail.counts.upvotes != nil
        ? DetailCountItem(
          id: "up", icon: voteState == 1 ? "arrowtriangle.up.fill" : "arrowtriangle.up",
          text: UnifiedPostCard.format(voteupCount),
          activeColor: voteState == 1 ? .accentColor : nil,
          action: { Task { await setVote(voteState == 1 ? 0 : 1) } })
        : nil,
      detail.counts.upvotes != nil
        ? DetailCountItem(
          id: "down",
          icon: voteState == -1 ? "arrowtriangle.down.fill" : "arrowtriangle.down",
          activeColor: voteState == -1 ? .accentColor : nil,
          action: { Task { await setVote(voteState == -1 ? 0 : -1) } })
        : nil,
      detail.counts.answers.map {
        DetailCountItem(
          id: "answers", icon: "text.bubble",
          text: UnifiedPostCard.format($0))
      },
      detail.counts.followers.map {
        DetailCountItem(
          id: "followers", icon: "person.2",
          text: UnifiedPostCard.format($0))
      },
    ].compactMap { $0 }) {
      // 元信息行统一（2026-12-23 用户定）：平台独有（赞同/反对等）
      // 放左，时间统一放右，与微博/X 同口径；原右槽「评论按热度」
      // 注脚去掉（评论排序在评论区自明）。
      if let date = detail.createdAt {
        Text(date, style: .relative)
      }
    }
  }

  // MARK: 评论区

  private var commentsSection: some View {
    UnifiedCommentsSection(
      thread: thread,
      isLoggedIn: raw?.isLoggedIn == true,
      authorID: (detail ?? post).author.id,
      onRetry: { Task { await loadComments(reset: true) } },
      onLoadMore: { Task { await loadComments(reset: false) } },
      onLike: { target in Task { await toggleCommentLike(target) } },
      onReply: { target in
        replyTarget = target
        showingComposer = true
      },
      loadChildren: { target, _ in
        // 知乎子评论接口一次全量，无游标分页。
        (try await ZhihuUnifiedAdapter().childComments(
          commentID: target.id.rawID), nil, false)
      },
      onAuthor: { target in
        if !target.author.id.isEmpty, target.author.id != "0" {
          authorRoute = UnifiedAuthorRoute(platform: .zhihu, author: target.author)
        } else {
          actionError = "该作者为匿名用户，没有可打开的主页"
        }
      },
      onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
      onMention: { authorRoute = .mention(platform: .zhihu, name: $0) },
      onSortChange: { newSort in
        let wasHot = commentSort == .hot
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
    do {
      let result = try await ZhihuUnifiedAdapter().detail(id: post.id.rawID)
      detail = result.post
      collected = result.post.viewerState.isCollected
      related = result.related
      raw = result.raw
      if let topic = result.raw.topics.first {
        topicCollected = LocalTopicStore.shared.isFollowing(topic)
      }
      voteState = result.post.viewerState.vote
      voteupCount = result.post.counts.upvotes ?? 0
      loadError = nil
      await loadComments(reset: true)
    } catch {
      loadError = error.localizedDescription
    }
  }

  private func loadComments(reset: Bool) async {
    await thread.load(reset: reset) { cursor in
      // 推荐流预取命中：评论首屏直接用预存的，零等待；
      // 命中即消费，重试走网络拿最新。
      if reset, cursor == nil, commentSort == .hot,
        let entry = CommentPrefetchCache.shared.take(postID: post.id)
      {
        return (entry.items, entry.nextCursor, entry.hasMore)
      }
      return try await ZhihuUnifiedAdapter().commentsPage(
        id: post.id.rawID, cursor: cursor, hot: commentSort == .hot)
    }
  }

  private func setVote(_ state: Int) async {
    guard raw?.isLoggedIn == true else {
      actionError = "请先登录"
      return
    }
    let previousState = voteState
    let previousCount = voteupCount
    voteState = state
    voteupCount += (state == 1 ? 1 : 0) - (previousState == 1 ? 1 : 0)
    do {
      if let count = try await ZhihuEntry.vote(id: post.id.rawID, state: state) {
        voteupCount = count
      }
    } catch {
      voteState = previousState
      voteupCount = previousCount
      actionError = error.localizedDescription
    }
  }

  private func toggleCommentLike(_ comment: UnifiedComment) async {
    guard raw?.isLoggedIn == true else {
      actionError = "请先登录"
      return
    }
    let liked = !comment.isLiked
    thread.update(comment.id) {
      $0.isLiked = liked
      $0.likeCount = max(0, ($0.likeCount ?? 0) + (liked ? 1 : -1))
    }
    do {
      try await ZhihuEntry.likeComment(commentID: comment.id.rawID, like: liked)
    } catch {
      thread.update(comment.id) {
        $0.isLiked = comment.isLiked
        $0.likeCount = comment.likeCount
      }
      actionError = error.localizedDescription
    }
  }

  private func sendComment() async -> Bool {
    let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return false }
    do {
      if let created = try await ZhihuEntry.postComment(
        id: post.id.rawID, text: text, replyToCommentID: replyTarget?.id.rawID)
      {
        let unified = ZhihuUnifiedAdapter.comment(from: created)
        if !thread.insertCreated(unified, replyTo: replyTarget) {
          thread.insertTop(unified)
        }
      }
      composerText = ""
      replyTarget = nil
      return true
    } catch {
      actionError = error.localizedDescription
      return false
    }
  }
}

/// 知乎收藏夹面板（第 7 步：收藏星接真接口）。
/// 点收藏夹行切换收藏/取消；可新建收藏夹（私密）。
struct ZhihuFavoritesSheet: View {
  let postID: String
  let onChange: (Bool) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var folders: [ZhihuFavoriteFolder] = []
  @State private var loaded = false
  @State private var error: String?
  @State private var newTitle = ""
  @State private var busyFolderID: String?

  var body: some View {
    NavigationStack {
      List {
        if let error {
          Text(error).font(.footnote).foregroundStyle(.secondary)
        }
        if loaded, folders.isEmpty, error == nil {
          Text("暂无收藏夹，在下方新建一个").font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(folders) { folder in
          Button { Task { await toggle(folder) } } label: {
            HStack(spacing: 12) {
              Image(systemName: folder.isFavorited ? "star.fill" : "star")
                .foregroundStyle(folder.isFavorited ? .orange : .secondary)
              VStack(alignment: .leading, spacing: 2) {
                Text(folder.title).foregroundStyle(.primary)
                Text("\(folder.itemCount) 条 · \(folder.isPublic ? "公开" : "私密")")
                  .font(.footnote).foregroundStyle(.secondary)
              }
              Spacer()
              if busyFolderID == folder.id { ProgressView() }
            }
          }
          .disabled(busyFolderID != nil)
        }
        Section("新建收藏夹") {
          HStack {
            TextField("名称", text: $newTitle)
            Button("创建") { Task { await create() } }
              .disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty)
          }
        }
      }
      .navigationTitle("收藏到")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
        }
      }
      .task { await reload() }
    }
  }

  private func reload() async {
    do {
      folders = try await ZhihuEntry.favoriteFolders(id: postID)
      error = nil
      onChange(folders.contains(where: \.isFavorited))
    } catch {
      self.error = error.localizedDescription
    }
    loaded = true
  }

  private func toggle(_ folder: ZhihuFavoriteFolder) async {
    busyFolderID = folder.id
    defer { busyFolderID = nil }
    do {
      try await ZhihuEntry.setFavorite(
        id: postID, folderID: folder.id, add: !folder.isFavorited)
      await reload()
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func create() async {
    do {
      try await ZhihuEntry.createFavoriteFolder(
        title: newTitle.trimmingCharacters(in: .whitespaces))
      newTitle = ""
      await reload()
    } catch {
      self.error = error.localizedDescription
    }
  }
}
