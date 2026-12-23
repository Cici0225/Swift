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

@MainActor
@Observable
final class WeiboUnifiedModel {
  /// 路线 A 原生 TabView：每页签独立导航栈；登录/发布 sheet
  /// 由壳层统一呈现（避免多页签根重复呈现）。
  var paths: [ShellTab: [UnifiedPost]] = [:]
  var scrollTokens: [ShellTab: Int] = [:]
  /// 首页双态已访问集合（包 C）：首次切到才建实例，之后保活显隐
  /// （与知乎/X 双态同构；包 B 微博单实例+标注的做法退役）。
  var visitedHomeModes: Set<FeedMode> = [.recommend]
  var showingLogin = false
  var showingCompose = false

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

  /// 右上 + 发微博：壳层经此唤起（未登录改登录）。
  func requestCompose() {
    if WeiboEntry.isWeiboLoggedIn {
      showingCompose = true
    } else {
      showingLogin = true
    }
  }
}

/// 微博每页签根（原生 TabView 的一个页签内容）。
struct WeiboUnifiedTabView: View {
  let controller: WeiboShellController
  let model: WeiboUnifiedModel
  let tab: ShellTab
  /// 当前平台+页签是否激活（隐藏变体不报详情状态）。
  var isActive = true
  /// 首页双态（包 B/C）：关注 = friendstimeline 真流；推荐 =
  /// hottimeline 热门/发现降级流（页内标注来源）。
  var feedMode: FeedMode = .recommend
  var onFeedModeChange: (FeedMode) -> Void = { _ in }

