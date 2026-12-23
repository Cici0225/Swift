// 底栏 minimize 修复探针（包 A，2026-12-22 run #43 反馈 1+2）。
//
// 根因分两层：
// 1. 系统 .onScrollDown 的展开触发只有滚回顶部 / 点小圆 / 切页签，
//    反向滚动不展开（HIG 口径与真机视频一致；WWDC 的「反向滚动
//    展开」在当前系统上不成立）。没有公开 API 可编程展开，唯一
//    系统内手段是临时把 minimizeBehavior 切到 .never（底栏立即
//    展开），下次下滚再切回 .onScrollDown 重新武装收缩。底栏本体、
//    lensing 透镜、收缩动画仍全是系统原生，不自绘模拟；代价是
//    展开一步可能无动画跳变（微博模块 HideOnScroll 文档已记录
//    同一现象），真机待验。
// 2. 首页各平台变体保活 ZStack 常驻同一页签，多个滚动视图同时在
//    层级里（隐藏变体 opacity 0），系统跟踪的 contentScrollView
//    容易停留在已隐藏变体上：切贴吧/微博再切回聚合后滚动不再
//    收缩。探针在平台/页签切换时把当前可见变体的主滚动视图
//    显式注册为页签根 VC 的 bottom contentScrollView，并只观察
//    有效可见（alpha 链 > 0）的主滚动视图方向驱动第 1 层切换。
import SwiftUI
import UIKit

