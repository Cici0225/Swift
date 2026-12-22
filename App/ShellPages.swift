// 壳层共用页面：聚合混排流 / 聚合消息 / 聚合搜索 / 共用「我的」。
// 自旧壳 TiebaLite/ShellPages.swift 复制，适配新贴吧模块：
// import TiebaNative -> TiebaModule、TiebaShellBridge -> TiebaEntry、
// accountSummary() 改为 async；一键签到经 onSignAll 回调走
// TiebaEntry.startSignAll()（无 presenter 参数）。
// 注：TiebaSearchView 保留备用——当前底栏「搜索」在贴吧平台直接切
// TiebaShellController.selected = .search（贴吧模块自带搜索页），
// 聚合搜索点贴吧热词走 TiebaEntry.openSearch(keyword:)。
import SwiftUI
import TiebaModule
import UIKit
import WeiboModule
import ZhihuModule

// MARK: - 平台枚举（壳层导航用；内容模型见 UnifiedModel.swift）

enum ShellPlatform: String, CaseIterable {
  case aggregate = "聚合"
  case weibo = "微博"
  case tieba = "贴吧"
  case zhihu = "知乎"
  case x = "X"

  var icon: String {
    switch self {
    case .aggregate: return "square.stack.3d.up"
    case .weibo: return "eye"
    case .tieba: return "text.bubble"
    case .zhihu: return "questionmark.bubble"
    case .x: return "xmark"
    }
  }

  var tint: Color {
    switch self {
    case .aggregate: return .accentColor
    case .weibo: return .orange
    case .tieba: return .blue
    case .zhihu: return .cyan
    case .x: return .primary
    }
  }
}

// MARK: - 聚合混排流

@MainActor
@Observable
final class AggregateFeedModel {
  private(set) var items: [UnifiedPost] = []
  private(set) var errors: [UnifiedPlatform: String] = [:]
  private(set) var isLoading = false
  private(set) var hasLoaded = false

  private var cursors: [UnifiedPlatform: String?] = [:]
  private var hasMore: [UnifiedPlatform: Bool] = [:]
  private var seq = 0
  private let adapters = UnifiedAdapters.aggregate

  var canLoadMore: Bool { adapters.contains { hasMore[$0.platform] == true } }

  func loadIfNeeded() async {
    guard !hasLoaded else { return }
    await refresh()
  }

  func refresh() async {
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false; hasLoaded = true }
    var collected: [UnifiedPost] = []
    var newErrors: [UnifiedPlatform: String] = [:]
    await withTaskGroup(
      of: (UnifiedPlatform, Result<UnifiedPage, Error>).self
    ) { group in
      for adapter in adapters {
        group.addTask {
          do { return (adapter.platform, .success(try await adapter.page(cursor: nil))) }
          catch { return (adapter.platform, .failure(error)) }
        }
      }
      for await (platform, result) in group {
        switch result {
        case .success(let page):
          collected += page.items
          cursors[platform] = page.nextCursor
          hasMore[platform] = page.hasMore
        case .failure(let error):
          newErrors[platform] = error.localizedDescription
          hasMore[platform] = false
        }
      }
    }
    errors = newErrors
    items = merged(collected)
  }

  func loadMore() async {
    guard !isLoading, canLoadMore else { return }
    isLoading = true
    defer { isLoading = false }
    var collected = items
    await withTaskGroup(
      of: (UnifiedPlatform, Result<UnifiedPage, Error>).self
    ) { group in
      for adapter in adapters where hasMore[adapter.platform] == true {
        let cursor = cursors[adapter.platform] ?? nil
        group.addTask {
          do { return (adapter.platform, .success(try await adapter.page(cursor: cursor))) }
          catch { return (adapter.platform, .failure(error)) }
        }
      }
      for await (platform, result) in group {
        switch result {
        case .success(let page):
          collected += page.items
          cursors[platform] = page.nextCursor
          hasMore[platform] = page.hasMore
          errors[platform] = nil
        case .failure(let error):
          errors[platform] = error.localizedDescription
          hasMore[platform] = false
        }
      }
    }
    items = merged(collected)
  }

  func retry(_ platform: UnifiedPlatform) async {
    errors[platform] = nil
    hasMore[platform] = true
    if items.contains(where: { $0.id.platform == platform }) {
      await loadMore()
    } else {
      await refresh()
    }
  }

  private func merged(_ all: [UnifiedPost]) -> [UnifiedPost] {
    var seen = Set<String>()
    var deduped = all.filter { seen.insert($0.id.key).inserted }
    for index in deduped.indices where deduped[index].seq == 0 {
      seq += 1
      deduped[index].seq = seq
    }
    return deduped.sorted {
      switch ($0.createdAt, $1.createdAt) {
      case let (a?, b?): return a > b
      case (_?, nil): return true
      case (nil, _?): return false
      case (nil, nil): return $0.seq < $1.seq
      }
    }
  }
}

