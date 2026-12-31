import Foundation

@MainActor
final class LXSourceManager: ObservableObject {
  @Published private(set) var scripts: [LXSourceScript] = []
  @Published private(set) var activeScriptID: UUID?
  @Published private(set) var status: LXSourceStatus = .idle
  @Published private(set) var logs: [LXLogEntry] = []
  @Published var preferredQuality: AudioQuality {
    didSet {
      UserDefaults.standard.set(preferredQuality.rawValue, forKey: Self.qualityKey)
    }
  }

  private let engine = LXScriptEngine()
  private let storeURL: URL
  private static let activeIDKey = "imusic.lx.activeSourceID"
  private static let qualityKey = "imusic.lx.preferredQuality"

  init(directory: URL? = nil) {
    let baseDir = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    self.storeURL = baseDir.appendingPathComponent("lx_sources.json")

    if let rawQ = UserDefaults.standard.string(forKey: Self.qualityKey),
       let q = AudioQuality(rawValue: rawQ) {
      self.preferredQuality = q
    } else {
      self.preferredQuality = .flac
    }

    engine.onLog = { [weak self] level, message in
      Task { @MainActor [weak self] in
        self?.appendLog(level, message)
      }
    }

    loadSavedScripts()
    if let savedIDStr = UserDefaults.standard.string(forKey: Self.activeIDKey),
       let savedID = UUID(uuidString: savedIDStr),
       let script = scripts.first(where: { $0.id == savedID }) {
      Task {
        await activate(script)
      }
    } else if let first = scripts.first {
      Task {
        await activate(first)
      }
    }
  }

  var activeScript: LXSourceScript? {
    scripts.first(where: { $0.id == activeScriptID })
  }

  func appendLog(_ level: LXLogEntry.Level, _ message: String) {
    logs.append(LXLogEntry(timestamp: Date(), level: level, message: message))
    if logs.count > 200 {
      logs.removeFirst(logs.count - 200)
    }
  }

  func clearLogs() {
    logs.removeAll()
  }

  func exportLogsText() -> String {
    logs.reversed().map { "[\($0.formattedTime)] [\($0.level.rawValue)] \($0.message)" }.joined(separator: "\n")
  }

  // MARK: - Importing

  func importFromURL(_ urlString: String) async throws {
    let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed), url.scheme == "http" || url.scheme == "https" else {
      throw NSError(domain: "LXSource", code: -1, userInfo: [NSLocalizedDescriptionKey: "请输入有效的 http/https 音源脚本链接"])
    }
    appendLog(.info, "正在下载落雪音源：\(trimmed)")
    var req = URLRequest(url: url)
    req.timeoutInterval = 20
    let (data, response) = try await URLSession.shared.data(for: req)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw NSError(domain: "LXSource", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "下载失败，HTTP \(http.statusCode)"])
    }
    guard let raw = String(data: data, encoding: .utf8), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw NSError(domain: "LXSource", code: -2, userInfo: [NSLocalizedDescriptionKey: "脚本内容为空或不是 UTF-8 文本"])
    }
    try await importFromRawScript(raw, sourceURL: trimmed, fallbackName: url.deletingPathExtension().lastPathComponent)
  }

  func importFromFileURL(_ fileURL: URL) async throws {
    let accessed = fileURL.startAccessingSecurityScopedResource()
    defer {
      if accessed { fileURL.stopAccessingSecurityScopedResource() }
    }
    let data = try Data(contentsOf: fileURL)
    guard let raw = String(data: data, encoding: .utf8) else {
      throw NSError(domain: "LXSource", code: -3, userInfo: [NSLocalizedDescriptionKey: "无法以 UTF-8 读取所选 .js 文件"])
    }
    try await importFromRawScript(raw, sourceURL: nil, fallbackName: fileURL.deletingPathExtension().lastPathComponent)
  }

  func importFromRawScript(_ rawScript: String, sourceURL: String? = nil, fallbackName: String = "自定义落雪音源") async throws {
    let trimmed = rawScript.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw NSError(domain: "LXSource", code: -4, userInfo: [NSLocalizedDescriptionKey: "脚本内容不能为空"])
    }
    let meta = LXSourceScript.parseMetadata(from: trimmed, fallbackName: fallbackName)
    let script = LXSourceScript(
      name: meta.name,
      description: meta.description,
      version: meta.version,
      author: meta.author,
      homepage: meta.homepage,
      rawScript: trimmed,
      sourceURL: sourceURL
    )
    scripts.insert(script, at: 0)
    saveScripts()
    await activate(script)
  }

  func deleteScript(_ script: LXSourceScript) {
    scripts.removeAll(where: { $0.id == script.id })
    saveScripts()
    if activeScriptID == script.id {
      activeScriptID = nil
      engine.reset()
      status = .idle
      UserDefaults.standard.removeObject(forKey: Self.activeIDKey)
      if let next = scripts.first {
        Task { await activate(next) }
      }
    }
  }

  func activate(_ script: LXSourceScript) async {
    activeScriptID = script.id
    UserDefaults.standard.set(script.id.uuidString, forKey: Self.activeIDKey)
    status = .initializing
    do {
      let supported = try await engine.load(script: script)
      status = .ready(supportedSources: supported)
    } catch {
      status = .failed(error.localizedDescription)
    }
  }

  // MARK: - Playback Resolution with Quality Fallback

  func resolvePlayableURL(for song: Song, preferred: AudioQuality? = nil) async throws -> (url: URL, quality: AudioQuality) {
    guard case .ready(let supportedMap) = status else {
      throw LXEngineError.scriptNotLoaded
    }

    let target = preferred ?? preferredQuality
    let allowedForPlatform = supportedMap[song.platform.rawValue]
    var candidates = target.fallbackChain
    if let allowed = allowedForPlatform, !allowed.isEmpty {
      let filtered = candidates.filter { allowed.contains($0.rawValue) }
      if !filtered.isEmpty {
        candidates = filtered
      }
    }

    var lastError: Error = LXEngineError.invalidURLResponse("未能解析到可用直链")
    for q in candidates {
      do {
        appendLog(.info, "解析直链：\(song.name) [\(song.platform.rawValue)/\(q.rawValue)]")
        let url = try await engine.resolveMusicURL(song: song, quality: q)
        appendLog(.success, "直链获取成功 [\(q.rawValue)]")
        return (url, q)
      } catch {
        lastError = error
        appendLog(.warn, "音质 \(q.rawValue) 获取失败，尝试降级：\(error.localizedDescription)")
      }
    }
    throw lastError
  }

  func resolveLyricFallback(for song: Song) async -> (lyric: String, tlyric: String?)? {
    guard status.isReady else { return nil }
    return try? await engine.resolveLyric(song: song)
  }

  func resolvePicFallback(for song: Song) async -> String? {
    guard status.isReady else { return nil }
    return try? await engine.resolvePic(song: song)
  }

  // MARK: - Persistence

  private func loadSavedScripts() {
    guard let data = try? Data(contentsOf: storeURL),
          let decoded = try? JSONDecoder().decode([LXSourceScript].self, from: data) else {
      return
    }
    scripts = decoded
  }

  private func saveScripts() {
    guard let data = try? JSONEncoder().encode(scripts) else { return }
    try? data.write(to: storeURL, options: .atomic)
  }
}
