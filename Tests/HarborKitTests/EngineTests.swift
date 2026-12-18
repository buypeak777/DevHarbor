import Foundation
import Testing

@testable import DevHarbor
@testable import HarborKit

struct EngineTests {
  @Test func javaVendorsFromReleaseAndMetadata() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bin = base.appendingPathComponent("bin")
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    for exe in ["java", "javac"] {
      let path = bin.appendingPathComponent(exe)
      try Data().write(to: path)
      try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
    }
    let marker = Data(#"{"tool":"java","version":"25.0.1","vendor":"oracle"}"#.utf8)
    try marker.write(to: base.appendingPathComponent(".devharbor.json"))
    for (actual, expected) in [
      ("Eclipse Adoptium", "temurin"), ("Azul Systems, Inc.", "zulu"),
      ("Oracle Corporation", "unknown"), ("", "unknown"), ("other", "unknown"),
    ] {
      let release = "JAVA_VERSION=\"25.0.1\"\nIMPLEMENTOR=\"\(actual)\""
      try Data(release.utf8).write(to: base.appendingPathComponent("release"))
      #expect(Catalog.item(.java, base)?.vendor == expected)
    }
    let release = "JAVA_VERSION=\"25.0.1\"\nIMPLEMENTOR=\"Oracle Corporation\"\n"
    for (name, expected) in [
      ("OpenJDK", "openjdk"), ("Java(TM) SE", "oracle"), ("Oracle JDK", "oracle"),
    ] {
      try Data((release + "JAVA_RUNTIME_NAME=\"\(name)\"").utf8).write(
        to: base.appendingPathComponent("release"))
      #expect(Catalog.item(.java, base)?.vendor == expected)
    }
    try Data(release.utf8).write(to: base.appendingPathComponent("release"))
    let legal = base.appendingPathComponent("legal/java.base")
    try fm.createDirectory(at: legal, withIntermediateDirectories: true)
    for (name, expected) in [
      ("GNU General Public License", "openjdk"), ("Oracle No-Fee Terms", "oracle"),
      ("Oracle Technology Network License", "oracle"), ("Oracle Binary Code License", "oracle"),
    ] {
      try Data(name.utf8).write(to: legal.appendingPathComponent("LICENSE"))
      #expect(Catalog.item(.java, base)?.vendor == expected)
    }
  }

  @Test func verifiedManagedVendorHasPriority() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let home = base.appendingPathComponent("java/25.0.1-oracle")
    let bin = home.appendingPathComponent("bin")
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    for exe in ["java", "javac"] {
      let file = bin.appendingPathComponent(exe)
      try Data().write(to: file)
      try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    try Data("JAVA_VERSION=\"25.0.1\"\nIMPLEMENTOR=\"Oracle Corporation\"".utf8).write(
      to: home.appendingPathComponent("release"))
    let marker = home.appendingPathComponent(".devharbor.json")
    for (version, expected) in [("25.0.2", "unknown"), ("25.0.1", "oracle")] {
      try Data("{\"tool\":\"java\",\"version\":\"\(version)\",\"vendor\":\"oracle\"}".utf8).write(
        to: marker)
      #expect(Catalog.item(.java, home, base: base)?.vendor == expected)
    }
    #expect(Catalog.item(.java, home)?.vendor == "unknown")
  }
  @Test func pythonRecycleRoundTrip() async throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .resolvingSymlinksInPath()
    let java = base.appendingPathComponent("java/17.0.21.1-temurin")
    try fm.createDirectory(at: java, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    let marker = Data(#"{"tool":"java","version":"17.0.21.1","vendor":"temurin"}"#.utf8)
    let tool = LocalTool(tool: .java, version: "17.0.21.1", home: java)
    let core = Engine()
    let removal = ["action": "remove", "base": base.path, "home": java.path, "tool": "java"]
    #expect(!tool.managed(in: base))
    await #expect(throws: (any Error).self) { try await core.send(removal) }
    try marker.write(to: java.appendingPathComponent(".devharbor.json"))
    #expect(tool.managed(in: base))
    let removed = try await core.send(removal)
    let token = try #require(removed.token)
    #expect(!fm.fileExists(atPath: java.path))
    let recycled = base.appendingPathComponent(".recycle/\(token)/.devharbor.json")
    #expect(try Data(contentsOf: recycled) == marker)
    let restored = try await core.send(["action": "restore", "token": token, "base": base.path])
    #expect(restored.home == java.path && tool.managed(in: base))
    #expect(try Data(contentsOf: java.appendingPathComponent(".devharbor.json")) == marker)
  }

  @MainActor @Test func readsProgressBeforeTerminalResult() async throws {
    let script = """
      read -r request
      echo '{"event":"progress","message":"50%"}'
      echo '{"event":"result","versions":["17.0.1","17.0.2"]}'
      """
    let core = Engine(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script])
    var seen: [String] = []
    let response = try await core.send(["action": "list"]) { seen.append($0) }
    #expect(seen == ["50%"])
    #expect(response.versions == ["17.0.1", "17.0.2"])
  }

  @Test func rejectsIncompleteOrAmbiguousMessages() async {
    for output in [
      "oops", #"{"event":"progress"}"#, "{\"event\":\"result\"}\n{\"event\":\"result\"}",
    ] {
      let core = Engine(
        executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "read -r request\necho '\(output)'"])
      await #expect(throws: (any Error).self) { try await core.send(["action": "ping"]) }
    }
  }
}
