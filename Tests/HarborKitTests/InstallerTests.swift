import CryptoKit
import Foundation
import Testing

@testable import HarborKit

@Suite final class InstallerTests {
  private let files = FileManager.default
  private let base = FileManager.default.temporaryDirectory.appendingPathComponent(
    "InstallerTests-\(UUID())")

  deinit {
    try? files.removeItem(at: base)
  }

  @Test func testVersionsAreSafePathComponents() throws {
    for (tool, version) in [
      (Tool.java, "21"), (.java, "17.0.16"), (.java, "17.0.21.1"), (.maven, "3.9.11"),
      (.gradle, "8.8"),
      (.gradle, "8.14.3"), (.node, "22"), (.node, "22.11.0"),
    ] {
      try Installer.validate(tool, version: version)
    }
    for (tool, version) in [
      (Tool.java, "21.0"), (.java, "../17"), (.node, "22.2"),
      (.maven, "3"), (.gradle, "8.0\n"), (.node, "20/../../22"),
      (.maven, "3.09.11"), (.gradle, "8..1"), (.java, "0"),
      (.node, "２２"), (.node, "v22"), (.java, String(repeating: "1", count: 33)),
    ] {
      #expect(throws: (any Error).self) { try Installer.validate(tool, version: version) }
    }
  }

