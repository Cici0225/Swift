import UIKit
import ZhihuModule
import WeiboModule

/// M1 壳层：顶栏平台切换（聚合/微博/贴吧/知乎/X）+ 各平台独立根容器。
/// 贴吧保留原导航壳与液态玻璃底栏；知乎/微博/X 用各自根视图（自带底栏页签），
/// 经 UIHostingController 嵌入。聚合页 M1 占位，完整混排在 M3。
@MainActor
final class PlatformShellViewController: UIViewController {
  enum Platform: String, CaseIterable {
    case aggregate = "聚合"
    case weibo = "微博"
    case tieba = "贴吧"
    case zhihu = "知乎"
    case x = "X"
    var icon: String {
      switch self {
      case .aggregate: return "square.stack.3d.up"
      case .weibo: return "eye"
      case .tieba: return "text.bubble"
      case .zhihu: return "questionmark.bubble"
      case .x: return "xmark"
      }
    }
  }

  private let tiebaRoot: UIViewController
  private var childrenByPlatform: [Platform: UIViewController] = [:]
  private var current: Platform = .tieba
  private let switcher = UIButton(type: .system)

  init(tiebaRoot: UIViewController) {
    self.tiebaRoot = tiebaRoot
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    show(.tieba, animated: false)
    setupSwitcher()
  }

  private func setupSwitcher() {
    var config = UIButton.Configuration.glass()
    config.cornerStyle = .capsule
    config.image = UIImage(systemName: "chevron.up.chevron.down")
    config.imagePlacement = .trailing
    config.imagePadding = 4
    config.title = current.rawValue
    config.baseForegroundColor = .label
    switcher.configuration = config
    switcher.showsMenuAsPrimaryAction = true
    switcher.menu = makeMenu()
    switcher.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(switcher)
    NSLayoutConstraint.activate([
      switcher.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      switcher.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
    ])
  }

  private func makeMenu() -> UIMenu {
    UIMenu(title: "切换平台", children: Platform.allCases.map { platform in
      UIAction(
        title: platform.rawValue,
        image: UIImage(systemName: platform.icon),
        state: platform == current ? .on : .off
      ) { [weak self] _ in self?.show(platform, animated: true) }
    })
  }

  private func rootViewController(for platform: Platform) -> UIViewController {
    if let cached = childrenByPlatform[platform] { return cached }
    let vc: UIViewController
    switch platform {
    case .tieba: vc = tiebaRoot
    case .zhihu: vc = ZhihuEntry.makeRootViewController()
    case .weibo: vc = WeiboEntry.makeRootViewController(feed: "weibo")
    case .x: vc = WeiboEntry.makeRootViewController(feed: "x")
    case .aggregate: vc = AggregatePlaceholderViewController { [weak self] platform in
        self?.show(platform, animated: true)
      }
    }
    childrenByPlatform[platform] = vc
    return vc
  }

  private func show(_ platform: Platform, animated: Bool) {
    let next = rootViewController(for: platform)
    let previous = childrenByPlatform[current]
    current = platform
    if previous !== next {
      addChild(next)
      next.view.frame = view.bounds
      next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.insertSubview(next.view, belowSubview: switcher)
      next.didMove(toParent: self)
      if let previous, previous.parent === self {
        previous.willMove(toParent: nil)
        previous.view.removeFromSuperview()
        previous.removeFromParent()
      }
      if animated {
        next.view.alpha = 0
        UIView.animate(withDuration: 0.25) { next.view.alpha = 1 }
      }
    }
    switcher.configuration?.title = platform.rawValue
    switcher.menu = makeMenu()
    view.bringSubviewToFront(switcher)
  }

  override var childForStatusBarStyle: UIViewController? { childrenByPlatform[current] }
}

/// 聚合占位页（M3 做微博+贴吧+知乎混排，不含 X）。
@MainActor
final class AggregatePlaceholderViewController: UIViewController {
  private let onSelect: (PlatformShellViewController.Platform) -> Void
  init(onSelect: @escaping (PlatformShellViewController.Platform) -> Void) {
    self.onSelect = onSelect
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let title = UILabel()
    title.text = "聚合"
    title.font = .preferredFont(forTextStyle: .largeTitle)
    let subtitle = UILabel()
    subtitle.text = "微博 + 贴吧 + 知乎混排即将到来（M3）\n先从下面进入各平台"
    subtitle.numberOfLines = 0
    subtitle.textAlignment = .center
    subtitle.textColor = .secondaryLabel
    let stack = UIStackView(arrangedSubviews: [title, subtitle])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 12
    for platform in [PlatformShellViewController.Platform.weibo, .tieba, .zhihu] {
      var config = UIButton.Configuration.glass()
      config.title = "打开\(platform.rawValue)"
      config.cornerStyle = .capsule
      let button = UIButton(configuration: config)
      button.addAction(UIAction { [weak self] _ in self?.onSelect(platform) }, for: .touchUpInside)
      stack.addArrangedSubview(button)
    }
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
    ])
  }
}
