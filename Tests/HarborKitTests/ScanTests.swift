import Foundation
import Testing

@testable import HarborKit

final class ScanTests {
  private let directory: URL
  private let manager = FileManager.default
  private let misc =
    #"<project><component name="ProjectRootManager" languageLevel="JDK_17" project-jdk-name="old"/></project>"#
  private let gradle =
    #"<project><component name="GradleSettings"><option name="linkedExternalProjectsSettings"><GradleProjectSettings><option name="gradleJvm" value="old"/></GradleProjectSettings></option></component></project>"#

  init() throws {
    directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  deinit {
    try? manager.removeItem(at: directory)
  }

  private func put(_ path: String, _ text: String) throws {
    let file = directory.appendingPathComponent(path)
    try manager.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: file, atomically: true, encoding: .utf8)
  }

  @Test func testEmptyDirectory() throws {
    let report = try ScannerKit.scan(directory)
    #expect(report.warnings == [])
    #expect(report.versions.isEmpty)
    #expect(!(report.isMaven || report.isGradle))
    #expect(throws: (any Error).self) { try ScannerKit.syncIDE(directory, sdk: "17") }
  }

  @Test func testExplicitVersionsWinAndWrappersAreSeparate() throws {
    try put(".java-version", "17.0.11\n")
    try put(".sdkmanrc", "java=21.0.3-tem\nmaven=3.9.6\n")
    try put(".tool-versions", "gradle 8.6\nnodejs 20.12.2\n")
    try put(".nvmrc", "v22")
    try put("package.json", #"{"engines":{"node":">=18 <24"}}"#)
    try put("gradlew", "")
    try put("mvnw", "")
    try put(
      "gradle/wrapper/gradle-wrapper.properties",
      "distributionUrl=https\\://example.invalid/gradle-8.10.1-bin.zip")
    try put(
      ".mvn/wrapper/maven-wrapper.properties",
      "distributionUrl=https://example.invalid/apache-maven-3.9.9-bin.zip")
    let report = try ScannerKit.scan(directory)
    #expect(report.versions == [.java: "17", .node: "22", .maven: "3.9.6", .gradle: "8.6"])
    #expect(report.wrappers == [.maven: "3.9.9", .gradle: "8.10.1"])
    #expect(report.warnings.contains { $0.contains("优先采用 17") })
    #expect(report.clues.contains { $0.contains(">=18 <24") })
  }

  @Test func testMissingWrapperScriptKeepsLocalSelectionAvailable() throws {
    try put(
      "gradle/wrapper/gradle-wrapper.properties",
      "distributionUrl=https://example.invalid/gradle-8.9-all.zip")
    let report = try ScannerKit.scan(directory)
    #expect(report.wrappers.isEmpty)
    #expect(report.versions[.gradle] == "8.9")
    #expect(report.warnings.contains { $0.contains("gradlew") })
  }

  @Test func testMavenPropertiesAndGradleDSL() throws {
    try put(
      "pom.xml",
      #"<project xmlns="http://maven.apache.org/POM/4.0.0"><properties><jdk>1.8</jdk><maven.compiler.release>${jdk}</maven.compiler.release></properties></project>"#
    )
    #expect(try ScannerKit.scan(directory).versions[.java] == "8")
    try manager.removeItem(at: directory.appendingPathComponent("pom.xml"))
    try put(
      "build.gradle", "// sourceCompatibility = 21\nsourceCompatibility = JavaVersion.VERSION_1_8")
    #expect(try ScannerKit.scan(directory).versions[.java] == "8")
    try put(
      "build.gradle.kts", "java { toolchain { languageVersion.set(JavaLanguageVersion.of(21)) } }")
    #expect(try ScannerKit.scan(directory).versions[.java] == "21")
  }

  @Test func testDynamicBuildValuesAndSensitiveSpringProperties() throws {
    try put("build.gradle", "sourceCompatibility = providers.gradleProperty('jdk')")
    try put(
      "src/main/resources/application-dev.yaml",
      """
      spring:
        datasource:
          url: jdbc:mysql://private.invalid/demo
        data:
          redis:
            password: sensitive-placeholder
        cloud:
          nacos:
            enabled: true
      """)
    try put("src/main/resources/bootstrap.properties", "spring.rabbitmq.port=5672")
    let report = try ScannerKit.scan(directory)
    #expect(report.versions[.java] == nil)
    #expect(report.warnings.contains { $0.contains("动态") })
    #expect(Set(report.services) == ["MySQL", "Redis", "Nacos", "RabbitMQ"])
    #expect(
      !(report.clues.contains {
        $0.contains("sensitive-placeholder") || $0.contains("private.invalid")
      }))
  }

