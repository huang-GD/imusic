import Foundation

@MainActor
final class LXSourceManager: ObservableObject {
  @Published private(set) var scripts: [LXSourceScript] = []
  @Published private(set) var activeScriptID: UUID?
  @Published private(set) var status: LXSourceStatus = .idle
  @Published private(set) var logs: [LXLogEntry] = []
  @Published private(set) var isCheckingUpdates = false
  @Published var updateNoticeBanner: String?
  @Published var subscribedRepos: [String] = [] {
    didSet {
      UserDefaults.standard.set(subscribedRepos, forKey: Self.subscribedReposKey)
    }
  }
  @Published var githubMirrorPrefix: String {
    didSet {
      UserDefaults.standard.set(githubMirrorPrefix, forKey: Self.mirrorPrefixKey)
    }
  }
  @Published var preferredQuality: AudioQuality {
    didSet {
      UserDefaults.standard.set(preferredQuality.rawValue, forKey: Self.qualityKey)
    }
  }

  private let engine = LXScriptEngine()
  /// Lazily initialized backup engines for zero-interruption multi-source failover.
  private var backupEngines: [UUID: (engine: LXScriptEngine, supported: [String: [String]])] = [:]
  private let storeURL: URL

  private static let activeIDKey = "imusic.lx.activeSourceID"
  private static let qualityKey = "imusic.lx.preferredQuality"
  private static let mirrorPrefixKey = "imusic.lx.githubMirrorPrefix"
  private static let subscribedReposKey = "imusic.lx.subscribedRepos"
  private static let lastAutoCheckKey = "imusic.lx.lastAutoCheckAt"
  private static let autoCheckCooldownSeconds: TimeInterval = 6 * 3600

  init(directory: URL? = nil) {
    let baseDir = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    self.storeURL = baseDir.appendingPathComponent("lx_sources.json")

    if let rawQ = UserDefaults.standard.string(forKey: Self.qualityKey),
       let q = AudioQuality(rawValue: rawQ) {
      self.preferredQuality = q
    } else {
      self.preferredQuality = .flac
    }

    self.githubMirrorPrefix = UserDefaults.standard.string(forKey: Self.mirrorPrefixKey) ?? ""
    self.subscribedRepos = UserDefaults.standard.stringArray(forKey: Self.subscribedReposKey) ?? []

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

  var trackableSourceCount: Int {
    scripts.filter { $0.isTrackable && $0.autoUpdateEnabled }.count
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

  func showNotice(_ message: String) {
    updateNoticeBanner = message
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 3_200_000_000)
      if self?.updateNoticeBanner == message {
        self?.updateNoticeBanner = nil
      }
    }
  }

  // MARK: - Importing & GitHub Repository Subscription

  func rememberSubscribedRepo(_ slug: String) {
    let trimmed = slug.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    var list = subscribedRepos.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
    list.insert(trimmed, at: 0)
    subscribedRepos = Array(list.prefix(12))
  }

  func removeSubscribedRepo(_ slug: String) {
    subscribedRepos.removeAll { $0.caseInsensitiveCompare(slug) == .orderedSame }
  }

  func importFromURL(_ urlString: String, trackedRepo: String? = nil, activateImmediately: Bool = true) async throws {
    let normalized = GitHubSourceDiscoveryService.normalizeScriptURL(urlString)
    guard let url = URL(string: normalized), url.scheme == "http" || url.scheme == "https" else {
      throw NSError(domain: "LXSource", code: -1, userInfo: [NSLocalizedDescriptionKey: "请输入有效的 http/https 音源脚本链接"])
    }
    appendLog(.info, "正在下载落雪音源：\(normalized)")
    let raw = try await GitHubSourceDiscoveryService.fetchScriptText(from: normalized, mirrorPrefix: githubMirrorPrefix)

    // Deduplicate if same URL already imported: update in place instead of creating duplicates
    if let existingIdx = scripts.firstIndex(where: { $0.sourceURL == normalized }) {
      let meta = LXSourceScript.parseMetadata(from: raw, fallbackName: scripts[existingIdx].name)
      var updated = scripts[existingIdx]
      updated.name = meta.name
      updated.description = meta.description
      updated.version = meta.version
      updated.author = meta.author
      updated.homepage = meta.homepage
      updated.rawScript = raw
      updated.trackedRepo = trackedRepo ?? updated.trackedRepo
      updated.contentHash = GitHubSourceDiscoveryService.sha256Hex(raw)
      updated.lastCheckedAt = Date()
      updated.lastUpdatedAt = Date()
      scripts[existingIdx] = updated
      backupEngines.removeValue(forKey: updated.id)
      saveScripts()
      if activateImmediately || activeScriptID == updated.id {
        await activate(updated)
      }
      return
    }

    try await importFromRawScript(
      raw,
      sourceURL: normalized,
      trackedRepo: trackedRepo,
      fallbackName: url.deletingPathExtension().lastPathComponent,
      activateImmediately: activateImmediately
    )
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

  func importFromRawScript(
    _ rawScript: String,
    sourceURL: String? = nil,
    trackedRepo: String? = nil,
    fallbackName: String = "自定义落雪音源",
    activateImmediately: Bool = true
  ) async throws {
    let trimmed = rawScript.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      throw NSError(domain: "LXSource", code: -4, userInfo: [NSLocalizedDescriptionKey: "脚本内容不能为空"])
    }
    let meta = LXSourceScript.parseMetadata(from: trimmed, fallbackName: fallbackName)
    let normalizedURL = sourceURL.map { GitHubSourceDiscoveryService.normalizeScriptURL($0) }
    let now = Date()
    let script = LXSourceScript(
      name: meta.name,
      description: meta.description,
      version: meta.version,
      author: meta.author,
      homepage: meta.homepage,
      rawScript: trimmed,
      sourceURL: normalizedURL,
      trackedRepo: trackedRepo,
      autoUpdateEnabled: normalizedURL != nil,
      contentHash: GitHubSourceDiscoveryService.sha256Hex(trimmed),
      lastCheckedAt: now,
      lastUpdatedAt: now
    )
    scripts.insert(script, at: 0)
    saveScripts()
    if activateImmediately || activeScriptID == nil {
      await activate(script)
    }
  }

