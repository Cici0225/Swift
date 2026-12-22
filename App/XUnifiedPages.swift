// X 统一页（统一架构第 7 步：X 拆）。
//
// 首页关注时间线 / 详情（祖先链+引用帖+回复串）/ 作者主页全部走
// 统一模型 + 统一卡片 + 统一详情控件；模块只提供内容接口 DTO 与
// 登录/账号宿主，原生 UI 退出 X 用户路径（文件保留待收尾）。
// 接口实况：时间线只有 HomeLatestTimeline（关注），无「为你」；
// 通知/私信/关注话题/收藏无接口，关注页如实占位，不借微博会话。
// 敏感媒体接统一设置全局开关 + 逐条点显（卡片与详情同语义）。
// 用户纯看不发言：阅读优先，回复/引用入口不做（点赞/转发保留）。
import AVKit
import SwiftUI
import WeiboModule

@MainActor
@Observable
final class XUnifiedModel {
  /// 每页签独立导航栈；登录/发帖 sheet 由壳层统一呈现。
  var paths: [ShellTab: [UnifiedPost]] = [:]
  var scrollTokens: [ShellTab: Int] = [:]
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

  /// 右上 + 发帖子：壳层经此唤起（未登录改登录直达官方网页）。
  func requestCompose() {
    if WeiboEntry.isXLoggedIn {
      showingCompose = true
    } else {
      showingLogin = true
    }
  }
}

/// X 每页签根（原生 TabView 的一个页签内容）。
/// 首页=关注时间线；我的=账号管理（未登录直达登录）；关注/搜索
/// 强制统合不走这里，仅为保活结构完整保留占位分支。
struct XUnifiedTabView: View {
  let model: XUnifiedModel
  let tab: ShellTab
  var isActive = true
  var onDetailVisibilityChanged: (Bool) -> Void = { _ in }

