// 统一图片管线（阶段2提前奠基，2026-12-23 用户定调统一化）：
// 壳层所有远程图走同一组件——内存 NSCache + URLCache 磁盘缓存，
// 同 URL 只下载一次；已缓存图首帧直接上屏，不闪占位图标
// （我的页头像闪、卡片图闪的共同根源是裸 AsyncImage 无缓存）。
// 微博图床需 Referer，统一在此注入，四平台同逻辑。
import ImageIO
import SwiftUI
import UIKit

@MainActor
final class UnifiedImageCache {
  static let shared = UnifiedImageCache()
  private let memory = NSCache<NSURL, UIImage>()
  private var inFlight: [URL: Task<UIImage?, Never>] = [:]

  private init() {
    applyLimit(megabytes: UnifiedSettings.imageCacheLimitMB)
  }

  /// 图片缓存上限一份口径：设置 Picker 同步到壳层内存/磁盘缓存
  /// （此前只作用微博模块，壳层固定值与设置脱节）。
  func applyLimit(megabytes: Int) {
    let mb = max(50, megabytes)
    memory.countLimit = 300
    memory.totalCostLimit = min(128, mb) * 1024 * 1024
    if URLCache.shared.diskCapacity != mb * 1024 * 1024 {
      URLCache.shared = URLCache(
        memoryCapacity: 32 * 1024 * 1024,
        diskCapacity: mb * 1024 * 1024)
    }
  }

  nonisolated static func downsample(_ data: Data, maxPixel: Int) -> UIImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let cg = CGImageSourceCreateThumbnailAtIndex(
        source, 0, options as CFDictionary)
    else { return UIImage(data: data) }
    return UIImage(cgImage: cg)
  }

  /// 壳层/知乎共用 URLCache 磁盘用量（全局缓存汇总用）。
  var diskUsageBytes: Int { URLCache.shared.currentDiskUsage }

  func clear() {
    memory.removeAllObjects()
    inFlight.removeAll()
    URLCache.shared.removeAllCachedResponses()
  }

  func cached(_ url: URL) -> UIImage? {
    memory.object(forKey: url as NSURL)
  }

  /// 大图查看器原图加载：不降采样（列表图 1200px 降采样
  /// 放大看会糊），Referer/UA 与列表同口径；结果回填内存
  /// 缓存，列表同 URL 之后直接命中。
  func loadFull(_ url: URL) async -> UIImage? {
    var request = URLRequest(url: url)
    request.cachePolicy = .returnCacheDataElseLoad
    if let host = url.host, host.contains("sinaimg") || host.contains("weibo") {
      request.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
    } else if let host = url.host, host.hasSuffix("twimg.com") {
      request.setValue("https://x.com/", forHTTPHeaderField: "Referer")
    }
    request.setValue(
      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
      forHTTPHeaderField: "User-Agent")
    guard let (data, response) = try? await URLSession.shared.data(for: request),
      (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
      let image = UIImage(data: data)
    else {
      URLCache.shared.removeCachedResponse(for: request)
      return cached(url)
    }
    memory.setObject(
      image, forKey: url as NSURL,
      cost: Int(image.size.width * image.size.height * 4))
    return image
  }

  func load(_ url: URL) async -> UIImage? {
    if let hit = cached(url) { return hit }
    if let task = inFlight[url] { return await task.value }
    let task = Task<UIImage?, Never> {
      var request = URLRequest(url: url)
      request.cachePolicy = .returnCacheDataElseLoad
      // 防盗链：微博图床无 Referer/浏览器 UA 回 403（模块
      // ImageLoader 同口径）；X 图床同理。
      if let host = url.host, host.contains("sinaimg") || host.contains("weibo") {
        request.setValue("https://weibo.com/", forHTTPHeaderField: "Referer")
      } else if let host = url.host, host.hasSuffix("twimg.com") {
        request.setValue("https://x.com/", forHTTPHeaderField: "Referer")
      }
      request.setValue(
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
          + "(KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36",
        forHTTPHeaderField: "User-Agent")
      guard let (data, response) = try? await URLSession.shared.data(for: request),
        (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true
      else {
        // 失败响应可能已被 URLCache 缓存（403 灰块恒不加载），
        // 清掉该 URL 缓存，下次重试走网络。
        URLCache.shared.removeCachedResponse(for: request)
        return nil
      }
      // 降采样后台解码（2026-12-23 横滑掉帧）：原图全尺寸在
      // 主线程解码+上屏缩放是滑动卡顿源；缩到屏宽级 1200px。
      return await Task.detached(priority: .userInitiated) {
        Self.downsample(data, maxPixel: 1200)
      }.value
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
