// 四页统一顶栏（包 D，用户 2026-12-22 17:17 定）：
// 三段式同字号同位置同颜色——左无胶囊粗体页名 / 中（首页双态
// 胶囊、关注搜索栏、我的搜索设置项、搜索搜索框）/ 右圆钮或胶囊。
// 顶部蒙版：渐变模糊（scroll edge 渐变），内容滚到顶栏下时
// 渐隐，不再是硬边色块。四页共用本组件保证一致。
// （run #47 排队超时被取消，本注释重新触发构建。）
import SwiftUI

/// 顶栏尺寸常量：四页同高同边距。
enum ShellTopBarMetrics {
  static let height: CGFloat = 48
  /// 三控件统一高度（2026-12-23 真机反馈）：左右圆钮与中段
  /// 分段同高 40，不再中段最短。
  static let controlHeight: CGFloat = 40
  static let horizontalPadding: CGFloat = 16
  /// 蒙版向下渐隐的额外高度。
  static let fadeHeight: CGFloat = 28
  static let titleFont = Font.system(size: 20, weight: .bold)
  /// 顶栏收缩（收起）上移距离：四页同一数值。
  static let collapseOffset: CGFloat = -56
  /// 顶栏收缩/展开动画：四页同一曲线同一时长（首页原 snappy
  /// 0.25，2026-12-23 统一到关注/我的/搜索，不再只有首页有）。
  static let collapseAnimation = Animation.snappy(duration: 0.25)
}

/// 顶栏收缩动画一份逻辑（2026-12-23）：收起 = 上移
/// collapseOffset + 淡出 + 不可点，展开反之，曲线统一
/// collapseAnimation。触发口径四页一致：本页签未选中或停在
/// 详情时 collapsed=true。appeared 保证切页签进来时从收起态
/// 动画展开（TabView 隐藏页的 collapsed 翻转可能不带动画，
/// 靠 onAppear 复位补上）；离开时复位，下次进来再播。
struct ShellTopBarCollapseModifier: ViewModifier {
  let collapsed: Bool
  @State private var appeared = false

  private var hidden: Bool { collapsed || !appeared }

  func body(content: Content) -> some View {
    content
      .opacity(hidden ? 0 : 1)
      .offset(y: hidden ? ShellTopBarMetrics.collapseOffset : 0)
      .allowsHitTesting(!hidden)
      .animation(ShellTopBarMetrics.collapseAnimation, value: hidden)
      .onAppear { appeared = true }
      .onDisappear { appeared = false }
  }
}

extension View {
  /// 四页顶栏共用收缩动画，见 ShellTopBarCollapseModifier。
  func shellTopBarCollapse(collapsed: Bool) -> some View {
    modifier(ShellTopBarCollapseModifier(collapsed: collapsed))
  }
}

/// 三段式顶栏。center/trailing 由各页提供；背景为渐变蒙版，
/// 向上延伸进状态栏区、向下渐隐，滚动内容从其下穿过渐糊。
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

  /// 顶部蒙版渐变模糊：毛玻璃 + 系统背景色双层渐变，
  /// 顶栏区近实、向下渐隐到透明（scroll edge 效果）。
  private var topMask: some View {
    ZStack {
      Rectangle()
        .fill(.ultraThinMaterial)
        .mask(
          LinearGradient(
            stops: [
              .init(color: .black, location: 0),
              .init(color: .black, location: 0.72),
              .init(color: .clear, location: 1),
            ],
            startPoint: .top, endPoint: .bottom))
      LinearGradient(
        stops: [
          .init(color: Color(.systemBackground).opacity(0.88), location: 0),
          .init(color: Color(.systemBackground).opacity(0.55), location: 0.72),
          .init(color: Color(.systemBackground).opacity(0), location: 1),
        ],
        startPoint: .top, endPoint: .bottom)
    }
    // 向上盖住状态栏区、向下渐隐 fadeHeight：总高含状态栏余量，
    // offset 上移使渐隐段落在顶栏下沿之下。
    .frame(
      height: ShellTopBarMetrics.height + ShellTopBarMetrics.fadeHeight + 64)
    .offset(y: -64)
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
