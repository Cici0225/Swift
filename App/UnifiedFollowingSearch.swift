// 强制统合页（第 6 步）：关注 / 搜索不随平台切换，一套界面装四平台。
// 关注：标题居中 + 页内搜索框（弹框过滤关注吧/本地话题）+ 私信右上
// 胶囊（用户 2026-12-22 12:16 纠正）+ 一键签到整行 + 贴吧关注吧双列
// 网格 + 本地关注话题一列（LocalTopicStore，不按平台区分，点进综合
// 话题页）；通知区已删（通知走底栏角标/各平台消息入口）。
// 搜索：自带可见搜索框 + 右侧筛选四平台勾选（默认微博/贴吧/知乎开、
// X 关并记忆）+ 热榜（点词进话题页）/发现（勾选平台切换）落地 +
// 手动提交勾选混排。
import SwiftUI
import TiebaModule
import WeiboModule
import ZhihuModule

// MARK: - 统一详情目的地（push 右向左进 / pop 左向右退）

/// 聚合/搜索/关注点开详情统一走导航栈 push，不再全屏 cover 上浮。
/// 微博/知乎/X 详情不藏导航栏，返回用系统 interactive pop
/// （藏栏会杀掉系统 pop 手势，见 UnifiedDetailChrome）。
/// 贴吧详情是模块宿主 VC 自带内层导航栈（进吧/作者/搜索在内层
/// push），外层壳栈若再显示导航栏会与内层 chrome 双行叠加，
/// 故贴吧目的地外层藏栏、内层保留关闭钮，左边缘返回用自定义
/// 手势独占（外层藏栏时系统 pop 已失效，不会双打透叠）。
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
          CachedHostedViewController(make: {
            TiebaEntry.makeThreadDetailViewController(
              id: id, onClose: { onClose() },
              authorName: post.author.name,
              authorAvatarURL: post.author.avatarURL,
              forumName: post.source?.name)
          })
          .ignoresSafeArea(.container, edges: .bottom)
          .toolbar(.hidden, for: .navigationBar)
          .edgeSwipeBack { onClose() }
        } else {
          ContentUnavailableView("无法打开详情", systemImage: "exclamationmark.triangle")
        }
      case .x:
        UnifiedXDetailView(post: post, onClose: onClose, onOpenRelated: onOpenRelated)
      }
    }
    .toolbar(.hidden, for: .tabBar)
    // per-push identity：同一帖子再打开也是全新目的地视图，
    // 不复用旧宿主 VC/closing 残留态（阶段0）。
    .id(post.pushID ?? post.id.key)
  }
}

/// path 非空兜底关闭钮（阶段0）：挂在导航栈根页 overlay，
/// 正常 push 时被目的地覆盖不可见；目的地残留透明/无 chrome
/// 时露出，点按 pop 一层，防无顶底栏无法返回只能杀 App。
struct PathFallbackCloseButton: View {
  let action: () -> Void
  var body: some View {
    Button { action() } label: {
      Image(systemName: "xmark")
        .font(.body.weight(.semibold))
        .foregroundStyle(.primary)
        .frame(width: 40, height: 40)
        .glassEffect(.regular.interactive(), in: Circle())
        .contentShape(Circle())
    }
    .accessibilityLabel("关闭")
    .padding(.top, 64)
    .padding(.trailing, 16)
  }
}

// MARK: - 关注页（强制统合）

struct UnifiedFollowingView: View {
  let model: ShellModel
  /// 异构导航栈：话题页（UnifiedTopicRoute）与详情（UnifiedPost）
  /// 同栈 push/pop，话题页内点帖子 append 详情走统一目的地。
  @State private var path = NavigationPath()
  @State private var forums: [TiebaForumSummary] = []
  @State private var forumsError: String?
  @State private var signText: String?
  @State private var showingPrivateMessages = false
  @State private var showingLocalSearch = false
  /// 本地关注话题（不按平台区分）：话题页关注/取消经通知刷新。
  @State private var topics: [String] = LocalTopicStore.all()
  /// 页内搜索弹框关闭后要执行的跳转（关框动画与 push 不打架）。
  @State private var pendingTopic: String?
  @State private var pendingForum: TiebaForumSummary?
  /// append 防重记录（异构 NavigationPath 无法读栈顶，自记）。
  @State private var lastPushedPostKey: String?
  @State private var lastPushedPathCount = 0

