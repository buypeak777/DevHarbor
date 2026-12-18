import Foundation

public struct Engine: Sendable {
  public struct Event: Decodable, Sendable {
    public let event: String
    public let message: String?
    public let versions: [String]?
    public let home: String?
    public let version: String?
    public let vendor: String?
    public let token: String?
  }

  struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
  }

  let executable: URL
  let arguments: [String]
  public init() {
    #if DEBUG
      if let path = ProcessInfo.processInfo.environment["DEVHARBOR_CORE"], path.hasPrefix("/") {
        executable = URL(fileURLWithPath: path)
        arguments = []
        return
      }
      let source = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("engine/main.py")
      executable = URL(fileURLWithPath: "/usr/bin/env")
      arguments = ["python3", "-B", source.path]
    #else
      executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/harbor-core")
      arguments = []
    #endif
  }

  init(executable: URL, arguments: [String]) {
    self.executable = executable
    self.arguments = arguments
  }

  public func send(
    _ request: [String: String],
    progress: @escaping @MainActor @Sendable (String) -> Void = { _ in }
  ) async throws -> Event {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let line = try JSONEncoder().encode(request) + Data([10])
    guard FileManager.default.isExecutableFile(atPath: executable.path) else {
      throw Failure("找不到 DevHarbor 核心引擎，请检查应用是否完整。")
    }
    try process.run()
    defer {
      if process.isRunning { process.terminate() }
      process.waitUntilExit()
    }
    try input.fileHandleForWriting.write(contentsOf: line)
    try input.fileHandleForWriting.close()
    var final: Event?
    for try await text in output.fileHandleForReading.bytes.lines {
      guard final == nil, let event = try? JSONDecoder().decode(Event.self, from: Data(text.utf8))
      else {
        throw Failure("核心引擎返回了无法识别的数据。")
      }
      switch event.event {
      case "progress":
        if let message = event.message { await progress(message) }
      case "result", "error": final = event
      default: throw Failure("核心引擎返回未知状态。")
      }
    }
    process.waitUntilExit()
    guard let final else { throw Failure("核心引擎未返回结果，请检查版本或网络连接。") }
    guard final.event == "result", process.terminationStatus == 0 else {
      throw Failure(final.message ?? "核心引擎执行失败。")
    }
    return final
  }
}
