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

// MARK: - 统一大图查看器（四平台一份）

/// 大图查看请求：一组原图 URL + 起始下标，fullScreenCover(item:) 用。
struct UnifiedImageViewerRequest: Identifiable {
  let urls: [URL]
  var index: Int
  var id: String { "\(urls.first?.absoluteString ?? "")#\(index)#\(urls.count)" }
}

/// 全屏大图：左右滑翻页、双击/捏合缩放、拖动平移（放大时）、
/// 点关闭钮或单击退出。原图走 UnifiedImageCache.loadFull
/// （不降采样）；加载中先显列表缓存图（displayURL 命中即显）。
struct UnifiedImageViewer: View {
  let request: UnifiedImageViewerRequest
  @Environment(\.dismiss) private var dismiss
  @State private var page: Int

  init(request: UnifiedImageViewerRequest) {
    self.request = request
    _page = State(initialValue: min(max(request.index, 0), max(request.urls.count - 1, 0)))
  }

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      TabView(selection: $page) {
        ForEach(Array(request.urls.enumerated()), id: \.offset) { offset, url in
          ZoomableFullImage(url: url) { dismiss() }
            .tag(offset)
        }
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
      VStack {
        HStack {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
              .font(.body.weight(.semibold))
              .frame(width: 36, height: 36)
              .background(.ultraThinMaterial, in: Circle())
          }
          .foregroundStyle(.white)
          Spacer()
          if request.urls.count > 1 {
            Text("\(page + 1) / \(request.urls.count)")
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 10).padding(.vertical, 5)
              .background(.ultraThinMaterial, in: Capsule())
          }
        }
        Spacer()
      }
      .padding(.horizontal, 16)
      .padding(.top, 8)
    }
  }
}

private struct ZoomableFullImage: View {
  let url: URL
  let onTapClose: () -> Void
  @State private var image: UIImage?
  @State private var scale: CGFloat = 1
  @State private var lastScale: CGFloat = 1
  @State private var offset: CGSize = .zero
  @State private var lastOffset: CGSize = .zero

  var body: some View {
    Group {
      if let image {
        Image(uiImage: image)
          .resizable().scaledToFit()
          .scaleEffect(scale)
          .offset(offset)
      } else {
        ProgressView().tint(.white)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    .gesture(
      MagnificationGesture()
        .onChanged { value in
          scale = min(max(lastScale * value, 1), 5)
        }
        .onEnded { _ in
          lastScale = scale
          if scale <= 1 { resetTransform() }
        }
    )
    .simultaneousGesture(
      DragGesture()
        .onChanged { value in
          guard scale > 1 else { return }
          offset = CGSize(
            width: lastOffset.width + value.translation.width,
            height: lastOffset.height + value.translation.height)
        }
        .onEnded { _ in lastOffset = offset }
    )
    .onTapGesture(count: 2) {
      withAnimation(.snappy(duration: 0.25)) {
        if scale > 1 {
          resetTransform()
        } else {
          scale = 2.5
          lastScale = 2.5
        }
      }
    }
    .onTapGesture {
      if scale <= 1 { onTapClose() }
    }
    .task(id: url) {
      // 先上缓存图（列表图/已看原图）秒显，再换原图。
      if image == nil { image = UnifiedImageCache.shared.cached(url) }
      if let full = await UnifiedImageCache.shared.loadFull(url) {
        image = full
      }
    }
  }

  private func resetTransform() {
    scale = 1
    lastScale = 1
    offset = .zero
    lastOffset = .zero
  }
}

extension View {
  /// 大图查看器一份挂载口径：request 非空全屏呈现。
  func unifiedImageViewer(_ request: Binding<UnifiedImageViewerRequest?>) -> some View {
    fullScreenCover(item: request) { item in
      UnifiedImageViewer(request: item)
    }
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
  /// 大图查看器翻页池（知乎图文混排单图渲染时传全组，
  /// 点开仍可左右翻全部配图）；nil 用本区 shown。
  var viewerPool: [UnifiedMedia]? = nil
  @AppStorage(UnifiedSettings.showSensitiveMediaKey)
  private var showSensitiveMedia = false
  /// 全局媒体加载（阅读设置）：manual 时壳层媒体默认不加载，
  /// 点按本区才加载，与贴吧原生手动加载同口径。
  @AppStorage(UnifiedSettings.readingMediaLoadingKey)
  private var mediaLoading = "automatic"
  @State private var revealedSensitive = false
  @State private var revealedManual = false
  @State private var viewerRequest: UnifiedImageViewerRequest?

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
        Group {
          switch layout {
          case .grid: grid(shown)
          case .stack: stack(shown)
          }
        }
        .unifiedImageViewer($viewerRequest)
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
      mediaItem(shown[0], index: 0, in: shown, aspect: shown[0].aspectRatio ?? 16.0 / 9.0)
    } else {
      let columns = shown.count == 2 || shown.count == 4 ? 2 : 3
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns),
        spacing: 4
      ) {
        ForEach(Array(shown.enumerated()), id: \.offset) { offset, item in
          mediaItem(item, index: offset, in: shown, aspect: 1)
        }
      }
    }
  }

  private func stack(_ shown: [UnifiedMedia]) -> some View {
    VStack(spacing: 10) {
      ForEach(Array(shown.enumerated()), id: \.offset) { offset, item in
        mediaItem(item, index: offset, in: shown, aspect: item.aspectRatio ?? 4.0 / 3.0)
      }
    }
  }

  private func mediaItem(
    _ media: UnifiedMedia, index: Int, in shown: [UnifiedMedia], aspect: Double
  ) -> some View {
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
      // 图片点开大图（2026-12-23 用户报重大：各平台图片无法
      // 点开——此前 onTapGesture 只处理视频，图片点击被空手势
      // 吸收，壳层根本没接大图查看器，模块原查看器在统一化
      // 时被绕过）。整组图片进查看器可左右翻，起始为点中张，
      // 用原图 url 非缩略图。视频：详情可点播放；卡片
      // onPlayVideo=nil 时不挂手势，点按落整卡进详情（此前
      // 空手势把整卡点击也吸收了）。
      .modifier(MediaTapModifier(
        enabled: media.kind != .video || onPlayVideo != nil
      ) {
        if media.kind == .video {
          onPlayVideo?(media.url)
        } else {
          let images = (viewerPool ?? shown).filter { $0.kind != .video }
          let start = images.firstIndex(where: { $0.id == media.id }) ?? 0
          viewerRequest = UnifiedImageViewerRequest(
            urls: images.map(\.url), index: start)
        }
      })
  }
}

