import Foundation

private struct ScanIssue: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

private struct ProjectFiles {
  let root: URL
  let manager = FileManager.default
  let limit = 1_048_576

  init(_ directory: URL) throws {
    guard directory.isFileURL else { throw ScanIssue("请选择本地项目目录") }
    root = directory.resolvingSymlinksInPath().standardizedFileURL
    guard (try root.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true,
      manager.isReadableFile(atPath: root.path)
    else { throw ScanIssue("无法读取项目目录") }
  }

  // Only inspect regular files beneath the chosen directory. Never follow project links.
  func location(_ path: String, directory: Bool = false) throws -> URL? {
    var url = root
    let parts = path.split(separator: "/")
    for (index, part) in parts.enumerated() {
      guard part != ".." else { throw ScanIssue("拒绝跨目录读取") }
      url.appendPathComponent(String(part))
      let attributes: [FileAttributeKey: Any]
      do {
        attributes = try manager.attributesOfItem(atPath: url.path)
      } catch CocoaError.fileReadNoSuchFile { return nil } catch CocoaError.fileNoSuchFile {
        return nil
      }
      let isFolder = directory || index < parts.count - 1
      let expected: FileAttributeType = isFolder ? .typeDirectory : .typeRegular
      guard attributes[.type] as? FileAttributeType == expected else {
        throw ScanIssue("\(path) 包含符号链接或文件类型异常")
      }
      if !isFolder, let size = attributes[.size] as? NSNumber, size.intValue > limit {
        throw ScanIssue("\(path) 超过 1 MiB")
      }
    }
    return url
  }

  func read(_ path: String) throws -> Data? {
    guard let url = try location(path) else { return nil }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let data = try file.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else { throw ScanIssue("\(path) 超过 1 MiB") }
    return data
  }

  func names(_ path: String) throws -> [String] {
    guard let folder = try location(path, directory: true),
      let entries = manager.enumerator(
        at: folder, includingPropertiesForKeys: nil,
        options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])
    else { return [] }
    return entries.prefix(256).compactMap { ($0 as? URL)?.lastPathComponent }.sorted()
  }
}

private func xml(_ data: Data, path: String) throws -> XMLDocument {
  guard let text = String(data: data, encoding: .utf8), !text.contains("\0"),
    !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY")
  else {
    throw ScanIssue("\(path) 不是 UTF-8 XML，或包含不支持的外部声明")
  }
  let parser = XMLParser(data: data)
  parser.shouldResolveExternalEntities = false
  guard parser.parse(), parser.parserError == nil else { throw ScanIssue("\(path) XML 格式错误") }
  return try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveAll])
}

extension String {
  fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

  fileprivate func capture(_ pattern: String) -> String? {
    guard let regex = try? NSRegularExpression(pattern: pattern),
      let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
      let range = Range(match.range(at: 1), in: self)
    else { return nil }
    return String(self[range])
  }
}

