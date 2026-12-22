// 设置底部「检测更新」与「关于」（包 F，用户 2026-12-22 17:36 定）。
//
// 检测更新：查公开仓库 Cici0225/Swift 的 GitHub Actions 最新成功
// run（公开 API，无需登录），与本机构建打包时间对比。现有
// workflow 不注入 commit/run 信息且本包不改 workflow，Info.plist
// 版本号为静态 1.0.0 (1)，故对比基准选「版本号 + 构建日期」：
// 构建日期取随包资源文件（LICENSE / x-web.json）的修改时间——
// 打包时写入 IPA，侧载重签只改可执行文件与 Info.plist，不动
// 资源文件时间。只检测提示并给 run 页下载入口，不自动下载安装。
//
// 关于：逐个写明每一个在用上游软件（名称 / 来源仓库 / 许可证，
// 以各模块 LICENSE 文件为准），点开看许可证全文（随包文本）
// 或仓库链接；整体 AGPL-3.0。旧 TiebaLite 树未进构建，不算
// 在用上游，如实注明未使用。
import SwiftUI
import WeiboModule

// MARK: - 构建信息

enum BuildInfo {
  static var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
      as? String ?? "-"
  }

  static var buildNumber: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion")
      as? String ?? "-"
  }

  /// 构建打包时间：随包资源文件修改时间（见文件头注释）。
  /// 读不到时退回可执行文件时间，再读不到为 nil（如实标注）。
  static var buildDate: Date? {
    let candidates: [URL?] = [
      Bundle.main.url(forResource: "LICENSE", withExtension: nil),
      Bundle.main.url(forResource: "x-web", withExtension: "json"),
      Bundle.main.executableURL,
    ]
    for case let url? in candidates {
      if let date = try? url.resourceValues(
        forKeys: [.contentModificationDateKey]).contentModificationDate
      {
        return date
      }
    }
    return nil
  }

  static var buildDateText: String {
    guard let buildDate else { return "未知" }
    return buildDate.formatted(
      .dateTime.year().month().day().hour().minute())
  }
}

// MARK: - 检测更新

struct LatestBuildRun: Sendable {
  let number: Int
  let headSHA: String
  let createdAt: Date
  let htmlURL: URL
  let title: String
}

private struct RunsResponse: Decodable {
  struct Run: Decodable {
    let runNumber: Int
    let headSHA: String
    let headBranch: String?
    let event: String
    let conclusion: String?
    let createdAt: Date
    let htmlURL: URL
    let displayTitle: String

    enum CodingKeys: String, CodingKey {
      case runNumber = "run_number"
      case headSHA = "head_sha"
      case headBranch = "head_branch"
      case event
      case conclusion
      case createdAt = "created_at"
      case htmlURL = "html_url"
      case displayTitle = "display_title"
    }
  }
  let workflowRuns: [Run]
  enum CodingKeys: String, CodingKey {
    case workflowRuns = "workflow_runs"
  }
}

struct UpdateCheckSection: View {
  private enum CheckState {
    case idle
    case checking
    /// 最新成功 run 不晚于本机构建（容差内视为同一包）。
    case upToDate(LatestBuildRun)
    case updateAvailable(LatestBuildRun)
    /// 本机构建日期未知：只报最新 run，不下结论。
    case unknown(LatestBuildRun)
    case failed(String)
  }

  @State private var state: CheckState = .idle

  var body: some View {
    Section {
      LabeledContent(
        "当前版本",
        value: "\(BuildInfo.version) (\(BuildInfo.buildNumber))")
      LabeledContent("构建日期", value: BuildInfo.buildDateText)
      Button {
        Task { await check() }
      } label: {
        HStack {
          Label("检测更新", systemImage: "arrow.triangle.2.circlepath")
          Spacer()
          if case .checking = state {
            ProgressView().controlSize(.small)
          }
        }
      }
      .disabled(isChecking)
      resultRows
    } header: {
      Text("检测更新")
    } footer: {
      Text("检测公开仓库 Cici0225/Swift 的最新成功构建（GitHub Actions），与本机构建日期对比；只提示并给下载入口，不自动下载安装。下载 IPA 需登录 GitHub 后在 run 页的 Artifacts 里取。")
    }
  }

  private var isChecking: Bool {
    if case .checking = state { return true }
    return false
  }

