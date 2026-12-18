import AppKit
import HarborKit
import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable {
  case overview = "环境概览"
  case tools = "开发工具"
  case services = "中间件"
  case idea = "IDEA 配置"
  case build = "构建验证"
  case library = "本机软件"
  case history = "任务记录"
  case network = "镜像与代理"
}

struct Preferences: Codable {
  var recent: [String] = []
  var projects: [String: [Tool: String]] = [:]
  var added: [String: [String]] = [:]
  var bindings: [String: [Tool: String]] = [:]
  var declarations: [String: [Tool: String]]?
  var trash: [String: String]?
}

struct Problem: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

extension Tool {
  var suggested: String {
    switch self {
    case .java: "25"
    case .node: "22"
    case .maven: "3.9.11"
    case .gradle: "8.14.3"
    }
  }
  var source: String {
    switch self {
    case .java: "Oracle JDK"
    case .node: "nodejs.org"
    case .maven: "Maven Central"
    case .gradle: "Gradle"
    }
  }
}

@MainActor final class Workspace: ObservableObject {
  @Published var prefs = Preferences()
  @Published var root: URL?
  @Published var report = ProjectReport()
  @Published var versions: [Tool: String] = [:]
  @Published var bins: [Tool: String] = [:]
  @Published var local: [LocalTool] = []
  @Published var page: Page = .library
  @Published var busy = false
  @Published var status = "就绪"
  @Published var messages: [String] = []
  @Published var failure: String?
  @Published var sdk = ""
  @Published var mirror = ""
  @Published var proxy = ""
  @Published var buildTool: Tool = .gradle
  @Published var receipt = ""
  @Published var lastKey = ""
  @Published var installPlan: [Tool: String] = [:]
  @Published var autoTest = false
  @Published private(set) var installForProject = false
  @Published var sourceChanges: [Tool: String] = [:]
  @Published var javaVendor = "oracle"
  @Published var selectedVendor = "oracle"
  var needsOracleConfirmation: Bool { installPlan[.java] != nil && selectedVendor == "oracle" }
  @Published var omitted: [Tool: String] = [:]
  @Published var retryPlan: [Tool: String] = [:]
  @Published var cancellation: URL?
  @Published var stopping = false
  @Published var transfer = ""
  @Published var retryRoot: URL?
  var retryVendor = "oracle"
  let engine: Engine
  let storage: UserDefaults
  init(_ storage: UserDefaults = .standard, engine: Engine = Engine()) {
    self.engine = engine
    self.storage = storage
    if let data = storage.data(forKey: "projects-v1"),
      let saved = try? JSONDecoder().decode(Preferences.self, from: data)
    {
      prefs = saved
    }
    local = Catalog.discover(prefs.added)
  }
  @discardableResult func persist() -> Bool {
    do {
      let data = try JSONEncoder().encode(prefs)
      storage.set(data, forKey: "projects-v1")
      guard storage.data(forKey: "projects-v1") == data else { throw Problem("无法保存本机设置") }
      return true
    } catch {
      fail(error)
      return false
    }
  }
  func note(_ text: String) {
    status = text
    messages.insert(Date.now.formatted(date: .omitted, time: .standard) + "   " + text, at: 0)
    if messages.count > 250 { messages.removeLast() }
  }
  func fail(_ error: Error) {
    note(error.localizedDescription)
    failure = error.localizedDescription
  }
  func chooseFolder(_ title: String) -> URL? {
    let dialog = NSOpenPanel()
    dialog.title = title
    dialog.canChooseFiles = false
    dialog.canChooseDirectories = true
    return dialog.runModal() == .OK ? dialog.url : nil
  }
  func selectProject() {
    guard !busy else { return }
    if let dir = chooseFolder("选择项目根目录") { load(dir) }
  }
  var edited: Bool {
    guard let path = root?.path else { return false }
    return versions != (prefs.projects[path] ?? report.versions)
      || bins != (prefs.bindings[path] ?? [:])
  }
  private var declaration: [Tool: String] {
    report.versions.merging(report.wrappers.mapValues { "Wrapper " + $0 }) { _, wrapper in wrapper }
  }
  func detectChanges() {
    sourceChanges = [:]
    guard let path = root?.path, let saved = prefs.projects[path] else { return }
    let last = prefs.declarations?[path]
    let now = declaration
    for tool in Tool.allCases {
      if let last {
        guard last[tool] != now[tool] else { continue }
        sourceChanges[tool] = "\(tool.title)  \(last[tool] ?? "未指定") → \(now[tool] ?? "未指定")"
      } else if let value = now[tool], let chosen = saved[tool], !Catalog.matches(chosen, value) {
        sourceChanges[tool] = "\(tool.title)  已保存 \(chosen)，项目声明 \(value)"
      }
    }
  }
  func resolveChanges(useProject: Bool) {
    guard let root, !sourceChanges.isEmpty else { return }
    if useProject {
      for tool in sourceChanges.keys {
        set(tool, report.versions[tool] ?? "")
        prefs.projects[root.path]?[tool] = versions[tool]
        prefs.bindings[root.path]?[tool] = nil
      }
    }
    rememberDeclaration(root.path)
    if persist() { note(useProject ? "已更新发生变化的工具版本" : "已保留本机方案") }
  }
  func rememberDeclaration(_ path: String) {
    var history = prefs.declarations ?? [:]
    history[path] = declaration
    prefs.declarations = history
    sourceChanges = [:]
  }
  func load(_ dir: URL) {
    guard !busy else { return }
    if edited && !confirm("放弃未保存的版本选择？", "重新检测会加载上次保存的方案或项目声明。", "放弃更改") { return }
    busy = true
    let dir = dir.standardizedFileURL
    let custom = prefs.added
    Task {
      defer { busy = false }
      do {
        let (analysis, items) = try await Task.detached {
          (try ScannerKit.scan(dir), Catalog.discover(custom))
        }.value
        if root != dir {
          proxy = ""
          mirror = ""
          javaVendor = "oracle"
        }
        root = dir
        report = analysis
        local = items
        receipt = ""
        sdk = report.sdk ?? ""
        buildTool = report.isGradle ? .gradle : .maven
        versions = prefs.projects[dir.path] ?? report.versions
        bins = prefs.bindings[dir.path] ?? [:]
        detectChanges()
        prefs.recent = Array(([dir.path] + prefs.recent.filter { $0 != dir.path }).prefix(10))
        persist()
        page = .overview
        note("已检测 \(dir.lastPathComponent)")
      } catch { fail(error) }
    }
  }
  func save() {
    guard let root else { return }
    prefs.projects[root.path] = versions
    prefs.bindings[root.path] = bins
    rememberDeclaration(root.path)
    if persist() { note("已保存 \(root.lastPathComponent) 的版本选择") }
  }
  func reset() {
    guard let root else { return }
    prefs.projects[root.path] = nil
    prefs.bindings[root.path] = nil
    prefs.declarations?[root.path] = nil
    sourceChanges = [:]
    bins = [:]
    versions = report.versions
    if persist() { note("已恢复项目版本声明") }
  }
  func add(_ tool: Tool) {
    guard let dir = chooseFolder("选择 \(tool.title) 安装根目录") else { return }
    guard let item = Catalog.item(tool, dir) else {
      fail(Problem("目录中没有可用的 " + tool.title))
      return
    }
    var dirs = prefs.added[tool.rawValue] ?? []
    if !dirs.contains(dir.path) { dirs.append(dir.path) }
    prefs.added[tool.rawValue] = dirs
    persist()
    local = Catalog.discover(prefs.added)
    if page == .tools && root != nil { pick(item) }
    note("已发现 \(item.label)")
  }
  func pick(_ item: LocalTool) {
    guard report.wrappers[item.tool] == nil else { return }
    bins[item.tool] = item.home.path
    versions[item.tool] = item.version
  }
  func set(_ tool: Tool, _ value: String) {
    bins[tool] = nil
    versions[tool] = value.isEmpty ? nil : value
  }
  func goal(_ t: Tool) -> String { report.wrappers[t] ?? versions[t] ?? "" }
  func current(_ t: Tool) -> LocalTool? {
    if report.wrappers[t] != nil { return nil }
    return local.first {
      guard $0.tool == t else { return false }
      if let path = bins[t] { return $0.home.path == path && $0.version == goal(t) }
      if t == .java && $0.vendor != javaVendor { return false }
      return Catalog.matches($0.version, goal(t))
    }
  }
  func candidate(_ tool: Tool) -> LocalTool? {
    current(tool) ?? local.first { $0.tool == tool && (tool != .java || $0.vendor == javaVendor) }
  }
  var requested: [Tool] { Tool.allCases.filter { !goal($0).isEmpty && report.wrappers[$0] == nil } }
  var unconfigured: [Tool] {
    var tools: [Tool] = []
    if report.isGradle || report.isMaven { tools.append(.java) }
    if report.isGradle { tools.append(.gradle) }
    if report.isMaven { tools.append(.maven) }
    return tools.filter { goal($0).isEmpty }
  }
  var missing: [Tool] { requested.filter { current($0) == nil } }
  var selected: [Tool: URL] {
    Dictionary(uniqueKeysWithValues: requested.compactMap { t in current(t).map { (t, $0.home) } })
  }
  var conflict: String? {
    guard let range = Catalog.runtimeRange(goal(.gradle)),
      let v = goal(.java).split(separator: ".").first.flatMap({ Int($0) }), !range.contains(v)
    else { return nil }
    return
      "Gradle \(goal(.gradle)) 运行时需要 Java \(range.lowerBound) 至 \(range.upperBound)，已选 Java \(v)。"
  }
  var fix: Int? {
    guard let range = Catalog.runtimeRange(goal(.gradle)) else { return nil }
    return [17, 21, 11, 8].first { range.contains($0) }
  }
  func confirm(_ title: String, _ detail: String, _ button: String) -> Bool {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = detail
    a.addButton(withTitle: button)
    a.addButton(withTitle: "取消")
    return a.runModal() == .alertFirstButtonReturn
  }
  func installHint(_ tool: Tool) -> String? {
    do {
      try Installer.validate(tool, version: goal(tool))
      return nil
    } catch { return error.localizedDescription }
  }
  func askInstall(_ plan: [Tool: String], vendor: String? = nil, project: Bool? = nil) {
    guard !plan.isEmpty, !busy, installPlan.isEmpty else { return }
    installForProject = project ?? (page == .tools && root != nil)
    selectedVendor = vendor ?? javaVendor
    omitted = [:]
    for tool in Tool.allCases {
      guard let version = plan[tool] else { continue }
      if installForProject, let conflict, tool == .gradle || tool == .java {
        omitted[tool] = conflict
        continue
      }
      do { try Installer.validate(tool, version: version) } catch {
        omitted[tool] = error.localizedDescription
      }
    }
    let accepted = plan.filter { omitted[$0.key] == nil }
    guard !accepted.isEmpty else {
      fail(Problem(Tool.allCases.compactMap { omitted[$0] }.joined(separator: "\n")))
      return
    }
    installPlan = accepted
    autoTest = false
  }
  func bindInstalled(_ installed: LocalTool, request: String) {
    guard installForProject, let root, goal(installed.tool) == request,
      report.wrappers[installed.tool] == nil
    else { return }
    pick(installed)
    let path = root.path
    var saved = prefs.projects[path] ?? report.versions
    saved[installed.tool] = installed.version
    prefs.projects[path] = saved
    prefs.bindings[path, default: [:]][installed.tool] = installed.home.path
    if sourceChanges.isEmpty { rememberDeclaration(path) }
    if persist() { note("已为 \(root.lastPathComponent) 绑定 \(installed.label)") }
  }
  func terminal() {
    guard let root else { return }
    guard conflict == nil, missing.isEmpty, selected[.java] != nil else {
      page = .tools
      fail(Problem(conflict ?? "请先选择可用的 JDK，并补齐缺失工具。"))
      return
    }
    do {
      try ProjectSession.terminal(root: root, homes: selected)
      note("已发送独立终端打开请求")
    } catch { fail(error) }
  }
  var signature: String {
    ([root?.path ?? "", buildTool.rawValue, mirror, proxy]
      + Tool.allCases.map { current($0)?.id ?? goal($0) }).joined(separator: "\n")
  }
  func build(trusted: Bool = false) {
    guard let root, !busy else { return }
    if buildTool == .gradle, let conflict {
      fail(Problem(conflict))
      return
    }
    guard selected[.java] != nil else {
      fail(Problem("请先选择可用的 JDK"))
      return
    }
    guard report.wrappers[buildTool] != nil || selected[buildTool] != nil else {
      page = .tools
      fail(Problem("缺少项目 Wrapper，请先选择本机 \(buildTool.title) 或填写版本安装。"))
      return
    }
    guard
      trusted
        || confirm(
          "运行可信项目测试？", root.path + "\n" + buildTool.title + " test 会执行项目代码，并可能下载依赖。", "运行测试")
    else { return }
    let homes = selected
    let tool = buildTool
    let m = mirror
    let p = proxy
    busy = true
    page = .build
    lastKey = signature
    receipt = ""
    note("正在运行 \(tool.title) test")
    Task {
      defer { busy = false }
      do {
        receipt = try await ProjectSession.build(
          root: root, homes: homes, tool: tool, mirror: m, proxy: p)
        note("测试命令成功")
      } catch {
        receipt = error.localizedDescription
        fail(Problem(receipt.components(separatedBy: "\n").first ?? "构建失败"))
      }
    }
  }
  func sync() {
    guard let root, !sdk.isEmpty,
      confirm("更新项目的 IDEA 配置？", "请确认 IDEA 已注册 \(sdk)。原配置将在当前项目内备份。", "备份并同步")
    else { return }
    do {
      try ScannerKit.syncIDE(root, sdk: sdk)
      note("已同步 IDEA 配置")
    } catch {
      fail(error)
      return
    }
    do { report = try ScannerKit.scan(root) } catch {
      fail(Problem("IDEA 配置已同步，重新检测失败。" + error.localizedDescription))
    }
  }
  func share() {
    guard !versions.filter({ report.wrappers[$0.key] == nil }).isEmpty else {
      fail(Problem("请先选择要导出的工具版本。"))
      return
    }
    let dialog = NSSavePanel()
    dialog.allowedContentTypes = [.json]
    dialog.nameFieldStringValue = "devharbor.json"
    do {
      let json = try Recipe.encode(versions.filter { report.wrappers[$0.key] == nil })
      if dialog.runModal() == .OK, let file = dialog.url {
        try json.write(to: file, options: .atomic)
        note("版本方案已导出")
      }
    } catch { fail(error) }
  }
  func importRecipe() {
    let dialog = NSOpenPanel()
    dialog.allowedContentTypes = [.json]
    guard dialog.runModal() == .OK, let url = dialog.url else { return }
    do {
      let file = try FileHandle(forReadingFrom: url)
      defer { try? file.close() }
      let items = try Recipe.decode(file.read(upToCount: 8192) ?? Data())
      let lines = Tool.allCases.compactMap { t in
        items[t].map { t.title + " " + $0 + (report.wrappers[t] != nil ? "（沿用 Wrapper）" : "") }
      }
      if confirm("合并版本方案？", lines.joined(separator: "\n"), "应用选择") {
        for (t, v) in items where report.wrappers[t] == nil { set(t, v) }
        page = .tools
      }
    } catch { fail(error) }
  }
}
