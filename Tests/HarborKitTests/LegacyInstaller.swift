import CryptoKit
import Darwin
import Foundation
import HarborKit

// v1.0 archive compatibility fixtures, excluded from the application.
enum LegacyInstaller {
  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }

  private static let files = FileManager.default

  public static func install(
    _ tool: Tool, version: String, base: URL, log: @escaping @Sendable (String) -> Void
  ) async throws -> URL {
    try validate(tool, version: version)
    try Task.checkCancellation()
    guard base.isFileURL, base.path.hasPrefix("/"), base.path != "/", !base.path.utf8.contains(0)
    else {
      throw Failure("请选择本机安装目录")
    }
    let name = "\(tool.rawValue)-\(version)"
    let parent = base.appendingPathComponent(tool.rawValue)
    let target = parent.appendingPathComponent(version)
    let cacheRoot = base.appendingPathComponent(".cache")
    let cache = cacheRoot.appendingPathComponent(name)
    for folder in [base, parent, cacheRoot] {
      if !files.fileExists(atPath: folder.path), !isType(folder, .typeSymbolicLink) {
        try files.createDirectory(
          at: folder, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
      }
      guard isType(folder, .typeDirectory) else {
        throw Failure("安装目录不能是符号链接：\(folder.path)")
      }
    }
    guard !files.fileExists(atPath: target.path), !isType(target, .typeSymbolicLink) else {
      throw Failure("目标已存在，已取消安装以防止覆盖：\(target.path)")
    }
    let work = base.appendingPathComponent(".install-\(UUID().uuidString)")
    try files.createDirectory(
      at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: work) }
    let package = work.appendingPathComponent("package")
    let archive = package.appendingPathComponent("archive")
    let digest = package.appendingPathComponent("digest")
    let cached = files.fileExists(atPath: cache.path) || isType(cache, .typeSymbolicLink)
    if cached {
      log("正在校验本地缓存 \(name)")
      guard isType(cache, .typeDirectory),
        isType(cache.appendingPathComponent("archive"), .typeRegular),
        isType(cache.appendingPathComponent("digest"), .typeRegular)
      else {
        throw Failure("缓存不完整，请移走该目录后重试：\(cache.path)")
      }
      try files.createDirectory(at: package, withIntermediateDirectories: false)
      for item in [archive, digest] {
        try files.copyItem(at: cache.appendingPathComponent(item.lastPathComponent), to: item)
      }
    } else {
      log("正在查询 \(name) 官方发行包")
      let release = try await resolve(tool, version: version)
      log("正在下载 \(release.url.lastPathComponent)")
      let (temporary, response) = try await URLSession.shared.download(from: release.url)
      defer { try? files.removeItem(at: temporary) }
      try check(response)
      try files.createDirectory(at: package, withIntermediateDirectories: false)
      try files.moveItem(at: temporary, to: archive)
      try release.digest.write(to: digest, atomically: true, encoding: .utf8)
    }
    try Task.checkCancellation()
    let digestSize = try digest.resourceValues(forKeys: [.fileSizeKey]).fileSize
    guard digestSize == (tool == .maven ? 128 : 64) else {
      throw Failure("缓存校验值长度无效，请移走该目录后重试：\(cache.path)")
    }
    let expected = try String(contentsOf: digest, encoding: .utf8)
    let actual =
      try tool == .maven ? hash(archive, using: SHA512()) : hash(archive, using: SHA256())
    guard expected.lowercased() == actual else {
      throw Failure(cached ? "缓存校验失败，请移走该目录后重试：\(cache.path)" : "下载文件校验失败，已取消安装")
    }
    log("\(tool == .maven ? "SHA-512" : "SHA-256") 校验通过，正在解压 \(name)")
    let home = try unpack(archive, in: work, tool: tool)
    try Task.checkCancellation()
    if !cached {
      do {
        try publish(package, to: cache)
      } catch {
        log("未能保存离线缓存：\(error.localizedDescription)")
      }
    }
    try publish(home, to: target)
    log("安装完成：\(target.path)")
    return target
  }

  public static func validate(_ tool: Tool, version: String) throws {
    let counts: [Int]
    let example: String
    switch tool {
    case .java:
      counts = [1]
      example = "21"
    case .maven:
      counts = [3]
      example = "3.9.11"
    case .gradle:
      counts = [2, 3]
      example = "8.8 或 8.14.3"
    case .node:
      counts = [1, 3]
      example = "22 或 22.11.0"
    }
    let parts = version.split(separator: ".", omittingEmptySubsequences: false)
    guard version.utf8.count <= 32, counts.contains(parts.count), parts.first != "0",
      parts.allSatisfy({ part in
        !part.isEmpty && (part == "0" || part.first != "0")
          && part.utf8.allSatisfy { (48...57).contains($0) }
      })
    else {
      throw Failure("\(tool.title) 版本格式无效，请输入 \(example) 这样的版本号")
    }
  }

  private static func isType(_ path: URL, _ type: FileAttributeType) -> Bool {
    let attributes = try? files.attributesOfItem(atPath: path.path)
    return attributes?[.type] as? FileAttributeType == type
  }

  // Pin the destination directory after downloads and avoid replacing another install.
  private static func publish(_ source: URL, to target: URL) throws {
    let directory = open(
      target.deletingLastPathComponent().path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard directory >= 0 else {
      throw Failure("无法安全打开目标目录：\(target.deletingLastPathComponent().path)")
    }
    defer { close(directory) }
    guard
      renameatx_np(AT_FDCWD, source.path, directory, target.lastPathComponent, UInt32(RENAME_EXCL))
        == 0
    else {
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: target.path])
    }
  }

  private static func hash<H: HashFunction>(_ url: URL, using algorithm: H) throws -> String {
    var hasher = algorithm
    let input = try FileHandle(forReadingFrom: url)
    defer { try? input.close() }
    while let data = try input.read(upToCount: 1 << 20), !data.isEmpty {
      try Task.checkCancellation()
      hasher.update(data: data)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private static func unpack(_ archive: URL, in work: URL, tool: Tool) throws -> URL {
    let output = work.appendingPathComponent("unpacked")
    try files.createDirectory(at: output, withIntermediateDirectories: false)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    process.arguments = ["-xf", archive.path, "-C", output.path, "--no-same-owner"]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw Failure("安装包解压失败") }
    let entries = try files.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
    guard entries.count == 1, let root = entries.first, isType(root, .typeDirectory) else {
      throw Failure("安装包目录结构异常")
    }
    let contents = root.appendingPathComponent("Contents")
    let home = tool == .java ? contents.appendingPathComponent("Home") : root
    let executable = home.appendingPathComponent("bin/\(tool.command)")
    guard tool != .java || isType(contents, .typeDirectory),
      isType(home, .typeDirectory), isType(home.appendingPathComponent("bin"), .typeDirectory),
      isType(executable, .typeRegular), files.isExecutableFile(atPath: executable.path)
    else {
      throw Failure("未找到有效的可执行文件：\(executable.lastPathComponent)")
    }
    return home
  }
}

