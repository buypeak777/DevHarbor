import Foundation
import Testing

@testable import HarborKit

@Test func matchingVersions() {
  #expect(Catalog.matches("17.0.12", "17"))
  #expect(!Catalog.matches("8.10", "8.1"))
  #expect(Catalog.runtimeRange("7.6.4") == 8...19)
  #expect(Catalog.runtimeRange("8.5")?.contains(21) == true)
  #expect(Catalog.runtimeRange("9.0")?.lowerBound == 17)
}
@Test func portableRecipe() throws {
  let v: [Tool: String] = [.java: "17", .maven: "3.9.11"]
  #expect(try Recipe.decode(Recipe.encode(v)) == v)
  #expect(throws: Error.self) { try Recipe.encode([.node: "path/to/node"]) }
  #expect(throws: Error.self) {
    try Recipe.decode(Data(#"{"schema":1,"tools":{"java":"17"},"proxy":"x"}"#.utf8))
  }
}
@Test func jreDoesNotPass() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? fm.removeItem(at: root) }
  try fm.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
  let exe = root.appendingPathComponent("bin/java")
  try Data().write(to: exe)
  try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
  #expect(Catalog.item(.java, root) == nil)
  try fm.copyItem(at: exe, to: root.appendingPathComponent("bin/javac"))
  try Data("JAVA_VERSION=\"1.8.0_402\"".utf8).write(to: root.appendingPathComponent("release"))
  #expect(Catalog.item(.java, root)?.version == "8.0.402")
}