struct AggregateFeedView: View {
  let onOpen: (UnifiedPost) -> Void
  @State private var model = AggregateFeedModel()
  @State private var showingZhihuVerification = false

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 12) {
        ForEach(Array(model.errors.keys), id: \.self) { source in
          HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
            Text("\(source.rawValue)加载失败：\(model.errors[source] ?? "")")
              .font(.footnote)
              .lineLimit(2)
            Spacer()
            if source == .zhihu, ZhihuEntry.pendingVerificationURL != nil {
              Button("去验证") { showingZhihuVerification = true }
                .font(.footnote.weight(.semibold))
            }
            Button("重试") { Task { await model.retry(source) } }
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
        } else if model.hasLoaded, model.items.isEmpty {
          ContentUnavailableView(
            "暂无聚合内容", systemImage: "square.stack.3d.up",
            description: Text("登录微博、贴吧、知乎后，这里会混排三平台信息流"))
            .padding(.top, 60)
        } else if model.hasLoaded, !model.canLoadMore, !model.items.isEmpty {
          Text("没有更多了").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 12)
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 64)
      .padding(.bottom, 96)
    }
    .shellScrollCollapse()
    .background(Color(.systemBackground))
    .refreshable { await model.refresh() }
    .task { await model.loadIfNeeded() }
    .sheet(isPresented: $showingZhihuVerification, onDismiss: {
      Task { await model.retry(.zhihu) }
    }) {
      if let controller = ZhihuEntry.makeVerificationViewController() {
        HostedShellViewController(viewController: controller)
          .ignoresSafeArea()
      }
    }
  }
}

/// 壳层内嵌模块 VC 的通用宿主（聚合详情/设置/验证共用）。
struct HostedShellViewController: UIViewControllerRepresentable {
  let viewController: UIViewController
  func makeUIViewController(context: Context) -> UIViewController { viewController }
  func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}

// MARK: - 聚合消息（通知汇总入口）

struct AggregateFollowingView: View {
  let onOpen: (ShellPlatform) -> Void

  var body: some View {
    List {
      Section("消息") {
        row(.weibo, subtitle: "微博通知")
        row(.tieba, subtitle: "贴吧消息")
        HStack(spacing: 12) {
          icon(.zhihu)
          VStack(alignment: .leading, spacing: 2) {
            Text("知乎")
            Text("知乎++ 暂无通知接口").font(.footnote).foregroundStyle(.secondary)
          }
        }
      }
    }
    .safeAreaInset(edge: .top) { Color.clear.frame(height: 52) }
    .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 84) }
  }

  private func row(_ platform: ShellPlatform, subtitle: String) -> some View {
    Button { onOpen(platform) } label: {
      HStack(spacing: 12) {
        icon(platform)
        VStack(alignment: .leading, spacing: 2) {
          Text(platform.rawValue).foregroundStyle(.primary)
          Text(subtitle).font(.footnote).foregroundStyle(.secondary)
        }
        Spacer()
        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
      }
    }
  }

  private func icon(_ platform: ShellPlatform) -> some View {
    Image(systemName: platform.icon)
      .frame(width: 32, height: 32)
      .background(platform.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
      .foregroundStyle(platform.tint)
  }
}

// MARK: - 搜索（聚合汇总 / 贴吧搜索）