extension LegacyInstaller {
  struct Release {
    let url: URL
    let digest: String

    init(_ path: String, digest: String, size: Int = 64) throws {
      guard let link = URL(string: path), link.scheme == "https",
        digest.count == size, digest.allSatisfy(\.isHexDigit)
      else {
        throw Failure("官方发行包地址或校验值无效")
      }
      self.url = link
      self.digest = digest
    }
  }

  private static func check(_ response: URLResponse) throws {
    guard let http = response as? HTTPURLResponse, http.url?.scheme == "https" else {
      throw Failure("下载来源需使用 HTTPS")
    }
    guard http.statusCode == 200 else {
      throw Failure("下载失败，\(http.url?.host ?? "发行站点") 返回 HTTP \(http.statusCode)")
    }
  }

  private static func metadata(_ path: String) async throws -> Data {
    guard let url = URL(string: path) else { throw Failure("版本查询地址无效") }
    let (data, response) = try await URLSession.shared.data(from: url)
    try check(response)
    return data
  }

  private static func resolve(_ tool: Tool, version: String) async throws -> Release {
    let path: String
    switch tool {
    case .java:
      let api = "https://api.adoptium.net/v3/assets/latest/\(version)/hotspot"
      let data = try await metadata(
        api + "?architecture=aarch64&image_type=jdk&os=mac&vendor=eclipse")
      return try temurin(version: version, data: data)
    case .node:
      let directory = version.contains(".") ? "v\(version)" : "latest-v\(version).x"
      let data = try await metadata("https://nodejs.org/dist/\(directory)/SHASUMS256.txt")
      return try node(version: version, manifest: String(decoding: data, as: UTF8.self))
    case .maven:
      path =
        "https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/\(version)/apache-maven-\(version)-bin.tar.gz"
    case .gradle:
      path = "https://downloads.gradle.org/distributions/gradle-\(version)-bin.zip"
    }
    let data = try await metadata(path + (tool == .maven ? ".sha512" : ".sha256"))
    let digest = String(decoding: data, as: UTF8.self).trimmingCharacters(
      in: .whitespacesAndNewlines)
    return try Release(path, digest: digest, size: tool == .maven ? 128 : 64)
  }

  static func temurin(version: String, data: Data) throws -> Release {
    struct Asset: Decodable {
      struct Binary: Decodable {
        struct Package: Decodable {
          let link: String
          let checksum: String
        }
        let package: Package
      }
      let binary: Binary
    }
    let assets = try JSONDecoder().decode([Asset].self, from: data)
    let prefix = "https://github.com/adoptium/temurin\(version)-binaries/releases/download/"
    guard let package = assets.first?.binary.package,
      package.link.hasPrefix(prefix), package.link.hasSuffix(".tar.gz"),
      package.link.contains("-jdk_aarch64_mac_hotspot_")
    else {
      throw Failure("没有找到适用于 Apple Silicon 的 Temurin JDK \(version)")
    }
    return try Release(package.link, digest: package.checksum)
  }

  static func node(version: String, manifest: String) throws -> Release {
    let suffix = "-darwin-arm64.tar.gz"
    for row in manifest.split(whereSeparator: \.isNewline) {
      let fields = row.split(whereSeparator: \.isWhitespace)
      guard fields.count == 2, fields[1].hasPrefix("node-v"), fields[1].hasSuffix(suffix) else {
        continue
      }
      let resolved = String(fields[1].dropFirst(6).dropLast(suffix.count))
      guard resolved.contains("."), (try? validate(.node, version: resolved)) != nil,
        version == resolved || version == resolved.split(separator: ".").first.map(String.init)
      else { continue }
      return try Release(
        "https://nodejs.org/dist/v\(resolved)/\(fields[1])", digest: String(fields[0]))
    }
    throw Failure("没有找到适用于 Apple Silicon 的 Node.js \(version)")
  }
}
