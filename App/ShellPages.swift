// 壳层共用页面：聚合混排流 / 聚合关注 / 聚合搜索 / 共用「我的」。
// 自旧壳 TiebaLite/ShellPages.swift 复制，适配新贴吧模块：
// import TiebaNative -> TiebaModule、TiebaShellBridge -> TiebaEntry、
// accountSummary() 改为 async；一键签到经 onSignAll 回调走
// TiebaEntry.startSignAll()（无 presenter 参数）。
// 注：TiebaSearchView 保留备用——当前底栏「搜索」在贴吧平台直接切
// TiebaShellController.selected = .search（贴吧模块自带搜索页），
// 聚合搜索点贴吧热词走 TiebaEntry.openSearch(keyword:)。
import SwiftUI
import TiebaModule
import WeiboModule
import ZhihuModule

// MARK: - 聚合统一卡片模型
//
// 三平台适配器（各模块门面）把微博关注流 / 贴吧关注吧动态 / 知乎推荐流
// 投影成同一形状，壳层在此混排。统一卡片组件按贴吧设计语言
// （间距 / 圆角 / 字号层级 / 图片网格 / 玻璃材质）用 SwiftUI 实现，
// 先在聚合页落地；后续替换微博/知乎/X 列表卡片时复用同一组件。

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

struct ShellFeedItem: Identifiable, Hashable {
  let id: String  // "<platform>:<rawID>"
  let platform: ShellPlatform
  let rawID: String
  let owner: String  // 微博多账号详情路由需要，其余为空
  let authorName: String
  let avatarURL: URL?
  let date: Date?
  let title: String
  let text: String
  let imageURLs: [URL]
  let sourceLabel: String
  var seq: Int = 0  // 拉取顺序，时间缺失时保持稳定排序
}

/// 统一卡片：作者行 + 来源标记 + 标题/正文 + 图片网格。
struct ShellFeedCard: View {
  let item: ShellFeedItem

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        AsyncImage(url: item.avatarURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Image(systemName: "person.crop.circle.fill")
            .resizable()
            .foregroundStyle(.secondary)
        }
        .frame(width: 36, height: 36)
        .clipShape(Circle())

        VStack(alignment: .leading, spacing: 1) {
          Text(item.authorName.isEmpty ? item.sourceLabel : item.authorName)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
          if let date = item.date {
            Text(date, style: .relative)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        Spacer()
        Text(item.sourceLabel)
          .font(.caption2.weight(.semibold))
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(item.platform.tint.opacity(0.14), in: Capsule())
          .foregroundStyle(item.platform.tint)
      }

      if !item.title.isEmpty {
        Text(item.title)
          .font(.headline)
          .lineLimit(3)
      }
      if !item.text.isEmpty, item.text != item.title {
        Text(item.text)
          .font(.body)
          .foregroundStyle(.primary.opacity(0.88))
          .lineLimit(item.title.isEmpty ? 6 : 3)
      }

      if !item.imageURLs.isEmpty {
        ShellImageGrid(urls: item.imageURLs)
      }
    }
    .padding(14)
    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16))
  }
}

struct ShellImageGrid: View {
  let urls: [URL]

  var body: some View {
    let shown = Array(urls.prefix(9))
    if shown.count == 1 {
      image(shown[0], aspect: 16.0 / 9.0)
    } else {
      let columns = shown.count == 2 || shown.count == 4 ? 2 : 3
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns),
        spacing: 4
      ) {
        ForEach(Array(shown.enumerated()), id: \.offset) { _, url in
          image(url, aspect: 1)
        }
      }
    }
  }

  private func image(_ url: URL, aspect: CGFloat) -> some View {
    AsyncImage(url: url) { image in
      image.resizable().scaledToFill()
    } placeholder: {
      Color(.tertiarySystemFill)
    }
    .aspectRatio(aspect, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .clipped()
  }
}

// MARK: - 聚合混排流

@MainActor
@Observable
final class AggregateFeedModel {
  private(set) var items: [ShellFeedItem] = []
  private(set) var errors: [ShellPlatform: String] = [:]
  private(set) var isLoading = false
  private(set) var hasLoaded = false

  private var cursors: [ShellPlatform: String?] = [:]
  private var hasMore: [ShellPlatform: Bool] = [:]
  private var seq = 0
  private let sources: [ShellPlatform] = [.weibo, .tieba, .zhihu]

  var canLoadMore: Bool { sources.contains { hasMore[$0] == true } }

  func loadIfNeeded() async {
    guard !hasLoaded else { return }
    await refresh()
  }

