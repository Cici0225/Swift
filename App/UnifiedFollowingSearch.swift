// 强制统合页（第 6 步）：关注 / 搜索不随平台切换，一套界面装四平台。
// 关注：私信右上胶囊（用户 2026-12-22 12:16 纠正）+ 贴吧关注吧/签到
// + 关注话题 + 通知汇总。搜索：自带可见搜索框 + 右侧筛选四平台勾选
// （默认微博/贴吧/知乎开、X 关并记忆）+ 热榜/发现落地 + 勾选混排。
import SwiftUI
import TiebaModule
import WeiboModule
import ZhihuModule

// MARK: - 统一详情目的地（push 右向左进 / pop 左向右退）

/// 聚合/搜索/关注点开详情统一走导航栈 push，不再全屏 cover 上浮。
/// 贴吧详情仍是模块宿主 VC（其内导航栈保留），外层 push/pop 语义统一，
/// 返回用系统 interactive pop（自定义边缘手势与系统 pop 双打会透叠，
/// 只保留给 fullScreenCover 场景）。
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

  @State private var path: [UnifiedPost] = []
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
  /// 搜索代次：新搜索/清空后，旧搜索的迟到结果不再回填。
  @State private var submitGeneration = 0
  /// 已处理过的外部打开搜索 token，避免页签重现时重复提交。
  @State private var lastHandledSubmitToken = -1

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
      VStack(spacing: 0) {
        searchBar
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

  /// 顶部常驻搜索框：放大镜 + 输入框 + 清空按钮，右侧筛选图标
  /// 点开四平台勾选（sheet 内多选不自动关闭，状态记忆）。
  private var searchBar: some View {
    HStack(spacing: 10) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
        TextField("搜索", text: $queryText)
          .focused($searchFocused)
          .submitLabel(.search)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled(true)
          .onSubmit { submit(queryText) }
        if !queryText.isEmpty {
          Button {
            queryText = ""
            searchFocused = true
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("清空搜索")
        }
      }
      .padding(.horizontal, 12)
      .frame(height: 40)
      .background(
        Color(.secondarySystemBackground),
        in: RoundedRectangle(cornerRadius: 12))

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
        .frame(height: 40)
        .background(Color(.secondarySystemBackground), in: Capsule())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("筛选搜索平台，已勾选 \(selectedPlatforms.count) 个")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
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
    } else if platform == .zhihu {
      // 发现段是知乎流：取消勾选知乎后回热榜段，不再请求知乎。
      landingSegment = 0
    }
  }

  // MARK: 落地（热榜 / 发现）

  private var landing: some View {
    VStack(spacing: 0) {
      if includeZhihu {
        Picker("搜索落地", selection: $landingSegment) {
          Text("热榜").tag(0)
          Text("发现").tag(1)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
      }
      if landingSegment == 0 || !includeZhihu {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 20) {
            if selectedPlatforms.isEmpty {
              ContentUnavailableView(
                "未勾选平台", systemImage: "line.3.horizontal.decrease.circle",
                description: Text("点搜索框右侧筛选图标勾选要搜索的平台。"))
                .padding(.top, 40)
            }
            if includeWeibo {
              hotSection("微博热搜", words: weiboHot, emptyNote: hotEmptyNote(.weibo))
            }
            if includeZhihu {
              hotSection("知乎热搜", words: zhihuHot, emptyNote: hotEmptyNote(.zhihu))
            }
            if includeTieba {
              hotSection("贴吧热门", words: tiebaHot, emptyNote: hotEmptyNote(.tieba))
            }
            // X 未勾选时趋势段整个不显示（且不发请求）。
            if includeXInSearch {
              hotSection("X 趋势", words: xHot, emptyNote: hotEmptyNote(.x))
            }
          }
          .padding(.horizontal, 16)
          .padding(.vertical, 12)
          .padding(.bottom, 84)
        }
        .scrollDismissesKeyboard(.interactively)
      } else {
        ZhihuFeedListView(surface: .discover, topPadding: 8) { post in
          path.append(post)
        }
      }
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
          queryText = word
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
          Button { path.append(item) } label: { UnifiedPostCard(post: item) }
            .buttonStyle(.plain)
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