  func toggleAutoUpdate(for script: LXSourceScript) {
    guard let idx = scripts.firstIndex(where: { $0.id == script.id }) else { return }
    scripts[idx].autoUpdateEnabled.toggle()
    saveScripts()
  }

  func deleteScript(_ script: LXSourceScript) {
    scripts.removeAll(where: { $0.id == script.id })
    backupEngines.removeValue(forKey: script.id)?.engine.reset()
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
    backupEngines.removeValue(forKey: script.id)?.engine.reset()
    status = .initializing
    do {
      let supported = try await engine.load(script: script)
      status = .ready(supportedSources: supported)
    } catch {
      status = .failed(error.localizedDescription)
    }
  }

  // MARK: - Automatic Silent Hot-Update with Sandbox Dry-Run Verification

  /// Checks all trackable URL/GitHub sources for updates.
  /// When `force == false`, respects a 6-hour cooldown so GitHub API limits are never abused.
  /// Returns the number of sources safely hot-updated.
  @discardableResult
  func checkAllSourceUpdates(force: Bool = false) async -> Int {
    guard !isCheckingUpdates else { return 0 }
    let trackables = scripts.filter { $0.isTrackable && $0.autoUpdateEnabled }
    guard !trackables.isEmpty else { return 0 }

    if !force {
      let lastCheck = UserDefaults.standard.double(forKey: Self.lastAutoCheckKey)
      if lastCheck > 0 && Date().timeIntervalSince1970 - lastCheck < Self.autoCheckCooldownSeconds {
        return 0
      }
    }

    isCheckingUpdates = true
    defer {
      isCheckingUpdates = false
      UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastAutoCheckKey)
    }

    appendLog(.info, "开始检查 \(trackables.count) 个落雪音源更新...")
    var updatedNames: [String] = []

    for script in trackables {
      guard let urlStr = script.sourceURL else { continue }
      let now = Date()
      do {
        let fetchedText = try await GitHubSourceDiscoveryService.fetchScriptText(
          from: urlStr,
          mirrorPrefix: githubMirrorPrefix
        )
        let trimmed = fetchedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let newHash = GitHubSourceDiscoveryService.sha256Hex(trimmed)
        let oldHash = script.contentHash ?? GitHubSourceDiscoveryService.sha256Hex(script.rawScript)
        let newMeta = LXSourceScript.parseMetadata(from: trimmed, fallbackName: script.name)

        // Mark checked timestamp
        if let idx = scripts.firstIndex(where: { $0.id == script.id }) {
          scripts[idx].lastCheckedAt = now
          scripts[idx].contentHash = oldHash
        }

        if newHash == oldHash && newMeta.version == script.version {
          continue
        }

        // Dry-run validate new script in an isolated temporary sandbox BEFORE replacing the working script!
        let candidate = LXSourceScript(
          id: script.id,
          name: newMeta.name,
          description: newMeta.description,
          version: newMeta.version,
          author: newMeta.author,
          homepage: newMeta.homepage,
          rawScript: trimmed,
          sourceURL: script.sourceURL,
          trackedRepo: script.trackedRepo,
          autoUpdateEnabled: script.autoUpdateEnabled,
          contentHash: newHash,
          lastCheckedAt: now,
          lastUpdatedAt: now,
          importedAt: script.importedAt
        )

        let validator = LXScriptEngine()
        do {
          let supported = try await validator.load(script: candidate)
          validator.reset()
          guard !supported.isEmpty else {
            appendLog(.warn, "新版音源「\(script.name)」未声明支持平台，已保留旧版")
            continue
          }
        } catch {
          validator.reset()
          appendLog(.warn, "新版音源「\(script.name)」沙箱校验失败（\(error.localizedDescription)），已安全保留旧版")
          continue
        }

        // Atomic swap after dry-run passes!
        if let idx = scripts.firstIndex(where: { $0.id == script.id }) {
          scripts[idx] = candidate
          backupEngines.removeValue(forKey: candidate.id)?.engine.reset()
          saveScripts()
          appendLog(.success, "音源「\(candidate.name)」已自动热更新至 v\(candidate.version)")
          updatedNames.append("\(candidate.name) v\(candidate.version)")

          if activeScriptID == candidate.id {
            await activate(candidate)
          }
        }
      } catch {
        appendLog(.warn, "检查音源「\(script.name)」更新失败：\(error.localizedDescription)")
      }
    }