/// 详情顶部大图轮播（2026-12-23 用户补充）：先展示第一张
/// 大图满宽，后面的图片左右滑动切换（系统 TabView 分页 +
/// 页码点）；点图进大图查看器，视频点按播放。敏感/手动
/// 加载门控与媒体区同口径。
struct UnifiedHeroCarousel: View {
  let media: [UnifiedMedia]
  var onPlayVideo: ((URL) -> Void)? = nil
  @AppStorage(UnifiedSettings.showSensitiveMediaKey)
  private var showSensitiveMedia = false
  @AppStorage(UnifiedSettings.readingMediaLoadingKey)
  private var mediaLoading = "automatic"
  @State private var revealedSensitive = false
  @State private var revealedManual = false
  @State private var viewerRequest: UnifiedImageViewerRequest?
  @State private var page = 0

  var body: some View {
    if !media.isEmpty {
      if media.contains(where: \.isSensitive), !showSensitiveMedia,
        !revealedSensitive
      {
        placeholder(
          icon: "eye.slash", title: "媒体已隐藏",
          actionTitle: "显示此条媒体") { revealedSensitive = true }
      } else if mediaLoading == "manual", !revealedManual {
        placeholder(
          icon: "photo.on.rectangle",
          title: "加载媒体（\(media.count)）",
          actionTitle: "加载") { revealedManual = true }
      } else {
        carousel
      }
    }
  }

  private var carousel: some View {
    let aspect = min(max(media[0].aspectRatio ?? 4.0 / 3.0, 0.6), 1.8)
    return TabView(selection: $page) {
      ForEach(Array(media.enumerated()), id: \.offset) { offset, item in
        CachedRemoteImage(url: item.displayURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Color(.tertiarySystemFill)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .overlay {
          if item.kind == .video {
            Image(systemName: "play.circle.fill")
              .font(.largeTitle).foregroundStyle(.white.opacity(0.92))
              .shadow(radius: 4)
          }
        }
        .contentShape(Rectangle())
        .onTapGesture {
          if item.kind == .video {
            onPlayVideo?(item.url)
          } else {
            let images = media.filter { $0.kind != .video }
            let start = images.firstIndex(where: { $0.id == item.id }) ?? 0
            viewerRequest = UnifiedImageViewerRequest(
              urls: images.map(\.url), index: start)
          }
        }
        .tag(offset)
      }
    }
    .tabViewStyle(.page(indexDisplayMode: media.count > 1 ? .always : .never))
    .aspectRatio(aspect, contentMode: .fit)
    .frame(maxWidth: .infinity)
    .unifiedImageViewer($viewerRequest)
  }

  private func placeholder(
    icon: String, title: String, actionTitle: String,
    action: @escaping () -> Void
  ) -> some View {
    VStack(spacing: 8) {
      Image(systemName: icon).font(.title3)
      Text(title).font(.subheadline.weight(.semibold))
      Button(actionTitle, action: action)
        .font(.footnote.weight(.semibold))
        .buttonStyle(.glass)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 28)
    .background(Color.primary.opacity(0.05))
  }
}

/// 条件挂点按：enabled=false 时不挂手势，点按穿透到外层
/// （整卡进详情）。
private struct MediaTapModifier: ViewModifier {
  let enabled: Bool
  let action: () -> Void

  func body(content: Content) -> some View {
    if enabled {
      content.onTapGesture(perform: action)
    } else {
      content
    }
  }
}
