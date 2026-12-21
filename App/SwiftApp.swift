import SwiftUI

/// Swift 三合一（微博/X + 贴吧 + 知乎）全 SwiftUI 壳入口。
/// 主题跟随系统：不设 preferredColorScheme，由系统浅色/深色决定，
/// 三个模块根视图同处一个窗口，自动跟随。
@main
struct SwiftApp: App {
  var body: some Scene {
    WindowGroup {
      ShellRootView()
    }
  }
}
