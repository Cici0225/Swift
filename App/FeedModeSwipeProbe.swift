// 首页双态横滑探针（包 B，2026-12-22）：根页左滑切关注、
// 右滑回推荐。
//
// 为什么用 UIKit pan 而不用 SwiftUI DragGesture：贴吧首页是托管
// VC（UIKit 滚动视图），SwiftUI 手势在其上不可靠；且要精确避开
// 底栏透镜拖动、顶栏胶囊、卡片内横滑与详情系统 pop。
//
// 做法：pan 挂在当前选中页签 VC 的 view 上（底栏与顶栏 overlay
// 都不在此子树，天然不接收）；与滚动视图 pan 同时识别，只在
// 松手时按横向主导判定，纵向滚动/下拉刷新不误触；卡片按钮与
// 链接的点击在拖动开始时被取消（cancelsTouchesInView），
// 小位移点击不受影响。详情页/非首页由壳层置 isEnabled=false，
// 包 A 修好的系统 interactive pop 完全不参与竞争。
// 左边缘 28pt 不接收，根页也给系统边缘手势留位。
import SwiftUI
import UIKit

struct FeedModeSwipeProbe: UIViewRepresentable {
  let isEnabled: Bool
  /// true = 左滑（切关注），false = 右滑（回推荐）。
  let onSwipe: (Bool) -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    return view
  }

  func updateUIView(_ uiView: UIView, context: Context) {
    context.coordinator.update(
      view: uiView, isEnabled: isEnabled, onSwipe: onSwipe)
  }

  static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
    coordinator.teardown()
  }

  @MainActor
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    /// 横滑判定：位移满 64pt 且横向占主导，或快速甩动。
    private static let distanceThreshold: CGFloat = 64
    private static let flickDistance: CGFloat = 36
    private static let flickVelocity: CGFloat = 550
    /// 左右边缘留位（系统边缘手势区）。
    private static let edgeInset: CGFloat = 28

    private weak var probeView: UIView?
    private weak var hostView: UIView?
    private var pan: UIPanGestureRecognizer?
    private var isEnabled = false
    private var onSwipe: ((Bool) -> Void)?
    private var retryTask: Task<Void, Never>?

    func update(view: UIView, isEnabled: Bool, onSwipe: @escaping (Bool) -> Void) {
      probeView = view
      self.isEnabled = isEnabled
      self.onSwipe = onSwipe
      pan?.isEnabled = isEnabled
      installIfNeeded()
    }

    func teardown() {
      retryTask?.cancel()
      retryTask = nil
      if let pan { pan.view?.removeGestureRecognizer(pan) }
      pan = nil
      hostView = nil
    }

    /// pan 挂选中页签 VC 的 view；首次 update 时可能还没挂上
    /// 窗口/选中态未定，补重试几次（与 TabBarMinimizeProbe 同法）。
    private func installIfNeeded() {
      guard let probeView, probeView.window != nil,
        let host = ancestorTabBarController(of: probeView)?
          .selectedViewController?.view
      else {
        scheduleRetry()
        return
      }
      if hostView === host, pan != nil { return }
      teardownPan()
      let recognizer = UIPanGestureRecognizer(
        target: self, action: #selector(handlePan(_:)))
      recognizer.delegate = self
      recognizer.maximumNumberOfTouches = 1
      recognizer.isEnabled = isEnabled
      host.addGestureRecognizer(recognizer)
      pan = recognizer
      hostView = host
    }

    private func teardownPan() {
      if let pan { pan.view?.removeGestureRecognizer(pan) }
      pan = nil
      hostView = nil
    }

    private func scheduleRetry() {
      guard retryTask == nil else { return }
      retryTask = Task { @MainActor [weak self] in
        for delay in [0.35, 1.0, 2.0] {
          try? await Task.sleep(for: .seconds(delay))
          guard let self, !Task.isCancelled else { return }
          self.installIfNeeded()
          if self.pan != nil { break }
        }
        self?.retryTask = nil
      }
    }

    private func ancestorTabBarController(of view: UIView) -> UITabBarController? {
      var responder: UIResponder? = view
      while let current = responder {
        if let viewController = current as? UIViewController {
          var ancestor: UIViewController? = viewController
          while let candidate = ancestor {
            if let tabBarController = candidate as? UITabBarController {
              return tabBarController
            }
            ancestor = candidate.parent
          }
        }
        responder = current.next
      }
      return nil
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
      guard isEnabled, recognizer.state == .ended, let hostView else { return }
      let translation = recognizer.translation(in: hostView)
      let velocity = recognizer.velocity(in: hostView)
      let horizontal = abs(translation.x)
      // 横向主导才算切双态：纵向滚动的斜向分量不误触。
      guard horizontal > abs(translation.y) * 1.6 else { return }
      let isSwipe = horizontal >= Self.distanceThreshold
        || (horizontal >= Self.flickDistance
          && abs(velocity.x) >= Self.flickVelocity
          && (velocity.x < 0) == (translation.x < 0))
      guard isSwipe else { return }
      onSwipe?(translation.x < 0)
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      // 与纵向滚动同时识别，松手判定方向；不抢滚动。
      true
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch
    ) -> Bool {
      guard isEnabled, let hostView else { return false }
      let location = touch.location(in: hostView)
      guard location.x >= Self.edgeInset,
        location.x <= hostView.bounds.width - Self.edgeInset
      else { return false }
      // 卡片内横滑（横向图集/分段控件/滑杆/文本）不误触发切双态。
      var current = touch.view
      while let view = current, view !== hostView {
        if view is UITextView || view is UISlider
          || view is UISegmentedControl || view is UISwitch
        {
          return false
        }
        if let scrollView = view as? UIScrollView,
          scrollView.contentSize.width > scrollView.bounds.width + 1,
          scrollView.contentSize.height <= scrollView.bounds.height + 1
        {
          return false
        }
        current = view.superview
      }
      return true
    }
  }
}
