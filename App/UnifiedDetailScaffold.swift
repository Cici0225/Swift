// 统一详情骨架（2026-12-23 彻底统一）：微博/知乎/X 三份详情
// 共用一份骨架——ScrollView 版式/顶底栏装配/话题作者路由/
// 错误 alert/评论 composer/视频 cover/本地收藏/加载错误行。
// 平台差异只剩内容槽与动作闭包（正文形态、计数、点赞语义、
// 评论计数公式），不在骨架内写平台 switch。
import AVKit
import SwiftUI

/// 进帖 zoom 转场命名空间（2026-12-23 参考视频大改）：根视图
/// 注入，信息流卡片媒体区 matchedTransitionSource、详情
/// navigationTransition(.zoom) 共用，点卡片图放大进详情、
/// 返回缩回原图（系统原生转场，不手搓动画）。
private struct HeroNamespaceKey: EnvironmentKey {
  static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
  var heroNamespace: Namespace.ID? {
    get { self[HeroNamespaceKey.self] }
    set { self[HeroNamespaceKey.self] = newValue }
  }
}

/// 详情 zoom 转场一份：有图帖从卡片图放大进入，无图/无
/// 命名空间走系统默认 push。
struct DetailZoomTransition: ViewModifier {
  let post: UnifiedPost
  @Environment(\.heroNamespace) private var namespace

  func body(content: Content) -> some View {
    if let namespace, !post.media.isEmpty {
      content.navigationTransition(
        .zoom(sourceID: post.id.key, in: namespace))
    } else {
      content
    }
  }
}

/// 详情计数条数据项（赞/踩/转发/回答数等，动作在平台闭包）。
struct DetailCountItem: Identifiable {
  let id: String
  let icon: String
  var text: String? = nil
  var activeColor: Color? = nil
  var action: (() -> Void)? = nil
}

/// 计数条一份版式：平台独有计数放左，trailing 槽统一放时间
/// （2026-12-23 用户定，四平台同位置；贴吧在 ThreadPostMetadataView
/// 同口径：地点+回复左、时间右）。
struct UnifiedDetailCountsBar<Trailing: View>: View {
  let items: [DetailCountItem]
  @ViewBuilder var trailing: () -> Trailing

  var body: some View {
    HStack(spacing: 20) {
      ForEach(items) { item in
        if let action = item.action {
          Button(action: action) { label(item) }
            .foregroundStyle(item.activeColor ?? .primary)
        } else {
          label(item)
        }
      }
      Spacer()
      trailing()
    }
    .font(.subheadline)
    .foregroundStyle(.secondary)
    .padding(.vertical, 4)
  }

  @ViewBuilder
  private func label(_ item: DetailCountItem) -> some View {
    if let text = item.text {
      Label(text, systemImage: item.icon)
    } else {
      Image(systemName: item.icon)
    }
  }
}

extension UnifiedDetailCountsBar where Trailing == EmptyView {
  init(items: [DetailCountItem]) {
    self.items = items
    self.trailing = { EmptyView() }
  }
}

/// 评论 composer 一份：发送中态/防重复/失败保留输入统一语义
/// （知乎原无 sending 态可重复发送，统一后获得防重复）。
struct UnifiedComposerSheet: View {
  let placeholder: String
  let title: String
  @Binding var text: String
  @Binding var isPresented: Bool
  let onSend: () async -> Bool

  @State private var sending = false

  var body: some View {
    NavigationStack {
      Form {
        TextField(placeholder, text: $text, axis: .vertical)
          .lineLimit(6...12)
      }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { isPresented = false }
            .disabled(sending)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(sending ? "发送中…" : "发送") {
            sending = true
            Task {
              let ok = await onSend()
              sending = false
              if ok { isPresented = false }
            }
          }
          .disabled(
            sending
              || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}

/// 详情加载错误行（微博/X 内联形态一份）。
struct DetailLoadErrorRow: View {
  let message: String
  let onRetry: () -> Void

  var body: some View {
    InlineErrorBar(message: "详情加载失败：\(message)", onRetry: onRetry)
  }
}

/// 统一详情骨架。content/bottom 收 ScrollViewProxy（滚到评论锚点）。
struct UnifiedDetailScaffold<Content: View, Bottom: View>: View {
  let author: UnifiedAuthor
  let platformLabel: String
  var rightTitle: String? = nil
  var rightTopics: [String] = []
  let onAuthor: () -> Void
  let onRight: (String) -> Void
  @Binding var topicRoute: UnifiedTopicRoute?
  @Binding var authorRoute: UnifiedAuthorRoute?
  @Binding var actionError: String?
  @Binding var playingVideo: URL?
  let load: () async -> Void
  /// 右上统一菜单的帖子（搜索/刷新/保存本地/复制/浏览器/分享）。
  var menuPost: UnifiedPost? = nil
  /// 右话题胶囊收藏星钮（知乎话题本地关注）；nil 不显示。
  var rightCollected: Bool? = nil
  var onToggleRightCollect: (() -> Void)? = nil
  var onAppearExtra: () -> Void = {}
  @ViewBuilder let content: (ScrollViewProxy) -> Content
  @ViewBuilder let bottom: (ScrollViewProxy) -> Bottom

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          content(proxy)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 40)
      }
      .background(Color(.systemBackground))
      // 帖子详情不要毛玻璃蒙版（2026-12-23 用户定）：关系统
      // scroll edge 渐进模糊，内容滚到顶/底栏下不渐糊；
      // 首页/关注/我的/搜索四页顶栏毛玻璃过渡保留
      // （ShellTopBar.topMask），控件液态玻璃保留。
      .scrollEdgeEffectHidden(true, for: .top)
      .scrollEdgeEffectHidden(true, for: .bottom)
      .unifiedDetailTopBar(
        author: author, platformLabel: platformLabel,
        rightTitle: rightTitle, rightTopics: rightTopics,
        onAuthor: onAuthor, onRight: onRight,
        menuPost: menuPost,
        onRefresh: { Task { await load() } },
        onSearch: {
          let name = rightTitle ?? menuPost?.title ?? author.name
          topicRoute = UnifiedTopicRoute(
            name: name,
            scope: menuPost?.id.platform == .x ? .x : .combined)
        },
        rightCollected: rightCollected,
        onToggleRightCollect: onToggleRightCollect)
      .safeAreaInset(edge: .bottom) {
        bottom(proxy)
      }
    }
    .task { await load() }
    .onAppear { onAppearExtra() }
    .navigationDestination(item: $topicRoute) { route in
      UnifiedTopicDestinationView(route: route)
    }
    .navigationDestination(item: $authorRoute) { route in
      UnifiedAuthorDestinationView(route: route)
    }
    .errorAlert($actionError)
    .fullScreenCover(item: Binding(
      get: { playingVideo.map { IdentifiedVideoURL(url: $0) } },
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
}

private struct IdentifiedVideoURL: Identifiable {
  let url: URL
  var id: String { url.absoluteString }
}
