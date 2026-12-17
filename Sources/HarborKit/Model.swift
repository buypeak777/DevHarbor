import Foundation

public enum Tool: String, CaseIterable, Codable, Sendable {
  case java, maven, gradle, node
  public var title: String {
    switch self {
    case .java: "Java JDK"
    case .maven: "Maven"
    case .gradle: "Gradle"
    case .node: "Node.js"
    }
  }
  public var command: String { self == .maven ? "mvn" : rawValue }
}
public struct ProjectReport: Sendable {
  public var versions: [Tool: String] = [:]
  public var wrappers: [Tool: String] = [:]
  public var clues: [String] = []
  public var warnings: [String] = []
  public var services: [String] = []
  public var sdk: String?
  public var jvm: String?
  public var isGradle = false
  public var isMaven = false
  public init() {}
}