  var body: some View {
    NavigationStack(path: model.pathBinding(tab)) {
      Group {
        switch tab {
        case .home:
          XFeedListView(scrollToken: model.scrollTokens[.home] ?? 0) { post in
            model.paths[.home, default: []].append(post)
          }
        case .mine:
          if WeiboEntry.isXLoggedIn {
            CachedHostedViewController(make: { WeiboEntry.makeAccountsViewController() })
              .padding(.top, 52)
          } else {
            ContentUnavailableView {
              Label("未登录 X", systemImage: "person.crop.circle.badge.questionmark")
            } description: {
              Text("登录后可看关注时间线。X 需梯子，聚合流不含 X。")
            } actions: {
              Button("登录 X") { model.showingLogin = true }
                .buttonStyle(.glassProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 52)
          }
        case .following, .search:
          ContentUnavailableView(
            "已统合", systemImage: "square.stack.3d.up",
            description: Text("关注与搜索在底栏对应页签统一查看。"))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .background(Color(.systemBackground))
      .toolbar(.hidden, for: .navigationBar)
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedXDetailView(post: post) { related in
          model.paths[tab, default: []].append(related)
        }
        .toolbar(.hidden, for: .tabBar)
      }
    }
    .onAppear {
      if isActive {
        onDetailVisibilityChanged(!(model.paths[tab] ?? []).isEmpty)
      }
    }
    .onChange(of: model.paths[tab] ?? []) { _, path in
      if isActive { onDetailVisibilityChanged(!path.isEmpty) }
    }
    .onChange(of: isActive) { _, active in
      if active {
        onDetailVisibilityChanged(!(model.paths[tab] ?? []).isEmpty)
      }
    }
  }
}

// MARK: - 首页关注时间线

@MainActor
@Observable
final class XFeedModel {
  private(set) var items: [UnifiedPost] = []
  private(set) var error: String?
  private(set) var isLoading = false
  private(set) var hasLoaded = false
  private(set) var hasMore = true
  private var cursor: String?
  private let adapter = XUnifiedAdapter()
  /// 正在展示启动缓存、尚未网络刷新：滑到底先 refresh 而非拿空 cursor 续拉。
  private var isShowingCache = false

  func loadIfNeeded() async {
    guard !hasLoaded else { return }
    // 缓存优先（默认）：先展示上次顶部，不自动刷新；双击 tab/下拉/滑到底才刷。
    if let cached = FeedCache.cachedIfCacheFirst("x.home") {
      items = cached
      hasLoaded = true
      isShowingCache = true
      return
    }
    await refresh()
  }

  func refresh() async {
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false; hasLoaded = true }
    do {
      let page = try await adapter.page(cursor: nil)
      items = page.items
      cursor = page.nextCursor
      hasMore = page.hasMore
      error = nil
      isShowingCache = false
      FeedCache.save("x.home", items)
    } catch {
      self.error = error.localizedDescription
    }
  }

  func loadMore() async {
    guard !isLoading, hasMore, hasLoaded else { return }
    // 缓存态没有有效 cursor，滑到底转为刷新拿最新首屏（之后可正常分页）。
    if isShowingCache { await refresh(); return }
    isLoading = true
    defer { isLoading = false }
    do {
      let page = try await adapter.page(cursor: cursor)
      var seen = Set(items.map(\.id.key))
      items += page.items.filter { seen.insert($0.id.key).inserted }
      cursor = page.nextCursor
      hasMore = page.hasMore
      error = nil
    } catch {
      self.error = error.localizedDescription
      hasMore = false
    }
  }
}

struct XFeedListView: View {
  var scrollToken = 0
  let onOpen: (UnifiedPost) -> Void
  @State private var model = XFeedModel()

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 12) {
          Color.clear.frame(height: 0).id("x-feed-top")
          HStack {
            Text("关注").font(.headline)
            Text("HomeLatestTimeline · 无「为你」接口")
              .font(.caption).foregroundStyle(.secondary)
            Spacer()
          }
          if let error = model.error {
            HStack(spacing: 8) {
              Image(systemName: "exclamationmark.triangle")
              Text("X 加载失败：\(error)").font(.footnote).lineLimit(2)
              Spacer()
              Button("重试") { Task { await model.refresh() } }
                .font(.footnote.weight(.semibold))
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
          }
          ForEach(model.items) { item in
            Button { onOpen(item) } label: { UnifiedPostCard(post: item) }
              .buttonStyle(.plain)
              .onAppear {
                if item.id.key == model.items.last?.id.key {
                  Task { await model.loadMore() }
                }
              }
          }
          if model.isLoading {
            ProgressView().padding(.vertical, 16)
          } else if model.hasLoaded, model.items.isEmpty, model.error == nil {
            ContentUnavailableView(
              "暂无内容", systemImage: "xmark",
              description: Text("下拉刷新试试（X 需梯子）"))
              .padding(.top, 40)
          } else if model.hasLoaded, !model.hasMore, !model.items.isEmpty {
            Text("没有更多了").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
          }
        }
        .padding(.horizontal, 16)
        .padding(.top, 64)
        .padding(.bottom, 96)
      }
      .refreshable { await model.refresh() }
      .task { await model.loadIfNeeded() }
      .onChange(of: scrollToken) { _, _ in
        // 双击首页 tab：滚顶 + 刷新（缓存优先时这也是手动刷新入口之一）。
        withAnimation { proxy.scrollTo("x-feed-top", anchor: .top) }
        Task { await model.refresh() }
      }
    }
  }
}

// MARK: - 详情（祖先链 + 焦点帖 + 回复串）

struct UnifiedXDetailView: View {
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
  @State private var showingAuthorPosts = false
  @AppStorage(UnifiedSettings.showSensitiveMediaKey)
  private var showSensitiveMedia = false
  @State private var revealedSensitive = false
  @Environment(\.dismiss) private var dismiss

