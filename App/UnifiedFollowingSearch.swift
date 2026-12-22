// 强制统合页（第 6 步）：关注 / 搜索不随平台切换，一套界面装四平台。
// 关注：私信右上胶囊（用户 2026-12-22 12:16 纠正）+ 贴吧关注吧/签到
// + 关注话题 + 通知汇总。搜索：热榜/发现落地 + 混排结果可按平台筛选。
import SwiftUI
import TiebaModule
import WeiboModule
import ZhihuModule

// MARK: - 统一详情目的地（push 右向左进 / pop 左向右退）

/// 聚合/搜索/关注点开详情统一走导航栈 push，不再全屏 cover 上浮。
/// 贴吧详情仍是模块宿主 VC（其内导航栈保留），外层 push/pop 语义统一，
/// 左边缘右滑由 edgeSwipeBack 补跟手返回。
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
            TiebaEntry.makeThreadDetailViewController(id: id, onClose: { onClose() })
          })
          .ignoresSafeArea(.container, edges: .bottom)
        } else {
          ContentUnavailableView("无法打开详情", systemImage: "exclamationmark.triangle")
        }
      case .x:
        UnifiedXDetailView(post: post, onClose: onClose, onOpenRelated: onOpenRelated)
      }
    }
    .toolbar(.hidden, for: .tabBar)
    .edgeSwipeBack { onClose() }
  }
}

// MARK: - 关注页（强制统合）

