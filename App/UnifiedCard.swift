// 统一行：只认 UnifiedPost，全平台同一行样式（2026-12-23 用户
// 参考图定：去灰底卡片，白底行 + 一条分隔线分割）。聚合/各平台
// 列表/搜索/话题/作者页共用同一组件，进哪个流无差别。
import SwiftUI

extension UnifiedPlatform {
  var tint: Color {
    switch self {
    case .weibo: return .orange
    case .tieba: return .blue
    case .zhihu: return .cyan
    case .x: return .primary
    }
  }
  var shellPlatform: ShellPlatform {
    switch self {
    case .weibo: return .weibo
    case .tieba: return .tieba
    case .zhihu: return .zhihu
    case .x: return .x
    }
  }
}

struct UnifiedPostCard: View {
  let post: UnifiedPost
  /// 整卡点按进详情（阶段0点击区域分离）：列表不再外包 Button，
  /// 头像/昵称区与来源徽标从整卡点击里分离出来（见 header）。
  /// nil 时整卡不可点（详情主卡）。
  var onOpen: (() -> Void)? = nil
  /// 正文/引用正文 #话题# 点按回调，参数为规范化话题名（无 #）。
  /// nil 时话题段只高亮不挂链接，整卡点击（外层 Button）不受影响。
  var onTopic: ((String) -> Void)? = nil
  /// 正文/引用正文 @提及 点按回调，参数为提及名（无 @）。
  var onMention: ((String) -> Void)? = nil
  @AppStorage(UnifiedSettings.showSensitiveMediaKey)
  private var showSensitiveMedia = false
  @State private var revealedSensitive = false
  /// 头像/昵称点按进统一用户页（本卡自带目的地，列表/详情通用）。
  @State private var authorRoute: UnifiedAuthorRoute?
  /// 连点防重：0.8 秒内重复整卡点按只认第一次，防重复 push。
  @State private var lastOpenAt: Date?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let action = post.actionText, !action.isEmpty {
        Text(action).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      header
      if let title = post.title, !title.isEmpty {
        Text(title).font(.headline).lineLimit(3)
      }
      if !post.body.isEmpty, post.body.plainText != post.title {
        richText(post.body)
          .font(.body)
          .foregroundStyle(.primary.opacity(0.88))
          .lineLimit(post.title == nil ? 6 : 3)
      }
      mediaGrid(post.media)
      if let quoted = post.quoted?.post {
        quotedCard(quoted)
      }
      countsRow
    }
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    // 分隔线贴满屏宽：各列表容器水平 padding 均为 16，
    // 负 padding 抵消后线到边（参考图形态）。
    .overlay(alignment: .bottom) {
      Divider().padding(.horizontal, -16)
    }
    .contentShape(Rectangle())
    .onTapGesture {
      guard let onOpen else { return }
      let now = Date()
      if let lastOpenAt, now.timeIntervalSince(lastOpenAt) < 0.8 { return }
      lastOpenAt = now
      onOpen()
    }
    .navigationDestination(item: $authorRoute) { route in
      UnifiedAuthorDestinationView(route: route)
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      // 头像+昵称区独立可点进统一用户页（阶段0），不进详情。
      // 作者标识缺失（匿名/旧缓存）时不挂按钮，点按落整卡。
      if post.author.id.isEmpty && post.author.name.isEmpty {
        authorIdentity
      } else {
        Button {
          authorRoute = UnifiedAuthorRoute(post: post)
        } label: {
          authorIdentity
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(post.author.name)主页")
      }
      Spacer()
      // 来源徽标纯展示不可点（阶段0）：空手势吸收点按，
      // 不触发整卡进详情，更不产生残留态。
      Text(post.platformLabel)
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(post.id.platform.tint.opacity(0.14), in: Capsule())
        .foregroundStyle(post.id.platform.tint)
        .contentShape(Capsule())
        .onTapGesture {}
        .accessibilityHidden(true)
    }
  }

  private var authorIdentity: some View {
    HStack(spacing: 10) {
      CachedRemoteImage(url: post.author.avatarURL) { image in
        image.resizable().scaledToFill()
      } placeholder: {
        Image(systemName: "person.crop.circle.fill")
          .resizable().foregroundStyle(.secondary)
      }
      .frame(width: 36, height: 36)
      .clipShape(Circle())

      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 4) {
          Text(post.author.name.isEmpty ? post.platformLabel : post.author.name)
            .font(.subheadline.weight(.semibold)).lineLimit(1)
          if post.author.isVerified {
            Image(systemName: "checkmark.seal.fill")
              .font(.caption).foregroundStyle(.blue)
          }
          if let badge = post.author.badgeText, !badge.isEmpty {
            Text(badge).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        HStack(spacing: 6) {
          if let date = post.createdAt {
            Text(date, style: .relative)
          }
          if let source = post.source {
            Text(source.name)
          } else if let handle = post.author.handle, !handle.isEmpty {
            Text(handle).lineLimit(1)
          }
          if let kind = post.kindLabel {
            Text(kind)
          }
        }
        .font(.caption).foregroundStyle(.secondary)
      }
    }
    .contentShape(Rectangle())
  }

