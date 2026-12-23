// 统一详情控件（第 6 步，参考 XHSNative 详情形态，用户 2026-12-22 定）：
// 顶部系统返回+作者胶囊（点头像进主页位）、右胶囊同一样式同一按钮位
// （贴吧=进吧，微博/X=话题，知乎=话题/问题；不要分享）；
// 底部固定评论长胶囊+点赞+收藏+看评论（带计数）。
// 正文下平台独有区由各详情页自己放（知乎赞/踩、微博排序等）。
import Observation
import SwiftUI
import UIKit

/// 壳层 chrome 显隐统一计数（2026-12-23 逻辑错误修复）：
/// 详情/作者/话题无论从首页 path push，还是卡片内
/// navigationDestination(item:) push（用户页进置顶微博），
/// 都在此登记；壳层顶栏/底栏只认 count>0，不再只认首页
/// path 非空。嵌套 push 计数叠加，逐层 pop 逐层减。
@MainActor
@Observable
final class ShellChromeVisibility {
  static let shared = ShellChromeVisibility()
  private(set) var pushedCount = 0
  func push() { pushedCount += 1 }
  func pop() { pushedCount = max(0, pushedCount - 1) }
}

extension View {
  /// pushed 页登记：出现藏壳层顶/底栏，消失恢复。
  /// 详情目的地与作者/话题目的地统一挂此修饰。
  ///
  /// 时机（2026-12-23 真机视频）：旧写法 onAppear/onDisappear
  /// 计数，onDisappear 在 pop 转场结束后才触发，顶/底栏等
  /// 转场播完还迟一拍才无动画蹦出来。改探针 VC 的
  /// viewWillAppear/viewWillDisappear：pop 转场一开始就减计数，
  /// 壳层顶/底栏立刻复现（无动画，用户定），侧滑中露出的
  /// 根页上已经有顶/底栏；侧滑取消时 willAppear 重新计数。
  func hidesShellChrome() -> some View {
    background { ShellChromeProbe().allowsHitTesting(false) }
      .toolbar(.hidden, for: .tabBar)
  }
}

/// 零尺寸探针 VC：只借生命周期时机登记 pushed 计数，
/// 不绘制、不拦截触摸。counted 防重复增减：被下一页盖住
/// 时 willDisappear 不减（祖先未 movingFromParent），
/// 揭开时 willAppear 不重复加（counted 仍 true）；
/// 探针被拆（dismantle）时若仍计数则补减防泄漏。
private struct ShellChromeProbe: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> ProbeViewController {
    ProbeViewController()
  }

  func updateUIViewController(
    _ uiViewController: ProbeViewController, context: Context
  ) {}

  static func dismantleUIViewController(
    _ uiViewController: ProbeViewController, coordinator: ()
  ) {
    MainActor.assumeIsolated { uiViewController.uncountIfNeeded() }
  }

  @MainActor
  final class ProbeViewController: UIViewController {
    private var counted = false

    override func loadView() {
      let view = UIView()
      view.backgroundColor = .clear
      view.isUserInteractionEnabled = false
      self.view = view
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      guard !counted else { return }
      counted = true
      ShellChromeVisibility.shared.push()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      // 只有真正离开（pop/dismiss）才减；被 push 盖住、
      // 被 sheet 盖住时祖先两标志皆 false，保持计数。
      var ancestor: UIViewController? = self
      while let candidate = ancestor {
        if candidate.isMovingFromParent || candidate.isBeingDismissed {
          uncountIfNeeded()
          return
        }
        ancestor = candidate.parent
      }
    }

    func uncountIfNeeded() {
      guard counted else { return }
      counted = false
      ShellChromeVisibility.shared.pop()
    }
  }
}

extension UnifiedPost {
  /// 正文中的 #话题#（微博/X 右胶囊位；多 tag 显示首个、长按展开）。
  var topics: [String] {
    var seen = Set<String>()
    return body.segments.compactMap { segment in
      guard case .topic(let text) = segment else { return nil }
      let name = text.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
      return seen.insert(name).inserted ? name : nil
    }
  }
}

