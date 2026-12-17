import Foundation
import Testing

@testable import DevHarbor
@testable import HarborKit

@MainActor
struct WorkspaceTests {
  private func isolated(_ body: (Workspace, URL) async throws -> Void) async throws {
    let suite = "test.devharbor.\(UUID())"
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let storage = try #require(UserDefaults(suiteName: suite))
    defer {
      storage.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: folder)
    }
    let w = Workspace(storage)
    #expect(w.page == .library)
    w.root = folder
    w.page = .tools
    w.local = []
    try await body(w, folder)
  }

  @Test func successfulBindingSurvivesRestartAndPartialInstall() async throws {
    try await isolated { w, root in
      w.report.versions = [.java: "17", .node: "22"]
      w.versions = w.report.versions
      let java = LocalTool(
        tool: .java, version: "17.0.16", home: root.appendingPathComponent("jdk17"))
      w.askInstall(w.versions)
      #expect(w.installForProject)
      w.bindInstalled(java, request: "17")
      let second = Workspace(w.storage)
      second.load(root)
      for _ in 0..<300 where second.busy { try await Task.sleep(for: .milliseconds(10)) }
      #expect(!second.busy)
      #expect(second.root == root.standardizedFileURL)
      second.local = [
        LocalTool(tool: .java, version: "17.0.16", home: root.appendingPathComponent("other")),
        java,
      ]
      #expect(second.current(.java) == java)
      #expect(second.missing == [.node])
      #expect(!second.edited)
      second.set(.java, "21")
      #expect(second.edited && second.bins[.java] == nil)
      second.reset()
      #expect(second.prefs.bindings[root.path] == nil)
      #expect(second.prefs.projects[root.path] == nil)
    }
  }

  @Test func libraryAndWrappersKeepProjectSelection() async throws {
    try await isolated { w, root in
      w.page = .library
      w.set(.java, "17")
      w.askInstall([.java: "17"])
      #expect(!w.installForProject)
      w.bindInstalled(LocalTool(tool: .java, version: "17.0.14", home: root), request: "17")
      #expect(w.bins.isEmpty && w.prefs.projects.isEmpty && w.goal(.java) == "17")
      w.report.wrappers = [.gradle: "7.6.4"]
      w.pick(LocalTool(tool: .gradle, version: "8.5", home: root))
      #expect(w.goal(.gradle) == "7.6.4" && w.selected[.gradle] == nil)
      w.set(.java, "21")
      #expect(w.conflict != nil && w.fix == 17)
    }
  }

  @Test func invalidRequestNeverOpensConfirmation() async throws {
    try await isolated { w, _ in
      for (tool, version) in [
        (Tool.java, "17.0.1"), (.node, ">=22"), (.maven, "3.9"), (.gradle, "8"),
      ] {
        w.set(tool, version)
        #expect(w.installHint(tool) != nil)
        w.askInstall([tool: version])
        #expect(w.failure != nil && w.installPlan.isEmpty)
        w.failure = nil
      }
    }
  }

  @Test func missingBuilderIsNeverReportedReady() async throws {
    try await isolated { w, _ in
      w.report.isMaven = true
      #expect(w.unconfigured == [.java, .maven])
      w.set(.java, "17")
      #expect(w.unconfigured == [.maven])
      w.report.wrappers = [.maven: "3.9.11"]
      #expect(w.unconfigured.isEmpty)
      #expect(w.missing == [.java])
    }
  }
}