  @ViewBuilder
  private var resultRows: some View {
    switch state {
    case .idle, .checking:
      EmptyView()
    case .upToDate(let run):
      Label("已是最新", systemImage: "checkmark.circle")
        .foregroundStyle(.green)
      runRows(run, linkTitle: "查看最新构建")
    case .updateAvailable(let run):
      Label("有新包可下载", systemImage: "arrow.down.circle")
        .foregroundStyle(.orange)
      runRows(run, linkTitle: "去下载新包（run 页）")
    case .unknown(let run):
      Text("本机构建日期未知，无法判断是否为最新；以下是最新成功构建。")
        .font(.footnote).foregroundStyle(.secondary)
      runRows(run, linkTitle: "查看最新构建")
    case .failed(let message):
      Label("检测失败", systemImage: "exclamationmark.triangle")
        .foregroundStyle(.red)
      Text(message).font(.footnote).foregroundStyle(.secondary)
    }
  }

  @ViewBuilder
  private func runRows(_ run: LatestBuildRun, linkTitle: String) -> some View {
    LabeledContent(
      "最新成功构建",
      value: "run #\(run.number) · \(String(run.headSHA.prefix(7)))")
    LabeledContent(
      "构建开始时间",
      value: run.createdAt.formatted(
        .dateTime.year().month().day().hour().minute()))
    if !run.title.isEmpty {
      Text(run.title)
        .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
    }
    Link(linkTitle, destination: run.htmlURL)
  }

  private func check() async {
    state = .checking
    do {
      let run = try await Self.fetchLatestSuccessfulRun()
      guard let buildDate = BuildInfo.buildDate else {
        state = .unknown(run)
        return
      }
      // 本包对应的 run 开始时间早于打包时间；新包 run 开始于
      // 打包之后。容差 5 分钟吸收同提交重跑与时钟偏差。
      state = run.createdAt > buildDate.addingTimeInterval(300)
        ? .updateAvailable(run) : .upToDate(run)
    } catch {
      state = .failed(error.localizedDescription)
    }
  }

  private static func fetchLatestSuccessfulRun() async throws -> LatestBuildRun {
    var components = URLComponents(
      string: "https://api.github.com/repos/Cici0225/Swift/actions/runs")!
    components.queryItems = [
      URLQueryItem(name: "branch", value: "main"),
      URLQueryItem(name: "status", value: "success"),
      URLQueryItem(name: "per_page", value: "10"),
    ]
    var request = URLRequest(url: components.url!)
    request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    request.setValue("Swift-iOS", forHTTPHeaderField: "User-Agent")
    request.timeoutInterval = 20
    let (data, response) = try await URLSession.shared.data(for: request)
    if let http = response as? HTTPURLResponse, http.statusCode != 200 {
      throw NSError(
        domain: "UpdateCheck", code: http.statusCode,
        userInfo: [
          NSLocalizedDescriptionKey:
            "GitHub 接口返回 HTTP \(http.statusCode)，请稍后重试（未登录接口有频率限制）。"
        ])
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let decoded = try decoder.decode(RunsResponse.self, from: data)
    guard
      let run = decoded.workflowRuns.first(where: {
        $0.headBranch == "main" && $0.conclusion == "success"
          && ($0.event == "push" || $0.event == "workflow_dispatch")
      })
    else {
      throw NSError(
        domain: "UpdateCheck", code: -1,
        userInfo: [NSLocalizedDescriptionKey: "没有找到 main 分支的成功构建记录。"])
    }
    return LatestBuildRun(
      number: run.runNumber, headSHA: run.headSHA,
      createdAt: run.createdAt, htmlURL: run.htmlURL,
      title: run.displayTitle)
  }
}

// MARK: - 关于：上游软件清单

struct UpstreamProject: Identifiable {
  let id: String
  let name: String
  /// 在本 App 中的用途。
  let role: String
  let repoLabel: String
  let repoURL: URL
  let licenseName: String
  /// 许可证在线全文（随包文本读不到时的兜底入口）。
  let licenseURL: URL
  /// 随包许可证全文（读不到为 nil，详情页如实标注并给链接）。
  let licenseText: () -> String?
}

enum UpstreamCatalog {
  /// 读 framework / 主包内随包分发的许可证文本。
  private static func bundledText(
    bundleIdentifier: String?, resource: String, ext: String?,
    subdirectory: String? = nil
  ) -> String? {
    let bundle = bundleIdentifier.flatMap { Bundle(identifier: $0) }
      ?? Bundle.main
    let url =
      bundle.url(
        forResource: resource, withExtension: ext,
        subdirectory: subdirectory)
      ?? bundle.url(forResource: resource, withExtension: ext)
      ?? Bundle.main.url(forResource: resource, withExtension: ext)
    return url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
  }

