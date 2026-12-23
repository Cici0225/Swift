// 统一评论行（微博/知乎共用，原定义在知乎文件，2026-12-23 迁出到统一层）。
import SwiftUI

// MARK: - 统一评论行（楼中楼递归）

struct UnifiedCommentRow: View {
  let comment: UnifiedComment
  let isChild: Bool
  let isLoggedIn: Bool
  let onLike: (UnifiedComment) -> Void
  let onReply: (UnifiedComment) -> Void
  let onExpand: (UnifiedComment) -> Void
  /// 点评论作者头像/名字进主页；正文话题/@可点（第二包 C 组）。
  var onAuthor: ((UnifiedComment) -> Void)? = nil
  var onTopic: ((String) -> Void)? = nil
  var onMention: ((String) -> Void)? = nil
  /// sheet 内父评论行隐藏预览框（回复在下方列表全量展示）。
  var showsChildren = true
  @AppStorage(UnifiedSettings.readingFontFamilyKey)
  private var readingFontFamily = "system"
  @AppStorage(UnifiedSettings.readingFontSizeKey)
  private var readingFontSize = "standard"
  @AppStorage(UnifiedSettings.readingLineSpacingKey)
  private var readingLineSpacing = "standard"
  @State private var viewerRequest: UnifiedImageViewerRequest?

