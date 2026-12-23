// 知乎统一页（统一架构第 2 步：知乎拆）。
//
// 首页推荐单流 / 搜索（热榜+发现精选+搜索）/ 详情 / 评论全部走
// 统一模型 + 统一卡片（贴吧 UI），知乎模块只提供内容接口 DTO。
// 消息页保持通知接口缺席占位；账号页仍用模块账号宿主（登录/收藏）。
import SwiftUI
import ZhihuModule

@MainActor
@Observable
final class ZhihuUnifiedModel {
  /// 路线 A 原生 TabView：每页签独立导航栈。
  var paths: [ShellTab: [UnifiedPost]] = [:]
  var scrollTokens: [ShellTab: Int] = [:]
  /// 首页双态已访问集合（包 B）：首次切到才建实例，之后保活显隐。
  var visitedHomeModes: Set<FeedMode> = [.recommend]

  func pathBinding(_ tab: ShellTab) -> Binding<[UnifiedPost]> {
    Binding(get: { self.paths[tab] ?? [] }, set: { self.paths[tab] = $0 })
  }

  func reselect(tab: ShellTab) {
    if (paths[tab] ?? []).isEmpty {
      scrollTokens[tab, default: 0] += 1
    } else {
      paths[tab] = []
    }
  }
}

/// 知乎每页签根（原生 TabView 的一个页签内容）。
struct ZhihuUnifiedTabView: View {
  let controller: ZhihuShellController
  let model: ZhihuUnifiedModel
  let tab: ShellTab
  /// 当前平台+页签是否激活（隐藏变体不报详情状态）。
  var isActive = true
  /// 首页双态（包 B）：推荐 = .home 面，关注 = .following moments 面。
  var feedMode: FeedMode = .recommend
  var onFeedModeChange: (FeedMode) -> Void = { _ in }

