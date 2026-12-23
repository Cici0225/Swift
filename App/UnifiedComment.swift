// 统一评论行（微博/知乎共用，原定义在知乎文件，2026-12-23 迁出到统一层）。
import SwiftUI

// MARK: - 统一评论行（楼中楼递归）

struct UnifiedCommentRow: View {
  let comment: UnifiedComment
  let isChild: Bool
  let isLoggedIn: Bool
  let expanded: Bool
  let onLike: (UnifiedComment) -> Void
  let onReply: (UnifiedComment) -> Void
  let onExpand: (UnifiedComment) -> Void
  /// 点评论作者头像/名字进主页；正文话题/@可点（第二包 C 组）。
  var onAuthor: ((UnifiedComment) -> Void)? = nil
  var onTopic: ((String) -> Void)? = nil
  var onMention: ((String) -> Void)? = nil
  @AppStorage(UnifiedSettings.readingFontFamilyKey)
  private var readingFontFamily = "system"
  @AppStorage(UnifiedSettings.readingFontSizeKey)
  private var readingFontSize = "standard"
  @AppStorage(UnifiedSettings.readingLineSpacingKey)
  private var readingLineSpacing = "standard"

  var body: some View {
  VStack(alignment: .leading, spacing: 6) {
    HStack(spacing: 8) {
      Button { onAuthor?(comment) } label: {
        AvatarView(url: comment.author.avatarURL, size: isChild ? 24 : 30)
      }
      .buttonStyle(.plain)
      .disabled(onAuthor == nil)
      .accessibilityLabel("\(comment.author.name)主页")
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 4) {
          Button { onAuthor?(comment) } label: {
            Text(comment.author.name).font(.subheadline.weight(.semibold)).lineLimit(1)
          }
          .buttonStyle(.plain)
          .disabled(onAuthor == nil)
          .foregroundStyle(.primary)
          if let tag = comment.author.handle, !tag.isEmpty {
            Text(tag).font(.caption2).foregroundStyle(.secondary)
          }
          if let replyTo = comment.replyToAuthorName, !replyTo.isEmpty {
            Text("回复 \(replyTo)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        if let date = comment.createdAt {
          Text(date, style: .relative).font(.caption2).foregroundStyle(.secondary)
        }
      }
      Spacer()
      Button {
        onLike(comment)
      } label: {
        Label(
          UnifiedPostCard.format(comment.likeCount ?? 0),
          systemImage: comment.isLiked ? "heart.fill" : "heart")
          .font(.caption)
      }
      .foregroundStyle(comment.isLiked ? .red : .secondary)
    }
    if !comment.body.isEmpty {
      UnifiedRichTextView(rich: comment.body, onTopic: onTopic, onMention: onMention)
        .font(UnifiedReadingStyle.font(
          family: readingFontFamily,
          size: UnifiedReadingStyle.bodyFontSize(level: readingFontSize)))
        .lineSpacing(UnifiedReadingStyle.lineSpacing(level: readingLineSpacing))
        .textSelection(.enabled)
    }
    ForEach(comment.media) { media in
      CachedRemoteImage(url: media.displayURL) { image in
        image.resizable().scaledToFit()
      } placeholder: {
        Color(.tertiarySystemFill).frame(height: 120)
      }
      .frame(maxWidth: 220, alignment: .leading)
      .clipShape(RoundedRectangle(cornerRadius: 10))
    }
    HStack(spacing: 16) {
      if isLoggedIn {
        Button("回复") { onReply(comment) }
          .font(.caption)
      }
      if !isChild, comment.childCount > comment.children.count,
        !expanded
      {
        Button("展开 \(comment.childCount) 条回复") {
          onExpand(comment)
        }
        .font(.caption)
      }
    }
    if !comment.children.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(comment.children.map(\.comment)) { child in
          UnifiedCommentRow(
              comment: child, isChild: true, isLoggedIn: isLoggedIn,
              expanded: true, onLike: onLike, onReply: onReply, onExpand: onExpand,
              onAuthor: onAuthor, onTopic: onTopic, onMention: onMention)
        }
      }
      .padding(.leading, 18)
      .padding(.vertical, 8)
      .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }
  }
  .padding(.vertical, 4)
}
}

// MARK: - 评论线程控制器（微博/知乎共用，2026-12-23 抽取）
//
// 状态机一份：分页去重、游标、展开楼中楼、新评论插入、按 id
// 更新（含子评论）。平台差异（接口、排序、登录守卫、乐观/悲观
// 点赞语义）留在各详情页的闭包里，不在此抹平。