  func refresh() async {
    guard !isLoading else { return }
    isLoading = true
    defer { isLoading = false; hasLoaded = true }
    var collected: [ShellFeedItem] = []
    var newErrors: [ShellPlatform: String] = [:]
    await withTaskGroup(of: (ShellPlatform, Result<([ShellFeedItem], String?, Bool), Error>).self) { group in
      for source in sources {
        group.addTask { @MainActor in
          do { return (source, .success(try await self.fetch(source, cursor: nil))) }
          catch { return (source, .failure(error)) }
        }
      }
      for await (source, result) in group {
        switch result {
        case .success(let (pageItems, cursor, more)):
          collected += pageItems
          cursors[source] = cursor
          hasMore[source] = more
        case .failure(let error):
          newErrors[source] = error.localizedDescription
          hasMore[source] = false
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
    await withTaskGroup(of: (ShellPlatform, Result<([ShellFeedItem], String?, Bool), Error>).self) { group in
      for source in sources where hasMore[source] == true {
        let cursor = cursors[source] ?? nil
        group.addTask { @MainActor in
          do { return (source, .success(try await self.fetch(source, cursor: cursor))) }
          catch { return (source, .failure(error)) }
        }
      }
      for await (source, result) in group {
        switch result {
        case .success(let (pageItems, cursor, more)):
          collected += pageItems
          cursors[source] = cursor
          hasMore[source] = more
          errors[source] = nil
        case .failure(let error):
          errors[source] = error.localizedDescription
          hasMore[source] = false
        }
      }
    }
    items = merged(collected)
  }

  func retry(_ source: ShellPlatform) async {
    errors[source] = nil
    hasMore[source] = true
    if items.contains(where: { $0.platform == source }) {
      await loadMore()
    } else {
      await refresh()
    }
  }

  private func merged(_ all: [ShellFeedItem]) -> [ShellFeedItem] {
    var seen = Set<String>()
    let deduped = all.filter { seen.insert($0.id).inserted }
    return deduped.sorted {
      switch ($0.date, $1.date) {
      case let (a?, b?): return a > b
      case (_?, nil): return true
      case (nil, _?): return false
      case (nil, nil): return $0.seq < $1.seq
      }
    }
  }

  private func fetch(
    _ source: ShellPlatform, cursor: String?
  ) async throws -> ([ShellFeedItem], String?, Bool) {
    switch source {
    case .weibo:
      let page = try await WeiboEntry.aggregatePage(cursor: cursor)
      return (page.items.map { item in
        seq += 1
        return ShellFeedItem(
          id: "weibo:\(item.id)", platform: .weibo, rawID: item.id, owner: item.owner,
          authorName: item.authorName, avatarURL: item.avatarURL, date: item.date,
          title: item.title, text: item.text, imageURLs: item.imageURLs,
          sourceLabel: item.sourceLabel, seq: seq)
      }, page.nextCursor, page.hasMore)
    case .tieba:
      let page = try await TiebaEntry.aggregatePage(cursor: cursor)
      return (page.items.map { item in
        seq += 1
        return ShellFeedItem(
          id: "tieba:\(item.id)", platform: .tieba, rawID: item.id, owner: "",
          authorName: item.authorName, avatarURL: item.avatarURL, date: item.date,
          title: item.title, text: item.text, imageURLs: item.imageURLs,
          sourceLabel: item.sourceLabel, seq: seq)
      }, page.nextCursor, page.hasMore)
    case .zhihu:
      let page = try await ZhihuEntry.aggregatePage(cursor: cursor)
      return (page.items.map { item in
        seq += 1
        return ShellFeedItem(
          id: "zhihu:\(item.id)", platform: .zhihu, rawID: item.id, owner: "",
          authorName: item.authorName, avatarURL: item.avatarURL, date: item.date,
          title: item.title, text: item.text, imageURLs: item.imageURLs,
          sourceLabel: item.sourceLabel, seq: seq)
      }, page.nextCursor, page.hasMore)
    case .aggregate, .x:
      return ([], nil, false)
    }
  }
}

struct AggregateFeedView: View {
  let onOpen: (ShellFeedItem) -> Void
  @State private var model = AggregateFeedModel()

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
            Button("重试") { Task { await model.retry(source) } }
              .font(.footnote.weight(.semibold))
          }
          .padding(12)
          .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        }

        ForEach(model.items) { item in
          Button { onOpen(item) } label: { ShellFeedCard(item: item) }
            .buttonStyle(.plain)
            .onAppear {
              if item.id == model.items.last?.id {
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
    .background(Color(.systemBackground))
    .refreshable { await model.refresh() }
    .task { await model.loadIfNeeded() }
  }
}

// MARK: - 聚合关注（通知汇总入口）

struct AggregateFollowingView: View {
  let onOpen: (ShellPlatform) -> Void

  var body: some View {
    List {
      Section("通知") {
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
  let onOpenZhihuSearch: () -> Void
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
          Button { onOpenZhihuSearch() } label: { hotRow(index + 1, word) }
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
  let onOpenAccount: (ShellPlatform) -> Void
  let onOpenSettings: (ShellPlatform) -> Void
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
          Button { onOpenAccount(account.platform) } label: {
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
      NavigationStack {
        List {
          ForEach([ShellPlatform.weibo, .tieba, .zhihu, .x], id: \.self) { platform in
            Button {
              showingSettings = false
              onOpenSettings(platform)
            } label: {
              HStack(spacing: 12) {
                Image(systemName: platform.icon)
                  .frame(width: 32, height: 32)
                  .background(platform.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                  .foregroundStyle(platform.tint)
                Text("\(platform.rawValue)设置").foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
              }
            }
          }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
      }
      .presentationDetents([.medium])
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