/// 详情顶部双胶囊（包 A 改走系统导航栏 toolbar；阶段0左胶囊
/// 一体化：返回+头像+昵称连体，中间留距，用户参考图形态）。
///
/// 导航栏保持可见但背景隐藏、标题为空（藏栏会杀系统 pop 且
/// chrome 无处安放，run #43 反馈 2）。转场统一系统 pop
/// （2026-12-23）：不藏系统 back button、不叠自定义边缘手势，
/// 左胶囊只装头像+昵称（系统返回钮在其左侧独立玻璃圆钮，
/// 一体胶囊形态让位于系统转场稳定性，用户定调稳定优先）。
/// 右胶囊：title 为首个话题/
/// 进吧/问题，topics 多于一个时点按开首个、长按菜单展开全部；
/// 不要分享（用户定）。
struct UnifiedDetailTopBarModifier: ViewModifier {
  let author: UnifiedAuthor
  let platformLabel: String
  let rightTitle: String?
  var rightTopics: [String] = []
  let onAuthor: () -> Void
  let onRight: (String) -> Void
  /// 统一右上菜单（贴吧同款补齐其他平台，2026-12-23）：
  /// 搜索/刷新/保存到本地/复制链接/浏览器打开/分享（菜单内
  /// 分享，右胶囊仍不放分享）。post 为 nil 时不显示菜单。
  var menuPost: UnifiedPost? = nil
  var onRefresh: (() -> Void)? = nil
  var onSearch: (() -> Void)? = nil
  /// 右话题胶囊收藏（知乎话题本地关注，2026-12-23 用户：
  /// 回答右上话题胶囊没有收藏需要补上）；nil 不显示星钮，
  /// 与话题页星标同一 LocalTopicStore 口径。
  var rightCollected: Bool? = nil
  var onToggleRightCollect: (() -> Void)? = nil

  func body(content: Content) -> some View {
    content
      .navigationTitle("")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar(.visible, for: .navigationBar)
      .toolbarBackground(.hidden, for: .navigationBar)
      // 不藏系统 back button：interactive pop + 内容区 pop
      // 手势全走系统（2026-12-23 转场统一）。
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          leftCapsule
        }
        .sharedBackgroundVisibility(.hidden)
        ToolbarItem(placement: .topBarTrailing) {
          HStack(spacing: 8) {
            if let rightTitle, !rightTitle.isEmpty {
              rightCapsule(rightTitle)
              if let rightCollected, let onToggleRightCollect {
                Button { onToggleRightCollect() } label: {
                  Image(systemName: rightCollected ? "star.fill" : "star")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(rightCollected ? .orange : .primary)
                    .frame(width: 40, height: 40)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                  rightCollected ? "取消收藏话题" : "收藏话题")
              }
            }
            if let menuPost {
              UnifiedDetailMoreMenu(
                post: menuPost, onRefresh: onRefresh, onSearch: onSearch)
            }
          }
        }
        .sharedBackgroundVisibility(.hidden)
      }
  }

  /// 左头像圆钮（2026-12-23）：头像圆、控件也圆，控件固定 40，
  /// 头像 36 露出液态玻璃底（用户：缩小一点点，别太小）；
  /// 点进作者主页，昵称走 accessibility；返回走系统 back button。
  private var leftCapsule: some View {
    Button { onAuthor() } label: {
      AvatarView(url: author.avatarURL, size: 36)
        .frame(width: 40, height: 40)
        .clipShape(Circle())
        .glassEffect(.regular.interactive(), in: Circle())
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(author.name.isEmpty ? platformLabel : author.name)主页")
  }

  private func rightCapsule(_ rightTitle: String) -> some View {
    Menu {
      ForEach(rightTopics, id: \.self) { topic in
        Button { onRight(topic) } label: {
          Label(topic, systemImage: "number")
        }
      }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: "number").font(.caption.weight(.bold))
        Text(rightTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
        if rightTopics.count > 1 {
          Text("+\(rightTopics.count - 1)")
            .font(.caption2.weight(.bold)).foregroundStyle(.secondary)
        }
      }
      .foregroundStyle(.primary)
      .padding(.horizontal, 14)
      .frame(height: 40)
      .frame(maxWidth: 160)
      .glassEffect(.regular.interactive(), in: .capsule)
      .contentShape(Capsule())
    } primaryAction: {
      onRight(rightTitle)
    }
    .accessibilityLabel(rightTitle)
  }
}

extension UnifiedPost {
  /// 原平台网页链接（复制/浏览器/分享共用一份构造）。
  var webURL: URL? {
    switch id.platform {
    case .weibo:
      return URL(string: "https://m.weibo.cn/status/\(id.rawID)")
    case .x:
      let handle = author.handle?.trimmingCharacters(in: CharacterSet(charactersIn: "@")) ?? "i"
      return URL(string: "https://x.com/\(handle)/status/\(id.rawID)")
    case .tieba:
      return URL(string: "https://tieba.baidu.com/p/\(id.rawID)")
    case .zhihu:
      if id.rawID.hasPrefix("question:") {
        return URL(string: "https://www.zhihu.com/question/\(id.rawID.dropFirst(9))")
      }
      if id.rawID.hasPrefix("answer:") {
        return URL(string: "https://www.zhihu.com/answer/\(id.rawID.dropFirst(7))")
      }
      return URL(string: "https://www.zhihu.com/search?q=\(title ?? author.name)")
    }
  }
}

