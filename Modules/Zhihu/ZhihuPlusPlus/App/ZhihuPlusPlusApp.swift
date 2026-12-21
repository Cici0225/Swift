import SwiftUI
import UIKit

/// M1 壳接入入口：原 @main App 改为工厂，根视图与环境注入保持原样。
@MainActor
public enum ZhihuEntry {
    public static func makeRootViewController() -> UIViewController {
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 512 * 1024 * 1024)
        let account = AccountStore.shared
        let settings = AppSettings.shared
        let root = MainTabView()
            .environment(account)
            .environment(settings)
            .task {
                await ZhihuClient.shared.ensureGuestCookies()
                await account.refreshProfile()
            }
        return UIHostingController(rootView: root)
    }
}