    saveScripts()

    if !updatedNames.isEmpty {
      let summary = updatedNames.count == 1
        ? "音源已自动热更新：\(updatedNames[0])"
        : "已自动热更新 \(updatedNames.count) 个落雪音源"
      showNotice(summary)
    } else if force {
      appendLog(.info, "全部跟踪音源均已是最新版本")
      showNotice("全部跟踪音源均已是最新")
    }
    return updatedNames.count
  }

  // MARK: - Playback Resolution with Quality Fallback + Multi-Source Failover

  func resolvePlayableURL(for song: Song, preferred: AudioQuality? = nil) async throws -> (url: URL, quality: AudioQuality) {
    let target = preferred ?? preferredQuality
    var lastError: Error = LXEngineError.scriptNotLoaded

    // 1. Try Primary Active Source
    if case .ready(let supportedMap) = status {
      do {
        return try await resolveWithEngine(
          engine,
          supportedMap: supportedMap,
          sourceLabel: activeScript?.name ?? "主音源",
          song: song,
          target: target
        )
      } catch {
        lastError = error
      }
    }

    // 2. Automatic Failover across other imported backup sources
    let backups = scripts.filter { $0.id != activeScriptID }
    guard !backups.isEmpty else {
      throw lastError
    }

    for backup in backups {
      do {
        let entry: (engine: LXScriptEngine, supported: [String: [String]])
        if let cached = backupEngines[backup.id] {
          entry = cached
        } else {
          appendLog(.info, "主音源失败，初始化备用源「\(backup.name)」进行容灾...")
          let eng = LXScriptEngine()
          eng.onLog = { [weak self] level, message in
            Task { @MainActor [weak self] in
              self?.appendLog(level, "[\(backup.name)] \(message)")
            }
          }
          let supported = try await eng.load(script: backup)
          entry = (eng, supported)
          backupEngines[backup.id] = entry
        }

        let resolved = try await resolveWithEngine(
          entry.engine,
          supportedMap: entry.supported,
          sourceLabel: "备用源·\(backup.name)",
          song: song,
          target: target
        )
        appendLog(.success, "容灾成功：已由备用源「\(backup.name)」接管播放「\(song.name)」")
        return resolved
      } catch {
        lastError = error
        appendLog(.warn, "备用源「\(backup.name)」解析失败：\(error.localizedDescription)")
      }
    }

    throw lastError
  }

  private func resolveWithEngine(
    _ targetEngine: LXScriptEngine,
    supportedMap: [String: [String]],
    sourceLabel: String,
    song: Song,
    target: AudioQuality
  ) async throws -> (url: URL, quality: AudioQuality) {
    let allowedForPlatform = supportedMap[song.platform.rawValue]
    // If the source explicitly declares supported platforms and doesn't include this platform, fail fast for failover
    if !supportedMap.isEmpty && allowedForPlatform == nil {
      throw LXEngineError.invalidURLResponse("\(sourceLabel) 不支持 \(song.platform.displayName)")
    }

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
        appendLog(.info, "[\(sourceLabel)] 解析直链：\(song.name) [\(song.platform.rawValue)/\(q.rawValue)]")
        let url = try await targetEngine.resolveMusicURL(song: song, quality: q)
        appendLog(.success, "[\(sourceLabel)] 直链获取成功 [\(q.rawValue)]")
        return (url, q)
      } catch {
        lastError = error
        appendLog(.warn, "[\(sourceLabel)] 音质 \(q.rawValue) 失败，降级重试：\(error.localizedDescription)")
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