  var body: some View {
    NavigationStack(path: model.pathBinding(tab)) {
      Group {
        switch tab {
        case .home:
          FeedModePager(feedMode: feedMode, onModeChange: onFeedModeChange) { mode in
            if model.visitedHomeModes.contains(mode) || mode == feedMode {
              ZhihuFeedListView(
                surface: mode == .recommend ? .home : .following,
                scrollToken: model.scrollTokens[.home] ?? 0,
                isActive: mode == feedMode
              ) { post in model.paths[.home, default: []].appendPush(post) }
            } else {
              Color.clear
            }
          }
          .onAppear { model.visitedHomeModes.insert(feedMode) }
          .onChange(of: feedMode) { _, mode in
            model.visitedHomeModes.insert(mode)
          }
        case .following:
          ContentUnavailableView {
            Label("消息", systemImage: "bell.slash")
          } description: {
            Text("知乎暂无通知接口，关注的人的新动态暂时无法在这里显示。")
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.top, 52)
        case .search:
          // 搜索统一走 UnifiedSearchView，此分支不可达（2026-12-23 删单平台搜索）。
          Color.clear
        case .mine:
          CachedHostedViewController(make: { ZhihuEntry.makeAccountViewController() })
            .padding(.top, 52)
        }
      }
      .background(Color(.systemBackground))
      .toolbar(.hidden, for: .navigationBar)
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedZhihuDetailView(post: post) { related in
          model.paths[tab, default: []].appendPush(related)
        }
        .toolbar(.hidden, for: .tabBar)
        .id(post.pushID ?? post.id.key)
      }
    }
    .onAppear {
      if isActive {
        controller.onDetailVisibilityChanged?(!(model.paths[tab] ?? []).isEmpty)
      }
    }
    .onChange(of: model.paths[tab] ?? []) { _, path in
      if isActive { controller.onDetailVisibilityChanged?(!path.isEmpty) }
    }
    .onChange(of: isActive) { _, active in
      if active {
        controller.onDetailVisibilityChanged?(!(model.paths[tab] ?? []).isEmpty)
      }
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
      fetch: { cursor in
        UnifiedFeedFetchResult(
          page: try await adapter.feedPage(surface: surface, cursor: cursor))
      }))
  }

  var body: some View {
    ScrollViewReader { proxy in
      UnifiedFeedListView(
        model: model, topID: "zhihu-feed-top", topPadding: topPadding,
        errorTitle: "知乎加载失败", emptyIcon: "questionmark.bubble",
        emptyDescription: surface == .following
          ? "关注的人暂无新动态，下拉刷新试试（关注流需登录知乎）"
          : "下拉刷新试试",
        ranked: surface == .hot, onOpen: onOpen) {
        EmptyView()
      } errorAccessory: {
        if ZhihuEntry.pendingVerificationURL != nil {
          Button("去验证") { showingVerification = true }
            .font(.footnote.weight(.semibold))
        }
      }
      .onChange(of: scrollToken) { _, _ in
        guard isActive else { return }
        withAnimation { proxy.scrollTo("zhihu-feed-top", anchor: .top) }
        if surface == .home || surface == .following {
          Task { await model.refresh() }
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
}

// MARK: - 统一详情（回答 / 文章 / 想法 / 问题）

struct UnifiedZhihuDetailView: View {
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
  @State private var composerText = ""
  @State private var replyTarget: UnifiedComment?
  @State private var showingComposer = false
  @State private var collected = false
  @State private var showingFavorites = false
  @State private var topicRoute: UnifiedTopicRoute?
  @State private var authorRoute: UnifiedAuthorRoute?
  @Environment(\.dismiss) private var dismiss

  private var fontSize: Double { ZhihuEntry.settingsSnapshot().fontSize }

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
    ScrollViewReader { proxy in
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if let detail {
          if let title = detail.title, !title.isEmpty {
            Text(title).font(.title3.weight(.bold))
          }
          ForEach(Array(paragraphs(detail.body.plainText).enumerated()), id: \.offset) { _, paragraph in
            UnifiedRichTextView(
              parsing: paragraph,
              onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
              onMention: { authorRoute = .mention(platform: .zhihu, name: $0) })
              .font(.system(size: fontSize))
              .lineSpacing(6)
              .textSelection(.enabled)
          }
          ForEach(detail.media) { media in
            CachedRemoteImage(url: media.displayURL) { image in
              image.resizable().scaledToFit()
            } placeholder: {
              Color(.tertiarySystemFill).aspectRatio(16.0 / 9.0, contentMode: .fit)
            }
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12))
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
      }
      .padding(.horizontal, 16)
      .padding(.top, 12)
      .padding(.bottom, 40)
    }
    .background(Color(.systemBackground))
    .unifiedDetailTopBar(
      author: (detail ?? post).author, platformLabel: "知乎",
      rightTitle: rightCapsuleTitle,
      rightTopics: raw?.topics ?? [],
      onBack: { if let onClose { onClose() } else { dismiss() } },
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
        })
    .safeAreaInset(edge: .bottom) {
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
    }
    }
    .task { await load() }
    .navigationDestination(item: $topicRoute) { route in
      UnifiedTopicDestinationView(route: route)
    }
    .navigationDestination(item: $authorRoute) { route in
      UnifiedAuthorDestinationView(route: route)
    }
    .alert("操作失败", isPresented: Binding(
      get: { actionError != nil }, set: { if !$0 { actionError = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: {
      Text(actionError ?? "")
    }
    .sheet(isPresented: $showingComposer) {
      NavigationStack {
        Form {
          TextField(
            replyTarget.map { "回复 \($0.author.name)" } ?? "友善评论，理性发言",
            text: $composerText, axis: .vertical)
            .lineLimit(6...12)
        }
        .navigationTitle(replyTarget == nil ? "写评论" : "回复")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { showingComposer = false }
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("发送") { Task { await sendComment() } }
              .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
    .sheet(isPresented: $showingFavorites) {
      ZhihuFavoritesSheet(postID: post.id.rawID) { isCollected in
        collected = isCollected
      }
      .presentationDetents([.medium, .large])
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

  private func paragraphs(_ text: String) -> [String] {
    text.components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }


  private func countsBar(_ detail: UnifiedPost) -> some View {
    HStack(spacing: 20) {
      if detail.counts.upvotes != nil {
        Button {
          Task { await setVote(voteState == 1 ? 0 : 1) }
        } label: {
          Label(
            UnifiedPostCard.format(voteupCount),
            systemImage: voteState == 1 ? "arrowtriangle.up.fill" : "arrowtriangle.up")
        }
        .foregroundStyle(voteState == 1 ? Color.accentColor : .primary)
        Button {
          Task { await setVote(voteState == -1 ? 0 : -1) }
        } label: {
          Image(systemName: voteState == -1 ? "arrowtriangle.down.fill" : "arrowtriangle.down")
        }
        .foregroundStyle(voteState == -1 ? Color.accentColor : .primary)
      }
      if let answers = detail.counts.answers {
        Label(UnifiedPostCard.format(answers), systemImage: "text.bubble")
      }
      if let followers = detail.counts.followers {
        Label(UnifiedPostCard.format(followers), systemImage: "person.2")
      }
      Spacer()
      Text("评论按热度").font(.caption)
    }
    .font(.subheadline)
    .foregroundStyle(.secondary)
    .padding(.vertical, 4)
  }

  // MARK: 评论区

  private var commentsSection: some View {
    UnifiedCommentsSection(
      thread: thread,
      isLoggedIn: raw?.isLoggedIn == true,
      onRetry: { Task { await loadComments(reset: true) } },
      onLoadMore: { Task { await loadComments(reset: false) } },
      onLike: { target in Task { await toggleCommentLike(target) } },
      onReply: { target in
        replyTarget = target
        showingComposer = true
      },
      onExpand: { target in Task { await expandChildren(target) } },
      onAuthor: { target in
        if !target.author.id.isEmpty, target.author.id != "0" {
          authorRoute = UnifiedAuthorRoute(platform: .zhihu, author: target.author)
        } else {
          actionError = "该作者为匿名用户，没有可打开的主页"
        }
      },
      onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
      onMention: { authorRoute = .mention(platform: .zhihu, name: $0) }
    ) {
      EmptyView()
    }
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
      try await ZhihuUnifiedAdapter().commentsPage(
        id: post.id.rawID, cursor: cursor)
    }
  }

  private func expandChildren(_ comment: UnifiedComment) async {
    do {
      try await thread.expand(comment) {
        try await ZhihuUnifiedAdapter().childComments(
          commentID: comment.id.rawID)
      }
    } catch {
      actionError = error.localizedDescription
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

  private func sendComment() async {
    let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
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
      showingComposer = false
    } catch {
      actionError = error.localizedDescription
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
