import Foundation

struct LXSourceScript: Identifiable, Codable, Hashable, Sendable {
  let id: UUID
  var name: String
  var description: String
  var version: String
  var author: String
  var homepage: String
  var rawScript: String
  var sourceURL: String?
  let importedAt: Date

  init(
    id: UUID = UUID(),
    name: String,
    description: String = "",
    version: String = "1.0.0",
    author: String = "Unknown",
    homepage: String = "",
    rawScript: String,
    sourceURL: String? = nil,
    importedAt: Date = Date()
  ) {
    self.id = id
    self.name = name
    self.description = description
    self.version = version
    self.author = author
    self.homepage = homepage
    self.rawScript = rawScript
    self.sourceURL = sourceURL
    self.importedAt = importedAt
  }

  /// Parse `@name`, `@description`, `@version`, `@author`, `@homepage` from script header comments.
  static func parseMetadata(from rawScript: String, fallbackName: String = "未命名落雪音源") -> (
    name: String, description: String, version: String, author: String, homepage: String
  ) {
    func extract(_ tag: String) -> String? {
      let pattern = "@\(tag)\\s+(.+)"
      guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
      let range = NSRange(rawScript.startIndex..., in: rawScript)
      guard let match = regex.firstMatch(in: rawScript, options: [], range: range),
            match.numberOfRanges > 1,
            let r = Range(match.range(at: 1), in: rawScript) else {
        return nil
      }
      let value = String(rawScript[r]).trimmingCharacters(in: .whitespacesAndNewlines)
      return value.isEmpty ? nil : value
    }

    return (
      name: extract("name") ?? fallbackName,
      description: extract("description") ?? "",
      version: extract("version") ?? "1.0.0",
      author: extract("author") ?? "Custom",
      homepage: extract("homepage") ?? ""
    )
  }
}

enum LXSourceStatus: Equatable, Sendable {
  case idle
  case initializing
  case ready(supportedSources: [String: [String]])
  case failed(String)

  var isReady: Bool {
    if case .ready = self { return true }
    return false
  }

  var supportedPlatforms: [String] {
    if case .ready(let map) = self {
      return Array(map.keys).sorted()
    }
    return []
  }

  var summaryText: String {
    switch self {
    case .idle: return "未加载音源"
    case .initializing: return "正在初始化沙箱..."
    case .ready(let map):
      let keys = map.keys.sorted().map { $0.uppercased() }.joined(separator: " / ")
      return keys.isEmpty ? "已就绪" : "运行正常 · \(keys)"
    case .failed(let msg): return "初始化失败: \(msg)"
    }
  }
}

struct LXLogEntry: Identifiable, Sendable {
  enum Level: String, Sendable {
    case info = "INFO"
    case success = "OK"
    case warn = "WARN"
    case error = "ERR"
  }

  let id = UUID()
  let timestamp: Date
  let formattedTime: String
  let level: Level
  let message: String

  private static let formatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    return f
  }()

  init(timestamp: Date = Date(), level: Level, message: String) {
    self.timestamp = timestamp
    self.formattedTime = Self.formatter.string(from: timestamp)
    self.level = level
    self.message = message
  }
}