struct AggregateSearchView: View {
  let onOpenWeiboSearch: (String) -> Void
  let onOpenTiebaSearch: (String) -> Void
  let onOpenZhihuSearch: (String) -> Void
  @State private var weiboHot: [String] = []
  @State private var tiebaHot: [String] = []
  @State private var zhihuHot: [String] = []

  var body: some View {
    List {
      Section("微博热搜") {
        if weiboHot.isEmpty { Text("加载中…").foregroundStyle(.secondary) }
        ForEach(Array(weiboHot.prefix(10).enumerated()), id: \.offset) { index, word in
          Button { onOpenWeiboSearch(word) } label: { hotRow(index + 1, word) }
        }
      }
      Section("贴吧热门") {
        if tiebaHot.isEmpty { Text("加载中…").foregroundStyle(.secondary) }
        ForEach(Array(tiebaHot.prefix(10).enumerated()), id: \.offset) { index, word in
          Button { onOpenTiebaSearch(word) } label: { hotRow(index + 1, word) }
        }
      }
      Section("知乎热搜") {
        if zhihuHot.isEmpty { Text("加载中…").foregroundStyle(.secondary) }
        ForEach(Array(zhihuHot.prefix(10).enumerated()), id: \.offset) { index, word in
          Button { onOpenZhihuSearch(word) } label: { hotRow(index + 1, word) }
        }
      }
    }
    .safeAreaInset(edge: .top) { Color.clear.frame(height: 52) }
    .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 84) }
    .task {
      async let weibo = try? WeiboEntry.hotSearchWords()
      async let tieba = try? TiebaEntry.hotThreadTitles()
      async let zhihu = try? ZhihuEntry.hotSearchWords()
      weiboHot = await weibo ?? []
      tiebaHot = await tieba ?? []
      zhihuHot = await zhihu ?? []
    }
  }

  private func hotRow(_ rank: Int, _ word: String) -> some View {
    HStack(spacing: 12) {
      Text("\(rank)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        .frame(width: 22, alignment: .trailing)
      Text(word).foregroundStyle(.primary).lineLimit(1)
      Spacer()
    }
  }
}

struct TiebaSearchView: View {
  let onSearch: (String) -> Void
  @State private var query = ""
  @State private var hot: [String] = []

  var body: some View {
    List {
      Section {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("搜吧、搜帖、搜人", text: $query)
            .submitLabel(.search)
            .onSubmit { submit(query) }
          if !query.isEmpty {
            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
              .foregroundStyle(.secondary)
          }
        }
      }
      Section("热门") {
        if hot.isEmpty { Text("加载中…").foregroundStyle(.secondary) }
        ForEach(Array(hot.enumerated()), id: \.offset) { index, word in
          Button { submit(word) } label: {
            HStack(spacing: 12) {
              Text("\(index + 1)").font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
              Text(word).foregroundStyle(.primary).lineLimit(1)
              Spacer()
            }
          }
        }
      }
    }
    .safeAreaInset(edge: .top) { Color.clear.frame(height: 52) }
    .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 84) }
    .task { hot = (try? await TiebaEntry.hotThreadTitles()) ?? [] }
  }

  private func submit(_ keyword: String) {
    let trimmed = keyword.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return }
    onSearch(trimmed)
  }
}

// MARK: - 共用「我的」页
//
// 账号信息在上（微博/知乎/X/贴吧上下排列），贴吧关注的吧列表与一键签到在下；
// 右上角齿轮进共用设置（各平台设置入口汇总）。

struct ShellAccountRow: Identifiable {
  let platform: ShellPlatform
  var name: String?
  var avatarURL: URL?
  var isLoggedIn: Bool
  var detail: String?
  var id: String { platform.rawValue }
}

struct MyPageView: View {
  /// 点账号行：未登录直达该平台登录网页，已登录进账号管理/资料页。
  let onOpenAccount: (ShellPlatform, Bool) -> Void
  let onOpenForum: (TiebaForumSummary) -> Void
  let onSignAll: () -> Void

  @State private var accounts: [ShellAccountRow] = []
  @State private var forums: [TiebaForumSummary] = []
  @State private var forumsError: String?
  @State private var signText: String?
  @State private var showingSettings = false
  @State private var signObserver: UUID?