  /// push 详情：栈顶同帖忽略（连点防重），带 per-push identity。
  private func pushPost(_ post: UnifiedPost) {
    if path.count == lastPushedPathCount, lastPushedPostKey == post.id.key {
      return
    }
    path.append(post.freshPushCopy())
    lastPushedPostKey = post.id.key
    lastPushedPathCount = path.count
  }

  var body: some View {
    NavigationStack(path: $path) {
      List {
        Section {
          Button { model.signAllTieba() } label: {
            HStack(spacing: 12) {
              Image(systemName: "checkmark.seal")
                .frame(width: 32, height: 32)
                .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(.blue)
              VStack(alignment: .leading, spacing: 2) {
                Text("一键签到").foregroundStyle(.primary)
                Text(signText ?? "签到全部关注的吧")
                  .font(.footnote).foregroundStyle(.secondary)
              }
              Spacer()
              if TiebaEntry.isSigning { ProgressView() }
            }
          }
          if let forumsError {
            Text("关注的吧加载失败：\(forumsError)")
              .font(.footnote).foregroundStyle(.secondary)
          }
          if forums.isEmpty, forumsError == nil {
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
            Label("私信", systemImage: "envelope")
              .font(.subheadline.weight(.semibold))
              .padding(.horizontal, 12)
              .frame(height: 36)
              .glassEffect(.regular.interactive(), in: .capsule)
          }
          .accessibilityLabel("私信")
        }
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
        // 进吧走当前可见导航栈 push（阶段0）：旧路由排进关注
        // 页签永不挂载的贴吧根 VC，无限期 pending 点不进。
        CachedHostedViewController(make: {
          TiebaEntry.makeForumViewController(
            name: route.name, id: route.forumID,
            onClose: { if !path.isEmpty { path.removeLast() } })
        })
        .ignoresSafeArea(.container, edges: .bottom)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .edgeSwipeBack { if !path.isEmpty { path.removeLast() } }
        .id(route.pushID)
      }
      .overlay(alignment: .topTrailing) {
        if !path.isEmpty {
          PathFallbackCloseButton {
            if !path.isEmpty { path.removeLast() }
          }
        }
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
    .task { await reloadForums() }
    .refreshable { await reloadForums() }
    .onAppear {
      signText = TiebaEntry.signProgressText()
      topics = LocalTopicStore.all()
    }
    .onReceive(NotificationCenter.default.publisher(for: .localTopicsChanged)) { _ in
      topics = LocalTopicStore.all()
    }
  }

  /// 页内搜索入口：长得像搜索框，点开弹框带键盘过滤关注吧与
  /// 本地话题，不跳搜索 tab。
  private var localSearchEntry: some View {
    Button { showingLocalSearch = true } label: {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .font(.subheadline).foregroundStyle(.secondary)
        Text("搜索吧和话题")
          .font(.subheadline).foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12)
      .frame(height: 36)
      .background(Color(.secondarySystemBackground), in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("搜索关注的吧和话题")
  }

  private func forumCell(_ forum: TiebaForumSummary) -> some View {
    Button { path.append(TiebaForumRoute(name: forum.name, forumID: forum.id)) } label: {
      HStack(spacing: 10) {
        CachedRemoteImage(url: forum.avatarURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Image(systemName: "text.bubble")
            .frame(width: 40, height: 40)
            .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(.blue)
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 10))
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
    // toggle 后以通知为准刷新；本地先同步一份防通知未到时行残留。
    LocalTopicStore.toggle(topic)
    topics = LocalTopicStore.all()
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

  private func reloadForums() async {
    do {
      forums = try await TiebaEntry.followedForums()
      forumsError = nil
    } catch {
      forumsError = error.localizedDescription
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
                  CachedRemoteImage(url: forum.avatarURL) { image in
                    image.resizable().scaledToFill()
                  } placeholder: {
                    Image(systemName: "text.bubble")
                      .frame(width: 32, height: 32)
                      .background(
                        Color.blue.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 8))
                      .foregroundStyle(.blue)
                  }
                  .frame(width: 32, height: 32)
                  .clipShape(RoundedRectangle(cornerRadius: 8))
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
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("搜索吧名或话题", text: $query)
            .focused($focused)
            .submitLabel(.search)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled(true)
          if !query.isEmpty {
            Button { query = "" } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("清空")
          }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(
          Color(.secondarySystemBackground),
          in: RoundedRectangle(cornerRadius: 12))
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
      .navigationDestination(isPresented: $showingTieba) {
        HostedViewControllerBridge(
          viewController: model.rootViewController(
            for: ShellContentKey(platform: .tieba, tab: .following)))
          .ignoresSafeArea(.container, edges: .bottom)
          .navigationTitle("贴吧消息")
          .navigationBarTitleDisplayMode(.inline)
      }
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

/// 模块根 VC 嵌入（关注页内 push 贴吧/X 消息页用）。
struct HostedViewControllerBridge: UIViewControllerRepresentable {
  let viewController: UIViewController
  func makeUIViewController(context: Context) -> UIViewController { viewController }
  func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

// MARK: - 统一搜索（强制统合）


struct UnifiedSearchView: View {
  let model: ShellModel
  /// 四平台勾选（多选，@AppStorage 记忆）：微博/贴吧/知乎默认开，
  /// X 默认关（需梯子，复用原「包含 X」key 保留既有记忆）。
  /// 只请求勾选平台：未勾选不发搜索/热榜请求，X 未勾选时
  /// 落地页不显示 X 趋势段。
  @AppStorage("shell.searchIncludeWeibo") private var includeWeibo = true
  @AppStorage("shell.searchIncludeTieba") private var includeTieba = true
  @AppStorage("shell.searchIncludeZhihu") private var includeZhihu = true
  @AppStorage(UnifiedSettings.searchIncludeXKey)
  private var includeXInSearch = false

  /// 异构导航栈：话题页（UnifiedTopicRoute）与详情（UnifiedPost）同栈。
  @State private var path = NavigationPath()
  /// 自带可见搜索框文本（不再依赖系统 searchable，键盘弹起时
  /// 搜索框仍固定在顶部可见）。
  @State private var queryText = ""
  @FocusState private var searchFocused: Bool
  @State private var showingPlatformFilter = false
  @State private var submitted = ""
  @State private var results: [UnifiedPost] = []
  @State private var errors: [UnifiedPlatform: String] = [:]
  /// 当前 submitted 已请求（或正在请求）过的平台：勾选新平台时
  /// 据此判断是否需要补搜；搜索失败的平台会移出，重新勾选可重试。
  @State private var searchedPlatforms: Set<UnifiedPlatform> = []
  @State private var activeSearchCount = 0
  @State private var weiboHot: [String] = []
  @State private var tiebaHot: [String] = []
  @State private var zhihuHot: [String] = []
  @State private var xHot: [String] = []
  @State private var hotLoadedPlatforms: Set<UnifiedPlatform> = []
  @State private var hotLoadingPlatforms: Set<UnifiedPlatform> = []
  @State private var showingTiebaSearch = false
  @State private var landingSegment = 0
  /// 发现段当前平台（只在微博/贴吧/知乎里选，X 不进发现）；
  /// 默认知乎（原发现段即知乎流），未勾选时自动切到已勾选平台。
  @State private var discoverPlatform: UnifiedPlatform = .zhihu
  /// 已打开过的发现平台（保活不重拉）；取消勾选即移除，
  /// 未勾选平台不显示、不请求。
  @State private var visitedDiscover: Set<UnifiedPlatform> = []
  /// 搜索代次：新搜索/清空后，旧搜索的迟到结果不再回填。
  @State private var submitGeneration = 0
  /// 已处理过的外部打开搜索 token，避免页签重现时重复提交。
  @State private var lastHandledSubmitToken = -1
  /// append 防重记录（同关注页）。
  @State private var lastPushedPostKey: String?
  @State private var lastPushedPathCount = 0

  private func pushPost(_ post: UnifiedPost) {
    if path.count == lastPushedPathCount, lastPushedPostKey == post.id.key {
      return
    }
    path.append(post.freshPushCopy())
    lastPushedPostKey = post.id.key
    lastPushedPathCount = path.count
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
        ShellTopBar(title: "搜索") {
          ShellTopBarSearchField(
            placeholder: "搜索", text: $queryText,
            focused: $searchFocused,
            onSubmit: { submit(queryText) })
        } trailing: {
          filterButton
        }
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
      .overlay(alignment: .topTrailing) {
        if !path.isEmpty {
          PathFallbackCloseButton {
            if !path.isEmpty { path.removeLast() }
          }
        }
      }
      .navigationDestination(isPresented: $showingTiebaSearch) {
        HostedViewControllerBridge(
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
      .frame(height: 36)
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
      // 取消勾选：发现段移除该平台（不显示、不请求）；当前发现
      // 平台被取消时切到其余已勾选平台，没有则回热榜段。
      visitedDiscover.remove(platform)
      if discoverPlatform == platform {
        if let fallback = discoverPlatforms.first {
          discoverPlatform = fallback
        } else {
          landingSegment = 0
        }
      }
    }
  }

  // MARK: 落地（热榜 / 发现）

  /// 发现段可选平台：勾选中的微博/贴吧/知乎（X 不进发现，
  /// 未勾选不显示、不请求）。
  private var discoverPlatforms: [UnifiedPlatform] {
    [.weibo, .tieba, .zhihu].filter { isSelected($0) }
  }

  private var landing: some View {
    VStack(spacing: 0) {
      if !discoverPlatforms.isEmpty {
        Picker("搜索落地", selection: $landingSegment) {
          Text("热榜").tag(0)
          Text("发现").tag(1)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
      }
      if landingSegment == 0 || discoverPlatforms.isEmpty {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 20) {
            if selectedPlatforms.isEmpty {
              ContentUnavailableView(
                "未勾选平台", systemImage: "line.3.horizontal.decrease.circle",
                description: Text("点搜索框右侧筛选图标勾选要搜索的平台。"))
                .padding(.top, 40)
            }
            if includeWeibo {
              hotSection(
                "微博热搜", words: weiboHot, emptyNote: hotEmptyNote(.weibo),
                makeRoute: { UnifiedTopicRoute(name: $0, scope: .combined) })
            }
            if includeZhihu {
              hotSection(
                "知乎热搜", words: zhihuHot, emptyNote: hotEmptyNote(.zhihu),
                makeRoute: { UnifiedTopicRoute(name: $0, scope: .combined) })
            }
            if includeTieba {
              hotSection(
                "贴吧热门", words: tiebaHot, emptyNote: hotEmptyNote(.tieba),
                makeRoute: { UnifiedTopicRoute(name: $0, scope: .combined) })
            }
            // X 未勾选时趋势段整个不显示（且不发请求）。
            if includeXInSearch {
              hotSection(
                "X 趋势", words: xHot, emptyNote: hotEmptyNote(.x),
                makeRoute: { UnifiedTopicRoute(name: $0, scope: .x) })
            }
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 12)
          .padding(.bottom, 84)
        }
        .scrollDismissesKeyboard(.interactively)
      } else {
        discoverContent
      }
    }
    .onAppear { normalizeDiscoverPlatform() }
    .onChange(of: landingSegment) { _, segment in
      if segment == 1 {
        normalizeDiscoverPlatform()
        visitedDiscover.insert(discoverPlatform)
      }
    }
    .onChange(of: discoverPlatform) { _, platform in
      if landingSegment == 1 { visitedDiscover.insert(platform) }
    }
  }

  /// 发现段：平台切换只列勾选平台；已打开的保活（切走不重拉），
  /// 未打开/未勾选的不实例化即不发请求。数据源实况：
  /// 知乎=发现精选流；贴吧=首页个性化推荐流（TiebaUnifiedAdapter.page）；
  /// 微博无独立发现接口，用首页流并如实标注。
  private var discoverContent: some View {
    VStack(spacing: 0) {
      if discoverPlatforms.count > 1 {
        Picker("发现平台", selection: $discoverPlatform) {
          ForEach(discoverPlatforms, id: \.self) { platform in
            Text(platform.rawValue).tag(platform)
          }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
      }
      ZStack {
        ForEach(discoverPlatforms, id: \.self) { platform in
          if visitedDiscover.contains(platform) {
            discoverFeed(platform)
              .opacity(discoverPlatform == platform ? 1 : 0)
              .allowsHitTesting(discoverPlatform == platform)
              .accessibilityHidden(discoverPlatform != platform)
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  @ViewBuilder
  private func discoverFeed(_ platform: UnifiedPlatform) -> some View {
    switch platform {
    case .zhihu:
      ZhihuFeedListView(surface: .discover, topPadding: 8) { post in
        pushPost(post)
      }
    case .tieba:
      DiscoverFeedView(
        note: "贴吧首页推荐流",
        load: { cursor in try await TiebaUnifiedAdapter().page(cursor: cursor) }
      ) { post in
        pushPost(post)
      }
    case .weibo:
      DiscoverFeedView(
        note: "微博无独立发现接口，以下为微博首页流",
        load: { cursor in try await WeiboUnifiedAdapter().homePage(cursor: cursor) }
      ) { post in
        pushPost(post)
      }
    case .x:
      // X 不进发现（需梯子）；discoverPlatforms 已排除，此处仅占位兜底。
      EmptyView()
    }
  }

  /// 当前发现平台未勾选（如上次记忆里知乎关着）时切到已勾选的
  /// 第一个，避免发现段空白/选择器无选中项。
  private func normalizeDiscoverPlatform() {
    if !discoverPlatforms.contains(discoverPlatform),
      let first = discoverPlatforms.first
    {
      discoverPlatform = first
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
    let words: [String]
    switch platform {
    case .weibo: words = (try? await WeiboEntry.hotSearchWords()) ?? []
    case .zhihu: words = (try? await ZhihuEntry.hotSearchWords()) ?? []
    case .tieba: words = (try? await TiebaEntry.hotThreadTitles()) ?? []
    case .x: words = (try? await WeiboEntry.xTrendWords()) ?? []
    }
    guard isSelected(platform) else { return }
    switch platform {
    case .weibo: weiboHot = words
    case .zhihu: zhihuHot = words
    case .tieba: tiebaHot = words
    case .x: xHot = words
    }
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
            Text("\(index + 1)").font(.subheadline.weight(.semibold))
              .foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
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
    ScrollView {
      LazyVStack(spacing: 12) {
        if searching { ProgressView().padding(.vertical, 16) }
        ForEach(visibleErrorPlatforms, id: \.self) { platform in
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text(errors[platform] ?? "").font(.footnote).lineLimit(2)
            Spacer()
            if platform == .tieba {
              Button("去贴吧搜") {
                model.prepareTiebaSearch(keyword: submitted)
                showingTiebaSearch = true
              }
              .font(.footnote.weight(.semibold))
            }
          }
          .padding(12)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        ForEach(visibleResults) { item in
          UnifiedPostCard(post: item, onOpen: { pushPost(item) })
        }
        if !searching, visibleResults.isEmpty {
          ContentUnavailableView(
            "无结果", systemImage: "magnifyingglass",
            description: Text(
              selectedPlatforms.isEmpty
                ? "未勾选任何平台，点搜索框右侧筛选图标勾选后再搜。"
                : "换个关键词，或调整搜索框右侧的平台勾选。"))
            .padding(.top, 40)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .padding(.bottom, 84)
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
        results += items
        results.sort {
          ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
        }
        errors.removeValue(forKey: platform)
      case .failure(let error):
        errors[platform] = "\(platform.rawValue)搜索失败：\(error.localizedDescription)"
        searchedPlatforms.remove(platform)
      }
    }
  }

  private func search(
    platform: UnifiedPlatform, query: String
  ) async -> Result<[UnifiedPost], Error> {
    do {
      let items: [UnifiedPost]
      switch platform {
      case .weibo:
        items = try await WeiboUnifiedAdapter().searchPage(query: query, cursor: nil).items
      case .tieba:
        items = try await TiebaUnifiedAdapter().searchPage(query: query, cursor: nil).items
      case .zhihu:
        // 知乎 searchPage 返回 (items, people, nextCursor, hasMore) 元组。
        items = try await ZhihuUnifiedAdapter().searchPage(query: query, cursor: nil).items
      case .x:
        items = try await XUnifiedAdapter().searchPage(query: query, cursor: nil).items
      }
      return .success(items)
    } catch {
      return .failure(error)
    }
  }
}

/// 发现段通用信息流（贴吧推荐流 / 微博首页流）：首屏加载、下拉
/// 刷新、滑到底分页；顶部如实标注数据源。只在被实例化时请求，
/// 未勾选平台不会走到这里。
private struct DiscoverFeedView: View {
  let note: String
  let load: (String?) async throws -> UnifiedPage
  let onOpen: (UnifiedPost) -> Void

  @State private var items: [UnifiedPost] = []
  @State private var cursor: String?
  @State private var hasMore = false
  @State private var isLoading = false
  @State private var hasLoaded = false
  @State private var errorText: String?

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 12) {
        if let errorText {
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text(errorText).font(.footnote).lineLimit(2)
            Spacer()
            Button("重试") { Task { await refresh() } }
              .font(.footnote.weight(.semibold))
          }
          .padding(12)
          .background(
            Color(.secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 12))
        }
        ForEach(items) { item in
          UnifiedPostCard(post: item, onOpen: { onOpen(item) })
            .onAppear {
              if item.id.key == items.last?.id.key {
                Task { await loadMore() }
              }
            }
        }
        if isLoading {
          ProgressView().padding(.vertical, 16)
        } else if hasLoaded, items.isEmpty, errorText == nil {
          ContentUnavailableView(
            "暂无内容", systemImage: "sparkles",
            description: Text("下拉刷新，或检查该平台登录状态。"))
            .padding(.top, 40)
        } else if hasLoaded, !hasMore, !items.isEmpty {
          Text("没有更多了").font(.footnote).foregroundStyle(.secondary)
            .padding(.vertical, 12)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .padding(.bottom, 84)
    }
    .scrollDismissesKeyboard(.interactively)
    .refreshable { await refresh() }
    .task {
      if !hasLoaded { await refresh() }
    }
  }

  private func refresh() async {
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false; hasLoaded = true }
    do {
      let page = try await load(nil)
      items = page.items.unifiedFiltered
      cursor = page.nextCursor
      hasMore = page.hasMore
      errorText = nil
    } catch {
      // 已有内容时保留展示，只报错误条。
      errorText = "加载失败：\(error.localizedDescription)"
    }
  }

  private func loadMore() async {
    guard !isLoading, hasMore else { return }
    isLoading = true
    defer { isLoading = false }
    do {
      let page = try await load(cursor)
      let known = Set(items.map(\.id.key))
      items += page.items.unifiedFiltered.filter { !known.contains($0.id.key) }
      cursor = page.nextCursor
      hasMore = page.hasMore
    } catch {
      hasMore = false
      errorText = "加载更多失败：\(error.localizedDescription)"
    }
  }
}
