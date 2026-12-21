import Foundation
import SwiftUI

// Swift 三合一整合：原 @main 入口已移除，壳层经 TiebaEntry.makeRootViewController
// 挂载本模块；此结构仅保留原 App 的环境注入清单作参照，不再作为入口运行。
struct TiebaPureApp: App {
    @StateObject private var environment = AppEnvironment.live()
    @StateObject private var appearanceStore = AppAppearanceStore.live()
    @StateObject private var readingPreferencesStore = ReadingPreferencesStore.live()
    @StateObject private var readerFontStore = ReaderFontStore.shared

    var body: some Scene {
        WindowGroup {
            Group {
#if DEBUG
                if ProcessInfo.processInfo.arguments.contains("UITEST_REMOTE_IMAGE_REUSE") {
                    RemoteImageReuseUITestHost()
                } else if ProcessInfo.processInfo.arguments.contains("UITEST_READER_MEDIA_POLICY") {
                    ReaderMediaPolicyUITestHost()
                } else if ProcessInfo.processInfo.arguments.contains("UITEST_IMAGE_VIEWER") {
                    ImageViewerUITestHost()
                } else {
                    RootView()
                }
#else
                RootView()
#endif
            }
            .environmentObject(environment)
            .environmentObject(environment.contentSubmissionSettingsStore)
            .environmentObject(environment.forumSignSettingsStore)
            .environmentObject(environment.forumSignCoordinator)
            .environmentObject(appearanceStore)
            .environmentObject(readingPreferencesStore)
            .environmentObject(readerFontStore)
            .environment(\.readingPreferences, readingPreferencesStore.preferences)
            .preferredColorScheme(appearanceStore.selection.preferredColorScheme)
            .task(id: readerFontStore.isReady) {
                guard readerFontStore.isReady else { return }
                readingPreferencesStore.reconcileAvailableImportedFonts(readerFontStore.entries)
            }
        }
    }
}
