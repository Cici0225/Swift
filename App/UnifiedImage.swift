// 统一图片管线（阶段2提前奠基，2026-12-23 用户定调统一化）：
// 壳层所有远程图走同一组件——内存 NSCache + URLCache 磁盘缓存，
// 同 URL 只下载一次；已缓存图首帧直接上屏，不闪占位图标
// （我的页头像闪、卡片图闪的共同根源是裸 AsyncImage 无缓存）。
// 微博图床需 Referer，统一在此注入，四平台同逻辑。
import SwiftUI
import UIKit

@MainActor
final class UnifiedImageCache {
  static let shared = UnifiedImageCache()
  private let memory = NSCache<NSURL, UIImage>()
  private var inFlight: [URL: Task<UIImage?, Never>] = [:]

  private init() {
    memory.countLimit = 300
    memory.totalCostLimit = 128 * 1024 * 1024
    if URLCache.shared.memoryCapacity < 32 * 1024 * 1024 {
      URLCache.shared = URLCache(
        memoryCapacity: 32 * 1024 * 1024,
        diskCapacity: 300 * 1024 * 1024)
    }
  }

  func cached(_ url: URL) -> UIImage? {
    memory.object(forKey: url as NSURL)
  }

  func load(_ url: URL) async -> UIImage? {
    if let hit = cached(url) { return hit }
    if let task = inFlight[url] { return await task.value }
    let task = Task<UIImage?, Never> {
      var request = URLRequest(url: url)
      request.cachePolicy = .returnCacheDataElseLoad
      if let host = url.host, host.contains("sinaimg") || host.contains("weibo") {
        request.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
      }
      guard let (data, _) = try? await URLSession.shared.data(for: request),
        let image = UIImage(data: data)
      else { return nil }
      return image
    }
    inFlight[url] = task
    let image = await task.value
    inFlight[url] = nil
    if let image {
      memory.setObject(
        image, forKey: url as NSURL,
        cost: Int(image.size.width * image.size.height * 4))
    }
    return image
  }

  /// 预加载（设置项后续接入）：批量暖缓存，不阻塞 UI。
  func prefetch(_ urls: [URL]) {
    for url in urls where cached(url) == nil {
      Task { _ = await load(url) }
    }
  }
}

/// 与 AsyncImage 同形态的统一缓存图：content 拿 SwiftUI Image，
/// placeholder 在未加载/失败时显示。缓存命中首帧即图、无闪烁。
struct CachedRemoteImage<Content: View, Placeholder: View>: View {
  let url: URL?
  @ViewBuilder let content: (Image) -> Content
  @ViewBuilder let placeholder: () -> Placeholder
  @State private var loaded: UIImage?

  init(
    url: URL?,
    @ViewBuilder content: @escaping (Image) -> Content,
    @ViewBuilder placeholder: @escaping () -> Placeholder
  ) {
    self.url = url
    self.content = content
    self.placeholder = placeholder
    _loaded = State(
      initialValue: url.flatMap { UnifiedImageCache.shared.cached($0) })
  }

  var body: some View {
    Group {
      if let loaded {
        content(Image(uiImage: loaded))
      } else {
        placeholder()
      }
    }
    .task(id: url) {
      guard let url else { return }
      if let hit = UnifiedImageCache.shared.cached(url) {
        loaded = hit
        return
      }
      loaded = await UnifiedImageCache.shared.load(url)
    }
  }
}