  /// 在用上游全清单（盘 project.yml 与 Modules 核对，包 F）：
  /// 三个平台模块 + SwiftProtobuf；知乎++ Android 原项目为
  /// 参照移植来源单列。Vendor/ 与旧 TiebaLite 树未进构建，
  /// 不在此列。
  static var projects: [UpstreamProject] {
    [
      UpstreamProject(
        id: "tiebapure",
        name: "TiebaPure-iOS",
        role: "贴吧基底（贴吧界面托管 + 内容接口）",
        repoLabel: "infinityf4p/TiebaPure-iOS",
        repoURL: URL(string: "https://github.com/infinityf4p/TiebaPure-iOS")!,
        licenseName: "GPL-3.0",
        licenseURL: URL(
          string: "https://github.com/infinityf4p/TiebaPure-iOS/blob/main/LICENSE")!,
        licenseText: {
          bundledText(
            bundleIdentifier: "com.cici0225.swift.tieba",
            resource: "LICENSE", ext: nil)
        }),
      UpstreamProject(
        id: "zhihu-plus-plus-ios",
        name: "知乎++ zhihu-plus-plus-IOS",
        role: "知乎模块（登录/账号宿主 + 内容接口，含评论表情资产）",
        repoLabel: "LumosBW/zhihu-plus-plus-IOS",
        repoURL: URL(string: "https://github.com/LumosBW/zhihu-plus-plus-IOS")!,
        licenseName: "AGPL-3.0",
        licenseURL: URL(
          string: "https://github.com/LumosBW/zhihu-plus-plus-IOS/blob/main/LICENSE")!,
        licenseText: {
          bundledText(
            bundleIdentifier: "com.cici0225.swift.zhihu",
            resource: "LICENSE", ext: nil)
        }),
      UpstreamProject(
        id: "zhihu-plus-plus-android",
        name: "Zhihu++（Android 原项目）",
        role: "知乎++ 的原项目：签名算法、接口、过滤规则与功能设计参照移植自它，未直接包含其代码",
        repoLabel: "zly2006/zhihu-plus-plus",
        repoURL: URL(string: "https://github.com/zly2006/zhihu-plus-plus")!,
        licenseName: "AGPL-3.0",
        licenseURL: URL(
          string: "https://github.com/zly2006/zhihu-plus-plus/blob/master/LICENSE")!,
        licenseText: {
          // 与 iOS 版同为 AGPL-3.0 全文，随知乎模块分发。
          bundledText(
            bundleIdentifier: "com.cici0225.swift.zhihu",
            resource: "LICENSE", ext: nil)
        }),
      UpstreamProject(
        id: "tidemeld",
        name: "Tidemeld 叠澜",
        role: "微博 / X 模块（登录/账号/发布宿主 + 内容接口）",
        repoLabel: "leonfox28/tidemeld",
        repoURL: URL(string: "https://github.com/leonfox28/tidemeld")!,
        licenseName: "GPL-3.0",
        licenseURL: URL(
          string: "https://github.com/leonfox28/tidemeld/blob/main/LICENSE")!,
        // 与 WeiboEntry.aboutTexts().license 同一份随包文件
        // （主包根 LICENSE）；直接读文件避开 @MainActor 隔离。
        licenseText: {
          bundledText(bundleIdentifier: nil, resource: "LICENSE", ext: nil)
        }),
      UpstreamProject(
        id: "swift-protobuf",
        name: "SwiftProtobuf 1.38.1",
        role: "贴吧模块的 Protocol Buffers 运行时（SPM 依赖，apple/swift-protobuf）",
        repoLabel: "apple/swift-protobuf",
        repoURL: URL(string: "https://github.com/apple/swift-protobuf")!,
        licenseName: "Apache-2.0",
        licenseURL: URL(
          string: "https://github.com/apple/swift-protobuf/blob/main/LICENSE.txt")!,
        licenseText: {
          bundledText(
            bundleIdentifier: "com.cici0225.swift.tieba",
            resource: "SwiftProtobuf-Apache-2.0", ext: "txt",
            subdirectory: "LICENSES")
        }),
    ]
  }

