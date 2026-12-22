import SwiftUI
import UIKit

/// M1 壳接入入口：原 @main App 改为工厂。AppGraph 全局单例，
/// 微博/X 共用同一图与同一根 VC，靠 feedSelection 区分
/// （壳层每次切平台调用 setFeed 更新，避免缓存 VC 后 feed 不重置）。
/// 其余壳接口见 ShellBridge.swift。
@MainActor
public enum WeiboEntry {
    static var graph: AppGraph?
    static var rootViewController: UIViewController?
    static var chromeVisibilityChanged: ((Bool) -> Void)?
    static var unreadChange: ((Bool) -> Void)?
    /// 最近一次上报的壳栏可见性 / 未读状态，供回调后设置时补发。
    static var lastChromeVisibility: Bool?
    static var lastUnread: Bool?
    /// aggregatePage 取回的 Status 缓存（id -> Status），供详情页 initial。
    static var aggregateStatuses: [String: Status] = [:]
    static var aggregateStatusOrder: [String] = []
    /// 聚合详情外部导航栈的根路由（见 ShellBridge）。
    static var externalRootRoute: Route?

    static func ensureGraph() -> AppGraph {
        if graph == nil { graph = AppGraph.create() }
        return graph!
    }

    /// 缓存单个根 VC 复用：微博/X 是同一页签栈，只换 feedSelection。
    public static func makeRootViewController(feed: String) -> UIViewController {
        setFeed(feed)
        if let rootViewController { return rootViewController }
        let controller = UIHostingController(rootView: RootView().environment(ensureGraph()))
        rootViewController = controller
        return controller
    }

    /// 壳层每次切到微博/X 平台时调用（"weibo" / "x"；"all" 亦可）。
    public static func setFeed(_ feed: String) {
        guard let selection = FeedSelection(rawValue: feed) else { return }
        ensureGraph().settings.update { $0.feedSelection = selection }
    }
}