struct UnifiedFollowingView: View {
  let model: ShellModel
  @State private var path: [UnifiedPost] = []
  @State private var forums: [TiebaForumSummary] = []
  @State private var forumsError: String?
  @State private var signText: String?
  @State private var showingPrivateMessages = false
  @State private var showingTiebaMessages = false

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
          ForEach(forums) { forum in
            Button { model.openForum(forum) } label: {
              HStack(spacing: 12) {
                AsyncImage(url: forum.avatarURL) { image in
                  image.resizable().scaledToFill()
                } placeholder: {
                  Image(systemName: "text.bubble")
                    .frame(width: 36, height: 36)
                    .background(Color.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                    .foregroundStyle(.blue)
                }
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                  Text(forum.name.hasSuffix("吧") ? forum.name : forum.name + "吧")
                    .foregroundStyle(.primary)
                  if !forum.levelName.isEmpty {
                    Text(forum.levelName).font(.footnote).foregroundStyle(.secondary)
                  }
                }
                Spacer()
                if forum.isSign {
                  Text("已签到").font(.caption).foregroundStyle(.secondary)
                }
              }
            }
          }
          if forums.isEmpty, forumsError == nil {
            Text("登录贴吧后，这里显示关注的吧").font(.footnote).foregroundStyle(.secondary)
          }
        } header: {
          Text("贴吧 · 关注的吧")
        }

        Section("关注的话题") {
          topicPlaceholder(.zhihu, note: "知乎关注话题暂无内容接口")
          topicPlaceholder(.weibo, note: "微博关注话题/超话暂无内容接口")
          topicPlaceholder(.x, note: "X 关注话题暂无内容接口")
        }

        Section("通知") {
          NavigationLink {
            WeiboNoticesView(topPadding: 8, onLogin: { model.weiboModel.showingLogin = true }) { post in
              path.append(post)
            }
            .navigationTitle("微博通知")
            .navigationBarTitleDisplayMode(.inline)
          } label: {
            noticeRow(.weibo, subtitle: "评论 / @ / 赞")
          }
          Button { showingTiebaMessages = true } label: {
            noticeRow(.tieba, subtitle: "回复我的 / @我的")
          }
          HStack(spacing: 12) {
            platformIcon(.zhihu)
            VStack(alignment: .leading, spacing: 2) {
              Text("知乎")
              Text("知乎暂无通知接口").font(.footnote).foregroundStyle(.secondary)
            }
          }
          // X 无真通知接口（x-web.json 无通知 operation）：如实占位。
          // 第 6 步此处 push 的其实是微博通知页（错接），第 7 步根除。
          HStack(spacing: 12) {
            platformIcon(.x)
            VStack(alignment: .leading, spacing: 2) {
              Text("X")
              Text("X 暂无通知接口").font(.footnote).foregroundStyle(.secondary)
            }
          }
        }
      }
      .navigationTitle("关注")
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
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
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedDetailDestination(
          post: post,
          onOpenRelated: { path.append($0) },
          onClose: { if !path.isEmpty { path.removeLast() } })
      }
      .navigationDestination(isPresented: $showingTiebaMessages) {
        HostedViewControllerBridge(
          viewController: model.rootViewController(
            for: ShellContentKey(platform: .tieba, tab: .following)))
          .ignoresSafeArea(.container, edges: .bottom)
          .navigationTitle("贴吧消息")
          .navigationBarTitleDisplayMode(.inline)
      }
    }
    .sheet(isPresented: $showingPrivateMessages) {
      PrivateMessagesSheet(model: model)
    }
    .task { await reloadForums() }
    .refreshable { await reloadForums() }
    .onAppear { signText = TiebaEntry.signProgressText() }
  }

  private func reloadForums() async {
    do {
      forums = try await TiebaEntry.followedForums()
      forumsError = nil
    } catch {
      forumsError = error.localizedDescription
    }
  }

  private func topicPlaceholder(_ platform: ShellPlatform, note: String) -> some View {
    HStack(spacing: 12) {
      platformIcon(platform)
      VStack(alignment: .leading, spacing: 2) {
        Text(platform.rawValue)
        Text(note).font(.footnote).foregroundStyle(.secondary)
      }
      Spacer()
      Text("待接入").font(.caption).foregroundStyle(.tertiary)
    }
  }

  private func noticeRow(_ platform: ShellPlatform, subtitle: String) -> some View {
    HStack(spacing: 12) {
      platformIcon(platform)
      VStack(alignment: .leading, spacing: 2) {
        Text(platform.rawValue).foregroundStyle(.primary)
        Text(subtitle).font(.footnote).foregroundStyle(.secondary)
      }
      Spacer()
      Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
    }
  }

  private func platformIcon(_ platform: ShellPlatform) -> some View {
    Image(systemName: platform.icon)
      .frame(width: 32, height: 32)
      .background(platform.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
      .foregroundStyle(platform.tint)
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

enum UnifiedSearchScope: String, CaseIterable, Hashable {
  case all = "全部"
  case weibo = "微博"
  case tieba = "贴吧"
  case zhihu = "知乎"
  case x = "X"

  /// 筛选里实际出现的 scopes：X 默认关闭（需梯子），
  /// 只有用户手动开启「包含 X」后 X 才出现在筛选里。
  static func availableScopes(includeX: Bool) -> [UnifiedSearchScope] {
    allCases.filter { includeX || $0 != .x }
  }
}

struct UnifiedSearchView: View {
  let model: ShellModel
  /// 包含 X 开关：默认关并记忆（见 UnifiedSettings.searchIncludeXKey）。
  /// 关时 scopes 不含 X、混排不请求 X 搜索、落地不请求 X 趋势。
  @AppStorage(UnifiedSettings.searchIncludeXKey)
  private var includeXInSearch = false
  @State private var path: [UnifiedPost] = []
  @State private var submitted = ""
  @State private var results: [UnifiedPost] = []
  @State private var errors: [String: String] = [:]
  @State private var searching = false
  @State private var weiboHot: [String] = []
  @State private var tiebaHot: [String] = []
  @State private var zhihuHot: [String] = []
  @State private var xHot: [String] = []
  @State private var xHotLoaded = false
  @State private var showingTiebaSearch = false
  @State private var landingSegment = 0
  /// 搜索代次：开关切换触发重搜时，旧搜索的迟到结果不再覆盖新结果。
  @State private var submitGeneration = 0
  /// submit 内因 X scope 自动开启开关时置位：本次搜索已含 X，
  /// onChange 不必再按旧搜索词重搜一遍。
  @State private var suppressIncludeXResubmit = false

  private var visibleResults: [UnifiedPost] {
    switch model.searchScope {
    case .all:
      // 关 X 时混排不含 X（不请求 + 关闭时已清除，此处再兜底过滤）。
      return includeXInSearch ? results : results.filter { $0.id.platform != .x }
    case .weibo: return results.filter { $0.id.platform == .weibo }
    case .tieba: return results.filter { $0.id.platform == .tieba }
    case .zhihu: return results.filter { $0.id.platform == .zhihu }
    case .x: return results.filter { $0.id.platform == .x }
    }
  }

  var body: some View {
    NavigationStack(path: $path) {
      VStack(spacing: 0) {
        includeXToggleRow
        Divider()
        if submitted.isEmpty {
          landing
        } else {
          resultsList
        }
      }
      .background(Color(.systemBackground))
      .navigationTitle("搜索")
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(for: UnifiedPost.self) { post in
        UnifiedDetailDestination(
          post: post,
          onOpenRelated: { path.append($0) },
          onClose: { if !path.isEmpty { path.removeLast() } })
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
    .onSubmit(of: .search) { submit(model.searchQuery) }
    .onChange(of: model.searchSubmitToken) { _, _ in
      submit(model.searchQuery)
    }
    .onChange(of: includeXInSearch) { _, enabled in
      if enabled {
        // 手动开启后才请求 X：补拉 X 趋势；已有搜索词则重搜，
        // 让混排立即含 X（scopes 里也随之出现 X，见 ShellRootView）。
        Task { await loadXHot() }
        if suppressIncludeXResubmit {
          suppressIncludeXResubmit = false
        } else if !submitted.isEmpty {
          submit(submitted)
        }
      } else {
        // 关闭：清掉已拉到的 X 趋势/结果/错误，不再发 X 请求；
        // 若当前筛选停在 X，ShellRootView 把 searchScope 复位「全部」。
        xHot = []
        xHotLoaded = false
        results.removeAll { $0.id.platform == .x }
        errors.removeValue(forKey: "X")
      }
    }
    .task {
      async let weibo = try? WeiboEntry.hotSearchWords()
      async let tieba = try? TiebaEntry.hotThreadTitles()
      async let zhihu = try? ZhihuEntry.hotSearchWords()
      // X 趋势默认不请求（需梯子）：仅开关开启（含记忆的开启）才拉。
      async let x = fetchXHotIfEnabled()
      weiboHot = await weibo ?? []
      tiebaHot = await tieba ?? []
      zhihuHot = await zhihu ?? []
      if let words = await x, includeXInSearch {
        xHot = words
        xHotLoaded = true
      }
    }
  }

  /// 搜索页顶部筛选开关：X 默认关，用户手动开启并记忆。
  private var includeXToggleRow: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("包含 X（需梯子）").font(.subheadline.weight(.semibold))
        Text(
          includeXInSearch
            ? "筛选含 X，混排与 X 趋势会请求 X"
            : "默认关闭，不请求 X；开启后筛选出现 X"
        )
        .font(.footnote).foregroundStyle(.secondary)
      }
      Spacer()
      Toggle("包含 X（需梯子）", isOn: $includeXInSearch)
        .labelsHidden()
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
  }

  /// 开关开启时拉 X 趋势（失败给空列表，落地页如实提示暂不可用）。
  /// 返回 nil 表示开关关、未发请求，与「请求了但失败/为空」区分。
  private func fetchXHotIfEnabled() async -> [String]? {
    guard includeXInSearch else { return nil }
    do {
      return try await WeiboEntry.xTrendWords()
    } catch {
      return []
    }
  }

  private func loadXHot() async {
    guard includeXInSearch, !xHotLoaded else { return }
    guard let words = await fetchXHotIfEnabled() else { return }
    // 拉取期间用户又关掉开关：结果丢弃，不回填。
    guard includeXInSearch else { return }
    xHot = words
    xHotLoaded = true
  }

  private var landing: some View {
    VStack(spacing: 0) {
      Picker("搜索落地", selection: $landingSegment) {
        Text("热榜").tag(0)
        Text("发现").tag(1)
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      if landingSegment == 0 {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 20) {
            hotSection("微博热搜", words: weiboHot)
            hotSection("知乎热搜", words: zhihuHot)
            hotSection("贴吧热门", words: tiebaHot)
            hotSection(
              "X 趋势", words: includeXInSearch ? xHot : [],
              emptyNote: includeXInSearch
                ? (xHotLoaded ? "X 趋势暂不可用（需登录/梯子）" : "加载中…")
                : "已关闭，开启上方「包含 X」后加载")
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 12)
          .padding(.bottom, 84)
        }
      } else {
        ZhihuFeedListView(surface: .discover, topPadding: 8) { post in
          path.append(post)
        }
      }
    }
  }

  @ViewBuilder
  private func hotSection(
    _ title: String, words: [String], emptyNote: String = "加载中…"
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.headline)
      if words.isEmpty {
        Text(emptyNote).font(.footnote).foregroundStyle(.secondary)
      }
      ForEach(Array(words.prefix(10).enumerated()), id: \.offset) { index, word in
        Button {
          model.searchQuery = word
          submit(word)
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

  private var resultsList: some View {
    ScrollView {
      LazyVStack(spacing: 12) {
        if searching { ProgressView().padding(.vertical, 16) }
        ForEach(Array(errors.keys.sorted()), id: \.self) { key in
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text(errors[key] ?? "").font(.footnote).lineLimit(2)
            Spacer()
            if key == "贴吧" {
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
          Button { path.append(item) } label: { UnifiedPostCard(post: item) }
            .buttonStyle(.plain)
        }
        if !searching, visibleResults.isEmpty {
          ContentUnavailableView(
            "无结果", systemImage: "magnifyingglass",
            description: Text("换个关键词或切换上方平台筛选。"))
            .padding(.top, 40)
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
      .padding(.bottom, 84)
    }
  }

  private func submit(_ raw: String) {
    let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    // 选了 X scope 视为手动开启 X 并记忆（正常路径 scopes 里
    // 出现 X 前开关已开；此处兜底程序化切到 X scope 的情况）。
    if model.searchScope == .x, !includeXInSearch {
      suppressIncludeXResubmit = true
      includeXInSearch = true
    }
    let includeX = includeXInSearch
    submitted = query
    searching = true
    errors = [:]
    results = []
    submitGeneration += 1
    let generation = submitGeneration
    Task {
      // 并行、逐个落结果：X 需梯子慢/失败不拖住其余混排；
      // 开关关时根本不发 X 搜索请求（searchXIfEnabled 直接返回 nil）。
      async let weibo = searchWeibo(query)
      async let zhihu = searchZhihu(query)
      async let tieba = searchTieba(query)
      async let x = searchXIfEnabled(query, includeX: includeX)
      var collected: [UnifiedPost] = []
      var newErrors: [String: String] = [:]
      func apply(_ name: String, _ result: Result<[UnifiedPost], Error>) {
        // 已被更新的搜索取代（开关切换重搜/连搜）：迟到结果丢弃。
        guard generation == submitGeneration else { return }
        // 搜索途中关掉 X：X 的迟到结果/错误不再回填混排。
        if name == "X", !includeXInSearch { return }
        switch result {
        case .success(let items): collected += items
        case .failure(let error):
          newErrors[name] = "\(name)搜索失败：\(error.localizedDescription)"
        }
        results = collected.sorted {
          ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
        }
        errors = newErrors
      }
      apply("微博", await weibo)
      apply("知乎", await zhihu)
      apply("贴吧", await tieba)
      if let xResult = await x {
        apply("X", xResult)
      }
      if generation == submitGeneration {
        searching = false
      }
    }
  }

  /// 开关关时不发 X 请求，返回 nil 与「请求失败」区分。
  private func searchXIfEnabled(
    _ query: String, includeX: Bool
  ) async -> Result<[UnifiedPost], Error>? {
    guard includeX else { return nil }
    return await searchX(query)
  }

  private func searchWeibo(_ query: String) async -> Result<[UnifiedPost], Error> {
    do {
      let page = try await WeiboUnifiedAdapter().searchPage(query: query, cursor: nil)
      return .success(page.items)
    } catch { return .failure(error) }
  }

  private func searchZhihu(_ query: String) async -> Result<[UnifiedPost], Error> {
    do {
      let page = try await ZhihuUnifiedAdapter().searchPage(query: query, cursor: nil)
      return .success(page.items)
    } catch { return .failure(error) }
  }

  private func searchTieba(_ query: String) async -> Result<[UnifiedPost], Error> {
    do {
      let page = try await TiebaUnifiedAdapter().searchPage(query: query, cursor: nil)
      return .success(page.items)
    } catch { return .failure(error) }
  }

  private func searchX(_ query: String) async -> Result<[UnifiedPost], Error> {
    do {
      let page = try await XUnifiedAdapter().searchPage(query: query, cursor: nil)
      return .success(page.items)
    } catch { return .failure(error) }
  }
}
