import Observation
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
    static var tabViewControllers: [String: UIViewController] = [:]
    /// 路线 A 原生 TabView：壳层告知当前激活的 X 页签，
    /// 只有激活根上报 chrome/呈现 sheet，避免隐藏页签抢呈现。
    public static let tabShell = WeiboTabShellController()
    static var chromeVisibilityChanged: ((Bool) -> Void)?
    static var unreadChange: ((Int) -> Void)?
    /// 最近一次上报的壳栏可见性 / 未读状态，供回调后设置时补发。
    static var lastChromeVisibility: Bool?
    static var lastUnread: Int?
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

    /// 路线 A：每页签一个固定页根 VC（home/search/notifications/settings），
    /// 缓存保活，导航栈在 AppGraph.router.paths 按页签保留。
    public static func makeTabViewController(tab name: String) -> UIViewController {
        setFeed("x")
        if let cached = tabViewControllers[name] { return cached }
        let tab: AppTab
        switch name.lowercased() {
        case "search": tab = .search
        case "notifications": tab = .notifications
        case "settings": tab = .settings
        default: tab = .home
        }
        let controller = UIHostingController(
            rootView: RootView(fixedTab: tab, tabShell: tabShell).environment(ensureGraph()))
        tabViewControllers[name] = controller
        return controller
    }

    /// 壳层每次切到微博/X 平台时调用（"weibo" / "x"；"all" 亦可）。
    public static func setFeed(_ feed: String) {
        guard let selection = FeedSelection(rawValue: feed) else { return }
        ensureGraph().settings.update { $0.feedSelection = selection }
    }
}


/// 壳层与 X 每页签根之间的激活状态通道。
@MainActor
@Observable
public final class WeiboTabShellController {
    public init() {}
    /// 当前激活页签名（home/search/notifications/settings），
    /// 不在 X 平台时为空串。
    public var activeTabName = ""
}
