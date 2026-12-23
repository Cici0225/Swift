// 四页统一顶栏（包 D，用户 2026-12-22 17:17 定）：
// 三段式同字号同位置同颜色——左无胶囊粗体页名 / 中（首页双态
// 胶囊、关注搜索栏、我的搜索设置项、搜索搜索框）/ 右圆钮或胶囊。
// 顶部蒙版：毛玻璃 + 系统背景色渐变（2026-12-23 用户
// 明确：不去掉毛玻璃，只去切换底栏时的顶栏动画），
// 内容滚到顶栏下时渐糊渐隐。四页共用本组件保证一致。
// 范围（2026-12-23 13:45 用户定）：毛玻璃过渡只在首页/
// 关注/我的/搜索四页顶栏，帖子详情页不要毛玻璃蒙版
// （详情关 scrollEdgeEffect，见 UnifiedDetailScaffold 与
// Tieba ThreadDetailView）。
// （run #47 排队超时被取消，本注释重新触发构建。）
import SwiftUI

/// 顶栏尺寸常量：四页同高同边距。
enum ShellTopBarMetrics {
  static let height: CGFloat = 48
  /// 三控件统一高度（2026-12-23 真机反馈）：左右圆钮与中段
  /// 分段同高 40，不再中段最短。
  static let controlHeight: CGFloat = 40
  static let horizontalPadding: CGFloat = 16
  /// 蒙版向上盖住状态栏区的余量。
  static let statusBarAllowance: CGFloat = 64
  /// 胶囊控件底边距顶栏顶边的距离：控件在顶栏内垂直居中。
  /// 蒙版下沿与此平齐（2026-12-23 用户定：蒙版纵向太宽，
  /// 收窄到与胶囊控件底部平齐，不再向下多伸渐隐段）。
  static var capsuleBottom: CGFloat { (height + controlHeight) / 2 }
  static let titleFont = Font.system(size: 20, weight: .bold)
}

/// 顶栏显隐一份逻辑（2026-12-23 用户定：砍掉切换底栏时的
/// 所有顶栏动画，统一无动画）：collapsed 时即时隐藏 + 不可点，
/// 展开即时显示，无上移、无淡出、无 appeared 展开动画。
/// 触发口径四页一致：本页签未选中或停在详情时 collapsed=true。
struct ShellTopBarCollapseModifier: ViewModifier {
  let collapsed: Bool

  func body(content: Content) -> some View {
    content
      .opacity(collapsed ? 0 : 1)
      .allowsHitTesting(!collapsed)
      // 切底栏/进详情时不继承外层隐式动画，显隐一步到位。
      .transaction { $0.animation = nil }
  }
}

extension View {
  /// 四页顶栏共用即时显隐（无动画），见 ShellTopBarCollapseModifier。
  func shellTopBarCollapse(collapsed: Bool) -> some View {
    modifier(ShellTopBarCollapseModifier(collapsed: collapsed))
  }
}

/// 三段式顶栏。center/trailing 由各页提供；背景为毛玻璃
/// + 背景色渐变蒙版，向上延伸进状态栏区、向下渐隐；
/// 控件本身另有液态玻璃（glassEffect）。
struct ShellTopBar<Leading: View, Center: View, Trailing: View>: View {
  /// true 时中段按整栏宽度绝对居中（首页推荐/关注），
  /// 不受左右控件宽度差影响；false 时中段填满剩余空间
  /// （搜索框类）。
  var centerAbsolutely = false
  @ViewBuilder let leading: () -> Leading
  @ViewBuilder let center: () -> Center
  @ViewBuilder let trailing: () -> Trailing

  var body: some View {
    Group {
      if centerAbsolutely {
        ZStack {
          HStack(spacing: 12) {
            leading().fixedSize()
            Spacer(minLength: 0)
            trailing().fixedSize()
          }
          center()
        }
      } else {
        HStack(spacing: 12) {
          leading()
            .fixedSize()
          center()
            .frame(maxWidth: .infinity)
          trailing()
            .fixedSize()
        }
      }
    }
    .padding(.horizontal, ShellTopBarMetrics.horizontalPadding)
    .frame(height: ShellTopBarMetrics.height)
    .background(alignment: .top) { topMask }
  }