  private var shown: UnifiedPost { detail ?? post }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          if !ancestors.isEmpty {
            Text("回复链").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(ancestors) { ancestor in
              Button { onOpenRelated(ancestor) } label: {
                UnifiedPostCard(post: ancestor)
              }
              .buttonStyle(.plain)
            }
            Divider()
          }
          if let action = shown.actionText, !action.isEmpty {
            Text(action).font(.caption).foregroundStyle(.secondary)
          }
          if !shown.body.isEmpty {
            Text(shown.body.plainText)
              .font(.body)
              .lineSpacing(5)
              .textSelection(.enabled)
          }
          mediaSection(shown.media)
          if let quoted = shown.quoted?.post {
            Button { onOpenRelated(quoted) } label: {
              UnifiedPostCard(post: quoted)
                .overlay(
                  RoundedRectangle(cornerRadius: 16)
                    .stroke(Color(.separator), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
          }
          // 正文下独有区：转发（X 独有动作）+ 计数。
          HStack(spacing: 18) {
            Button { Task { await toggleRepost() } } label: {
              HStack(spacing: 5) {
                Image(systemName: "arrow.2.squarepath")
                Text(UnifiedPostCard.format(repostCount))
              }
              .foregroundStyle(reposted ? .green : .secondary)
            }
            .accessibilityLabel("转发")
            HStack(spacing: 5) {
              Image(systemName: "bubble.right")
              Text(UnifiedPostCard.format(shown.counts.comments ?? replies.count))
            }
            .foregroundStyle(.secondary)
            if let date = shown.createdAt {
              Text(date, style: .relative).foregroundStyle(.secondary)
            }
            Spacer()
          }
          .font(.subheadline.weight(.semibold))
          if !loaded, loadError == nil {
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
          repliesSection.id("replies")
        }
        .padding(.horizontal, 16)
        .padding(.top, 64)
        .padding(.bottom, 40)
      }
      .background(Color(.systemBackground))
      .toolbar(.hidden, for: .navigationBar)
      .overlay(alignment: .top) {
        UnifiedDetailTopBar(
          author: shown.author, platformLabel: "X",
          rightTitle: shown.topics.first,
          rightTopics: shown.topics,
          onBack: { if let onClose { onClose() } else { dismiss() } },
          onAuthor: {
            if shown.author.id.isEmpty {
              actionError = "作者主页接口缺少作者 id"
            } else {
              showingAuthorPosts = true
            }
          },
          onRight: { openUnifiedSearch($0) })
      }
      .safeAreaInset(edge: .bottom) {
        UnifiedDetailBottomBar(
          commentCount: shown.counts.comments ?? replies.count,
          likeCount: likeCount, liked: liked,
          onComment: {},
          onLike: { Task { await toggleLike() } },
          onShowComments: { withAnimation { proxy.scrollTo("replies", anchor: .top) } })
      }
    }
    .task { await load() }
    .alert("操作失败", isPresented: Binding(
      get: { actionError != nil }, set: { if !$0 { actionError = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: {
      Text(actionError ?? "")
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
    .sheet(isPresented: $showingAuthorPosts) {
      NavigationStack {
        XAuthorPostsView(author: shown.author, owner: shown.routeOwner) { related in
          showingAuthorPosts = false
          onOpenRelated(related)
        }
        .navigationTitle(shown.author.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("关闭") { showingAuthorPosts = false }
          }
        }
      }
    }
  }

  private struct IdentifiedURL: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
  }

  private var repliesSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Divider()
      Text("回复").font(.headline)
      if loaded, replies.isEmpty, loadError == nil {
        Text("暂无回复").font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(replies) { reply in
        Button { onOpenRelated(reply) } label: { UnifiedPostCard(post: reply) }
          .buttonStyle(.plain)
          .onAppear {
            if reply.id.key == replies.last?.id.key {
              Task { await loadMoreReplies() }
            }
          }
      }
      if repliesHasMore {
        ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
      }
    }
  }

  @ViewBuilder
  private func mediaSection(_ media: [UnifiedMedia]) -> some View {
    if !media.isEmpty {
      let masked = media.contains(where: \.isSensitive)
        && !showSensitiveMedia && !revealedSensitive
      if masked {
        Button { revealedSensitive = true } label: {
          VStack(spacing: 8) {
            Image(systemName: "eye.slash").font(.title3)
            Text("媒体已隐藏").font(.subheadline.weight(.semibold))
            Text("平台将此媒体标记为敏感内容，默认不加载图片或视频。点按显示此条媒体，或在统一设置开启全局显示。")
              .font(.footnote).foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 28)
          .padding(.horizontal, 16)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
      } else {
        VStack(spacing: 10) {
          ForEach(media) { item in
            Button {
              if item.kind == .video { playingVideo = item.url }
            } label: {
              AsyncImage(url: item.displayURL) { image in
                image.resizable().scaledToFit()
              } placeholder: {
                Color(.secondarySystemBackground)
                  .aspectRatio(item.aspectRatio ?? 4 / 3, contentMode: .fit)
                  .overlay { ProgressView() }
              }
              .frame(maxWidth: .infinity)
              .clipShape(RoundedRectangle(cornerRadius: 12))
              .overlay(alignment: .center) {
                if item.kind == .video {
                  Image(systemName: "play.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(radius: 4)
                }
              }
            }
            .buttonStyle(.plain)
            .disabled(item.kind != .video)
          }
        }
      }
    }
  }

  private func load() async {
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

// MARK: - 作者主页（UserTweets）

struct XAuthorPostsView: View {
  let author: UnifiedAuthor
  let owner: String
  let onOpen: (UnifiedPost) -> Void
  @State private var items: [UnifiedPost] = []
  @State private var cursor: String?
  @State private var hasMore = true
  @State private var loaded = false
  @State private var error: String?

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 12) {
        HStack(spacing: 12) {
          AsyncImage(url: author.avatarURL) { image in
            image.resizable().scaledToFill()
          } placeholder: {
            Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
          }
          .frame(width: 52, height: 52)
          .clipShape(Circle())
          VStack(alignment: .leading, spacing: 2) {
            Text(author.name).font(.headline)
            if let handle = author.handle {
              Text(handle).font(.subheadline).foregroundStyle(.secondary)
            }
          }
          Spacer()
        }
        if let error {
          HStack(spacing: 8) {
            Text("主页加载失败：\(error)").font(.footnote).lineLimit(2)
            Spacer()
            Button("重试") { Task { await load(reset: true) } }
              .font(.footnote.weight(.semibold))
          }
          .padding(12)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        ForEach(items) { item in
          Button { onOpen(item) } label: { UnifiedPostCard(post: item) }
            .buttonStyle(.plain)
            .onAppear {
              if item.id.key == items.last?.id.key {
                Task { await load(reset: false) }
              }
            }
        }
        if !loaded {
          ProgressView().padding(.vertical, 16)
        } else if items.isEmpty, error == nil {
          ContentUnavailableView("暂无帖子", systemImage: "xmark")
            .padding(.top, 32)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
    }
    .refreshable { await load(reset: true) }
    .task { await load(reset: true) }
  }

  private func load(reset: Bool) async {
    if reset {
      cursor = nil
      hasMore = true
    }
    guard hasMore else { return }
    do {
      let page = try await XUnifiedAdapter().authorPostsPage(
        authorID: author.id, owner: owner, cursor: cursor)
      if reset {
        items = page.items
      } else {
        var seen = Set(items.map(\.id.key))
        items += page.items.filter { seen.insert($0.id.key).inserted }
      }
      cursor = page.nextCursor
      hasMore = page.hasMore
      error = nil
    } catch {
      self.error = error.localizedDescription
      hasMore = false
    }
    loaded = true
  }
}

// MARK: - 发帖（右上 +，纯看不发言入口接现有接口）

struct XComposeView: View {
  @Environment(\.dismiss) private var dismiss
  @State private var text = ""
  @State private var sending = false
  @State private var error: String?

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 12) {
        TextEditor(text: $text)
          .frame(minHeight: 160)
          .overlay(
            RoundedRectangle(cornerRadius: 12)
              .stroke(Color(.separator), lineWidth: 0.5))
        if let error {
          Text(error).font(.footnote).foregroundStyle(.red)
        }
        Spacer()
      }
      .padding(16)
      .navigationTitle("发帖子")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }.disabled(sending)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(sending ? "发送中…" : "发送") {
            Task { await send() }
          }
          .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }
  }

  private func send() async {
    sending = true
    defer { sending = false }
    do {
      try await WeiboEntry.xPublish(text: text)
      dismiss()
    } catch {
      self.error = error.localizedDescription
    }
  }
}
