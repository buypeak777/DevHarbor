import Foundation
import HarborKit

let oracleDownloads = URL(string: "https://www.oracle.com/cn/java/technologies/downloads/")!
func javaSource(_ vendor: String) -> String {
  switch vendor {
  case "oracle": return "Oracle JDK"
  case "zulu": return "Azul Zulu"
  case "temurin": return "Eclipse Temurin"
  case "openjdk": return "OpenJDK"
  default: return "未确认发行商"
  }
}

extension LocalTool {
  func managed(in base: URL = Catalog.base) -> Bool {
    Catalog.managedVendor(self, base: base) != nil
  }

  var distribution: String {
    guard tool == .java else { return "" }
    return javaSource(vendor)
  }
}

extension Workspace {
  func cancelInstall() {
    guard let cancellation, !stopping else { return }
    do {
      try Data().write(to: cancellation, options: .withoutOverwriting)
      stopping = true
      note("正在取消安装…")
    } catch { fail(error) }
  }

  func retry() {
    guard !busy else { return }
    if let retryRoot, retryRoot != root || retryPlan.contains(where: { goal($0.key) != $0.value }) {
      fail(Problem("项目或版本已变化，请回到原项目重新选择需要安装的版本。"))
      return
    }
    askInstall(retryPlan, vendor: retryVendor, project: retryRoot != nil)
  }

  func install() {
    guard !busy, !installPlan.isEmpty else { return }
    let items = installPlan
    let runTests = installForProject && autoTest && omitted.isEmpty
    let vendor = selectedVendor
    let cancel = FileManager.default.temporaryDirectory.appendingPathComponent(
      "devharbor-\(UUID()).cancel")
    retryRoot = installForProject ? root : nil
    retryVendor = vendor
    retryPlan = [:]
    installPlan = [:]
    busy = true
    stopping = false
    cancellation = cancel
    Task {
      defer { try? FileManager.default.removeItem(at: cancel) }
      var rejected = [String]()
      let order = Tool.allCases.filter { items[$0] != nil }
      for (index, tool) in order.enumerated() {
        guard let value = items[tool] else { continue }
        if stopping {
          retryPlan[tool] = value
          continue
        }
        let prefix = "\(index+1)/\(items.count)  \(tool.title) \(value)"
        transfer = prefix
        note("准备安装 " + prefix)
        do {
          let result = try await engine.send([
            "action": "install", "tool": tool.rawValue, "version": value,
            "vendor": tool == .java ? vendor : "", "base": Catalog.base.path, "cancel": cancel.path,
          ]) { [weak self] text in
            self?.transfer = prefix + " · " + text
            self?.status = prefix + " · " + text
          }
          guard let home = result.home, let version = result.version,
            let installed = Catalog.item(tool, URL(fileURLWithPath: home)),
            installed.version == version, installed.managed(),
            tool != .java || installed.vendor == vendor
          else {
            let text = "\(tool.title) 已写入，但版本识别失败，请重新扫描。"
            rejected.append(text)
            note(text)
            continue
          }
          note("已安装 " + installed.label)
          bindInstalled(installed, request: value)
        } catch {
          retryPlan[tool] = value
          if !stopping {
            let reason = tool.title + " " + error.localizedDescription
            rejected.append(reason)
            note(reason)
          }
        }
      }
      local = Catalog.discover(prefs.added)
      transfer = ""
      cancellation = nil
      busy = false
      if !rejected.isEmpty {
        fail(Problem(rejected.joined(separator: "\n")))
      } else if stopping && !retryPlan.isEmpty {
        note("已取消。\(retryPlan.count) 项待重试，已完成的安装已保留。")
      } else if runTests && !stopping {
        build(trusted: true)
      } else {
        let skipped = omitted.isEmpty ? "" : "，跳过 \(omitted.count) 项"
        note("完成 \(items.count) 项安装" + skipped)
      }
      stopping = false
    }
  }

  func usingProjects(_ item: LocalTool) -> [String] {
    let paths = Set(prefs.projects.keys).union(prefs.bindings.keys)
    var users = paths.filter { path in
      if let pinned = prefs.bindings[path]?[item.tool] { return pinned == item.home.path }
      guard let goal = prefs.projects[path]?[item.tool] else { return false }
      return local.first(where: {
        $0.tool == item.tool && (item.tool != .java || $0.vendor == "oracle")
          && Catalog.matches($0.version, goal)
      })?.home == item.home
    }
    if let root, current(item.tool)?.home == item.home { users.insert(root.path) }
    return users.sorted()
  }

  func remove(_ item: LocalTool) {
    guard !busy, item.managed() else { return }
    let users = usingProjects(item)
    guard users.isEmpty else {
      fail(Problem("请先为以下项目切换版本并保存方案。\n" + users.joined(separator: "\n")))
      return
    }
    guard confirm("卸载 \(item.label)？", "将移入 DevHarbor 回收区，可在本机软件中恢复。\n" + item.home.path, "卸载")
    else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        let result = try await engine.send([
          "action": "remove", "tool": item.tool.rawValue,
          "base": Catalog.base.path, "home": item.home.path,
        ])
        local = Catalog.discover(prefs.added)
        guard let token = result.token else { throw Problem("已卸载，但未能获取恢复凭证。") }
        var trash = prefs.trash ?? [:]
        trash[token] = item.label
        prefs.trash = trash
        if persist() { note("已移入回收区 " + item.label) }
      } catch { fail(error) }
    }
  }

  func restore(_ token: String) {
    guard !busy, let label = prefs.trash?[token] else { return }
    busy = true
    Task {
      defer { busy = false }
      do {
        _ = try await engine.send(["action": "restore", "base": Catalog.base.path, "token": token])
        prefs.trash?[token] = nil
        local = Catalog.discover(prefs.added)
        if persist() { note("已恢复 " + label) }
      } catch { fail(error) }
    }
  }
}
