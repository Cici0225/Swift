// 统一小组件（2026-12-23 彻底统一）：错误条/平台徽标/头像/
// 错误 alert/push 防重各一份，全 App 共用，不再逐处复制。
import SwiftUI

/// 全局阅读样式（2026-12-23）：字体/正文字号/行距一份口径，
/// 壳层卡片/评论/三详情正文共用，值与贴吧阅读偏好同义
/// （family: system/serif/rounded/monospaced/imported:<PS名>；
/// size: small/standard/large/extraLarge；spacing: compact/
/// standard/relaxed）。视图以 @AppStorage 读三键传入，保证
/// 设置页改动即时刷新已打开页面。
enum UnifiedReadingStyle {
  static func bodyFontSize(level: String) -> CGFloat {
    switch level {
    case "small": return 17 * 0.90
    case "large": return 17 * 1.12
    case "extraLarge": return 17 * 1.25
    default: return 17
    }
  }

  static func font(family: String, size: CGFloat) -> Font {
    switch family {
    case "serif": return .system(size: size, design: .serif)
    case "rounded": return .system(size: size, design: .rounded)
    case "monospaced": return .system(size: size, design: .monospaced)
    default:
      if family.hasPrefix("imported:") {
        return .custom(String(family.dropFirst("imported:".count)), size: size)
      }
      return .system(size: size)
    }
  }

  static func lineSpacing(level: String) -> CGFloat {
    switch level {
    case "compact": return 2
    case "relaxed": return 8
    default: return 4
    }
  }
}

/// 内联错误条：三角图标 + 两行文案 + 重试（+可选附加按钮）。
struct InlineErrorBar<Accessory: View>: View {
  let message: String
  var retryTitle = "重试"
  let onRetry: () -> Void
  @ViewBuilder var accessory: () -> Accessory

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.triangle")
      Text(message).font(.footnote).lineLimit(2)
      Spacer()
      accessory()
      Button(retryTitle, action: onRetry)
        .font(.footnote.weight(.semibold))
    }
    .padding(12)
    .background(
      Color(.secondarySystemBackground),
      in: RoundedRectangle(cornerRadius: 12))
  }
}

extension InlineErrorBar where Accessory == EmptyView {
  init(message: String, retryTitle: String = "重试", onRetry: @escaping () -> Void) {
    self.message = message
    self.retryTitle = retryTitle
    self.onRetry = onRetry
    self.accessory = { EmptyView() }
  }
}

/// 平台来源徽标胶囊（纯展示）。
struct PlatformBadge: View {
  let platform: UnifiedPlatform
  var label: String? = nil

  var body: some View {
    Text(label ?? platform.rawValue)
      .font(.caption2.weight(.semibold))
      .padding(.horizontal, 8).padding(.vertical, 3)
      .background(platform.tint.opacity(0.14), in: Capsule())
      .foregroundStyle(platform.tint)
  }
}

/// 圆形头像（统一占位）。
struct AvatarView: View {
  let url: URL?
  var size: CGFloat = 36
  var placeholderIcon = "person.crop.circle.fill"
  var placeholderTint: Color = .secondary

  var body: some View {
    CachedRemoteImage(url: url) { image in
      image.resizable().scaledToFill()
    } placeholder: {
      Image(systemName: placeholderIcon)
        .resizable().scaledToFit().foregroundStyle(placeholderTint)
        .padding(size * 0.18)
        .background(Color(.tertiarySystemFill), in: Circle())
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
  }
}

/// 吧头像（圆角方形一份，关注页/选吧/搜索弹框共用）。
struct ForumAvatarView: View {
  let url: URL?
  var size: CGFloat = 40

  var body: some View {
    CachedRemoteImage(url: url) { image in
      image.resizable().scaledToFill()
    } placeholder: {
      Image(systemName: "text.bubble")
        .frame(width: size, height: size)
        .background(
          Color.blue.opacity(0.14),
          in: RoundedRectangle(cornerRadius: size * 0.25))
        .foregroundStyle(.blue)
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: size * 0.25))
  }
}

/// 热榜/名次序号一份（搜索热榜行与知乎热榜 feed 共用）。
struct RankBadge: View {
  let rank: Int
  var prominent = false

  var body: some View {
    Text("\(rank)")
      .font(prominent ? .title3.weight(.bold) : .subheadline.weight(.semibold))
      .foregroundStyle(prominent && rank <= 3 ? .orange : .secondary)
      .frame(width: prominent ? 28 : 22, alignment: .trailing)
  }
}

