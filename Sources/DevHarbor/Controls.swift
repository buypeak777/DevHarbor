import HarborKit
import SwiftUI

extension Dashboard {
  var settings: some View {
    Group {
      heading("项目工具版本")
      ForEach(Tool.allCases, id: \.self) { t in
        HStack {
          name(t)
          if let version = w.report.wrappers[t] {
            Text(version)
            Spacer()
            Text("项目 Wrapper").foregroundStyle(.secondary)
          } else {
            TextField(t.suggested, text: Binding(get: { w.goal(t) }, set: { w.set(t, $0) }))
              .textFieldStyle(.roundedBorder).frame(width: 110)
            Menu("本机版本") {
              ForEach(w.local.filter { $0.tool == t }) { item in
                Button(item.version + " · " + item.home.path) { w.pick(item) }
              }
              Button("添加安装目录…") { w.add(t) }
            }.frame(width: 105)
            if w.unconfigured.contains(t) {
              Button {
                w.set(t, t.suggested)
              } label: {
                Image(systemName: "plus.circle")
              }.help("填入建议版本 " + t.suggested)
            }
            Spacer()
            badge(t)
          }
        }
        if let item = w.current(t) {
          Text(item.home.path).font(.caption.monospaced()).foregroundStyle(.secondary)
            .textSelection(.enabled)
        } else if w.missing.contains(t), let hint = w.installHint(t) {
          Text(hint).font(.caption).foregroundStyle(.orange)
        }
        Divider()
      }
      if let fix = w.fix, w.conflict != nil {
        Button("选择兼容的 JDK \(fix)") { w.set(.java, String(fix)) }
      }
      HStack {
        Button("恢复项目声明") { w.reset() }
        Spacer()
        Button("安装缺失项 (\(w.missing.count))") {
          w.askInstall(Dictionary(uniqueKeysWithValues: w.missing.map { ($0, w.goal($0)) }))
        }.buttonStyle(.borderedProminent).disabled(
          w.missing.isEmpty || w.conflict != nil || w.missing.contains { w.installHint($0) != nil })
      }
    }
  }

