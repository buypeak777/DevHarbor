import Foundation
import Testing

@testable import HarborKit

final class SessionTests {
  private let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("Harbor test '\(UUID()) $(false)")
  private var jdk: URL { root.appendingPathComponent("My JDK") }

  private func fixture(_ relative: String, _ contents: String, executable: Bool = false) throws {
    let file = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try contents.write(to: file, atomically: true, encoding: .utf8)
    if executable {
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    }
  }

  init() throws {
    try fixture("My JDK/bin/java", "#!/bin/sh\necho fixture-java\n", executable: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: root)
  }

  @Test func testTerminalQuotesPathsWithoutOpeningWindow() throws {
    try fixture("shared/bin/mvn", "#!/bin/sh\necho maven\n", executable: true)
    try fixture("shared/bin/node", "#!/bin/sh\necho wrong\n", executable: true)
    try fixture("selected/bin/node", "#!/bin/sh\necho selected\n", executable: true)
    let script = try ProjectSession.terminalScript(
      root: root,
      homes: [
        .java: jdk, .maven: root.appendingPathComponent("shared"),
        .node: root.appendingPathComponent("selected"),
      ])
    try fixture("run.command", script, executable: true)
    let shell = Process()
    shell.executableURL = root.appendingPathComponent("run.command")
    shell.environment = ["JAVA_HOME": "/wrong", "JAVA_TOOL_OPTIONS": "wrong", "PATH": "/bin"]
    let stdin = Pipe()
    shell.standardInput = stdin
    shell.standardError = FileHandle.nullDevice
    try shell.run()
    let probe = """
      [[ "$JAVA_HOME" == "$PWD/My JDK" && "$(java)" == fixture-java ]] || exit 1
      [[ -z "$JAVA_TOOL_OPTIONS" && "$MAVEN_SKIP_RC" == true ]] || exit 2
      [[ "$(node)" == selected && "$(mvn)" == maven ]] || exit 3
      exit 0

      """
    try stdin.fileHandleForWriting.write(contentsOf: Data(probe.utf8))
    try stdin.fileHandleForWriting.close()
    shell.waitUntilExit()
    #expect(shell.terminationStatus == 0)
    #expect(
      !FileManager.default.fileExists(atPath: root.appendingPathComponent("run.command").path))
  }

  @Test func testConflictingPrefixesAreRejected() throws {
    for dir in ["one", "two"] {
      for tool in ["mvn", "gradle"] {
        try fixture("\(dir)/bin/\(tool)", "#!/bin/sh\nexit 0\n", executable: true)
      }
    }
    #expect(throws: (any Error).self) {
      try ProjectSession.terminalScript(
        root: root,
        homes: [
          .maven: root.appendingPathComponent("one"), .gradle: root.appendingPathComponent("two"),
        ])
    }
  }

  @Test func testMavenWrapperOverridesLocalToolAndUsesTemporarySettings() async throws {
    try fixture(
      "mvnw",
      """
      #!/bin/sh
      set -eu
      [ "$1" = -B ] && [ "$2" = -s ] && [ "$4" = test ] || exit 3
      grep -Fq 'https://repo.example.org/a&amp;b' "$3"
      grep -Fq '<port>1080</port>' "$3"
      echo "$3" > settings-path
      java
      """)
    let result = try await ProjectSession.build(
      root: root, homes: [.java: jdk, .maven: root], tool: .maven,
      mirror: "https://repo.example.org/a&b", proxy: "http://localhost:1080")
    #expect(result.contains("fixture-java"))
    let path = try String(contentsOf: root.appendingPathComponent("settings-path"), encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(!FileManager.default.fileExists(atPath: path))
  }

  @Test func testGradleLocalFallbackAndScopedArguments() async throws {
    try fixture(
      "bin/gradle",
      """
      #!/bin/sh
      set -eu
      [ "$3" = "-Dorg.gradle.java.home=$JAVA_HOME" ]
      [ "$4" = --init-script ] && [ -s "$5" ] && [ "$6" = test ] || exit 4
      [ "$DEVHARBOR_MIRROR" = https://repo.example.org/ ]
      echo "$JAVA_TOOL_OPTIONS"
      """, executable: true)
    let result = try await ProjectSession.build(
      root: root, homes: [.java: jdk, .gradle: root], tool: .gradle,
      mirror: "https://repo.example.org/", proxy: "http://localhost:1080")
    #expect(result.contains("-Dhttps.proxyHost=localhost -Dhttps.proxyPort=1080"))
  }

  @Test func testWrapperFailureReportedOnceWithBoundedDiagnostics() async throws {
    try fixture(
      "gradlew",
      """
      #!/bin/sh
      /usr/bin/yes output | /usr/bin/head -n 20000
      echo 'failed https://example:private@repo.example.org' >&2
      exit 13
      """, executable: true)
    do {
      _ = try await ProjectSession.build(
        root: root, homes: [.java: jdk], tool: .gradle, mirror: "", proxy: "")
      Issue.record("Expected failure")
    } catch {
      #expect(error.localizedDescription.contains("13"))
      #expect(error.localizedDescription.contains("failed"))
      #expect(!error.localizedDescription.contains("private"))
      #expect(error.localizedDescription.count < 4100)
    }
  }

  @Test func testRejectInvalidNetworkOptionsBeforeLaunch() async throws {
    try fixture("gradlew", "#!/bin/sh\ntouch started\n")
    for (mirror, proxy) in [
      ("file:///tmp", ""), ("", "http://host:65536"), ("", "http://user@host:8080"),
    ] {
      do {
        _ = try await ProjectSession.build(
          root: root, homes: [.java: jdk], tool: .gradle, mirror: mirror, proxy: proxy)
        Issue.record("Expected invalid configuration")
      } catch {
        #expect(
          !FileManager.default.fileExists(atPath: root.appendingPathComponent("started").path))
      }
    }
  }

  @Test func testTimeoutStopsBuild() async throws {
    try fixture(
      "gradlew",
      """
      #!/bin/sh
      trap '' TERM
      /bin/sleep 8 &
      echo "$!" > child.pid
      wait
      """)
    do {
      _ = try await ProjectSession.build(
        root: root, homes: [.java: jdk], tool: .gradle,
        mirror: "", proxy: "", timeout: .milliseconds(500))
      Issue.record("Expected timeout")
    } catch {
      #expect(error.localizedDescription.contains("超时"))
    }
    let raw = try String(contentsOf: root.appendingPathComponent("child.pid"), encoding: .utf8)
    let pid = try #require(Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)))
    for _ in 0..<20 {
      if kill(pid, 0) != 0 { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
  }
}