extension View {
  /// 操作失败 alert 一份：error 非空弹出，点好清空。
  func errorAlert(
    _ error: Binding<String?>, title: String = "操作失败"
  ) -> some View {
    alert(
      title,
      isPresented: Binding(
        get: { error.wrappedValue != nil },
        set: { if !$0 { error.wrappedValue = nil } })
    ) {
      Button("好", role: .cancel) {}
    } message: {
      Text(error.wrappedValue ?? "")
    }
  }
}

/// push 连点防重：只认 0.8 秒内同帖连点，pop 后再点不被吞。
struct PushDeduper {
  private var lastKey: String?
  private var lastAt: Date?

  mutating func shouldPush(_ post: UnifiedPost) -> Bool {
    if lastKey == post.id.key, let lastAt,
      Date().timeIntervalSince(lastAt) < 0.8
    {
      return false
    }
    lastKey = post.id.key
    lastAt = Date()
    return true
  }
}

// MARK: - 统一媒体区（卡片/三详情共用一份）

/// 媒体区一份实现：layout 区分九宫格（卡片/微博）与纵向大图
/// （知乎/X 阅读形态）；敏感遮罩+逐条点显+全局开关统一生效；
/// onPlayVideo 非 nil 时视频可点播放（详情），nil 时只展示（卡片，
/// 点按落整卡进详情）。
struct UnifiedMediaSection: View {
  enum Layout { case grid, stack }
  let media: [UnifiedMedia]
  var layout: Layout = .grid
  var maxCount = 9
  var onPlayVideo: ((URL) -> Void)? = nil
  @AppStorage(UnifiedSettings.showSensitiveMediaKey)
  private var showSensitiveMedia = false
  /// 全局媒体加载（阅读设置）：manual 时壳层媒体默认不加载，
  /// 点按本区才加载，与贴吧原生手动加载同口径。
  @AppStorage(UnifiedSettings.readingMediaLoadingKey)
  private var mediaLoading = "automatic"
  @State private var revealedSensitive = false
  @State private var revealedManual = false

  var body: some View {
    let shown = Array(media.prefix(maxCount))
    if !shown.isEmpty {
      if shown.contains(where: \.isSensitive), !showSensitiveMedia,
        !revealedSensitive
      {
        sensitivePlaceholder
      } else if mediaLoading == "manual", !revealedManual {
        manualPlaceholder(count: shown.count)
      } else {
        switch layout {
        case .grid: grid(shown)
        case .stack: stack(shown)
        }
      }
    }
  }

  private var sensitivePlaceholder: some View {
    VStack(spacing: 6) {
      Image(systemName: "eye.slash").font(.title3)
      Text("媒体已隐藏").font(.subheadline.weight(.semibold))
      Text("平台将此媒体标记为敏感内容，默认不加载图片或视频。点按显示此条媒体，或在统一设置开启全局显示。")
        .font(.footnote).foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
      Button("显示此条媒体") { revealedSensitive = true }
        .font(.footnote.weight(.semibold))
        .buttonStyle(.glass)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 20)
    .padding(.horizontal, 16)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
  }

  private func manualPlaceholder(count: Int) -> some View {
    Button {
      revealedManual = true
    } label: {
      Label("加载媒体（\(count)）", systemImage: "photo.on.rectangle")
        .font(.footnote.weight(.semibold))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("手动加载媒体")
  }

  @ViewBuilder
  private func grid(_ shown: [UnifiedMedia]) -> some View {
    if shown.count == 1 {
      mediaItem(shown[0], aspect: shown[0].aspectRatio ?? 16.0 / 9.0)
    } else {
      let columns = shown.count == 2 || shown.count == 4 ? 2 : 3
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns),
        spacing: 4
      ) {
        ForEach(Array(shown.enumerated()), id: \.offset) { _, item in
          mediaItem(item, aspect: 1)
        }
      }
    }
  }

  private func stack(_ shown: [UnifiedMedia]) -> some View {
    VStack(spacing: 10) {
      ForEach(shown) { item in
        mediaItem(item, aspect: item.aspectRatio ?? 4.0 / 3.0)
      }
    }
  }

  private func mediaItem(_ media: UnifiedMedia, aspect: Double) -> some View {
    // 先占位定死宽高比再叠图：防原始尺寸溢出与加载前后高度跳变
    // 导致的滑动残影（run #25 已验证的修法）。
    Color.clear
      .aspectRatio(min(max(aspect, 0.5), 2.0), contentMode: .fit)
      .frame(maxWidth: .infinity)
      .overlay {
        CachedRemoteImage(url: media.displayURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Color(.tertiarySystemFill)
        }
        if media.kind == .video {
          Image(systemName: "play.circle.fill")
            .font(.largeTitle).foregroundStyle(.white.opacity(0.92))
            .shadow(radius: 4)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .clipped()
      .contentShape(Rectangle())
      .onTapGesture {
        if media.kind == .video { onPlayVideo?(media.url) }
      }
  }
}
