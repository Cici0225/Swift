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
  var icon: String {
    switch self {
    case .weibo: return "eye"
    case .tieba: return "text.bubble"
    case .zhihu: return "questionmark.bubble"
    case .x: return "xmark"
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
  /// 头像/昵称点按进统一用户页（本卡自带目的地，列表/详情通用）。
  @AppStorage(UnifiedSettings.readingFontFamilyKey)
  private var readingFontFamily = "system"
  @AppStorage(UnifiedSettings.readingFontSizeKey)
  private var readingFontSize = "standard"
  @AppStorage(UnifiedSettings.readingLineSpacingKey)
  private var readingLineSpacing = "standard"
  @State private var authorRoute: UnifiedAuthorRoute?
  /// 连点防重：0.8 秒内重复整卡点按只认第一次，防重复 push。
  @State private var deduper = PushDeduper()
  /// 信息流操作栏第三键收藏态（本地收藏仓，详情收藏同仓）。
  @State private var collected: Bool? = nil
  @Environment(\.heroNamespace) private var heroNamespace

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
        UnifiedRichTextView(
          rich: post.body, onTopic: onTopic, onMention: onMention,
          highlightAlways: true)
          .font(UnifiedReadingStyle.font(
            family: readingFontFamily,
            size: UnifiedReadingStyle.bodyFontSize(level: readingFontSize)))
          .lineSpacing(UnifiedReadingStyle.lineSpacing(level: readingLineSpacing))
          .foregroundStyle(.primary.opacity(0.88))
          .lineLimit(post.title == nil ? 6 : 3)
      }
      // 进帖 zoom 转场源：媒体区与详情 hero 同 id，点进
      // 放大、返回缩回（详情主卡 onOpen=nil 不挂，避免自匹配）。
      Group {
        if let heroNamespace, onOpen != nil, !post.media.isEmpty {
          UnifiedMediaSection(media: post.media)
            .matchedTransitionSource(id: post.id.key, in: heroNamespace)
        } else {
          UnifiedMediaSection(media: post.media)
        }
      }
      if let quoted = post.quoted?.post {
        quotedCard(quoted)
      }
      if onOpen != nil {
        hotCommentView
        actionBar
      } else {
        countsRow
      }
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
      guard let onOpen, deduper.shouldPush(post) else { return }
      onOpen()
    }
    .onAppear {
      // 热评窗口补齐：卡片露头即预取该帖热评（微博/知乎），
      // 缓存 Observable，回来自动显窗；此前只有预存批次
      // 预取、首屏卡片永远没热评（2026-12-23 真机）。
      if onOpen != nil {
        CommentPrefetchCache.shared.prefetch(posts: [post])
      }
    }
    .navigationDestination(item: $authorRoute) { route in
      UnifiedAuthorDestinationView(route: route)
    }
    .contextMenu {
      if post.id.platform == .zhihu, !post.author.id.isEmpty {
        Button(role: .destructive) {
          ZhihuBlocklist.blockAuthor(id: post.author.id, name: post.author.name)
        } label: {
          Label("屏蔽作者", systemImage: "person.crop.circle.badge.xmark")
        }
      }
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
      PlatformBadge(platform: post.id.platform, label: post.platformLabel)
        .contentShape(Capsule())
        .onTapGesture {}
        .accessibilityHidden(true)
    }
  }

  private var authorIdentity: some View {
    HStack(spacing: 10) {
      AvatarView(url: post.author.avatarURL, size: 36)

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
        UnifiedRichTextView(
          rich: quoted.body, onTopic: onTopic, onMention: onMention,
          highlightAlways: true
        )
        .font(UnifiedReadingStyle.font(
          family: readingFontFamily,
          size: UnifiedReadingStyle.bodyFontSize(level: readingFontSize) * 0.88))
        .lineSpacing(UnifiedReadingStyle.lineSpacing(level: readingLineSpacing))
        .lineLimit(4)
      }
      UnifiedMediaSection(media: quoted.media)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
  }

  /// 一条热评（图二布局）：灰底圆角框，左上赞数标，
  /// 作者名主题色 + 正文三行截断；无预取热评不占位。
  @ViewBuilder
  private var hotCommentView: some View {
    if let hot = CommentPrefetchCache.shared.peekHotComment(postID: post.id),
      !hot.body.plainText.isEmpty
    {
      VStack(alignment: .leading, spacing: 6) {
        if let likes = hot.likeCount, likes > 0 {
          Text("\(Self.format(likes))赞")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.accentColor, in: Capsule())
        }
        (Text(hot.author.name).foregroundStyle(Color.accentColor)
          + Text("：\(hot.body.plainText)"))
          .font(.subheadline)
          .lineLimit(3)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        Color.primary.opacity(0.06),
        in: RoundedRectangle(cornerRadius: 14))
    }
  }

  /// 操作栏三键统一（图二，用户更正）：大图标+计数三等分
  /// 点赞/评论/收藏，第三键是收藏不是分享。点赞/评论进
  /// 详情（真操作在详情底栏），收藏直接切换本地收藏仓
  /// （与详情收藏、「我的收藏」同仓）。
  private var isCollected: Bool {
    collected ?? (post.viewerState.isCollected
      || LocalCollectionStore.isCollected(post))
  }

  private var actionBar: some View {
    HStack(spacing: 0) {
      actionKey(
        icon: post.viewerState.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup",
        count: post.counts.likes ?? post.counts.upvotes)
      actionKey(icon: "text.bubble", count: post.counts.comments ?? post.counts.answers)
      Button {
        collected = LocalCollectionStore.toggle(post)
      } label: {
        actionLabel(
          icon: isCollected ? "star.fill" : "star",
          count: post.counts.favorites,
          tint: isCollected ? .orange : .secondary)
      }
      .buttonStyle(.plain)
      .frame(maxWidth: .infinity)
      .accessibilityLabel(isCollected ? "取消收藏" : "收藏")
    }
    .padding(.top, 2)
  }

  private func actionKey(icon: String, count: Int?) -> some View {
    Button {
      guard let onOpen, deduper.shouldPush(post) else { return }
      onOpen()
    } label: {
      actionLabel(icon: icon, count: count)
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity)
  }

  private func actionLabel(
    icon: String, count: Int?, tint: Color = .secondary
  ) -> some View {
    HStack(spacing: 6) {
      Image(systemName: icon).font(.title3)
      if let count {
        Text(Self.format(count)).font(.body)
      }
    }
    .foregroundStyle(tint)
    .frame(maxWidth: .infinity, minHeight: 36)
    .contentShape(Rectangle())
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