@MainActor
@Observable
final class CommentThreadModel {
  private(set) var comments: [UnifiedComment] = []
  private(set) var hasMore = false
  private(set) var loaded = false
  private(set) var error: String?
  private(set) var expanded: Set<String> = []
  private var cursor: String?

  func load(
    reset: Bool,
    fetch: (String?) async throws
      -> (items: [UnifiedComment], nextCursor: String?, hasMore: Bool)
  ) async {
    do {
      let page = try await fetch(reset ? nil : cursor)
      if reset {
        comments = page.items
      } else {
        var seen = Set(comments.map(\.id.key))
        comments += page.items.filter { seen.insert($0.id.key).inserted }
      }
      cursor = page.nextCursor
      hasMore = page.hasMore
      loaded = true
      error = nil
    } catch {
      loaded = true
      self.error = error.localizedDescription
    }
  }

  /// 展开楼中楼：先标记展开再拉取，失败由调用方报错。
  func expand(
    _ comment: UnifiedComment,
    fetch: () async throws -> [UnifiedComment]
  ) async throws {
    expanded.insert(comment.id.rawID)
    let children = try await fetch()
    if let index = comments.firstIndex(where: { $0.id == comment.id }) {
      comments[index].children = children.map(UnifiedCommentBox.init)
    }
  }

  func update(_ id: UnifiedPostID, _ mutate: (inout UnifiedComment) -> Void) {
    for index in comments.indices {
      if comments[index].id == id {
        mutate(&comments[index])
        return
      }
      for childIndex in comments[index].children.indices
      where comments[index].children[childIndex].comment.id == id {
        var child = comments[index].children[childIndex].comment
        mutate(&child)
        comments[index].children[childIndex] = UnifiedCommentBox(child)
        return
      }
    }
  }

  /// 插入刚发表的评论。回复顶层评论→挂到其楼中楼并展开；
  /// 新评论→插顶。回复楼中楼子评论（父级不在顶层）返回 false，
  /// 由调用方决定刷新回读还是插顶，不在此编造位置。
  @discardableResult
  func insertCreated(_ created: UnifiedComment, replyTo: UnifiedComment?) -> Bool {
    if let replyTo {
      guard let index = comments.firstIndex(where: { $0.id == replyTo.id })
      else { return false }
      comments[index].children.append(UnifiedCommentBox(created))
      comments[index].childCount += 1
      expanded.insert(replyTo.id.rawID)
      return true
    }
    comments.insert(created, at: 0)
    return true
  }

  func insertTop(_ comment: UnifiedComment) {
    comments.insert(comment, at: 0)
  }
}

/// 评论区版式一份（标题行槽位放微博排序 Picker，知乎传空）。
struct UnifiedCommentsSection<Header: View>: View {
  let thread: CommentThreadModel
  let isLoggedIn: Bool
  let onRetry: () -> Void
  let onLoadMore: () -> Void
  let onLike: (UnifiedComment) -> Void
  let onReply: (UnifiedComment) -> Void
  let onExpand: (UnifiedComment) -> Void
  var onAuthor: ((UnifiedComment) -> Void)? = nil
  var onTopic: ((String) -> Void)? = nil
  var onMention: ((String) -> Void)? = nil
  @ViewBuilder var header: () -> Header

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Divider()
      HStack {
        Text("评论").font(.headline)
        Spacer()
        header()
      }
      if let error = thread.error {
        HStack(spacing: 8) {
          Text("评论加载失败：\(error)").font(.footnote).lineLimit(2)
          Spacer()
          Button("重试", action: onRetry)
            .font(.footnote.weight(.semibold))
        }
      }
      ForEach(thread.comments) { comment in
        UnifiedCommentRow(
          comment: comment, isChild: false,
          isLoggedIn: isLoggedIn,
          expanded: thread.expanded.contains(comment.id.rawID),
          onLike: onLike, onReply: onReply, onExpand: onExpand,
          onAuthor: onAuthor, onTopic: onTopic, onMention: onMention)
      }
      if thread.loaded, thread.comments.isEmpty, thread.error == nil {
        Text("还没有评论").font(.footnote).foregroundStyle(.secondary)
      }
      if thread.hasMore {
        Button("加载更多评论", action: onLoadMore)
          .font(.footnote.weight(.semibold))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
      }
    }
  }
}