  var body: some View {
    NavigationStack(path: model.pathBinding(tab)) {
      Group {
        switch tab {
        case .home:
          FeedModePager(feedMode: feedMode, onModeChange: onFeedModeChange) { mode in
            if model.visitedHomeModes.contains(mode) || mode == feedMode {
              WeiboFeedListView(
                mode: mode,
                scrollToken: model.scrollTokens[.home] ?? 0,
                isActive: mode == feedMode
              ) { post in
                model.paths[.home, default: []].appendPush(post)
              }
            } else {
              Color.clear
            }
          }
          .onAppear { model.visitedHomeModes.insert(feedMode) }
          .onChange(of: feedMode) { _, mode in
            model.visitedHomeModes.insert(mode)
          }
        case .following:
          WeiboNoticesView(onLogin: { model.showingLogin = true }) { post in
            model.paths[.following, default: []].appendPush(post)
          }
        case .search:
          // 搜索统一走 UnifiedSearchView，此分支不可达（2026-12-23 删单平台搜索）。
          Color.clear
        case .mine:
          if WeiboEntry.isWeiboLoggedIn {
            CachedHostedViewController(make: { WeiboEntry.makeAccountsViewController() })
              .padding(.top, 52)
          } else {
            ContentUnavailableView {
              Label("未登录微博", systemImage: "person.crop.circle.badge.questionmark")
            } description: {
              Text("登录后可看关注流与消息。")
            } actions: {
              Button("登录微博") { model.showingLogin = true }
                .buttonStyle(.glassProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 52)
          }
        }
      }
      .background(Color(.systemBackground))
      .toolbar(.hidden, for: .navigationBar)
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedWeiboDetailView(post: post) { related in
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
      WeiboEntry.refreshUnread()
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
      fetch: { cursor in
        UnifiedFeedFetchResult(page: mode == .recommend
          ? try await adapter.recommendPage(cursor: cursor)
          : try await adapter.homePage(cursor: cursor))
      }))
  }

  var body: some View {
    ScrollViewReader { proxy in
      UnifiedFeedListView(
        model: model, topID: "weibo-feed-top",
        errorTitle: "微博加载失败", emptyIcon: "eye", onOpen: onOpen,
        onRefreshExtra: { WeiboEntry.refreshUnread() })
      .onChange(of: scrollToken) { _, _ in
        guard isActive else { return }
        withAnimation { proxy.scrollTo("weibo-feed-top", anchor: .top) }
        Task {
          await model.refresh()
          WeiboEntry.refreshUnread()
        }
      }
    }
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
              HStack(spacing: 8) {
                Text("消息加载失败：\(error)").font(.footnote).lineLimit(2)
                Spacer()
                Button("重试") { Task { await load(reset: true) } }
                  .font(.footnote.weight(.semibold))
              }
              .padding(12)
              .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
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
      CachedRemoteImage(url: notice.actor?.avatarURL) { image in
        image.resizable().scaledToFill()
      } placeholder: {
        Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
      }
      .frame(width: 36, height: 36)
      .clipShape(Circle())
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(notice.actor?.name ?? "")
            .font(.subheadline.weight(.semibold)).lineLimit(1)
          if let date = notice.createdAt {
            Text(date, style: .relative).font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          Text(kind.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.orange.opacity(0.14), in: Capsule())
            .foregroundStyle(.orange)
        }
        Text(notice.summary)
          .font(.subheadline)
          .foregroundStyle(.primary.opacity(0.88))
          .lineLimit(3)
          .multilineTextAlignment(.leading)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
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
  let post: UnifiedPost
  var onClose: (() -> Void)?
  let onOpenRelated: (UnifiedPost) -> Void

  @State private var detail: UnifiedPost?
  @State private var loadError: String?
  @State private var liked = false
  @State private var likeCount = 0
  @State private var actionError: String?
  @State private var thread = CommentThreadModel()
  @State private var hotOrder = true
  @State private var playingVideo: URL?
  @State private var topicRoute: UnifiedTopicRoute?
  @State private var authorRoute: UnifiedAuthorRoute?
  @State private var composerText = ""
  @State private var replyTarget: UnifiedComment?
  @State private var showingComposer = false
  @State private var sendingComment = false
  @State private var postedCommentDelta = 0
  @State private var localCollected = false
  @Environment(\.dismiss) private var dismiss

  private var shown: UnifiedPost { detail ?? post }

  var body: some View {
    ScrollViewReader { proxy in
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if !shown.body.isEmpty {
          UnifiedRichTextView(
            rich: shown.body,
            onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
            onMention: {
              authorRoute = .mention(platform: .weibo, name: $0, owner: shown.routeOwner)
            })
            .font(.body)
            .lineSpacing(5)
            .textSelection(.enabled)
        }
        mediaSection(shown.media)
        if let quoted = shown.quoted?.post {
          quotedSection(quoted)
        }
        countsBar(shown)
        if detail == nil, loadError == nil {
          ProgressView().frame(maxWidth: .infinity).padding(.vertical, 16)
        }
        if let loadError {
          HStack(spacing: 8) {
            Text("详情加载失败：\(loadError)").font(.footnote).lineLimit(2)
            Spacer()
            Button("重试") { Task { await load() } }
              .font(.footnote.weight(.semibold))
          }
          .padding(12)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        commentsSection.id("comments")
      }
      .padding(.horizontal, 16)
      .padding(.top, 12)
      .padding(.bottom, 40)
    }
    .background(Color(.systemBackground))
    .unifiedDetailTopBar(
      author: shown.author, platformLabel: "微博",
      rightTitle: shown.topics.first,
      rightTopics: shown.topics,
      onBack: { if let onClose { onClose() } else { dismiss() } },
      onAuthor: { authorRoute = UnifiedAuthorRoute(post: shown) },
      onRight: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) })
    .safeAreaInset(edge: .bottom) {
      VStack(spacing: 2) {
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
    }
    }
    .task { await load() }
    .onAppear { localCollected = LocalCollectionStore.isCollected(post) }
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
            replyTarget.map { "回复 @\($0.author.name)" } ?? "写评论…",
            text: $composerText, axis: .vertical)
            .lineLimit(6...12)
        }
        .navigationTitle(replyTarget == nil ? "写评论" : "回复评论")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { showingComposer = false }
              .disabled(sendingComment)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button(sendingComment ? "发送中…" : "发送") {
              Task { await sendComment() }
            }
            .disabled(
              sendingComment
                || composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
    .fullScreenCover(item: Binding(
      get: { playingVideo.map { IdentifiedURL(url: $0) } },
      set: { playingVideo = $0?.url }
    )) { item in
      VideoPlayer(player: AVPlayer(url: item.url))
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
          Button("关闭") { playingVideo = nil }
            .padding()
            .buttonStyle(.glass)
        }
    }
  }

  private struct IdentifiedURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
  }


  @ViewBuilder
  private func mediaSection(_ media: [UnifiedMedia]) -> some View {
    let shownMedia = Array(media.prefix(9))
    if shownMedia.count == 1 {
      mediaItem(shownMedia[0], aspect: shownMedia[0].aspectRatio ?? 16.0 / 9.0)
    } else if !shownMedia.isEmpty {
      let columns = shownMedia.count == 2 || shownMedia.count == 4 ? 2 : 3
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns),
        spacing: 4
      ) {
        ForEach(Array(shownMedia.enumerated()), id: \.offset) { _, item in
          mediaItem(item, aspect: 1)
        }
      }
    }
  }

  private func mediaItem(_ media: UnifiedMedia, aspect: Double) -> some View {
    Color.clear
      .aspectRatio(min(max(aspect, 0.5), 2.0), contentMode: .fit)
      .frame(maxWidth: .infinity)
      .overlay {
        CachedRemoteImage(url: media.displayURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Color(.tertiarySystemFill)
        }
        if media.kind == .video {
          Image(systemName: "play.circle.fill")
            .font(.largeTitle).foregroundStyle(.white.opacity(0.92))
            .shadow(radius: 4)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .clipped()
      .contentShape(Rectangle())
      .onTapGesture {
        if media.kind == .video { playingVideo = media.url }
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
        mediaSection(quoted.media)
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
    HStack(spacing: 22) {
      if let value = post.counts.reposts {
        Label(UnifiedPostCard.format(value), systemImage: "arrow.2.squarepath")
      }
      if let date = post.createdAt {
        Text(date, style: .relative)
      }
      Spacer()
    }
    .font(.subheadline)
    .foregroundStyle(.secondary)
    .padding(.vertical, 4)
  }

  // MARK: 评论区

  private var commentsSection: some View {
    UnifiedCommentsSection(
      thread: thread,
      isLoggedIn: WeiboEntry.isWeiboLoggedIn,
      onRetry: { Task { await loadComments(reset: true) } },
      onLoadMore: { Task { await loadComments(reset: false) } },
      onLike: { target in Task { await toggleCommentLike(target) } },
      onReply: { target in
        replyTarget = target
        showingComposer = true
      },
      onExpand: { target in Task { await expandChildren(target) } },
      onAuthor: { target in
        authorRoute = UnifiedAuthorRoute(
          platform: .weibo, author: target.author, owner: shown.routeOwner)
      },
      onTopic: { topicRoute = UnifiedTopicRoute(name: $0, scope: .combined) },
      onMention: {
        authorRoute = .mention(platform: .weibo, name: $0, owner: shown.routeOwner)
      }
    ) {
      Picker("排序", selection: $hotOrder) {
        Text("按热度").tag(true)
        Text("按时间").tag(false)
      }
      .pickerStyle(.segmented)
      .frame(width: 160)
    }
    .onChange(of: hotOrder) { _, _ in
      Task { await loadComments(reset: true) }
    }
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
      let page = try await WeiboUnifiedAdapter().commentsPage(
        statusID: post.id.rawID, authorID: shown.author.id,
        cursor: cursor, hot: hotOrder)
      return (page.items, page.nextCursor, page.hasMore)
    }
  }

  private func expandChildren(_ comment: UnifiedComment) async {
    do {
      try await thread.expand(comment) {
        try await WeiboUnifiedAdapter().commentRepliesPage(
          commentID: comment.id.rawID, authorID: shown.author.id,
          cursor: nil
        ).items
      }
    } catch {
      actionError = error.localizedDescription
    }
  }

  /// 发评论 / 回复（用户点击发送触发；失败如实报错且保留输入）。
  private func sendComment() async {
    let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !sendingComment else { return }
    guard WeiboEntry.isWeiboLoggedIn else {
      actionError = "登录微博后可评论"
      return
    }
    sendingComment = true
    defer { sendingComment = false }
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
      showingComposer = false
    } catch {
      actionError = error.localizedDescription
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
