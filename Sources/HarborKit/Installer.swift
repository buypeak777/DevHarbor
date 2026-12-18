import Foundation

public enum Installer {
  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
  }
  public static func validate(_ tool: Tool, version: String) throws {
    let counts: [Int]
    let example: String
    switch tool {
    case .java:
      counts = [1, 3, 4]
      example = "21 或 17.0.16"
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
}