  /// 整体许可证 AGPL-3.0 全文（与知乎模块随包文本同一份）。
  static var overallLicenseText: String? {
    bundledText(
      bundleIdentifier: "com.cici0225.swift.zhihu",
      resource: "LICENSE", ext: nil)
  }
}

struct AboutSection: View {
  var body: some View {
    Section {
      LabeledContent(
        "Swift 版本",
        value: "\(BuildInfo.version) (\(BuildInfo.buildNumber))")
      ForEach(UpstreamCatalog.projects) { project in
        NavigationLink {
          UpstreamDetailView(project: project)
        } label: {
          VStack(alignment: .leading, spacing: 2) {
            HStack {
              Text(project.name)
              Spacer()
              Text(project.licenseName)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
                .foregroundStyle(Color.accentColor)
            }
            Text("\(project.role) · \(project.repoLabel)")
              .font(.footnote).foregroundStyle(.secondary)
              .lineLimit(2)
          }
        }
      }
      NavigationLink("整体许可证（AGPL-3.0）") {
        LicenseTextView(
          title: "AGPL-3.0",
          intro: "Swift 整体按 AGPL-3.0 分发（知乎++ 为 AGPL，合并作品从其条款）；各上游模块保留原项目版权与许可证，见上方逐项说明。",
          text: UpstreamCatalog.overallLicenseText,
          onlineURL: URL(
            string: "https://github.com/Cici0225/Swift/blob/main/LICENSE")!)
      }
      NavigationLink("微博 / X 隐私政策") {
        ModuleAboutTextView(
          title: "隐私政策", text: WeiboEntry.aboutTexts().privacyPolicy,
          onlineURL: URL(
            string: "https://github.com/leonfox28/tidemeld/blob/main/docs/PRIVACY.md"))
      }
      NavigationLink("微博 / X 使用条款") {
        ModuleAboutTextView(
          title: "使用条款", text: WeiboEntry.aboutTexts().terms,
          onlineURL: nil)
      }
      Link(
        "Swift 项目仓库",
        destination: URL(string: "https://github.com/Cici0225/Swift")!)
      Text("贴吧 + 知乎 + 微博/X 三合一，自用侧载。叠澜是非官方客户端，与微博、X 及其运营方没有任何关联；使用非官方客户端可能导致账号被风控或受到限制，风险由使用者自行承担。知乎++ 是开源社区开发的第三方知乎客户端，不由知乎官方开发或运营。旧 TiebaLite 代码树仍在仓库中但未参与构建，不是在用上游，未列入上方清单。")
        .font(.footnote).foregroundStyle(.secondary)
    } header: {
      Text("关于")
    } footer: {
      Text("上方逐项列明本 App 用到的每一个上游软件及其来源与许可证，点开可看许可证全文或来源仓库。")
    }
  }
}

struct UpstreamDetailView: View {
  let project: UpstreamProject

  var body: some View {
    List {
      Section {
        LabeledContent("用途", value: project.role)
        LabeledContent("许可证", value: project.licenseName)
        Link("来源仓库：\(project.repoLabel)", destination: project.repoURL)
        Link("在线查看许可证全文", destination: project.licenseURL)
      } header: {
        Text(project.name)
      }
      Section("许可证全文（随包文本）") {
        if let text = project.licenseText() {
          Text(text)
            .font(.caption.monospaced())
            .textSelection(.enabled)
        } else {
          Text("随包文本暂时无法读取，请用上方链接在线查看许可证全文。")
            .foregroundStyle(.secondary)
        }
      }
    }
    .navigationTitle(project.name)
    .navigationBarTitleDisplayMode(.inline)
  }
}

struct LicenseTextView: View {
  let title: String
  let intro: String
  let text: String?
  let onlineURL: URL

  var body: some View {
    List {
      Section {
        Text(intro).font(.footnote).foregroundStyle(.secondary)
        Link("在线查看许可证全文", destination: onlineURL)
      }
      Section("许可证全文（随包文本）") {
        if let text {
          Text(text)
            .font(.caption.monospaced())
            .textSelection(.enabled)
        } else {
          Text("随包文本暂时无法读取，请用上方链接在线查看许可证全文。")
            .foregroundStyle(.secondary)
        }
      }
    }
    .navigationTitle(title)
    .navigationBarTitleDisplayMode(.inline)
  }
}