  /// 顶部蒙版：ultraThinMaterial 毛玻璃 + 系统背景色渐变
  /// （2026-12-23 用户明确不去掉毛玻璃，只去动画，
  /// 见 ShellTopBarCollapseModifier），整体再以 alpha
  /// 渐变向下渐隐。蒙版下沿与胶囊控件底部平齐
  /// （2026-12-23 用户定：纵向太宽，收窄），渐隐段收进
  /// 胶囊高度内完成，不再伸到顶栏下沿之下。
  private var topMask: some View {
    // 渐隐起点 = 胶囊顶边在蒙版总高中的位置；此前保持
    // 遮盖，胶囊高度内渐隐到 0，下沿正好落在胶囊底边。
    let totalHeight =
      ShellTopBarMetrics.statusBarAllowance + ShellTopBarMetrics.capsuleBottom
    let fadeStart =
      (ShellTopBarMetrics.statusBarAllowance
        + (ShellTopBarMetrics.height - ShellTopBarMetrics.controlHeight) / 2)
      / totalHeight
    return Rectangle()
      .fill(.ultraThinMaterial)
      .overlay {
        LinearGradient(
          stops: [
            .init(color: Color(.systemBackground).opacity(0.85), location: 0),
            .init(
              color: Color(.systemBackground).opacity(0.55), location: fadeStart),
            .init(color: Color(.systemBackground).opacity(0), location: 1),
          ],
          startPoint: .top, endPoint: .bottom)
      }
      .mask {
        LinearGradient(
          stops: [
            .init(color: .black, location: 0),
            .init(color: .black.opacity(0.92), location: fadeStart),
            .init(color: .black.opacity(0), location: 1),
          ],
          startPoint: .top, endPoint: .bottom)
      }
      // 向上盖住状态栏区，下沿与胶囊控件底部平齐：
      // 总高 = 状态栏余量 + 胶囊底边距顶栏顶边，offset
      // 上移状态栏余量使下沿落在胶囊底边。
      .frame(height: totalHeight)
      .offset(y: -ShellTopBarMetrics.statusBarAllowance)
      .allowsHitTesting(false)
  }
}

/// 左段标题形态（具体类型供泛型约束，修饰后的 Text 不是 Text）。
struct ShellTopBarTitle: View {
  let title: String
  var body: some View {
    Text(title)
      .font(ShellTopBarMetrics.titleFont)
      .foregroundStyle(.primary)
      .lineLimit(1)
  }
}

extension ShellTopBar where Leading == ShellTopBarTitle {
  init(
    title: String,
    @ViewBuilder center: @escaping () -> Center,
    @ViewBuilder trailing: @escaping () -> Trailing
  ) {
    self.init(
      leading: { ShellTopBarTitle(title: title) },
      center: center, trailing: trailing)
  }
}

extension ShellTopBar where Leading == ShellTopBarTitle, Center == EmptyView {
  init(title: String, @ViewBuilder trailing: @escaping () -> Trailing) {
    self.init(title: title, center: { EmptyView() }, trailing: trailing)
  }
}

/// 顶栏圆钮图标（只留图标，2026-12-23）：左右对称同径
/// controlHeight，玻璃圆形；文字靠展开列表/accessibility。
struct ShellTopBarCircleIcon: View {
  let systemName: String
  var body: some View {
    Image(systemName: systemName)
      .font(.body.weight(.semibold))
      .foregroundStyle(.primary)
      .frame(
        width: ShellTopBarMetrics.controlHeight,
        height: ShellTopBarMetrics.controlHeight)
      .glassEffect(.regular.interactive(), in: Circle())
      .contentShape(Circle())
  }
}

/// 顶栏中段搜索栏形态（关注页内搜索入口 / 我的搜索设置项 /
/// 搜索页搜索框共用外观）：圆角填充 + 放大镜 + 清空钮。
struct ShellTopBarSearchField: View {
  let placeholder: String
  @Binding var text: String
  var focused: FocusState<Bool>.Binding? = nil
  var onSubmit: (() -> Void)? = nil

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.subheadline)
        .foregroundStyle(.secondary)
      TextField(placeholder, text: $text)
        .font(.subheadline)
        .submitLabel(.search)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled(true)
        .modifier(FocusModifier(focused: focused))
        .onSubmit { onSubmit?() }
      if !text.isEmpty {
        Button { text = "" } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清空")
      }
    }
    .padding(.horizontal, 12)
    .frame(height: ShellTopBarMetrics.controlHeight)
    .background(Color(.secondarySystemBackground), in: Capsule())
  }

  private struct FocusModifier: ViewModifier {
    let focused: FocusState<Bool>.Binding?
    func body(content: Content) -> some View {
      if let focused {
        content.focused(focused)
      } else {
        content
      }
    }
  }
}

/// 顶栏假搜索入口（关注页点开弹框过滤）：与搜索栏同外观一份。
struct ShellTopBarSearchEntry: View {
  let placeholder: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass")
          .font(.subheadline).foregroundStyle(.secondary)
        Text(placeholder)
          .font(.subheadline).foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12)
      .frame(height: ShellTopBarMetrics.controlHeight)
      .background(Color(.secondarySystemBackground), in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
  }
}