/// 详情右上列表菜单（固定 40 圆钮）：与贴吧详情菜单同项。
struct UnifiedDetailMoreMenu: View {
  let post: UnifiedPost
  var onRefresh: (() -> Void)?
  var onSearch: (() -> Void)?
  @Environment(\.openURL) private var openURL
  @State private var savedLocally = false

  var body: some View {
    Menu {
      if let onSearch {
        Button(action: onSearch) {
          Label("搜索", systemImage: "magnifyingglass")
        }
      }
      if let onRefresh {
        Button(action: onRefresh) {
          Label("刷新", systemImage: "arrow.clockwise")
        }
      }
      Button {
        savedLocally = OfflineCacheStore.toggle(post)
      } label: {
        Label(
          savedLocally ? "取消本地保存" : "保存到本地",
          systemImage: "arrow.down.doc")
      }
      if let url = post.webURL {
        Button {
          UIPasteboard.general.string = url.absoluteString
        } label: {
          Label("复制链接", systemImage: "doc.on.doc")
        }
        Button {
          openURL(url)
        } label: {
          Label("浏览器打开", systemImage: "safari")
        }
        ShareLink(item: url) {
          Label("分享", systemImage: "square.and.arrow.up")
        }
      }
    } label: {
      Image(systemName: "ellipsis")
        .font(.body.weight(.semibold))
        .foregroundStyle(.primary)
        .frame(width: 40, height: 40)
        .glassEffect(.regular.interactive(), in: Circle())
        .contentShape(Circle())
    }
    .accessibilityLabel("更多")
    .onAppear { savedLocally = OfflineCacheStore.isSaved(post) }
  }
}

extension View {
  func unifiedDetailTopBar(
    author: UnifiedAuthor, platformLabel: String, rightTitle: String?,
    rightTopics: [String] = [],
    onAuthor: @escaping () -> Void,
    onRight: @escaping (String) -> Void,
    menuPost: UnifiedPost? = nil,
    onRefresh: (() -> Void)? = nil,
    onSearch: (() -> Void)? = nil,
    rightCollected: Bool? = nil,
    onToggleRightCollect: (() -> Void)? = nil
  ) -> some View {
    modifier(UnifiedDetailTopBarModifier(
      author: author, platformLabel: platformLabel, rightTitle: rightTitle,
      rightTopics: rightTopics,
      onAuthor: onAuthor, onRight: onRight,
      menuPost: menuPost, onRefresh: onRefresh, onSearch: onSearch,
      rightCollected: rightCollected,
      onToggleRightCollect: onToggleRightCollect))
  }
}

/// 详情底部固定栏：评论长胶囊 + 点赞 + 收藏 + 看评论（带计数）。
/// 纯看不发言：评论胶囊可只读占位（onComment 为 nil 时禁用输入形态保留）。
struct UnifiedDetailBottomBar: View {
  let commentCount: Int
  let likeCount: Int
  let liked: Bool
  var commentEnabled = false
  let onComment: () -> Void
  let onLike: () -> Void
  let onShowComments: () -> Void
  /// 外部收藏状态（知乎真接口）；nil 时本地形态（微博/X 无收藏接口）。
  var collected: Bool? = nil
  var onCollect: (() -> Void)? = nil
  @State private var localCollected = false

  private var isCollected: Bool { collected ?? localCollected }

  var body: some View {
    HStack(spacing: 10) {
      Button { onComment() } label: {
        HStack(spacing: 6) {
          Image(systemName: "square.and.pencil")
          Text(commentEnabled ? "说点什么…" : "评论")
            .lineLimit(1)
          Spacer(minLength: 0)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .frame(height: 48)
        .glassEffect(.regular.interactive(), in: .capsule)
      }
      .disabled(!commentEnabled)
      .accessibilityLabel("写评论")

      HStack(spacing: 18) {
        Button { onLike() } label: {
          HStack(spacing: 5) {
            Image(systemName: liked ? "heart.fill" : "heart")
            Text(UnifiedPostCard.format(likeCount))
          }
          .foregroundStyle(liked ? .red : .primary)
        }
        .accessibilityLabel("点赞")
        Button {
          if let onCollect { onCollect() } else { localCollected.toggle() }
        } label: {
          Image(systemName: isCollected ? "star.fill" : "star")
            .foregroundStyle(isCollected ? .orange : .primary)
        }
        .accessibilityLabel("收藏")
        Button { onShowComments() } label: {
          HStack(spacing: 5) {
            Image(systemName: "bubble.right")
            Text(UnifiedPostCard.format(commentCount))
          }
          .foregroundStyle(.primary)
        }
        .accessibilityLabel("看评论")
      }
      .font(.subheadline.weight(.semibold))
      .padding(.horizontal, 18)
      .frame(height: 48)
      .glassEffect(.regular.interactive(), in: .capsule)
    }
    .padding(.horizontal, 12)
    .padding(.bottom, 6)
  }
}