  private func quotedCard(_ quoted: UnifiedPost) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("@\(quoted.author.name)")
        .font(.subheadline.weight(.semibold)).lineLimit(1)
      if !quoted.body.isEmpty {
        richText(quoted.body).font(.subheadline).lineLimit(4)
      }
      mediaGrid(quoted.media)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
  }

  @ViewBuilder
  private func mediaGrid(_ media: [UnifiedMedia]) -> some View {
    let shown = Array(media.prefix(9))
    if !shown.isEmpty {
      if shown.contains(where: \.isSensitive), !showSensitiveMedia, !revealedSensitive {
        sensitivePlaceholder
      } else if shown.count == 1 {
        mediaImage(shown[0], aspect: 16.0 / 9.0)
      } else {
        let columns = shown.count == 2 || shown.count == 4 ? 2 : 3
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns),
          spacing: 4
        ) {
          ForEach(Array(shown.enumerated()), id: \.offset) { _, item in
            mediaImage(item, aspect: 1)
          }
        }
      }
    }
  }

  private var sensitivePlaceholder: some View {
    VStack(spacing: 6) {
      Image(systemName: "eye.slash").font(.title3)
      Text("媒体已隐藏").font(.subheadline.weight(.semibold))
      Text("平台将此媒体标记为敏感内容")
        .font(.caption).foregroundStyle(.secondary)
      Button("显示此条媒体") { revealedSensitive = true }
        .font(.footnote.weight(.semibold))
        .buttonStyle(.glass)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 20)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
  }

  private func mediaImage(_ media: UnifiedMedia, aspect: CGFloat) -> some View {
    // 先占位定死宽高比再叠图：防原始尺寸溢出与加载前后高度跳变
    // 导致的滑动残影（run #25 已验证的修法，统一卡片沿用）。
    Color.clear
      .aspectRatio(aspect, contentMode: .fit)
      .frame(maxWidth: .infinity)
      .overlay {
        CachedRemoteImage(url: media.displayURL) { image in
          image.resizable().scaledToFill()
        } placeholder: {
          Color(.tertiarySystemFill)
        }
        if media.kind == .video {
          Image(systemName: "play.circle.fill")
            .font(.title).foregroundStyle(.white.opacity(0.9))
            .shadow(radius: 4)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .clipped()
  }

  @ViewBuilder
  private var countsRow: some View {
    let items = countItems
    if !items.isEmpty {
      HStack(spacing: 18) {
        ForEach(items, id: \.icon) { item in
          Label(item.text, systemImage: item.icon)
            .font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
      }
    }
  }

  private var countItems: [(icon: String, text: String)] {
    var items: [(String, String)] = []
    if let value = post.counts.reposts {
      items.append(("arrow.2.squarepath", Self.format(value)))
    }
    if let value = post.counts.comments {
      items.append(("bubble.right", Self.format(value)))
    }
    if let value = post.counts.upvotes {
      items.append(("arrow.up.circle", Self.format(value)))
    }
    if let value = post.counts.likes {
      items.append((post.viewerState.isLiked ? "heart.fill" : "heart", Self.format(value)))
    }
    if let value = post.counts.answers {
      items.append(("text.bubble", Self.format(value)))
    }
    if let value = post.counts.views {
      items.append(("eye", Self.format(value)))
    }
    return items
  }

  /// 富文本：链接/话题/@提及高亮；可点段走 AttributedString link +
  /// openURL 环境拦截（自定义 scheme 回调、http(s) 原样交系统打开）。
  /// 话题/@ 仅在对应回调非 nil 时挂链接：列表里卡片常包在 Button
  /// label 内，无回调时不抢整卡点击；详情主卡不在 Button 内，
  /// 传回调即可点。lineLimit 由调用处照常控制。
  private func richText(_ rich: RichText) -> some View {
    Text(attributed(rich))
      .environment(\.openURL, richTextOpenURLAction)
  }

  private var richTextOpenURLAction: OpenURLAction {
    OpenURLAction { url in
      let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "name" })?.value ?? ""
      switch url.scheme {
      case Self.topicLinkScheme:
        guard let onTopic, !name.isEmpty else { return .discarded }
        onTopic(name)
        return .handled
      case Self.mentionLinkScheme:
        guard let onMention, !name.isEmpty else { return .discarded }
        onMention(name)
        return .handled
      default:
        return .systemAction
      }
    }
  }

  private static let topicLinkScheme = "swift-topic"
  private static let mentionLinkScheme = "swift-mention"

  private func attributed(_ rich: RichText) -> AttributedString {
    var result = AttributedString()
    for segment in rich.segments {
      var piece = AttributedString(segment.text)
      switch segment {
      case .link(_, let url):
        piece.foregroundColor = .accentColor
        if let url { piece.link = url }
      case .topic(let text):
        piece.foregroundColor = .accentColor
        let name = UnifiedTopicRoute.normalizedName(text)
        if onTopic != nil, !name.isEmpty,
          let url = Self.callbackURL(scheme: Self.topicLinkScheme, name: name)
        {
          piece.link = url
        }
      case .mention(let text):
        piece.foregroundColor = .accentColor
        let name = text.hasPrefix("@") ? String(text.dropFirst()) : text
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if onMention != nil, !trimmed.isEmpty,
          let url = Self.callbackURL(scheme: Self.mentionLinkScheme, name: trimmed)
        {
          piece.link = url
        }
      case .plain, .emoticon:
        break
      }
      result += piece
    }
    return result
  }

  private static func callbackURL(scheme: String, name: String) -> URL? {
    var components = URLComponents()
    components.scheme = scheme
    components.host = "open"
    components.queryItems = [URLQueryItem(name: "name", value: name)]
    return components.url
  }

  static func format(_ value: Int) -> String {
    if value >= 10000 {
      return String(format: "%.1f万", Double(value) / 10000)
    }
    return "\(value)"
  }
}

extension UnifiedPost {
  var platformLabel: String { id.platform.rawValue }
}