  private var previewChildren: [UnifiedComment] {
    Array(comment.children.prefix(3).map(\.comment))
  }
  private var showsOpenAll: Bool {
    comment.childCount > previewChildren.count
      || comment.children.count > previewChildren.count
      || (comment.childCount == 0 && !comment.children.isEmpty)
  }
  private var openAllTitle: String {
    let total = max(comment.childCount, comment.children.count)
    return total > previewChildren.count
      ? "查看全部\(total)条回复" : "查看全部回复"
  }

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
    ForEach(Array(comment.media.enumerated()), id: \.offset) { offset, media in
      CachedRemoteImage(url: media.displayURL) { image in
        image.resizable().scaledToFit()
      } placeholder: {
        Color(.tertiarySystemFill).frame(height: 120)
      }
      .frame(maxWidth: 220, alignment: .leading)
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .contentShape(Rectangle())
      // 评论图点开大图，与帖子媒体同一查看器（整组翻页）。
      .onTapGesture {
        let images = comment.media.filter { $0.kind != .video }
        let start = images.firstIndex(where: { $0.id == media.id }) ?? offset
        viewerRequest = UnifiedImageViewerRequest(
          urls: images.map(\.url), index: start)
      }
    }
    if isLoggedIn {
      Button("回复") { onReply(comment) }
        .font(.caption)
    }
    // 楼中楼打开方式与贴吧统一（2026-12-23 用户定）：灰框预览
    // 前 3 条 +「查看全部N条回复 >」，点开 sheet 看全部（父评论
    // 置顶 + 回复列表分页），不再行内展开。微博此前行内展开
    // 拉取失败/为空时按钮消失且无重试，看起来打不开；sheet 内
    // 有加载/失败重试/空态。childCount 接口未下发（0）但已有
    // 预览时也给入口，不把楼中楼堵死。
    if showsChildren, !isChild, !previewChildren.isEmpty || comment.childCount > 0 {
      VStack(alignment: .leading, spacing: 10) {
        ForEach(previewChildren) { child in
          UnifiedCommentRow(
              comment: child, isChild: true, isLoggedIn: isLoggedIn,
              onLike: onLike, onReply: onReply, onExpand: onExpand,
              onAuthor: onAuthor, onTopic: onTopic, onMention: onMention)
        }
        if showsOpenAll {
          Button { onExpand(comment) } label: {
            HStack(spacing: 2) {
              Text(openAllTitle)
              Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }
  }
  .padding(.vertical, 4)
  .unifiedImageViewer($viewerRequest)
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

  /// 插入刚发表的评论。回复顶层评论→挂到其楼中楼预览；
  /// 新评论→插顶。回复楼中楼子评论（父级不在顶层）返回 false，
  /// 由调用方决定刷新回读还是插顶，不在此编造位置。
  @discardableResult
  func insertCreated(_ created: UnifiedComment, replyTo: UnifiedComment?) -> Bool {
    if let replyTo {
      guard let index = comments.firstIndex(where: { $0.id == replyTo.id })
      else { return false }
      comments[index].children.append(UnifiedCommentBox(created))
      comments[index].childCount += 1
      return true
    }
    comments.insert(created, at: 0)
    return true
  }

  func insertTop(_ comment: UnifiedComment) {
    comments.insert(comment, at: 0)
  }
}


/// 评论区头统一（2026-12-23 用户定）：全平台同一条——
/// 左「全部回复 / 只看作者」，右胶囊「热门 / 正序 / 倒序」，
/// 与贴吧 ReplyControlBar 同形态（贴吧「只看楼主」改名
/// 「只看作者」）。排序语义：热门=服务端热度序原样，
/// 正序/倒序=按时间升/降（微博/知乎切服务端时间序重拉后
/// 本地再排方向，X 无排序接口本地排）。
enum UnifiedReplySort: String, CaseIterable, Identifiable {
  case hot, ascending, descending
  var id: String { rawValue }
  var title: String {
    switch self {
    case .hot: return "热门"
    case .ascending: return "正序"
    case .descending: return "倒序"
    }
  }
}

struct UnifiedReplyControlBar: View {
  @Binding var onlyAuthor: Bool
  @Binding var sort: UnifiedReplySort

  var body: some View {
    HStack(spacing: 16) {
      filterButton("全部回复", selected: !onlyAuthor) { onlyAuthor = false }
      filterButton("只看作者", selected: onlyAuthor) { onlyAuthor = true }
      Spacer(minLength: 8)
      HStack(spacing: 0) {
        ForEach(UnifiedReplySort.allCases) { item in
          Button { sort = item } label: {
            Text(item.title)
              .font(.subheadline.weight(sort == item ? .semibold : .regular))
              .foregroundStyle(sort == item ? Color.primary : Color.secondary)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
              .frame(minWidth: 48, minHeight: 36)
              .background(
                Capsule(style: .continuous)
                  .fill(sort == item ? Color(uiColor: .systemBackground) : Color.clear)
                  .padding(3))
          }
          .buttonStyle(.plain)
          .accessibilityLabel("按\(item.title)排列回复")
          .accessibilityAddTraits(sort == item ? [.isSelected] : [])
        }
      }
      .background(
        Capsule(style: .continuous).fill(Color.primary.opacity(0.06)))
    }
    .accessibilityElement(children: .contain)
  }

  private func filterButton(
    _ title: String, selected: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Text(title)
        .font(.body.weight(selected ? .bold : .regular))
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(minHeight: 36)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? [.isSelected] : [])
  }
}

/// 评论区版式一份（头统一为全部回复/只看作者 + 热门/正序/倒序）。
/// 楼中楼打开方式与贴吧统一：预览框「查看全部N条回复」→ sheet
/// （父评论置顶 + 全部回复分页），微博/知乎同一套，平台差异只
/// 在 loadChildren 接口（微博游标分页，知乎一次全量）。
struct UnifiedCommentsSection: View {
  let thread: CommentThreadModel
  let isLoggedIn: Bool
  /// 帖子作者 id，「只看作者」按此过滤已加载评论。
  let authorID: String
  let onRetry: () -> Void
  let onLoadMore: () -> Void
  let onLike: (UnifiedComment) -> Void
  let onReply: (UnifiedComment) -> Void
  let loadChildren: (UnifiedComment, String?) async throws
    -> (items: [UnifiedComment], nextCursor: String?, hasMore: Bool)
  var onAuthor: ((UnifiedComment) -> Void)? = nil
  var onTopic: ((String) -> Void)? = nil
  var onMention: ((String) -> Void)? = nil
  /// 排序切换通知详情页切服务端序重拉（热门/时间）。
  var onSortChange: ((UnifiedReplySort) -> Void)? = nil
  @State private var threadParent: UnifiedComment?
  @State private var onlyAuthor = false
  @State private var sort: UnifiedReplySort = .hot

  private var displayed: [UnifiedComment] {
    var items = thread.comments
    if onlyAuthor {
      items = items.filter { $0.author.id == authorID }
    }
    switch sort {
    case .hot:
      return items
    case .ascending:
      return items.sorted {
        ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast)
      }
    case .descending:
      return items.sorted {
        ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Divider()
      UnifiedReplyControlBar(onlyAuthor: $onlyAuthor, sort: $sort)
        .onChange(of: sort) { _, newValue in onSortChange?(newValue) }
      if let error = thread.error {
        HStack(spacing: 8) {
          Text("评论加载失败：\(error)").font(.footnote).lineLimit(2)
          Spacer()
          Button("重试", action: onRetry)
            .font(.footnote.weight(.semibold))
        }
      }
      ForEach(displayed) { comment in
        UnifiedCommentRow(
          comment: comment, isChild: false,
          isLoggedIn: isLoggedIn,
          onLike: onLike, onReply: onReply,
          onExpand: { threadParent = $0 },
          onAuthor: onAuthor, onTopic: onTopic, onMention: onMention)
      }
      if thread.loaded, displayed.isEmpty, thread.error == nil {
        Text(onlyAuthor ? "作者还没有回复" : "还没有评论")
          .font(.footnote).foregroundStyle(.secondary)
      }
      if thread.hasMore {
        Button("加载更多评论", action: onLoadMore)
          .font(.footnote.weight(.semibold))
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
      }
    }
    .sheet(item: $threadParent) { parent in
      UnifiedCommentThreadSheet(
        parent: parent, isLoggedIn: isLoggedIn,
        loadChildren: loadChildren,
        onLike: onLike, onReply: onReply,
        onAuthor: onAuthor, onTopic: onTopic, onMention: onMention)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
  }
}

/// 楼中楼 sheet（贴吧 SubpostListSheet 同形态）：父评论置顶、
/// 分隔线、全部回复列表分页；加载/失败重试/空态都在 sheet 内，
/// 不再行内展开后无声消失。回复/作者/话题需回详情层呈现，
/// 先关 sheet 再回调，避免双 sheet 冲突。
private struct UnifiedCommentThreadSheet: View {
  let parent: UnifiedComment
  let isLoggedIn: Bool
  let loadChildren: (UnifiedComment, String?) async throws
    -> (items: [UnifiedComment], nextCursor: String?, hasMore: Bool)
  let onLike: (UnifiedComment) -> Void
  let onReply: (UnifiedComment) -> Void
  var onAuthor: ((UnifiedComment) -> Void)? = nil
  var onTopic: ((String) -> Void)? = nil
  var onMention: ((String) -> Void)? = nil
  @Environment(\.dismiss) private var dismiss
  @State private var children: [UnifiedComment] = []
  @State private var cursor: String?
  @State private var hasMore = false
  @State private var loaded = false
  @State private var loading = false
  @State private var error: String?

  private var total: Int { max(parent.childCount, children.count) }

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          UnifiedCommentRow(
            comment: parent, isChild: false, isLoggedIn: isLoggedIn,
            onLike: onLike, onReply: { c in closeThen { onReply(c) } },
            onExpand: { _ in },
            onAuthor: onAuthor.map { cb in { c in closeThen { cb(c) } } },
            onTopic: onTopic.map { cb in { t in closeThen { cb(t) } } },
            onMention: onMention.map { cb in { m in closeThen { cb(m) } } },
            showsChildren: false)
          Divider()
          if loading, !loaded, children.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
          }
          ForEach(children) { child in
            UnifiedCommentRow(
              comment: child, isChild: true, isLoggedIn: isLoggedIn,
              onLike: { target in
                toggleLocalLike(target)
                onLike(target)
              },
              onReply: { c in closeThen { onReply(c) } },
              onExpand: { _ in },
              onAuthor: onAuthor.map { cb in { c in closeThen { cb(c) } } },
              onTopic: onTopic.map { cb in { t in closeThen { cb(t) } } },
              onMention: onMention.map { cb in { m in closeThen { cb(m) } } })
              .onAppear {
                if child.id == children.last?.id, hasMore, !loading {
                  Task { await load(reset: false) }
                }
              }
          }
          if let error {
            HStack(spacing: 8) {
              Text("回复加载失败：\(error)").font(.footnote).lineLimit(2)
              Spacer()
              Button("重试") { Task { await load(reset: !loaded) } }
                .font(.footnote.weight(.semibold))
            }
          } else if loaded, children.isEmpty {
            Text("还没有回复").font(.footnote).foregroundStyle(.secondary)
          }
          if hasMore, !loading {
            Button("加载更多回复") { Task { await load(reset: false) } }
              .font(.footnote.weight(.semibold))
              .frame(maxWidth: .infinity).padding(.vertical, 8)
          }
          if loading, loaded {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
          }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
      }
      .navigationTitle(total > 0 ? "本楼的回复(\(total)条)" : "本楼的回复")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button { dismiss() } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
          }
          .accessibilityLabel("关闭楼中楼")
        }
      }
      .task { await load(reset: true) }
    }
  }

  private func closeThen(_ action: @escaping () -> Void) {
    dismiss()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: action)
  }

  private func toggleLocalLike(_ target: UnifiedComment) {
    guard let index = children.firstIndex(where: { $0.id == target.id })
    else { return }
    children[index].isLiked = !target.isLiked
    children[index].likeCount = max(
      0, (target.likeCount ?? 0) + (target.isLiked ? -1 : 1))
  }

  private func load(reset: Bool) async {
    guard !loading else { return }
    loading = true
    defer { loading = false }
    // 先拿预览垫底，拉取失败/为空也不把已有回复弄没。
    if reset, children.isEmpty {
      children = parent.children.map(\.comment)
    }
    do {
      let page = try await loadChildren(parent, reset ? nil : cursor)
      if reset {
        if !page.items.isEmpty { children = page.items }
      } else {
        var seen = Set(children.map(\.id.key))
        children += page.items.filter { seen.insert($0.id.key).inserted }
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
}
