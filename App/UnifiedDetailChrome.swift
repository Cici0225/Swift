// 统一详情控件（第 6 步，参考 XHSNative 详情形态，用户 2026-12-22 定）：
// 顶部左胶囊返回+用户（点头像进主页位）、右胶囊同一样式同一按钮位
// （贴吧=进吧，微博/X=话题，知乎=话题/问题；不要分享）；
// 底部固定评论长胶囊+点赞+收藏+看评论（带计数）。
// 正文下平台独有区由各详情页自己放（知乎赞/踩、微博排序等）。
import SwiftUI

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

/// 打开统一搜索（详情话题位等跨页签动作经通知回壳层）。
extension Notification.Name {
  static let shellOpenUnifiedSearch = Notification.Name("shell.openUnifiedSearch")
}

func openUnifiedSearch(_ query: String) {
  NotificationCenter.default.post(
    name: .shellOpenUnifiedSearch, object: nil, userInfo: ["query": query])
}

/// 详情顶部双胶囊。右胶囊：title 为首个话题/进吧/问题，
/// topics 多于一个时点按开首个、长按菜单展开全部。
struct UnifiedDetailTopBar: View {
  let author: UnifiedAuthor
  let platformLabel: String
  let rightTitle: String?
  var rightTopics: [String] = []
  let onBack: () -> Void
  let onAuthor: () -> Void
  let onRight: (String) -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      HStack(spacing: 8) {
        Button { onBack() } label: {
          Image(systemName: "chevron.left")
            .font(.body.weight(.semibold))
            .frame(width: 28, height: 36)
        }
        .accessibilityLabel("返回")
        Button { onAuthor() } label: {
          HStack(spacing: 8) {
            AsyncImage(url: author.avatarURL) { image in
              image.resizable().scaledToFill()
            } placeholder: {
              Image(systemName: "person.crop.circle.fill").foregroundStyle(.secondary)
            }
            .frame(width: 30, height: 30)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 0) {
              Text(author.name.isEmpty ? platformLabel : author.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
              if let handle = author.handle, !handle.isEmpty {
                Text(handle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
              }
            }
          }
        }
        .accessibilityLabel("\(author.name)主页")
      }
      .foregroundStyle(.primary)
      .padding(.leading, 6)
      .padding(.trailing, 14)
      .frame(height: 44)
      .glassEffect(.regular.interactive(), in: .capsule)

      Spacer(minLength: 0)

      if let rightTitle, !rightTitle.isEmpty {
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
          .frame(height: 44)
          .glassEffect(.regular.interactive(), in: .capsule)
        } primaryAction: {
          onRight(rightTitle)
        }
        .accessibilityLabel(rightTitle)
      }
    }
    .padding(.horizontal, 12)
    .padding(.top, 6)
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
