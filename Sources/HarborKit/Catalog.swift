import Foundation

public struct LocalTool: Identifiable, Equatable, Sendable {
  public let tool: Tool
  public let version: String
  public let home: URL
  public var vendor: String = ""
  public var id: String { tool.rawValue + ":" + home.path }
  public var label: String { "\(tool.title) \(version) · \(home.lastPathComponent)" }
}

public enum Catalog {
  public static let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Application Support/DevHarbor/Tools", isDirectory: true)
  public static func numeric(_ value: String) -> Bool {
    value.range(of: #"^[1-9]\d{0,2}(\.\d{1,5}){0,3}$"#, options: .regularExpression) != nil
  }
  public static func matches(_ version: String, _ request: String) -> Bool {
    let v = request.hasPrefix("v") ? String(request.dropFirst()) : request
    return numeric(v) && (version == v || version.hasPrefix(v + ".") || version.hasPrefix(v + "+"))
  }
  public static func runtimeRange(_ version: String) -> ClosedRange<Int>? {
    let parts = version.split(separator: ".").compactMap { Int($0) }
    guard numeric(version), parts.count >= 2, (2...9).contains(parts[0]), parts[1] < 100 else {
      return nil
    }
    let code = parts[0] * 100 + parts[1]
    guard code <= 908 else { return nil }
    let minReleases = [
      200, 403, 407, 500, 504, 600, 603, 607, 700, 703, 705, 706, 803, 805, 808, 810, 814, 901, 904,
      908,
    ]
    return (code >= 900 ? 17 : 8)...(7 + minReleases.filter { code >= $0 }.count)
  }

  private static func version(in url: URL, prefix: String) -> String? {
    guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? fh.close() }
    guard let data = try? fh.read(upToCount: 65536), let str = String(data: data, encoding: .utf8)
    else { return nil }
    return str.components(separatedBy: .newlines).first(where: { $0.hasPrefix(prefix) }).map {
      String($0.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
    }
  }

  public static func managedVendor(_ item: LocalTool, base: URL = base) -> String? {
    let expectedParent = base.appendingPathComponent(item.tool.rawValue).resolvingSymlinksInPath()
    let home = item.home.resolvingSymlinksInPath()
    guard home.deletingLastPathComponent().path == expectedParent.path else { return nil }
    let marker = home.appendingPathComponent(".devharbor.json")
    guard
      let info = try? marker.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ]),
      info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 4096,
      let data = try? Data(contentsOf: marker),
      let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      entry["tool"] as? String == item.tool.rawValue, entry["version"] as? String == item.version,
      let vendor = entry["vendor"] as? String
    else { return nil }
    if item.tool == .java {
      guard ["oracle", "temurin", "zulu"].contains(vendor),
        home.lastPathComponent == item.version + "-" + vendor
      else { return nil }
    } else if !vendor.isEmpty || home.lastPathComponent != item.version {
      return nil
    }
    return vendor
  }

  private static func javaVendor(_ item: LocalTool, base: URL) -> String {
    if let managed = managedVendor(item, base: base) { return managed }
    let home = item.home
    func text(_ path: String) -> String {
      let url = home.appendingPathComponent(path).resolvingSymlinksInPath()
      guard url.path.hasPrefix(home.path + "/"),
        (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
        let handle = try? FileHandle(forReadingFrom: url)
      else { return "" }
      defer { try? handle.close() }
      guard let data = try? handle.read(upToCount: 65536) else { return "" }
      return String(decoding: data, as: UTF8.self).lowercased()
    }
    let release = text("release")
    let implementor =
      release.split(whereSeparator: \.isNewline).first { $0.hasPrefix("implementor=") } ?? ""
    if implementor.contains("adoptium") || release.contains("temurin") { return "temurin" }
    if implementor.contains("azul") || release.contains("zulu") { return "zulu" }
    guard implementor.contains("oracle") else { return "unknown" }
    let bundle =
      home.path.hasSuffix("/Contents/Home")
      ? home.deletingLastPathComponent().deletingLastPathComponent() : home
    if release.contains("openjdk") || bundle.lastPathComponent.lowercased().contains("openjdk") {
      return "openjdk"
    }
    if release.contains("java(tm)") || release.contains("oracle jdk") { return "oracle" }
    for filename in ["LICENSE", "legal/java.base/LICENSE"] {
      let license = text(filename)
      if license.contains("gnu general public license") { return "openjdk" }
      if ["oracle no-fee", "oracle technology network license", "oracle binary code license"]
        .contains(where: license.contains)
      {
        return "oracle"
      }
    }
    return "unknown"
  }

  public static func item(_ tool: Tool, _ location: URL, base: URL = base) -> LocalTool? {
    let manager = FileManager.default
    var home = location.resolvingSymlinksInPath().standardizedFileURL
    for path in ["Contents/Home", "libexec"]
    where manager.isExecutableFile(
      atPath: home.appendingPathComponent(path + "/bin/" + tool.command).path)
    {
      home.appendPathComponent(path)
    }
    guard manager.isExecutableFile(atPath: home.appendingPathComponent("bin/" + tool.command).path)
    else { return nil }
    var text =
      home.lastPathComponent == "libexec"
      ? home.deletingLastPathComponent().lastPathComponent : home.lastPathComponent
    if tool == .java {
      guard manager.isExecutableFile(atPath: home.appendingPathComponent("bin/javac").path) else {
        return nil
      }
      text = version(in: home.appendingPathComponent("release"), prefix: "JAVA_VERSION=") ?? text
      if text.hasPrefix("1.8.") { text.removeFirst(2) }
    } else if tool == .node {
      let file = home.appendingPathComponent("include/node/node_version.h")
      let values = ["MAJOR", "MINOR", "PATCH"].compactMap {
        version(in: file, prefix: "#define NODE_\($0)_VERSION ")
      }
      if values.count == 3 { text = values.joined(separator: ".") }
    } else if let lib = try? manager.contentsOfDirectory(
      atPath: home.appendingPathComponent("lib").path),
      let jar = lib.first(where: {
        $0.hasPrefix(tool == .gradle ? "gradle-core-" : "maven-core-") && !$0.contains("api")
          && $0.hasSuffix(".jar")
      })
    {
      text = jar
    }
    let number =
      text.range(of: #"\d+(?:[._]\d+){0,3}"#, options: .regularExpression).map {
        String(text[$0]).replacingOccurrences(of: "_", with: ".")
      } ?? "?"
    var found = LocalTool(tool: tool, version: number, home: home)
    if tool == .java { found.vendor = javaVendor(found, base: base) }
    return found
  }

  public static func discover(_ custom: [String: [String]], base: URL = base) -> [LocalTool] {
    let fm = FileManager.default
    var result: [LocalTool] = []
    func add(_ tool: Tool, _ u: URL) {
      if let found = item(tool, u, base: base), !result.contains(found) { result.append(found) }
    }
    func children(_ dir: URL) -> [URL] {
      (try? fm.contentsOfDirectory(
        at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    }
    let user = fm.homeDirectoryForCurrentUser
    let localTools = children(user.appendingPathComponent("codeutil"))
    for tool in Tool.allCases {
      for path in custom[tool.rawValue] ?? [] { add(tool, URL(fileURLWithPath: path)) }
      for candidate in localTools
      where candidate.lastPathComponent.lowercased().contains(tool == .java ? "jdk" : tool.rawValue)
      {
        add(tool, candidate)
      }
      var roots = [
        base.appendingPathComponent(tool.rawValue),
        user.appendingPathComponent(".sdkman/candidates/" + tool.rawValue),
        user.appendingPathComponent(".asdf/installs/" + (tool == .node ? "nodejs" : tool.rawValue)),
      ]
      if tool == .java {
        roots += [
          URL(fileURLWithPath: "/Library/Java/JavaVirtualMachines"),
          user.appendingPathComponent("Library/Java/JavaVirtualMachines"),
        ]
        if let jdk = ProcessInfo.processInfo.environment["JAVA_HOME"] {
          add(tool, URL(fileURLWithPath: jdk))
        }
      }
      if tool == .node { roots.append(user.appendingPathComponent(".nvm/versions/node")) }
      for prefix in ["/opt/homebrew", "/usr/local"] {
        let brew = URL(fileURLWithPath: prefix)
        let name = tool == .java ? "openjdk" : tool.rawValue
        let folders = children(brew.appendingPathComponent("opt")).filter {
          $0.lastPathComponent == name || $0.lastPathComponent.hasPrefix(name + "@")
        }
        for folder in folders {
          add(tool, tool == .java ? folder.appendingPathComponent("libexec/openjdk.jdk") : folder)
        }
        if tool != .java { add(tool, brew) }
      }
      for root in roots { for candidate in children(root) { add(tool, candidate) } }
    }
    return result.sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
  }
}

public enum Recipe {
  public static func decode(_ data: Data) throws -> [Tool: String] {
    guard data.count < 8192,
      let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      Set(root.keys) == ["schema", "tools"], root["schema"] as? Int == 1,
      let tools = root["tools"] as? [String: String], !tools.isEmpty
    else { throw CocoaError(.fileReadCorruptFile) }
    var result: [Tool: String] = [:]
    for (key, v) in tools {
      guard let tool = Tool(rawValue: key), Catalog.numeric(v) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      result[tool] = v
    }
    return result
  }
  public static func encode(_ versions: [Tool: String]) throws -> Data {
    let tools = Dictionary(uniqueKeysWithValues: versions.map { ($0.key.rawValue, $0.value) })
    let data = try JSONSerialization.data(
      withJSONObject: ["schema": 1, "tools": tools], options: [.prettyPrinted, .sortedKeys])
    _ = try decode(data)
    return data
  }
}