  @Test func testSpringSubmodulesAreShallowAndIgnoreGeneratedOrLinkedFiles() throws {
    try put(
      "web/src/main/resources/application-dev.yml", "spring.redis.password: sensitive-placeholder")
    try put(
      "jobs/src/main/resources/config/bootstrap.properties",
      "spring.cloud.nacos.server-addr=private.invalid")
    for folder in ["build", "target", "out", "node_modules", ".private", "group/deep"] {
      try put(
        "\(folder)/src/main/resources/application.yaml", "spring.rabbitmq.host: private.invalid")
    }
    try manager.createSymbolicLink(
      at: directory.appendingPathComponent("linked"),
      withDestinationURL: directory.appendingPathComponent(".private"))
    try manager.createSymbolicLink(
      at: directory.appendingPathComponent("web/src/main/resources/application.yml"),
      withDestinationURL: directory.appendingPathComponent(
        "target/src/main/resources/application.yaml"))
    let report = try ScannerKit.scan(directory)
    #expect(Set(report.services) == ["Redis", "Nacos"])
    #expect(report.clues.contains("web/src/main/resources/application-dev.yml · Redis"))
    #expect(
      !(report.clues + report.warnings).contains {
        $0.contains("sensitive-placeholder") || $0.contains("private.invalid")
      })
  }

  @Test func testSpringConfigLimitIsSharedByModules() throws {
    for index in 0..<32 {
      try put("api/src/main/resources/application-\(index).yaml", "spring.redis.port: 6379")
    }
    try put("web/src/main/resources/application.properties", "spring.rabbitmq.port=5672")
    let report = try ScannerKit.scan(directory)
    #expect(report.services == ["Redis"])
    #expect(report.warnings.contains { $0.contains("32 份 Spring 配置") })
  }

  @Test func testUnsafeAndOversizedInputsDoNotBlockOthers() throws {
    try put(".java-version", String(repeating: "1", count: 1_048_577))
    try put("pom.xml", #"<!DOCTYPE project SYSTEM "file:///invalid"><project/>"#)
    try put(".nvmrc", "20")
    let report = try ScannerKit.scan(directory)
    #expect(report.versions[.java] == nil)
    #expect(report.versions[.node] == "20")
    #expect(report.warnings.count == 2)
  }

  @Test func testIDESyncBacksUpBothOriginalsAndIsIdempotent() throws {
    try put(".idea/misc.xml", misc)
    try put(".idea/gradle.xml", gradle)
    let name = "JDK 21 & vendor"
    try ScannerKit.syncIDE(directory, sdk: name)
    let report = try ScannerKit.scan(directory)
    #expect(report.sdk == name)
    #expect(report.jvm == name)
    try ScannerKit.syncIDE(directory, sdk: name)
    let folder = directory.appendingPathComponent(".idea")
    let copies = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "bak" }
    #expect(copies.count == 2)
    #expect(Set(try copies.map { try String(contentsOf: $0, encoding: .utf8) }) == [misc, gradle])
    let edited = try String(contentsOf: folder.appendingPathComponent("misc.xml"), encoding: .utf8)
    #expect(edited.contains("JDK_17"))
  }

  @Test func testMalformedOrAmbiguousGradleLeavesMiscUntouched() throws {
    try put(".idea/misc.xml", misc)
    for invalid in [
      "<project>",
      gradle.replacingOccurrences(
        of: "<GradleProjectSettings>",
        with: "<GradleProjectSettings/><GradleProjectSettings>"),
    ] {
      try put(".idea/gradle.xml", invalid)
      #expect(throws: (any Error).self) { try ScannerKit.syncIDE(directory, sdk: "17") }
      let file = directory.appendingPathComponent(".idea/misc.xml")
      #expect(try String(contentsOf: file, encoding: .utf8) == misc)
    }
  }

  @Test func testIDEFolderSymlinkRejected() throws {
    try put("other/misc.xml", misc)
    try manager.createSymbolicLink(
      at: directory.appendingPathComponent(".idea"),
      withDestinationURL: directory.appendingPathComponent("other"))
    #expect(try ScannerKit.scan(directory).sdk == nil)
    #expect(throws: (any Error).self) { try ScannerKit.syncIDE(directory, sdk: "21") }
    let other = directory.appendingPathComponent("other/misc.xml")
    #expect(try String(contentsOf: other, encoding: .utf8) == misc)
  }
}