  var body: some View {
    List {
      Section("账号") {
        ForEach(accounts) { account in
          Button { onOpenAccount(account.platform, account.isLoggedIn) } label: {
            HStack(spacing: 12) {
              AsyncImage(url: account.avatarURL) { image in
                image.resizable().scaledToFill()
              } placeholder: {
                Image(systemName: account.platform.icon)
                  .frame(width: 40, height: 40)
                  .background(account.platform.tint.opacity(0.14), in: Circle())
                  .foregroundStyle(account.platform.tint)
              }
              .frame(width: 40, height: 40)
              .clipShape(Circle())

              VStack(alignment: .leading, spacing: 2) {
                Text(account.isLoggedIn ? (account.name ?? account.platform.rawValue) : "未登录")
                  .foregroundStyle(.primary)
                Text(account.detail ?? account.platform.rawValue)
                  .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
              }
              Spacer()
              Text(account.platform.rawValue)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(account.platform.tint.opacity(0.14), in: Capsule())
                .foregroundStyle(account.platform.tint)
              Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
          }
        }
      }

      Section {
        Button {
          onSignAll()
        } label: {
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
          Text("关注的吧加载失败：\(forumsError)").font(.footnote).foregroundStyle(.secondary)
        }
        ForEach(forums) { forum in
          Button { onOpenForum(forum) } label: {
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
      } header: {
        Text("贴吧 · 关注的吧")
      }
    }
    .safeAreaInset(edge: .top) {
      HStack {
        Text("我的").font(.largeTitle.bold())
        Spacer()
        Button { showingSettings = true } label: {
          Image(systemName: "gearshape")
            .font(.title3)
            .frame(width: 40, height: 40)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel("设置")
      }
      .padding(.horizontal, 20)
      .padding(.top, 52)
      .background(Color(.systemBackground).opacity(0.85))
    }
    .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 84) }
    .sheet(isPresented: $showingSettings) {
      UnifiedSettingsView(
        accounts: accounts,
        onOpenAccount: { platform, isLoggedIn in
          showingSettings = false
          onOpenAccount(platform, isLoggedIn)
        })
    }
    .task { await reload() }
    .refreshable { await reload() }
    .onAppear {
      signText = TiebaEntry.signProgressText()
      signObserver = TiebaEntry.addSignProgressObserver { text in
        signText = text
      }
    }
    .onDisappear {
      if let signObserver { TiebaEntry.removeSignProgressObserver(signObserver) }
      signObserver = nil
    }
  }

  private func reload() async {
    let weibo = WeiboEntry.accountSummary(feed: "weibo")
    let x = WeiboEntry.accountSummary(feed: "x")
    let tieba = await TiebaEntry.accountSummary()
    let zhihu = await ZhihuEntry.accountSummary()
    accounts = [
      ShellAccountRow(platform: .weibo, name: weibo.name, avatarURL: weibo.avatarURL,
                      isLoggedIn: weibo.isLoggedIn, detail: weibo.detail),
      ShellAccountRow(platform: .zhihu, name: zhihu.name, avatarURL: zhihu.avatarURL,
                      isLoggedIn: zhihu.isLoggedIn, detail: zhihu.detail),
      ShellAccountRow(platform: .x, name: x.name, avatarURL: x.avatarURL,
                      isLoggedIn: x.isLoggedIn, detail: x.detail),
      ShellAccountRow(platform: .tieba, name: tieba.name, avatarURL: tieba.avatarURL,
                      isLoggedIn: tieba.isLoggedIn, detail: tieba.detail),
    ]
    do {
      forums = try await TiebaEntry.followedForums()
      forumsError = nil
    } catch {
      forumsError = error.localizedDescription
    }
  }
}

// MARK: - 统一设置（一套新应用设置，不是四套）
//
// 外观/账号/内容/图片等共用项直接在本页控制并同步到各模块；
// 平台特有项收进对应分区，低频项经「更多设置」在本页导航栈内打开
// 模块设置页（仍是同一套设置界面，不再跳四个应用各自的设置）。

struct UnifiedSettingsView: View {
  let accounts: [ShellAccountRow]
  let onOpenAccount: (ShellPlatform, Bool) -> Void

  @Environment(\.dismiss) private var dismiss
  @AppStorage("shell.themeMode") private var themeMode = "system"
  @AppStorage(UnifiedSettings.showSensitiveMediaKey)
  private var showSensitiveMedia = false
  @State private var weibo = WeiboEntry.settingsSnapshot()
  @State private var zhihu = ZhihuEntry.settingsSnapshot()
  @State private var tiebaAutoSign = TiebaEntry.automaticSignEnabled
  @State private var confirmingClearCache = false

  var body: some View {
    NavigationStack {
      Form {
        Section("外观") {
          Picker("主题", selection: $themeMode) {
            Text("跟随系统").tag("system")
            Text("浅色").tag("light")
            Text("深色").tag("dark")
          }
          Picker("微博 / X 字号", selection: weiboBinding(\.textSize)) {
            Text("特小").tag("extraSmall")
            Text("小").tag("small")
            Text("标准").tag("standard")
            Text("大").tag("large")
            Text("特大").tag("extraLarge")
          }
          Stepper(value: zhihuFontBinding, in: 13...26, step: 1) {
            HStack {
              Text("知乎正文字号")
              Spacer()
              Text("\(Int(zhihu.fontSize))").foregroundStyle(.secondary)
            }
          }
        }

        Section("账号") {
          ForEach(accounts) { account in
            Button { onOpenAccount(account.platform, account.isLoggedIn) } label: {
              HStack(spacing: 12) {
                Image(systemName: account.platform.icon)
                  .frame(width: 32, height: 32)
                  .background(account.platform.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                  .foregroundStyle(account.platform.tint)
                VStack(alignment: .leading, spacing: 2) {
                  Text(account.platform.rawValue).foregroundStyle(.primary)
                  Text(account.isLoggedIn ? (account.name ?? "已登录") : "未登录，点击登录")
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
              }
            }
          }
        }

        Section("图片") {
          Picker("微博 / X 图片质量", selection: weiboBinding(\.imageQuality)) {
            Text("省流量").tag("dataSaver")
            Text("标准").tag("standard")
            Text("原图").tag("original")
          }
          Toggle("自动播放实况照片", isOn: weiboBoolBinding(\.autoplayLivePhotos))
          Picker("图片缓存上限", selection: weiboIntBinding(\.imageCacheLimitMB)) {
            ForEach([100, 300, 500, 1024], id: \.self) { mb in
              Text(mb >= 1024 ? "1 GB" : "\(mb) MB").tag(mb)
            }
          }
          Button("清除微博 / X 图片缓存") { confirmingClearCache = true }
            .badge(Text(weibo.imageCacheUsageText))
        }

        Section("内容过滤") {
          Toggle("显示被标记为敏感内容的媒体", isOn: $showSensitiveMedia)
          Toggle("知乎质量过滤", isOn: zhihuBoolBinding(\.qualityFilter))
          Toggle("屏蔽知乎盐选付费内容", isOn: zhihuBoolBinding(\.blockPaidContent))
          Toggle("显示被屏蔽内容占位", isOn: zhihuBoolBinding(\.showFilteredPlaceholder))
          LabeledContent("微博 / X 过滤关键词", value: "\(weibo.filterKeywordCount) 个")
          LabeledContent("知乎屏蔽词", value: "\(zhihu.blockedKeywordCount) 个")
        }

        Section("贴吧") {
          Toggle("每日自动签到", isOn: $tiebaAutoSign)
            .onChange(of: tiebaAutoSign) { _, enabled in
              TiebaEntry.setAutomaticSignEnabled(enabled)
            }
        }

        Section("更多设置") {
          NavigationLink("微博 / X 更多设置") {
            CachedHostedViewController(make: { WeiboEntry.makeSettingsViewController() })
              .ignoresSafeArea(.container, edges: .bottom)
              .navigationTitle("微博 / X 设置")
              .navigationBarTitleDisplayMode(.inline)
          }
          NavigationLink("贴吧更多设置") {
            CachedHostedViewController(make: { TiebaEntry.makeSettingsViewController(onClose: {}) })
              .ignoresSafeArea(.container, edges: .bottom)
              .navigationTitle("贴吧设置")
              .navigationBarTitleDisplayMode(.inline)
          }
          NavigationLink("知乎更多设置") {
            CachedHostedViewController(make: { ZhihuEntry.makeSettingsViewController(onClose: {}) })
              .ignoresSafeArea(.container, edges: .bottom)
              .navigationTitle("知乎设置")
              .navigationBarTitleDisplayMode(.inline)
          }
        }

        Section("关于") {
          LabeledContent(
            "Swift 版本",
            value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
              as? String ?? "-")
          Text("贴吧 + 知乎 + 微博/X 三合一，自用侧载。整体 AGPL-3.0，各平台模块保留原项目版权与许可证。")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }
      .navigationTitle("设置")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
        }
      }
      .confirmationDialog("清除图片缓存", isPresented: $confirmingClearCache, titleVisibility: .visible) {
        Button("清除", role: .destructive) {
          Task {
            await WeiboEntry.clearImageCache()
            weibo = WeiboEntry.settingsSnapshot()
          }
        }
      } message: {
        Text("已下载的微博 / X 图片会被删除，之后浏览时重新下载。")
      }
      .onChange(of: themeMode) { _, mode in
        WeiboEntry.updateSettings(themeMode: mode)
        TiebaEntry.setAppearance(rawValue: mode)
      }
      .onAppear {
        weibo = WeiboEntry.settingsSnapshot()
        zhihu = ZhihuEntry.settingsSnapshot()
        tiebaAutoSign = TiebaEntry.automaticSignEnabled
      }
    }
  }

  // MARK: 绑定（改动即同步模块）

  private func weiboBinding(_ key: WritableKeyPath<WeiboSettingsSnapshot, String>) -> Binding<String> {
    Binding(
      get: { weibo[keyPath: key] },
      set: { value in
        weibo[keyPath: key] = value
        WeiboEntry.updateSettings(
          textSize: key == \.textSize ? value : nil,
          imageQuality: key == \.imageQuality ? value : nil)
      })
  }

  private func weiboBoolBinding(_ key: WritableKeyPath<WeiboSettingsSnapshot, Bool>) -> Binding<Bool> {
    Binding(
      get: { weibo[keyPath: key] },
      set: { value in
        weibo[keyPath: key] = value
        WeiboEntry.updateSettings(autoplayLivePhotos: value)
      })
  }

  private func weiboIntBinding(_ key: WritableKeyPath<WeiboSettingsSnapshot, Int>) -> Binding<Int> {
    Binding(
      get: { weibo[keyPath: key] },
      set: { value in
        weibo[keyPath: key] = value
        WeiboEntry.updateSettings(imageCacheLimitMB: value)
      })
  }

  private func zhihuBoolBinding(_ key: WritableKeyPath<ZhihuSettingsSnapshot, Bool>) -> Binding<Bool> {
    Binding(
      get: { zhihu[keyPath: key] },
      set: { value in
        zhihu[keyPath: key] = value
        ZhihuEntry.updateSettings(
          qualityFilter: key == \.qualityFilter ? value : nil,
          blockPaidContent: key == \.blockPaidContent ? value : nil,
          showFilteredPlaceholder: key == \.showFilteredPlaceholder ? value : nil)
      })
  }

  private var zhihuFontBinding: Binding<Double> {
    Binding(
      get: { zhihu.fontSize },
      set: { value in
        zhihu.fontSize = value
        ZhihuEntry.updateSettings(fontSize: value)
      })
  }
}

/// 只创建一次的模块 VC 宿主（设置子页等），重渲染不重置其导航栈。
struct CachedHostedViewController: View {
  let make: @MainActor () -> UIViewController
  @State private var controller: UIViewController?

  var body: some View {
    Group {
      if let controller {
        HostedShellViewController(viewController: controller)
      } else {
        ProgressView()
      }
    }
    .onAppear {
      if controller == nil { controller = make() }
    }
  }
}
