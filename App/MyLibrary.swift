// 我的页资料库（2026-12-23 我的页重构）：浏览历史 / 我的收藏 /
// 离线缓存全平台统一快照仓 + 主题色。快照存 UnifiedPost
// （Codable），列表直接渲染统一卡片、点开走统一详情目的地，
// 四平台同形态，不再只有贴吧有本地保存。
import SwiftUI
import TiebaModule

// MARK: - 主题色（设置·外观：蓝/黄/深蓝/灰/RGB 取色器）

enum ThemeColorOption: String, CaseIterable {
  case blue, yellow, deepBlue, gray, custom

  var label: String {
    switch self {
    case .blue: return "蓝"
    case .yellow: return "黄"
    case .deepBlue: return "深蓝"
    case .gray: return "灰"
    case .custom: return "自定义"
    }
  }

  /// 预设色；custom 读用户取色器存的 hex。
  var color: Color {
    switch self {
    case .blue: return .blue
    case .yellow: return .yellow
    case .deepBlue: return Color(red: 0.05, green: 0.18, blue: 0.55)
    case .gray: return .gray
    case .custom:
      let hex = UserDefaults.standard.string(
        forKey: UnifiedSettings.themeColorCustomKey) ?? ""
      return Color(hex: hex) ?? .blue
    }
  }

  static var current: ThemeColorOption {
    ThemeColorOption(
      rawValue: UserDefaults.standard.string(
        forKey: UnifiedSettings.themeColorKey) ?? "") ?? .blue
  }
}

extension Color {
  /// "#RRGGBB" → Color；非法返回 nil。
  init?(hex: String) {
    var value = hex.trimmingCharacters(in: .whitespaces)
    if value.hasPrefix("#") { value.removeFirst() }
    guard value.count == 6, let rgb = UInt64(value, radix: 16) else {
      return nil
    }
    self.init(
      red: Double((rgb >> 16) & 0xFF) / 255,
      green: Double((rgb >> 8) & 0xFF) / 255,
      blue: Double(rgb & 0xFF) / 255)
  }

  /// Color → "#RRGGBB"（取色器落盘用）。
  var hexString: String {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
    return String(
      format: "#%02X%02X%02X",
      Int((r * 255).rounded()), Int((g * 255).rounded()),
      Int((b * 255).rounded()))
  }
}

// MARK: - 快照仓（历史/离线共用一份形态）

struct LibraryEntry: Codable, Identifiable {
  var post: UnifiedPost
  var savedAt: Date
  var id: String { post.id.key }
}

/// 按 platform:rawID 索引的快照仓：存/删/列（新→旧）。
enum PostSnapshotStore {
  static func entries(key: String) -> [LibraryEntry] {
    let all = DefaultsJSONStore.load([String: LibraryEntry].self, key: key) ?? [:]
    return all.values.sorted { $0.savedAt > $1.savedAt }
  }

  static func contains(key: String, post: UnifiedPost) -> Bool {
    (DefaultsJSONStore.load([String: LibraryEntry].self, key: key) ?? [:])[
      post.id.key] != nil
  }

  static func put(key: String, post: UnifiedPost, cap: Int? = nil) {
    var all = DefaultsJSONStore.load([String: LibraryEntry].self, key: key) ?? [:]
    var snapshot = post
    snapshot.pushID = nil
    all[post.id.key] = LibraryEntry(post: snapshot, savedAt: Date())
    if let cap, all.count > cap {
      for entry in all.values.sorted(by: { $0.savedAt > $1.savedAt })
        .dropFirst(cap)
      {
        all.removeValue(forKey: entry.id)
      }
    }
    DefaultsJSONStore.save(all, key: key)
  }

  @discardableResult
  static func toggle(key: String, post: UnifiedPost) -> Bool {
    if contains(key: key, post: post) {
      remove(key: key, post: post)
      return false
    }
    put(key: key, post: post)
    return true
  }

  static func remove(key: String, post: UnifiedPost) {
    var all = DefaultsJSONStore.load([String: LibraryEntry].self, key: key) ?? [:]
    all.removeValue(forKey: post.id.key)
    if all.isEmpty {
      DefaultsJSONStore.remove(key: key)
    } else {
      DefaultsJSONStore.save(all, key: key)
    }
  }

  static func clear(key: String) {
    DefaultsJSONStore.remove(key: key)
  }
}

/// 浏览历史：统一详情目的地打开即记（四平台，含贴吧原生详情），
/// 同帖重复打开只更新时间置顶，上限 200 条。
enum BrowsingHistoryStore {
  private static let key = UnifiedSettings.browsingHistoryKey
  static func record(_ post: UnifiedPost) {
    PostSnapshotStore.put(key: key, post: post, cap: 200)
  }
  static func entries() -> [LibraryEntry] { PostSnapshotStore.entries(key: key) }
  static func remove(_ post: UnifiedPost) {
    PostSnapshotStore.remove(key: key, post: post)
  }
  static func clear() { PostSnapshotStore.clear(key: key) }
}

