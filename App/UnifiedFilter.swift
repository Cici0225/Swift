// 统一过滤层（阶段2，2026-12-23 统一化）：一份规则、一处执行。
// 旧问题：微博/X 过滤词只在模块原生卡片里生效，统一流/搜索/
// 话题全部绕过，设置填了不生效；知乎屏蔽只覆盖部分路径。
// 现：规则仍存各原 store（设置 UI 不变、不丢旧数据），壳层在
// UnifiedPost 入列处统一执行——关键词命中标题/正文/作者名、
// 知乎屏蔽用户命中作者 id/名，四平台同覆盖面。
// 贴吧模块内已有更全引擎（吧/用户/词），此处关键词再过一遍无害。
import Foundation
import WeiboModule
import ZhihuModule

@MainActor
enum UnifiedFilter {
  private static var keywords: [String] {
    let weibo = WeiboEntry.settingsSnapshot().filterKeywords
    let zhihu = ZhihuEntry.settingsSnapshot().blockedKeywords
    return (weibo + zhihu)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  private static var blockedAuthorKeys: Set<String> {
    Set(ZhihuEntry.settingsSnapshot().blockedUsers.flatMap { [$0.id, $0.name] })
  }

  static func shouldKeep(_ post: UnifiedPost) -> Bool {
    shouldKeep(post, keywords: keywords, blocked: blockedAuthorKeys)
  }

  private static func shouldKeep(
    _ post: UnifiedPost, keywords: [String], blocked: Set<String>
  ) -> Bool {
    if blocked.contains(post.author.id) || blocked.contains(post.author.name) {
      return false
    }
    guard !keywords.isEmpty else { return true }
    let haystack = [
      post.title ?? "", post.body.plainText, post.author.name,
      post.source?.name ?? "",
    ].joined(separator: "\n")
    return !keywords.contains {
      haystack.localizedCaseInsensitiveContains($0)
    }
  }

  static func apply(_ posts: [UnifiedPost]) -> [UnifiedPost] {
    let words = keywords
    let blocked = blockedAuthorKeys
    guard !words.isEmpty || !blocked.isEmpty else { return posts }
    return posts.filter { shouldKeep($0, keywords: words, blocked: blocked) }
  }
}

@MainActor
extension Array where Element == UnifiedPost {
  /// 入列前统一过滤（各信息流/搜索/话题模型共用）。
  var unifiedFiltered: [UnifiedPost] { UnifiedFilter.apply(self) }
}

/// 知乎屏蔽作者一份入口（卡片长按菜单调用，写回模块原 store）。
@MainActor
enum ZhihuBlocklist {
  static func blockAuthor(id: String, name: String) {
    ZhihuEntry.updateSettings(addBlockedUser: (id: id, name: name))
  }
}