/// 挂在每个页签内容背景上的零尺寸探针。只有当前选中页签的那份
/// isActive=true 并工作，其余立即拆观察，避免非选中页签抢注册。
struct TabBarMinimizeProbe: UIViewRepresentable {
  let isActive: Bool
  /// 页签 + 平台 + override 组成的身份串，变化即重新找主滚动视图。
  let identity: String
  /// true 时壳层把 tabBarMinimizeBehavior 切到 .never 展开底栏；
  /// false 时切回 .onScrollDown 武装收缩。
  let expandedOverride: Binding<Bool>
  /// 大概率处于收缩态（已下滚过阈值且未展开覆盖）：壳层据此
  /// 实现两段式点选——收缩时第一次点只展开不切页。
  let minimizedLikely: Binding<Bool>

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    view.backgroundColor = .clear
    return view
  }

  func updateUIView(_ uiView: UIView, context: Context) {
    context.coordinator.update(
      view: uiView, isActive: isActive, identity: identity,
      expandedOverride: expandedOverride,
      minimizedLikely: minimizedLikely)
  }

  static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
    coordinator.teardown()
  }

  @MainActor
  final class Coordinator: NSObject {
    private struct ScrollState {
      var anchor: CGFloat = 0
      var last: CGFloat = 0
      var topInset: CGFloat = -1
      var bottomInset: CGFloat = -1
    }

    private final class WeakScrollView {
      weak var value: UIScrollView?
      init(_ value: UIScrollView) { self.value = value }
    }

    /// 方向判定阈值（pt）：转向前先走满这段距离才切换，
    /// 与微博模块 ScrollHider 同口径，轻 nudging 不误触。
    private static let threshold: CGFloat = 24

    private weak var probeView: UIView?
    private var isActive = false
    private var identity = ""
    private var expandedOverride: Binding<Bool>?
    private var minimizedLikely: Binding<Bool>?
    private var observations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var observed: [ObjectIdentifier: WeakScrollView] = [:]
    private var states: [ObjectIdentifier: ScrollState] = [:]
    private var lastSearchAt: Date?
    private var retryTask: Task<Void, Never>?

    func update(
      view: UIView, isActive: Bool, identity: String,
      expandedOverride: Binding<Bool>,
      minimizedLikely: Binding<Bool>
    ) {
      probeView = view
      self.expandedOverride = expandedOverride
      self.minimizedLikely = minimizedLikely
      let identityChanged = identity != self.identity
      self.identity = identity
      if !isActive {
        if self.isActive { teardown() }
        self.isActive = false
        return
      }
      self.isActive = true
      if identityChanged {
        // 切平台/页签：旧变体的方向状态作废，底栏先武装收缩，
        // 主滚动视图重新注册到新可见变体（反馈 2 的修复点）。
        teardownObservations()
        states.removeAll()
        setExpandedOverride(false)
        scheduleRetries()
      }
      refreshScrollViews(force: identityChanged)
    }

    func teardown() {
      retryTask?.cancel()
      retryTask = nil
      teardownObservations()
      states.removeAll()
      isActive = false
      setMinimizedLikely(false)
    }

    private func teardownObservations() {
      for observation in observations.values { observation.invalidate() }
      observations.removeAll()
      observed.removeAll()
    }

    /// 贴吧等托管页的主滚动视图可能在异步加载后才出现，
    /// 身份变化后补找几次，避免注册停留在占位滚动视图上。
    private func scheduleRetries() {
      retryTask?.cancel()
      let expectedIdentity = identity
      retryTask = Task { @MainActor [weak self] in
        for delay in [0.35, 1.0, 2.0] {
          try? await Task.sleep(for: .seconds(delay))
          guard let self, !Task.isCancelled, self.isActive,
            self.identity == expectedIdentity
          else { return }
          self.refreshScrollViews(force: true)
        }
      }
    }

    private func setExpandedOverride(_ expanded: Bool) {
      if expanded { setMinimizedLikely(false) }
      guard let expandedOverride, expandedOverride.wrappedValue != expanded
      else { return }
      expandedOverride.wrappedValue = expanded
    }

    private func setMinimizedLikely(_ minimized: Bool) {
      guard let minimizedLikely,
        minimizedLikely.wrappedValue != minimized
      else { return }
      minimizedLikely.wrappedValue = minimized
    }

    // MARK: 主滚动视图发现与注册

    private func refreshScrollViews(force: Bool) {
      guard isActive, let probeView, probeView.window != nil else {
        // 还没挂上窗口时 update 可能先到，靠重试补找。
        if isActive { scheduleRetries() }
        return
      }
      if !force, let lastSearchAt,
        Date().timeIntervalSince(lastSearchAt) < 0.25,
        !observations.isEmpty
      {
        return
      }
      lastSearchAt = Date()

      guard let tabBarController = ancestorTabBarController(of: probeView),
        let selected = tabBarController.selectedViewController
      else { return }

      let candidates = primaryScrollViews(in: selected.view)
      let candidateIDs = Set(candidates.map { ObjectIdentifier($0) })

      // 已消失或已隐藏的滚动视图摘掉观察（隐藏变体不驱动底栏）。
      for id in Array(observations.keys) where !candidateIDs.contains(id) {
        observations[id]?.invalidate()
        observations.removeValue(forKey: id)
        observed.removeValue(forKey: id)
        states.removeValue(forKey: id)
      }
      for scrollView in candidates {
        let id = ObjectIdentifier(scrollView)
        guard observations[id] == nil else { continue }
        observed[id] = WeakScrollView(scrollView)
        states[id] = ScrollState(
          anchor: offsetFromTop(scrollView), last: offsetFromTop(scrollView),
          topInset: scrollView.adjustedContentInset.top,
          bottomInset: scrollView.adjustedContentInset.bottom)
        observations[id] = scrollView.observe(
          \.contentOffset, options: [.new]
        ) { [weak self, weak scrollView] _, _ in
          guard let self, let scrollView else { return }
          MainActor.assumeIsolated {
            self.scrollViewDidScroll(scrollView)
          }
        }
      }

      // 显式注册当前可见主滚动视图为页签根的 bottom
      // contentScrollView，系统 minimize 跟踪它而非隐藏变体。
      // 候选按高度降序、层级后序（详情压在根页之上）排序，
      // 取第一名；无候选时清空注册等重试。
      selected.setContentScrollView(candidates.first, for: .bottom)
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

    /// 页签子树里有效可见的主纵向滚动视图：全宽、占大半屏高、
    /// alpha 链不为 0（隐藏保活变体在此被排除）、内容可纵滚。
    /// 卡片内横向图集/小列表因高度不够被排除。
    private func primaryScrollViews(in root: UIView) -> [UIScrollView] {
      guard let window = root.window else { return [] }
      var found: [(scrollView: UIScrollView, height: CGFloat, order: Int)] = []
      var order = 0
      func walk(_ view: UIView, effectiveAlpha: CGFloat) {
        order += 1
        let alpha = effectiveAlpha * view.alpha
        if view.isHidden || alpha < 0.01 { return }
        if let scrollView = view as? UIScrollView,
          !(scrollView is UITextView),
          scrollView.isScrollEnabled
        {
          let frame = scrollView.convert(scrollView.bounds, to: window)
          // 双态分页两页预渲染后，非当前页滚动视图同尺寸同 alpha
          // 常驻层级、仅横向偏移出屏：只 intersects 会误选它注册
          // 为 bottom contentScrollView，系统 minimize 跟踪不滚动
          // 的那页，底栏滑动不收缩（2026-12-23 run #86 新 bug）。
          // 要求可见交集占窗口大半，当前页才入选。
          let visible = frame.intersection(window.bounds)
          if frame.width >= window.bounds.width * 0.7,
            frame.height >= window.bounds.height * 0.45,
            visible.width >= window.bounds.width * 0.7,
            visible.height >= window.bounds.height * 0.45,
            scrollView.contentSize.height > scrollView.bounds.height + 1
              || scrollView.alwaysBounceVertical
          {
            found.append((scrollView, frame.height, order))
          }
        }
        for subview in view.subviews { walk(subview, effectiveAlpha: alpha) }
      }
      walk(root, effectiveAlpha: 1)
      return found
        .sorted {
          if abs($0.height - $1.height) > 1 { return $0.height > $1.height }
          return $0.order > $1.order
        }
        .map(\.scrollView)
    }

    // MARK: 滚动方向驱动展开/武装

    private func offsetFromTop(_ scrollView: UIScrollView) -> CGFloat {
      let inset = scrollView.adjustedContentInset
      let end = max(
        scrollView.contentSize.height + inset.top + inset.bottom
          - scrollView.bounds.height, 0)
      // 拉过末尾的回弹不算反向滚动（与 ScrollHider 同口径）。
      return min(scrollView.contentOffset.y + inset.top, end)
    }

    private func scrollViewDidScroll(_ scrollView: UIScrollView) {
      guard isActive else { return }
      let id = ObjectIdentifier(scrollView)
      guard var state = states[id] else { return }
      // 隐藏变体/被详情盖住的根页不驱动（根页此时不滚动，
      // 主要是防平台切换瞬间旧变体的惯性滚动误触）。
      guard isEffectivelyVisible(scrollView) else { return }

      let inset = scrollView.adjustedContentInset
      let offset = offsetFromTop(scrollView)
      if inset.top != state.topInset || inset.bottom != state.bottomInset {
        // 底栏收缩/展开会改 bottom inset 并带动 offset 跳变，
        // 这类位移不是用户滚动，只重置锚点不判定方向。
        state.topInset = inset.top
        state.bottomInset = inset.bottom
        state.anchor = offset
        state.last = offset
        states[id] = state
        return
      }

      if offset <= 0 {
        state.anchor = offset
        state.last = offset
        states[id] = state
        // 回到顶部系统本会展开；切回 .onScrollDown 武装下次收缩。
        setMinimizedLikely(false)
        setExpandedOverride(false)
        return
      }
      if (offset > state.last) != (state.last > state.anchor) {
        state.anchor = state.last
      }
      let moved = offset - state.anchor
      if moved < -Self.threshold {
        // 反向滚动满阈值：切 .never 让系统底栏展开（反馈 1）。
        setExpandedOverride(true)
        state.anchor = offset
      } else if moved > Self.threshold {
        // 继续下滚：切回 .onScrollDown，系统重新收缩。
        setExpandedOverride(false)
        if offset > 60 { setMinimizedLikely(true) }
        state.anchor = offset
      }
      state.last = offset
      states[id] = state
    }

    private func isEffectivelyVisible(_ view: UIView) -> Bool {
      var current: UIView? = view
      var alpha: CGFloat = 1
      while let candidate = current {
        if candidate.isHidden { return false }
        alpha *= candidate.alpha
        if alpha < 0.01 { return false }
        current = candidate.superview
      }
      return view.window != nil
    }
  }
}