public enum ScannerKit {
  public static func scan(_ root: URL) throws -> ProjectReport {
    let files = try ProjectFiles(root)
    var report = ProjectReport()

    func text(_ path: String) -> String? {
      do {
        guard let data = try files.read(path) else { return nil }
        guard let value = String(data: data, encoding: .utf8) else {
          throw ScanIssue("\(path) 不是 UTF-8 文本")
        }
        return value
      } catch {
        report.warnings.append("跳过 \(path) · \(error.localizedDescription)")
        return nil
      }
    }

    func version(_ tool: Tool, _ input: String?, _ source: String) {
      guard let input else { return }
      let raw = input.trimmed
      let value: String?
      switch tool {
      case .java:
        value = raw.capture(
          #"(?i)^(?:[a-z]+[-@]?)?(?:1[._])?([0-9]{1,2})(?:[._+-][a-z0-9._+-]+)?$"#)
      case .node:
        value = raw.capture(#"^v?([0-9. xX*<>=|~^+-]{1,64})$"#)
      default:
        value = raw.capture(#"^([0-9]+(?:\.[0-9]+)*(?:-[a-zA-Z0-9.-]+)?)$"#)
      }
      guard let value, value.contains(where: \.isNumber) else {
        report.warnings.append("\(source) 中的 \(tool.rawValue) 版本为动态值或无法识别")
        return
      }
      report.clues.append("\(source) · \(tool.rawValue) \(value)")
      if let prior = report.versions[tool], prior != value {
        report.warnings.append("\(source) 指定 \(tool.rawValue) \(value)，优先采用 \(prior)")
      } else {
        report.versions[tool] = value
      }
    }

    func firstValue(_ path: String) -> String? {
      text(path)?.split(whereSeparator: \.isNewline).map { String($0).trimmed }
        .first { !$0.isEmpty && !$0.hasPrefix("#") }?
        .split(whereSeparator: \.isWhitespace).first.map(String.init)
    }
    version(.java, firstValue(".java-version"), ".java-version")
    version(.node, firstValue(".nvmrc"), ".nvmrc")
    for (path, separator) in [(".sdkmanrc", #"[\t ]*=[\t ]*"#), (".tool-versions", #"[\t ]+"#)] {
      guard let body = text(path) else { continue }
      for tool in Tool.allCases {
        let key = tool == .node ? "node(?:js)?" : tool.rawValue
        let pattern = #"(?m)^[\t ]*"# + key + separator + #"([^\s#]+)"#
        version(tool, body.capture(pattern), path)
      }
    }
    if let package = text("package.json") {
      do {
        let json = try JSONSerialization.jsonObject(with: Data(package.utf8)) as? [String: Any]
        let engines = json?["engines"] as? [String: Any]
        version(.node, engines?["node"] as? String, "package.json · engines.node")
      } catch { report.warnings.append("package.json 格式错误") }
    }

    let wrappers: [(Tool, String, String, String)] = [
      (
        .gradle, "gradle/wrapper/gradle-wrapper.properties", "gradlew",
        #"gradle-([0-9][0-9a-zA-Z.-]*)-(?:bin|all)\.zip$"#
      ),
      (
        .maven, ".mvn/wrapper/maven-wrapper.properties", "mvnw",
        #"apache-maven-([0-9][0-9a-zA-Z.-]*)-bin\.(?:zip|tar\.gz)$"#
      ),
    ]
    for (tool, path, script, pattern) in wrappers {
      let body = text(path)
      let hasScript = (try? files.location(script)) != nil
      guard body != nil || hasScript else { continue }
      let url = body?.capture(#"(?m)^[\t ]*distributionUrl[\t ]*=[\t ]*([^\s?#]+)"#)
      let release = url?.capture(pattern)
      if hasScript {
        report.wrappers[tool] = release ?? "未知"
        report.clues.append("\(script) · \(release ?? "版本未知")")
      } else {
        version(tool, release, path)
        report.warnings.append("缺少可用的 \(script) 脚本，可选用本地 \(tool.title)")
      }
      if release == nil { report.warnings.append("\(script) 的发行版本无法静态识别") }
    }

    let pom = text("pom.xml")
    report.isMaven = pom != nil || report.wrappers[.maven] != nil
    if let pom {
      do {
        let document = try xml(Data(pom.utf8), path: "pom.xml")
        func field(_ query: String) throws -> String? {
          try document.nodes(forXPath: query).first?.stringValue?.trimmed
        }
        let props = "/*[local-name()='project']/*[local-name()='properties']"
        let compiler =
          "/*[local-name()='project']/*[local-name()='build']//*[local-name()='plugin'][*[local-name()='artifactId']='maven-compiler-plugin']/*[local-name()='configuration']"
        for fieldName in [
          "maven.compiler.release", "java.version", "maven.compiler.source",
          "maven.compiler.target", "release", "source", "target",
        ] {
          let prefix = fieldName.contains(".") ? props : compiler
          guard var value = try field(prefix + "/*[local-name()='\(fieldName)']") else { continue }
          if let key = value.capture(#"^\$\{([a-zA-Z0-9._-]+)\}$"#),
            let resolved = try field(props + "/*[local-name()='\(key)']")
          {
            value = resolved
          }
          version(.java, value, "pom.xml · \(fieldName)")
        }
      } catch { report.warnings.append("无法解析 pom.xml · \(error.localizedDescription)") }
    }

    report.isGradle =
      report.wrappers[.gradle] != nil || (try? files.location("settings.gradle")) != nil
      || (try? files.location("settings.gradle.kts")) != nil
    for path in ["build.gradle.kts", "build.gradle"] {
      guard let body = text(path) else { continue }
      report.isGradle = true
      let clean = body.replacingOccurrences(
        of: #"(?s)/\*.*?\*/|(?m)^[\t ]*//[^\r\n]*"#,
        with: "", options: .regularExpression)
      for pattern in [
        #"JavaLanguageVersion\s*\.\s*of\s*\(\s*['"]?([^\s'")]+)"#,
        #"jvmToolchain\s*\(\s*([^\s)]+)"#,
        #"\bsourceCompatibility\s*(?:=|\()?\s*(?:JavaVersion\.VERSION_|JavaVersion\.toVersion\()?['"]?([^\s'";)]+)"#,
        #"\btargetCompatibility\s*(?:=|\()?\s*(?:JavaVersion\.VERSION_|JavaVersion\.toVersion\()?['"]?([^\s'";)]+)"#,
      ] {
        version(.java, clean.capture(pattern), path)
      }
    }

    detectServices(files, report: &report)
    for path in [IDEFile.misc, .gradle] {
      do {
        guard let data = try files.read(path.rawValue) else { continue }
        let config = try IDEConfig(path, data)
        if path == .misc { report.sdk = config.name } else { report.jvm = config.name }
      } catch { report.warnings.append("跳过 \(path.rawValue) · \(error.localizedDescription)") }
    }
    return report
  }

  private static func detectServices(_ files: ProjectFiles, report: inout ProjectReport) {
    let hints = [
      ("MySQL", #"(?i)\bjdbc:mysql:|\bcom\.mysql\.|\bmysql[.:]"#),
      ("Redis", #"(?i)\bredis(?:\.|\s*[:=])"#),
      ("Nacos", #"(?i)\bnacos(?:\.|\s*[:=])"#),
      ("RabbitMQ", #"(?i)\brabbitmq(?:\.|\s*[:=])|\bamqps?://"#),
    ]
    let namePattern = #"^(?:application|bootstrap)(?:-[\w.-]+)?\.(?:ya?ml|properties)$"#
    let excluded: Set<String> = [
      "build", "target", "out", "dist", "bin", "node_modules", "vendor", "coverage",
      "generated", "generated-sources", "classes", "src", "config",
    ]
    var roots = ["src/main/resources", "src/main/resources/config", "config", ""]
    let topLevel: [String]
    do {
      topLevel = try files.names("")
    } catch {
      report.warnings.append("无法枚举项目根目录")
      topLevel = []
    }
    var modules = 0
    for name in topLevel where !name.hasPrefix(".") && !excluded.contains(name.lowercased()) {
      let resources = "\(name)/src/main/resources"
      guard (try? files.location(resources, directory: true)) != nil else { continue }
      guard modules < 32 else {
        report.warnings.append("只检查前 32 个包含 Spring 资源目录的一级子模块")
        break
      }
      modules += 1
      roots += [resources, resources + "/config"]
    }
    var count = 0
    for directory in roots {
      let names: [String]
      do { names = directory.isEmpty ? topLevel : try files.names(directory) } catch {
        report.warnings.append(error.localizedDescription)
        continue
      }
      for name in names where name.range(of: namePattern, options: .regularExpression) != nil {
        guard count < 32 else {
          report.warnings.append("只检查前 32 份 Spring 配置")
          return
        }
        count += 1
        let path = directory.isEmpty ? name : directory + "/" + name
        do {
          guard let data = try files.read(path),
            let body = String(data: data, encoding: .utf8)
          else { continue }
          let text = body.replacingOccurrences(
            of: #"(?m)(?:^|[ \t])[#!][^\r\n]*"#,
            with: "", options: .regularExpression)
          for (service, pattern) in hints where !report.services.contains(service) {
            if text.range(of: pattern, options: .regularExpression) != nil {
              report.services.append(service)
              report.clues.append("\(path) · \(service)")
            }
          }
        } catch { report.warnings.append("跳过 \(path) · \(error.localizedDescription)") }
      }
    }
  }
}

private enum IDEFile: String {
  case misc = ".idea/misc.xml"
  case gradle = ".idea/gradle.xml"
}

private struct IDEConfig {
  let document: XMLDocument
  let target: XMLElement
  let key: String
  var name: String? { target.attribute(forName: key)?.stringValue }

  init(_ file: IDEFile, _ data: Data) throws {
    document = try xml(data, path: file.rawValue)
    let query =
      file == .misc
      ? "/project/component[@name='ProjectRootManager']"
      : "/project/component[@name='GradleSettings']//GradleProjectSettings"
    let matches = try document.nodes(forXPath: query)
    guard matches.count == 1, let component = matches.first as? XMLElement else {
      throw ScanIssue("\(file.rawValue) 中找不到唯一的项目设置")
    }
    switch file {
    case .misc:
      target = component
      key = "project-jdk-name"
    case .gradle:
      let options = try component.nodes(forXPath: "./option[@name='gradleJvm']")
      guard options.count <= 1 else { throw ScanIssue("gradleJvm 设置重复") }
      if let current = options.first as? XMLElement {
        target = current
      } else {
        let option = XMLElement(name: "option")
        option.addAttribute(
          XMLNode.attribute(withName: "name", stringValue: "gradleJvm") as! XMLNode)
        component.addChild(option)
        target = option
      }
      key = "value"
    }
  }

  func updated(_ sdk: String, file: IDEFile) throws -> Data {
    func set(_ name: String, _ value: String) {
      if let attr = target.attribute(forName: name) {
        attr.stringValue = value
      } else {
        target.addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode)
      }
    }
    set(key, sdk)
    if file == .misc { set("project-jdk-type", "JavaSDK") }
    let data = document.xmlData(options: [.nodePreserveAll, .nodeCompactEmptyElement])
    guard try IDEConfig(file, data).name == sdk else { throw ScanIssue("写入前校验失败") }
    return data
  }
}

extension ScannerKit {
  public static func syncIDE(_ root: URL, sdk: String) throws {
    let sdk = sdk.trimmed
    guard !sdk.isEmpty, sdk.count <= 128, sdk.rangeOfCharacter(from: .controlCharacters) == nil
    else {
      throw ScanIssue("请填写有效的 IDEA SDK 名称")
    }
    let files = try ProjectFiles(root)
    struct Change {
      let url: URL
      let file: IDEFile
      let original: Data
      let updated: Data
    }
    var changes: [Change] = []
    for file in [IDEFile.misc, .gradle] {
      guard let original = try files.read(file.rawValue) else {
        if file == .misc { throw ScanIssue("缺少 .idea/misc.xml，请先用 IDEA 打开项目") }
        continue
      }
      let config = try IDEConfig(file, original)
      if config.name == sdk,
        file == .gradle
          || config.target.attribute(forName: "project-jdk-type")?.stringValue == "JavaSDK"
      {
        continue
      }
      changes.append(
        Change(
          url: files.root.appendingPathComponent(file.rawValue),
          file: file, original: original, updated: try config.updated(sdk, file: file)))
    }

    let token = UUID().uuidString
    func check(_ change: Change, expected: Data) throws {
      guard try files.read(change.file.rawValue) == expected else {
        throw ScanIssue("\(change.file.rawValue) 已发生其他改动")
      }
    }
    for change in changes {
      try check(change, expected: change.original)
      let backup = change.url.appendingPathExtension("devharbor-\(token).bak")
      try change.original.write(to: backup, options: .withoutOverwriting)
      guard try Data(contentsOf: backup) == change.original else { throw ScanIssue("IDEA 备份校验失败") }
    }
    var written: [Change] = []
    do {
      for change in changes {
        try check(change, expected: change.original)
        try change.updated.write(to: change.url, options: .atomic)
        written.append(change)
        try check(change, expected: change.updated)
      }
    } catch {
      var failed: [String] = []
      for change in written.reversed() {
        do {
          try check(change, expected: change.updated)
          try change.original.write(to: change.url, options: .atomic)
          try check(change, expected: change.original)
        } catch { failed.append(change.file.rawValue) }
      }
      if !failed.isEmpty {
        throw ScanIssue(
          "未能还原 \(failed.joined(separator: "、"))，请核对 .idea 下 devharbor-\(token).bak 备份")
      }
      throw error
    }
  }
}
