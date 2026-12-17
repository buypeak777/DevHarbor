import Darwin
import Foundation

public enum ProjectSession {
  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  private static func workspace() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("DevHarbor-\(UUID())")
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    return dir
  }

  private static func variables(root: URL, homes: [Tool: URL]) throws -> [String: String] {
    guard root.isFileURL,
      (try? root.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory)
        == true
    else { throw Failure("项目目录不存在或不可访问。") }
    var variables = ["MAVEN_SKIP_RC": "true"]
    var bins: [Tool: URL] = [:]
    for tool in Tool.allCases {
      guard let home = homes[tool] else { continue }
      let bin = home.appendingPathComponent("bin")
      let executable = bin.appendingPathComponent(tool.command)
      guard home.isFileURL, !home.path.contains(":"),
        (try? executable.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
          .isRegularFile) == true,
        FileManager.default.isExecutableFile(atPath: executable.path)
      else { throw Failure("请检查 \(tool.title) 的安装目录和执行权限。") }
      variables[tool.rawValue.uppercased() + "_HOME"] = home.path
      bins[tool] = bin
    }
    // Shared prefixes (Homebrew, /usr/local) may also contain other selected tools.
    var paths = [String]()
    while !bins.isEmpty {
      let next = Tool.allCases.compactMap { bins[$0] }.first { candidate in
        bins.allSatisfy { tool, bin in
          bin == candidate
            || !FileManager.default.isExecutableFile(
              atPath: candidate.appendingPathComponent(tool.command).path)
        }
      }
      guard let next else { throw Failure("所选工具目录中的命令互相覆盖，请选择各工具独立的安装目录。") }
      paths.append(next.path)
      bins = bins.filter { $0.value != next }
    }
    variables["PATH"] = (paths + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":")
    return variables
  }

  static func terminalScript(root: URL, homes: [Tool: URL]) throws -> String {
    func quote(_ value: String) -> String {
      "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    let environment = try variables(root: root, homes: homes)
    let exports = environment.sorted { $0.key < $1.key }
      .map { "export \($0.key)=\(quote($0.value))" }.joined(separator: "\n")
    return """
      #!/bin/zsh -f
      /bin/rm -f -- "$0"
      /bin/rmdir -- "${0:h}" 2>/dev/null
      cd -q -- \(quote(root.path)) || exit 1
      unset JAVA_HOME MAVEN_HOME M2_HOME GRADLE_HOME NODE_HOME JAVACMD
      unset JAVA_OPTS JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS GRADLE_OPTS MAVEN_OPTS NODE_OPTIONS
      \(exports)
      exec /bin/zsh -if
      """
  }

  public static func terminal(root: URL, homes: [Tool: URL]) throws {
    let script = try terminalScript(root: root, homes: homes)
    let dir = try workspace()
    let file = dir.appendingPathComponent("DevHarbor.command")
    do {
      try script.write(to: file, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
      let open = Process()
      open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      open.arguments = ["-b", "com.apple.Terminal", file.path]
      try open.run()
      open.waitUntilExit()
      guard open.terminationStatus == 0 else { throw Failure("无法打开系统终端。") }
    } catch {
      try? FileManager.default.removeItem(at: dir)
      throw error
    }
  }

  private static func endpoint(_ input: String, proxy: Bool = false) throws -> URLComponents? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    guard let url = URLComponents(string: text, encodingInvalidCharacters: false),
      let host = url.host, !host.isEmpty,
      host.range(of: #"[^a-zA-Z0-9._:\[\]-]"#, options: .regularExpression) == nil,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      (1...65535).contains(url.port ?? 80),
      proxy
        ? (url.scheme == "http" && url.port != nil && ["", "/"].contains(url.path))
        : ["http", "https"].contains(url.scheme)
    else { throw Failure(proxy ? "HTTP 代理格式应为 http://主机:端口。" : "镜像需填写不含凭据、查询参数或片段的 HTTP(S) 地址。") }
    return url
  }

  private static let gradleInit = """
    def redirect = { repos ->
        repos.withType(org.gradle.api.artifacts.repositories.MavenArtifactRepository).all { repo ->
            if (repo.url?.host in ['repo.maven.apache.org', 'repo1.maven.org']) {
                repo.url = URI.create(System.getenv('DEVHARBOR_MIRROR'))
                if (repo.url.scheme == 'http' && repo.hasProperty('allowInsecureProtocol')) {
                    repo.allowInsecureProtocol = true
                }
            }
        }
    }
    if (gradle.respondsTo('beforeSettings', Closure)) {
        gradle.beforeSettings { settings ->
            redirect(settings.pluginManagement.repositories)
            if (settings.hasProperty('dependencyResolutionManagement')) {
                redirect(settings.dependencyResolutionManagement.repositories)
            }
        }
    }
    gradle.beforeProject { project ->
        redirect(project.buildscript.repositories)
        redirect(project.repositories)
    }
    """

  private static func mavenSettings(mirror: URLComponents?, proxy: URLComponents?) -> Data {
    let settings = XMLElement(name: "settings")
    func add(_ tag: String, _ entries: [(String, String)]) {
      let group = XMLElement(name: tag == "mirror" ? "mirrors" : "proxies")
      let item = XMLElement(name: tag)
      for (name, value) in entries {
        item.addChild(XMLElement(name: name, stringValue: value))
      }
      group.addChild(item)
      settings.addChild(group)
    }
    if let url = mirror?.string {
      add("mirror", [("id", "devharbor"), ("url", url), ("mirrorOf", "external:*")])
    }
    if let host = proxy?.host, let port = proxy?.port {
      add(
        "proxy",
        [
          ("id", "devharbor"), ("active", "true"), ("protocol", "http"),
          ("host", host), ("port", String(port)), ("nonProxyHosts", "localhost|127.*"),
        ])
    }
    return XMLDocument(rootElement: settings).xmlData
  }

  public static func build(root: URL, homes: [Tool: URL], tool: Tool, mirror: String, proxy: String)
    async throws -> String
  {
    try await build(
      root: root, homes: homes, tool: tool, mirror: mirror, proxy: proxy, timeout: .seconds(600))
  }

  static func build(
    root: URL, homes: [Tool: URL], tool: Tool, mirror: String, proxy: String,
    timeout: Duration
  ) async throws -> String {
    guard tool == .maven || tool == .gradle else { throw Failure("仅支持 Maven 和 Gradle 测试。") }
    guard let jdk = homes[.java] else { throw Failure("请先选择 JDK。") }
    let wrapper = root.appendingPathComponent(tool.command + "w")
    let useWrapper = FileManager.default.fileExists(atPath: wrapper.path)
    var selected = homes
    let program: URL
    if useWrapper {
      guard (try? wrapper.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
        FileManager.default.isReadableFile(atPath: wrapper.path)
      else { throw Failure("无法读取 \(wrapper.lastPathComponent)，请检查项目 Wrapper。") }
      selected.removeValue(forKey: tool)
      program = wrapper
    } else if let home = homes[tool] {
      program = home.appendingPathComponent("bin/\(tool.command)")
    } else {
      throw Failure("项目缺少 \(wrapper.lastPathComponent)，请选择本地 \(tool.title)。")
    }

    var env = try variables(root: root, homes: selected)
    let inherited = ProcessInfo.processInfo.environment
    for name in [
      "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_CTYPE", "GRADLE_USER_HOME", "SSH_AUTH_SOCK",
    ] {
      env[name] = inherited[name]
    }
    let mirror = try endpoint(mirror)
    let proxy = try endpoint(proxy, proxy: true)
    let dir = try workspace()
    defer { try? FileManager.default.removeItem(at: dir) }
    var args =
      tool == .gradle
      ? ["--no-daemon", "--console=plain", "-Dorg.gradle.java.home=\(jdk.path)"] : ["-B"]
    if let host = proxy?.host, let port = proxy?.port {
      env["JAVA_TOOL_OPTIONS"] =
        "-Dhttp.proxyHost=\(host) -Dhttp.proxyPort=\(port) -Dhttps.proxyHost=\(host) -Dhttps.proxyPort=\(port)"
    }
    if tool == .maven, mirror != nil || proxy != nil {
      let settings = dir.appendingPathComponent("settings.xml")
      try mavenSettings(mirror: mirror, proxy: proxy).write(to: settings)
      args += ["-s", settings.path]
    } else if let url = mirror?.string {
      let script = dir.appendingPathComponent("mirror.gradle")
      try gradleInit.write(to: script, atomically: true, encoding: .utf8)
      env["DEVHARBOR_MIRROR"] = url
      args += ["--init-script", script.path]
    }
    let process = Process()
    process.environment = env
    process.currentDirectoryURL = root
    if useWrapper && !FileManager.default.isExecutableFile(atPath: program.path) {
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      args.insert(program.path, at: 0)
    } else {
      process.executableURL = program
    }
    process.arguments = args + ["test"]
    process.standardInput = FileHandle.nullDevice
    let log = dir.appendingPathComponent("build.log")
    try Data().write(to: log)
    let handle = try FileHandle(forUpdating: log)
    defer { try? handle.close() }
    process.standardOutput = handle
    process.standardError = handle
    try Task.checkCancellation()
    try process.run()
    let deadline = ContinuousClock.now + timeout
    while process.isRunning {
      if Task.isCancelled || ContinuousClock.now >= deadline {
        let pid = process.processIdentifier
        let target = getpgid(pid) == pid ? -pid : pid
        if process.isRunning { kill(target, SIGTERM) }
        try? await Task.sleep(for: .milliseconds(300))
        if process.isRunning || target < 0 { kill(target, SIGKILL) }
        try Task.checkCancellation()
        throw Failure("\(tool.title) 测试超时，已请求停止。\n\(summary(handle))")
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    let output = summary(handle)
    guard process.terminationStatus == 0 else {
      throw Failure(
        "\(program.lastPathComponent) test 失败，退出码 \(process.terminationStatus)。\n\(output)")
    }
    return "\(program.lastPathComponent) test 执行成功。\n\(output)"
  }

  private static func summary(_ log: FileHandle) -> String {
    guard let end = try? log.seekToEnd() else { return "" }
    try? log.seek(toOffset: end > 65536 ? end - 65536 : 0)
    guard let data = try? log.read(upToCount: 65536) else { return "" }
    let text = String(decoding: data, as: UTF8.self)
      .replacingOccurrences(of: #"\x1B\[[0-9;]*m"#, with: "", options: .regularExpression)
      .replacingOccurrences(
        of: #"(https?://)[^/\s@]+@"#, with: "$1***@", options: .regularExpression)
    return String(
      text.split(whereSeparator: \.isNewline).suffix(32).joined(separator: "\n").suffix(4000))
  }
}