  @ViewBuilder var library: some View {
    HStack {
      heading("已发现 \(w.local.count) 个本机版本")
      Spacer()
      Button("重新扫描", systemImage: "arrow.clockwise") {
        w.local = Catalog.discover(w.prefs.added)
        w.note("扫描完成")
      }.disabled(w.busy)
    }
    ForEach(Tool.allCases, id: \.self) { t in
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          name(t)
          Text(t.source).foregroundStyle(.secondary).font(.caption)
          Spacer()
          TextField(
            "版本", text: Binding(get: { installs[t] ?? t.suggested }, set: { installs[t] = $0 })
          ).frame(width: 115).textFieldStyle(.roundedBorder)
          Button("安装", systemImage: "arrow.down.circle") {
            w.askInstall([t: installs[t] ?? t.suggested])
          }
          Button {
            w.add(t)
          } label: {
            Image(systemName: "folder.badge.plus")
          }.help("添加已有的工具")
        }
        let items = w.local.filter { $0.tool == t }
        if items.isEmpty { Text("暂未发现本机安装").foregroundStyle(.secondary).padding(.leading, 33) }
        ForEach(items) { item in
          HStack {
            Text(item.version).font(.body.monospacedDigit()).frame(width: 95, alignment: .leading)
            Text(item.home.path).lineLimit(1).truncationMode(.middle).help(item.home.path)
              .foregroundStyle(.secondary).textSelection(.enabled)
            Spacer()
            Button {
              NSWorkspace.shared.open(item.home)
            } label: {
              Image(systemName: "folder")
            }.buttonStyle(.plain).help("在访达中打开")
            if w.root != nil && w.report.wrappers[t] == nil {
              Button("选用") {
                w.pick(item)
                w.page = .tools
              }
            }
          }.padding(.leading, 33)
        }
        Divider().padding(.top, 8)
      }
    }.disabled(w.busy)
  }

  var confirmation: some View {
    VStack(alignment: .leading, spacing: 18) {
      heading("确认安装")
      ForEach(Tool.allCases.filter { w.installPlan[$0] != nil }, id: \.self) { t in
        HStack {
          name(t)
          Text(w.installPlan[t] ?? "")
          Spacer()
          Text(t.source).foregroundStyle(.secondary)
        }
      }
      Divider()
      Text(Catalog.base.path).font(.caption.monospaced()).foregroundStyle(.secondary)
      if let root = w.root, w.installForProject {
        Text("安装成功的版本将绑定至 \(root.lastPathComponent)。")
        if (w.report.isGradle || w.report.isMaven) && !w.unconfigured.contains(.java)
          && !w.unconfigured.contains(w.buildTool)
        {
          Toggle(
            "信任 \(root.lastPathComponent) 并在安装完成后运行 \(w.buildTool.title) test", isOn: $w.autoTest)
          if w.autoTest { Text("将执行项目脚本，可能访问网络。").foregroundStyle(.orange) }
        }
      }
      HStack {
        Spacer()
        Button("取消") { w.installPlan = [:] }.keyboardShortcut(.cancelAction)
        Button("确认安装") { w.install() }.buttonStyle(.borderedProminent)
      }
    }.padding(24).frame(width: 500)
  }
  @ViewBuilder var history: some View {
    heading("本次任务记录")
    if w.messages.isEmpty { Text("暂无任务").foregroundStyle(.secondary) }
    ForEach(w.messages.indices, id: \.self) { i in
      Text(w.messages[i]).font(.body.monospaced()).textSelection(.enabled)
      Divider()
    }
  }
  @ViewBuilder var idea: some View {
    heading("IntelliJ IDEA")
    LabeledContent("Project SDK", value: w.report.sdk ?? "未识别")
    LabeledContent("Gradle JVM", value: w.report.jvm ?? "未识别")
    Divider()
    TextField("已注册的 SDK 名称", text: $w.sdk).textFieldStyle(.roundedBorder)
    Button("备份并同步") { w.sync() }.buttonStyle(.borderedProminent).disabled(w.sdk.isEmpty)
  }
  @ViewBuilder var network: some View {
    heading("项目构建设置")
    if let root = w.root {
      Text(root.path).foregroundStyle(.secondary)
      Text("Maven 镜像或私服")
      HStack {
        TextField("https://", text: $w.mirror).textFieldStyle(.roundedBorder)
        Menu("常用镜像") {
          Button("阿里云") { w.mirror = "https://maven.aliyun.com/repository/public/" }
          Button("华为云") { w.mirror = "https://repo.huaweicloud.com/repository/maven/" }
          Button("默认") { w.mirror = "" }
        }.frame(width: 105)
      }
      Text("HTTP 代理")
      TextField("http://127.0.0.1:7890", text: $w.proxy).textFieldStyle(.roundedBorder)
      if !w.mirror.isEmpty || !w.proxy.isEmpty {
        Text("本次 Maven 构建将改用临时 settings.xml，不加载用户配置中的私服凭据。").foregroundStyle(.orange)
      }
      Button("返回构建验证") { w.page = .build }
    } else {
      Button("选择项目") { w.selectProject() }
    }
  }
  private var buildToolLabel: String {
    let tool = w.buildTool
    let location: String
    if let version = w.report.wrappers[tool] {
      location = "Wrapper \(version)"
    } else {
      location = w.current(tool)?.home.path ?? "未选择"
    }
    return "\(tool.title)  \(location)"
  }

  private var buildOptions: some View {
    HStack {
      Picker("", selection: $w.buildTool) {
        Text("Gradle").tag(Tool.gradle)
        Text("Maven").tag(Tool.maven)
      }
      .labelsHidden().pickerStyle(.segmented).frame(width: 200)
      Spacer()
      Button("镜像与代理") { w.page = .network }
    }
  }

  @ViewBuilder var build: some View {
    heading("构建验证")
    buildOptions
    let java = w.current(.java)?.home.path ?? "未匹配"
    Text("JDK  \(java)").font(.caption.monospaced()).textSelection(.enabled)
    Text(buildToolLabel).font(.caption.monospaced()).textSelection(.enabled)
    Button("运行测试", systemImage: "play.fill") { w.build() }.buttonStyle(.borderedProminent)
    if w.lastKey == w.signature && !w.receipt.isEmpty {
      Text(w.receipt).font(.body.monospaced()).textSelection(.enabled).frame(
        maxWidth: .infinity, alignment: .leading
      ).padding(15).background(panel, in: RoundedRectangle(cornerRadius: 7))
    }
  }
}