/// 离线缓存：详情菜单「保存到本地」全平台快照（此前只有贴吧
/// 原生保存、壳层菜单误用本地收藏仓）。贴吧原生离线帖子仍在
/// TiebaEntry.savedThreads，离线页一并列出。
enum OfflineCacheStore {
  private static let key = UnifiedSettings.offlineCacheKey
  static func isSaved(_ post: UnifiedPost) -> Bool {
    PostSnapshotStore.contains(key: key, post: post)
  }
  @discardableResult
  static func toggle(_ post: UnifiedPost) -> Bool {
    PostSnapshotStore.toggle(key: key, post: post)
  }
  static func entries() -> [LibraryEntry] { PostSnapshotStore.entries(key: key) }
  static func remove(_ post: UnifiedPost) {
    PostSnapshotStore.remove(key: key, post: post)
  }
  static func clear() { PostSnapshotStore.clear(key: key) }
}

// MARK: - 资料库列表页（历史/收藏/离线共用一份）

struct LibraryPostListView: View {
  let title: String
  let emptyTitle: String
  let emptyIcon: String
  let emptyDescription: String
  let load: () -> [LibraryEntry]
  let remove: (UnifiedPost) -> Void
  var clearAll: (() -> Void)? = nil
  /// 列表尾追加区（离线页贴吧原生保存入口）。
  var footer: (() -> AnyView)? = nil

  @State private var entries: [LibraryEntry] = []
  @State private var selectedPost: UnifiedPost?
  @State private var confirmingClear = false

  var body: some View {
    List {
      if entries.isEmpty {
        ContentUnavailableView(
          emptyTitle, systemImage: emptyIcon,
          description: Text(emptyDescription))
          .listRowSeparator(.hidden)
      }
      ForEach(entries) { entry in
        VStack(alignment: .leading, spacing: 2) {
          UnifiedPostCard(post: entry.post) {
            selectedPost = entry.post.freshPushCopy()
          }
          Text(entry.savedAt, format: .dateTime.month().day().hour().minute())
            .font(.caption).foregroundStyle(.tertiary)
            .padding(.leading, 52)
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
        .listRowSeparator(.hidden)
        .swipeActions(edge: .trailing) {
          Button(role: .destructive) {
            remove(entry.post)
            entries = load()
          } label: {
            Image(systemName: "trash")
          }
          .accessibilityLabel("删除")
        }
      }
      if let footer {
        footer()
      }
    }
    .listStyle(.plain)
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if clearAll != nil, !entries.isEmpty {
        Button("清空", role: .destructive) { confirmingClear = true }
      }
    }
    .confirmationDialog(
      "清空\(title)？", isPresented: $confirmingClear, titleVisibility: .visible
    ) {
      Button("清空", role: .destructive) {
        clearAll?()
        entries = load()
      }
      Button("取消", role: .cancel) {}
    }
    .navigationDestination(item: $selectedPost) { post in
      UnifiedDetailDestination(
        post: post,
        onOpenRelated: { selectedPost = $0.freshPushCopy() },
        onClose: { selectedPost = nil })
    }
    .onAppear { entries = load() }
  }
}

struct BrowsingHistoryView: View {
  var body: some View {
    LibraryPostListView(
      title: "浏览历史",
      emptyTitle: "暂无浏览历史", emptyIcon: "clock.arrow.circlepath",
      emptyDescription: "打开过的帖子会出现在这里，四平台都在。",
      load: { BrowsingHistoryStore.entries() },
      remove: { BrowsingHistoryStore.remove($0) },
      clearAll: { BrowsingHistoryStore.clear() })
  }
}

/// 我的收藏：微博/X 本地收藏 + 知乎收藏时同步记的快照同列；
/// 贴吧收藏走原生接口、暂不在此列（见离线缓存贴吧区）。
struct MyFavoritesView: View {
  var body: some View {
    LibraryPostListView(
      title: "我的收藏",
      emptyTitle: "暂无收藏", emptyIcon: "star",
      emptyDescription: "在详情点收藏后，会保存在本机这里。",
      load: {
        LocalCollectionStore.all().map {
          LibraryEntry(post: $0, savedAt: $0.createdAt ?? .distantPast)
        }
      },
      remove: { _ = LocalCollectionStore.toggle($0) })
  }
}

/// 离线缓存：壳层全平台快照 + 贴吧原生离线帖子入口同页。
struct OfflineCacheView: View {
  var body: some View {
    LibraryPostListView(
      title: "离线缓存",
      emptyTitle: "暂无离线缓存", emptyIcon: "arrow.down.doc",
      emptyDescription: "在帖子页右上角菜单选「保存到本地」，四平台都可离线看快照。",
      load: { OfflineCacheStore.entries() },
      remove: { OfflineCacheStore.remove($0) },
      clearAll: { OfflineCacheStore.clear() },
      footer: {
        AnyView(
          Section {
            NavigationLink {
              TiebaSavedThreadsSettingsView {}
            } label: {
              HStack {
                Text("贴吧离线帖子")
                Spacer()
                Text("\(TiebaEntry.savedThreads().count) 个")
                  .foregroundStyle(.secondary)
              }
            }
          } header: {
            Text("贴吧原生保存")
          })
      })
  }
}
