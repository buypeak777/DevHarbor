import AppKit
import HarborKit
import SwiftUI

@main
struct HarborApp: App {
  @StateObject var model = Workspace()
  var body: some Scene {
    Window("DevHarbor", id: "workspace") {
      Dashboard(w: model)
        .frame(minWidth: 1030, minHeight: 665)
        .onAppear { NSApp.activate(ignoringOtherApps: true) }
    }
    .defaultSize(width: 1270, height: 798)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("选择项目…") { model.selectProject() }.keyboardShortcut("o").disabled(model.busy)
      }
    }
  }
}

struct Dashboard: View {
  @ObservedObject var w: Workspace
  @State var installs = Dictionary(uniqueKeysWithValues: Tool.allCases.map { ($0, $0.suggested) })
  @State var browsing: Tool?
  @State private var hovered = ""
  @Environment(\.colorScheme) var scheme
  let tint = Color(red: 0.12, green: 0.38, blue: 0.89)
  var panel: Color {
    scheme == .dark ? Color(white: 0.13) : Color(red: 0.955, green: 0.965, blue: 0.98)
  }
  var canvas: Color { scheme == .dark ? Color(white: 0.1) : .white }
  var blue: Color { scheme == .dark ? .cyan : tint }
  var active: Bool { w.root != nil && ![Page.library, .history, .network].contains(w.page) }
  var body: some View {
    HStack(spacing: 0) {
      sidebar.frame(width: 207).background(panel)
      Divider()
      VStack(spacing: 0) {
        HStack {
          Image(
            systemName: active
              ? "square.grid.2x2"
              : w.page == .library
                ? "shippingbox" : w.page == .network ? "network" : "list.bullet.rectangle"
          ).foregroundStyle(.secondary)
          Text(active ? "项目工作台" : w.page.rawValue).fixedSize()
          if active {
            Text("/").foregroundStyle(.tertiary)
            Text(w.root?.lastPathComponent ?? "").lineLimit(1).truncationMode(.middle)
              .foregroundStyle(.secondary)
            if w.edited { Text("未保存").font(.caption).foregroundStyle(.orange) }
          }
          Spacer()
          Button {
            w.selectProject()
          } label: {
            Label("选择项目", systemImage: "folder.badge.plus")
          }.buttonStyle(.borderedProminent).disabled(w.busy)
        }.padding(.horizontal, 25).frame(height: 52)
        Divider()
        if active {
          project
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              if w.page == .history {
                history
              } else if w.page == .network {
                network.disabled(w.busy)
              } else {
                library
              }
            }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        Divider()
        HStack {
          if w.busy {
            ProgressView().controlSize(.small)
          } else {
            Circle().fill(Color.green).frame(width: 7, height: 7)
          }
          Text(w.status).lineLimit(1).truncationMode(.middle).help(w.status)
          Spacer()
          if w.cancellation != nil {
            Button(w.stopping ? "取消中" : "取消安装") { w.cancelInstall() }.disabled(w.stopping)
          } else if !w.retryPlan.isEmpty && !w.busy {
            Button("重试 \(w.retryPlan.count) 项") { w.retry() }
          }
          Button("任务记录") { w.page = .history }.buttonStyle(.plain)
        }.padding(.horizontal, 22).font(.caption).foregroundStyle(.secondary).frame(height: 34)
      }.background(canvas)
    }.tint(blue)
      .sheet(isPresented: Binding(get: { browsing != nil }, set: { if !$0 { browsing = nil } })) {
        if let tool = browsing {
          VersionBrowser(w: w, tool: tool) { version in
            if w.page == .tools { w.set(tool, version) } else { installs[tool] = version }
            browsing = nil
          }
        }
      }
      .sheet(
        isPresented: Binding(
          get: { !w.installPlan.isEmpty }, set: { if !$0 { w.installPlan = [:] } })
      ) { confirmation }
      .alert(
        "DevHarbor",
        isPresented: Binding(get: { w.failure != nil }, set: { if !$0 { w.failure = nil } })
      ) {
        Button("好", role: .cancel) { w.failure = nil }
      } message: {
        Text(w.failure ?? "")
      }
  }
  func nav(_ text: String, _ icon: String, _ on: Bool = false, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      HStack(spacing: 11) {
        Image(systemName: icon).font(.system(size: 15)).frame(width: 19)
        Text(text).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 1)
      }.foregroundStyle(on ? blue : Color.primary)
        .padding(.horizontal, 11).frame(height: 37)
        .background(
          on ? blue.opacity(0.11) : hovered == text ? Color.secondary.opacity(0.09) : Color.clear,
          in: RoundedRectangle(cornerRadius: 6)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hovered = $0 ? text : "" }
  }
  var sidebar: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 9) {
        Image(systemName: "sailboat.fill").font(.system(size: 19)).foregroundStyle(.white)
          .frame(width: 34, height: 34).background(tint, in: RoundedRectangle(cornerRadius: 8))
        Text("DevHarbor").font(.system(size: 19, weight: .bold))
      }.padding(.horizontal, 8).padding(.vertical, 20)
      nav("项目工作台", "square.grid.2x2", active || w.page == .overview) {
        if w.root == nil { w.selectProject() } else { w.page = .overview }
      }.disabled(w.busy)
      nav("本机软件", "shippingbox", w.page == .library) { w.page = .library }
      nav("任务记录", "list.bullet.rectangle", w.page == .history) { w.page = .history }
      nav("镜像与代理", "network", w.page == .network) { w.page = .network }
      Divider().padding(.vertical, 12)
      HStack {
        Text("最近项目").font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button {
          w.selectProject()
        } label: {
          Image(systemName: "plus")
        }.buttonStyle(.plain).disabled(w.busy).help("选择项目")
      }.padding(.horizontal, 12)
      if w.prefs.recent.isEmpty {
        Text("暂无最近项目").foregroundStyle(.secondary).font(.caption).padding(12)
      }
      ScrollView {
        VStack(spacing: 3) {
          ForEach(w.prefs.recent, id: \.self) { path in
            let url = URL(fileURLWithPath: path)
            nav(url.lastPathComponent, "folder", active && path == w.root?.path) { w.load(url) }
              .help(path)
              .contextMenu {
                Button("在访达打开") { NSWorkspace.shared.open(url) }
                Button("从最近项目移除") {
                  w.prefs.recent.removeAll { $0 == path }
                  w.persist()
                }
              }
          }
        }.disabled(w.busy)
      }
      Divider()
      HStack {
        Image(systemName: "desktopcomputer")
        Text("本机 · macOS")
        Spacer()
        Text(
          Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1"
        ).foregroundStyle(.secondary)
      }.font(.caption).padding(11)
    }.padding(.horizontal, 13)
  }
  var project: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Image(systemName: "folder.fill").font(.title).frame(width: 45, height: 45).foregroundStyle(
          blue
        ).background(blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        VStack(alignment: .leading, spacing: 5) {
          Text(w.root?.lastPathComponent ?? "").font(.system(size: 23, weight: .bold)).lineLimit(1)
          Text(w.root?.path ?? "").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        }.textSelection(.enabled)
        Spacer()
        Button {
          if let dir = w.root { w.load(dir) }
        } label: {
          Label("重新检测", systemImage: "arrow.clockwise")
        }
        if w.page == .tools {
          Button("保存方案", systemImage: "checkmark") { w.save() }.disabled(!w.edited).buttonStyle(
            .borderedProminent)
        } else {
          Button {
            w.page = .tools
          } label: {
            Label(
              w.missing.isEmpty && w.unconfigured.isEmpty && w.conflict == nil ? "管理版本" : "查看修复方案",
              systemImage: "wrench.and.screwdriver")
          }.buttonStyle(.borderedProminent)
        }
      }.padding(.vertical, 22).controlSize(.large).disabled(w.busy)
      HStack(spacing: 24) {
        ForEach([Page.overview, .tools, .services, .idea, .build], id: \.self) { tab in
          Button {
            w.page = tab
          } label: {
            Text(tab.rawValue).fontWeight(.medium).padding(.bottom, 12)
              .foregroundStyle(w.page == tab ? blue : Color.secondary)
              .overlay(alignment: .bottom) {
                if w.page == tab { Rectangle().fill(blue).frame(height: 2) }
              }
          }.buttonStyle(.plain)
        }
      }
      Divider()
      ScrollView {
        HStack(alignment: .top, spacing: 21) {
          VStack(alignment: .leading, spacing: 16) {
            if !w.sourceChanges.isEmpty {
              VStack(alignment: .leading, spacing: 8) {
                Label("项目版本声明有变化", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                ForEach(Tool.allCases, id: \.self) { tool in
                  if let change = w.sourceChanges[tool] {
                    Text(change).font(.callout.monospacedDigit())
                  }
                }
                HStack {
                  Button("保留本机方案") { w.resolveChanges(useProject: false) }
                  Button("采用变更项") { w.resolveChanges(useProject: true) }.buttonStyle(
                    .borderedProminent)
                }
              }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(
                panel, in: RoundedRectangle(cornerRadius: 7))
            }
            switch w.page {
            case .overview: overview
            case .tools: settings
            case .idea: idea
            case .services: services
            case .build: build
            default: EmptyView()
            }
          }.frame(maxWidth: .infinity, alignment: .leading).disabled(w.busy)
          Divider()
          summary.frame(width: 210)
        }.padding(.vertical, 21)
      }.id(w.page)
    }.padding(.horizontal, 25)
  }
  func symbol(_ tool: Tool) -> some View {
    let icons: [Tool: String] = [
      .java: "cup.and.saucer.fill", .maven: "shippingbox.fill", .node: "hexagon.fill",
      .gradle: "hammer.fill",
    ]
    let colors: [Tool: Color] = [.java: .orange, .maven: .red, .gradle: .teal, .node: .green]
    return Image(systemName: icons[tool]!).foregroundStyle(colors[tool]!).font(.system(size: 19))
      .frame(width: 26)
  }
  func name(_ tool: Tool) -> some View {
    HStack(spacing: 7) {
      symbol(tool)
      Text(tool.title).fontWeight(.medium)
    }.frame(width: 107, alignment: .leading)
  }
  func heading(_ text: String) -> some View {
    Text(text).font(.system(size: 16, weight: .semibold))
  }
  @ViewBuilder var overview: some View {
    heading("开发工具")
    VStack(spacing: 0) {
      HStack {
        Text("工具").frame(width: 107, alignment: .leading)
        Text("项目目标").frame(width: 74, alignment: .leading)
        Text("本机候选")
        Spacer()
        Text("检测结果").frame(width: 74)
      }
      .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 13).frame(height: 34)
      .background(panel)
      ForEach(Tool.allCases, id: \.self) { t in
        Divider()
        Button {
          w.page = .tools
        } label: {
          HStack {
            name(t)
            Text(w.goal(t).isEmpty ? "–" : w.goal(t)).lineLimit(1).frame(
              width: 74, alignment: .leading
            ).help(w.goal(t))
            if w.report.wrappers[t] != nil {
              Text("Wrapper")
            } else if let candidate = w.candidate(t) {
              VStack(alignment: .leading, spacing: 2) {
                Text(candidate.version).lineLimit(1)
                if t == .java {
                  Text(candidate.distribution).font(.caption).foregroundStyle(.secondary)
                }
              }
            } else {
              Text("–")
            }
            Spacer()
            badge(t)
          }.padding(.horizontal, 13).frame(height: 53).contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }.clipShape(RoundedRectangle(cornerRadius: 7)).overlay {
      RoundedRectangle(cornerRadius: 7).stroke(Color.secondary.opacity(0.23))
    }
    services
    if !w.report.clues.isEmpty {
      DisclosureGroup("版本依据") {
        ForEach(w.report.clues.indices, id: \.self) { i in
          Text(w.report.clues[i]).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
  }
  func badge(_ t: Tool) -> some View {
    let wrapper = w.report.wrappers[t] != nil
    let empty = w.goal(t).isEmpty
    let problem = t == .java && w.conflict != nil
    let ready = w.current(t) != nil
    let needsChoice = w.unconfigured.contains(t)
    let color: Color =
      wrapper
      ? blue
      : needsChoice ? .orange : empty ? .secondary : problem ? .red : ready ? .green : .orange
    return Text(
      wrapper
        ? "项目自带" : needsChoice ? "待选择" : empty ? "未指定" : problem ? "版本冲突" : ready ? "已匹配" : "缺少版本"
    ).font(.caption.weight(.medium)).foregroundStyle(color).frame(width: 74, height: 24).background(
      color.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
  }
  @ViewBuilder var services: some View {
    heading("中间件声明").padding(.top, 6)
    if w.report.services.isEmpty { Text("未发现明确的服务配置").foregroundStyle(.secondary) }
    ForEach(w.report.services.indices, id: \.self) { i in
      HStack(spacing: 12) {
        Image(systemName: "cylinder.split.1x2.fill").foregroundStyle(.teal)
        Text(w.report.services[i])
        Spacer()
        Text("配置已识别").foregroundStyle(.secondary).font(.caption)
      }
      Divider()
    }
  }
  var summary: some View {
    let total = w.requested.count + w.unconfigured.count
    let count = w.requested.filter { w.current($0) != nil && !($0 == .java && w.conflict != nil) }
      .count
    return VStack(alignment: .leading, spacing: 14) {
      heading("检测结果")
      HStack(spacing: 14) {
        if total > 0 {
          ZStack {
            Circle().stroke(.secondary.opacity(0.12), lineWidth: 6)
            Circle().trim(from: 0, to: CGFloat(count) / CGFloat(max(total, 1))).stroke(
              Color.teal, style: StrokeStyle(lineWidth: 6, lineCap: .round)
            ).rotationEffect(.degrees(-90))
            Text("\(count)/\(total)").font(.title3.bold())
          }.frame(width: 65, height: 65)
        }
        VStack(alignment: .leading, spacing: 5) {
          Text(total == 0 ? "待指定版本" : count == total ? "版本已匹配" : "\(total-count) 项待处理").font(
            .headline)
          Text("本机工具 · 不含 Wrapper").font(.caption).foregroundStyle(.secondary)
        }
      }.padding(4)
      if let error = w.conflict {
        Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
      }
      ForEach(w.unconfigured, id: \.self) { tool in
        Text(tool.title + " 待选择版本").foregroundStyle(.orange)
      }
      ForEach(w.missing, id: \.self) { tool in
        Text(tool.title + " " + w.goal(tool) + " 未匹配").foregroundStyle(.orange)
      }
      ForEach(w.report.warnings.indices, id: \.self) { i in
        Text(w.report.warnings[i]).foregroundStyle(.secondary).font(.caption).fixedSize(
          horizontal: false, vertical: true)
      }
      Divider()
      heading("常用操作")
      VStack(spacing: 0) {
        nav("独立终端", "terminal") { w.terminal() }
        nav("同步 IDEA", "slider.horizontal.3") { w.page = .idea }
        nav("导入环境方案", "square.and.arrow.down") { w.importRecipe() }
        nav("导出环境方案", "square.and.arrow.up") { w.share() }
        nav("验证构建", "play.circle") { w.page = .build }
      }.disabled(w.busy)
    }
  }
}