  @Test func testNodePinsMatchingVersionAndArchitecture() throws {
    let digest = String(repeating: "ab", count: 32)
    let manifest = """
      \(digest)  node-v22.1.3-darwin-x64.tar.gz
      \(digest)  node-v23.0.0-darwin-arm64.tar.gz
      \(digest)  node-v22.1.3-darwin-arm64.tar.gz
      """
    let release = try LegacyInstaller.node(version: "22", manifest: manifest)
    #expect(
      release.url.absoluteString
        == "https://nodejs.org/dist/v22.1.3/node-v22.1.3-darwin-arm64.tar.gz")
    #expect(release.digest == digest)
    #expect(throws: (any Error).self) {
      try LegacyInstaller.node(version: "22.1.4", manifest: manifest)
    }
    #expect(throws: (any Error).self) {
      try LegacyInstaller.node(version: "22", manifest: "abc  node-v22.1.3-darwin-arm64.tar.gz")
    }
  }

  @Test func testTemurinRequiresExpectedOfficialRelease() throws {
    let digest = String(repeating: "fc", count: 32)
    let url =
      "https://github.com/adoptium/temurin21-binaries/releases/download/jdk-21%2B1/OpenJDK21U-jdk_aarch64_mac_hotspot_21_1.tar.gz"
    let json = #"[{"binary":{"package":{"link":"\#(url)","checksum":"\#(digest)"}}}]"#
    let release = try LegacyInstaller.temurin(version: "21", data: Data(json.utf8))
    #expect(release.url.absoluteString == url)
    #expect(throws: (any Error).self) {
      try LegacyInstaller.temurin(version: "17", data: Data(json.utf8))
    }
    let bad = json.replacingOccurrences(of: "github.com", with: "example.org")
    #expect(throws: (any Error).self) {
      try LegacyInstaller.temurin(version: "21", data: Data(bad.utf8))
    }
  }

  private func fixture(_ tool: Tool, _ version: String, executable: Bool = true) throws -> URL {
    let cache = base.appendingPathComponent(".cache/\(tool.rawValue)-\(version)")
    let archive = cache.appendingPathComponent("archive")
    let folder = base.appendingPathComponent("release-\(tool.rawValue)")
    let home = tool == .java ? folder.appendingPathComponent("Contents/Home") : folder
    let bin = home.appendingPathComponent("bin")
    try files.createDirectory(at: bin, withIntermediateDirectories: true)
    try files.createDirectory(at: cache, withIntermediateDirectories: true)
    let command = bin.appendingPathComponent(tool.command)
    try Data("test".utf8).write(to: command)
    try files.setAttributes(
      [.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: command.path)
    let tar = Process()
    tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    tar.arguments = [
      "-cf", archive.path, "--format", tool == .gradle ? "zip" : "pax",
      "-C", base.path, folder.lastPathComponent,
    ]
    try tar.run()
    tar.waitUntilExit()
    #expect(tar.terminationStatus == 0)
    let data = try Data(contentsOf: archive)
    let digest = tool == .maven ? Array(SHA512.hash(data: data)) : Array(SHA256.hash(data: data))
    try digest.map { String(format: "%02x", $0) }.joined()
      .write(to: cache.appendingPathComponent("digest"), atomically: true, encoding: .utf8)
    return archive
  }

  @Test func testOfflineInstallPreservesExecutableAndRefusesOverwrite() async throws {
    for (tool, version) in [(Tool.java, "21"), (.maven, "3.9.11"), (.gradle, "8.8"), (.node, "22")]
    {
      _ = try fixture(tool, version)
      let home = try await LegacyInstaller.install(tool, version: version, base: base) { _ in }
      #expect(home.path == base.appendingPathComponent("\(tool.rawValue)/\(version)").path)
      let file = home.appendingPathComponent("bin/\(tool.command)")
      #expect(files.isExecutableFile(atPath: file.path))
      try Data("keep".utf8).write(to: file)
      do {
        _ = try await LegacyInstaller.install(tool, version: version, base: base) { _ in }
        Issue.record("Existing installation overwritten")
      } catch {
        #expect(error.localizedDescription.contains("目标已存在"))
      }
      #expect(try Data(contentsOf: file) == Data("keep".utf8))
    }
  }

  @Test func testCorruptedCacheDoesNotInstall() async throws {
    let archive = try fixture(.maven, "3.9.11")
    try Data("bad".utf8).write(to: archive)
    do {
      _ = try await LegacyInstaller.install(.maven, version: "3.9.11", base: base) { _ in }
      Issue.record("Corrupted archive accepted")
    } catch {
      #expect(error.localizedDescription.contains("校验失败"))
    }
    #expect(!files.fileExists(atPath: base.appendingPathComponent("maven/3.9.11").path))
    #expect(
      !(try files.contentsOfDirectory(atPath: base.path).contains { $0.hasPrefix(".install-") }))
  }

  @Test func testMissingExecutableModeDoesNotInstall() async throws {
    _ = try fixture(.java, "21", executable: false)
    do {
      _ = try await LegacyInstaller.install(.java, version: "21", base: base) { _ in }
      Issue.record("Non-executable command accepted")
    } catch {
      #expect(error.localizedDescription.contains("可执行文件"))
    }
    #expect(!files.fileExists(atPath: base.appendingPathComponent("java/21").path))
  }

  @Test func testRefusesSymlinkedInstallFolders() async throws {
    let other = base.appendingPathComponent("outside")
    try files.createDirectory(at: other, withIntermediateDirectories: true)
    for path in ["", "node", ".cache"] {
      let root = base.appendingPathComponent("root-\(UUID())")
      if !path.isEmpty {
        try files.createDirectory(at: root, withIntermediateDirectories: false)
      }
      let link = path.isEmpty ? root : root.appendingPathComponent(path)
      try files.createSymbolicLink(at: link, withDestinationURL: other)
      do {
        _ = try await LegacyInstaller.install(.node, version: "22", base: root) { _ in }
        Issue.record("Symbolic link accepted")
      } catch {
        #expect(error.localizedDescription.contains("符号链接"))
      }
      #expect(try files.contentsOfDirectory(atPath: other.path).isEmpty)
    }
  }

  @Test func testRefusesLinkedCachedArchive() async throws {
    let archive = try fixture(.gradle, "8.8")
    let other = base.appendingPathComponent("other.zip")
    try files.moveItem(at: archive, to: other)
    try files.createSymbolicLink(at: archive, withDestinationURL: other)
    do {
      _ = try await LegacyInstaller.install(.gradle, version: "8.8", base: base) { _ in }
      Issue.record("Linked cache archive accepted")
    } catch {
      #expect(error.localizedDescription.contains("缓存不完整"))
    }
    #expect(!files.fileExists(atPath: base.appendingPathComponent("gradle/8.8").path))
    #expect(files.fileExists(atPath: other.path))
  }
}
