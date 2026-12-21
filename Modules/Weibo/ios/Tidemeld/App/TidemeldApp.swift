import SwiftUI
import UIKit

/// M1 壳接入入口：原 @main App 改为工厂。AppGraph 全局单例，
/// 微博/X 共用同一图，靠 feedSelection 区分（壳层切换时设置）。
@MainActor
public enum WeiboEntry {
    private static var graph: AppGraph?

    public static func makeRootViewController(feed: String) -> UIViewController {
        if graph == nil { graph = AppGraph.create() }
        let graph = graph!
        if let selection = FeedSelection(rawValue: feed) {
            graph.settings.update { $0.feedSelection = selection }
        }
        return UIHostingController(rootView: RootView().environment(graph))
    }
}
