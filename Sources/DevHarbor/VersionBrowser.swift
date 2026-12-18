import HarborKit
import SwiftUI

struct VersionBrowser: View {
  @ObservedObject var w: Workspace
  let tool: Tool
  let choose: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var versions: [String] = []
  @State private var selection: String?
  @State private var major = ""
  @State private var error: String?
  @State private var pending = true
  @State private var refresh = 0

  var filtered: [String] {
    versions.filter { version in
      (major.isEmpty || version.split(separator: ".").first.map(String.init) == major)
        && (query.isEmpty || version.contains(query))
    }
  }
  private var majors: [String] {
    Set(versions.compactMap { $0.split(separator: ".").first.map(String.init) })
      .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
  }
  private var vendor: String { tool == .java ? w.javaVendor : "" }
  private var source: String { tool == .java ? javaSource(vendor) : tool.source }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text(tool.title + " 在线版本").font(.title2.bold())
        Spacer()
        if tool == .java {
          Picker("发行商", selection: $w.javaVendor) {
            Text("Oracle JDK").tag("oracle")
            Text("Temurin").tag("temurin")
            Text("Azul Zulu").tag("zulu")
          }.pickerStyle(.segmented).labelsHidden().frame(width: 275)
        }
      }
      HStack {
        TextField("搜索完整版本或补丁号", text: $query).textFieldStyle(.roundedBorder)
        Picker("主版本", selection: $major) {
          Text("全部主版本").tag("")
          ForEach(majors, id: \.self) { Text($0).tag($0) }
        }.labelsHidden().frame(width: 120)
        Button {
          refresh += 1
        } label: {
          Image(systemName: "arrow.clockwise")
        }.help("刷新版本").disabled(pending)
      }
      Group {
        if pending {
          ProgressView("正在查询 " + source)
        } else if let error {
          VStack(spacing: 12) {
            Text(error).multilineTextAlignment(.center)
            Button("重新加载") { refresh += 1 }
          }
        } else if filtered.isEmpty {
          Text("没有匹配的版本").foregroundStyle(.secondary)
        } else {
          List(filtered, id: \.self, selection: $selection) { version in
            HStack {
              Text(version).font(.body.monospacedDigit())
              Spacer()
              if w.local.contains(where: {
                $0.tool == tool && $0.version == version && (tool != .java || $0.vendor == vendor)
              }) {
                Text("本机有此版本").foregroundStyle(.secondary).font(.caption)
              }
            }.padding(.vertical, 5).tag(version)
          }.listStyle(.bordered)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      if vendor == "oracle" {
        Link("Oracle 中国 · JDK 下载及使用条款", destination: oracleDownloads).font(.caption)
      }
      HStack {
        Text("\(source) · \(filtered.count) 个版本").font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("选择版本") {
          if let selection { choose(selection) }
        }.keyboardShortcut(.defaultAction).disabled(
          pending || !(selection.map(filtered.contains) ?? false))
      }
    }.padding(24).frame(width: 545, height: 510)
      .task(id: vendor + String(refresh)) {
        pending = true
        error = nil
        selection = nil
        versions = []
        major = ""
        defer { if !Task.isCancelled { pending = false } }
        do {
          let result = try await w.engine.send([
            "action": "list", "tool": tool.rawValue, "vendor": vendor, "base": Catalog.base.path,
          ])
          guard !Task.isCancelled else { return }
          versions = result.versions ?? []
        } catch {
          if !Task.isCancelled { self.error = error.localizedDescription }
        }
      }
  }
}
