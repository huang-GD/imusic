import Foundation

struct DownloadedTrack: Identifiable, Codable, Hashable, Sendable {
  var id: String { song.id }
  let song: Song
  let fileName: String
  let quality: AudioQuality
  let fileSize: Int64
  let downloadedAt: Date
}

@MainActor
final class DownloadManager: ObservableObject {
  @Published private(set) var tracks: [DownloadedTrack] = []
  @Published private(set) var downloadedIDs: Set<String> = []
  @Published private(set) var activeProgress: [String: Double] = [:]
  @Published private(set) var downloadingSongs: [Song] = []
  @Published var lastError: String?

  private let downloadsDir: URL
  private let indexURL: URL

  init(directory: URL? = nil) {
    let baseDir = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    self.downloadsDir = baseDir.appendingPathComponent("Downloads", isDirectory: true)
    self.indexURL = baseDir.appendingPathComponent("downloads_index.json")
    try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
    load()
  }

  /// O(1) in-memory check so scrolling lists never trigger synchronous disk I/O.
  func isDownloaded(_ song: Song) -> Bool {
    downloadedIDs.contains(song.id)
  }

  func isDownloading(_ song: Song) -> Bool {
    activeProgress[song.id] != nil
  }

  func localFileURL(for song: Song) -> URL? {
    guard let track = tracks.first(where: { $0.song.id == song.id }) else { return nil }
    let url = downloadsDir.appendingPathComponent(track.fileName)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }

  func downloadedQuality(for song: Song) -> AudioQuality? {
    tracks.first(where: { $0.song.id == song.id })?.quality
  }

  var totalBytes: Int64 {
    tracks.reduce(0) { $0 + $1.fileSize }
  }

  var formattedTotalSize: String {
    ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
  }

  func download(song: Song, sourceManager: LXSourceManager, tasteProfile: TasteProfileStore? = nil) async {
    guard !isDownloaded(song), !isDownloading(song) else { return }
    activeProgress[song.id] = 0.01
    downloadingSongs.insert(song, at: 0)
    lastError = nil

    defer {
      activeProgress.removeValue(forKey: song.id)
      downloadingSongs.removeAll(where: { $0.id == song.id })
    }

    do {
      let resolved = try await sourceManager.resolvePlayableURL(for: song)
      var req = URLRequest(url: resolved.url)
      req.timeoutInterval = 40

      let (bytes, response) = try await URLSession.shared.bytes(for: req)
      let expectedLength = max(response.expectedContentLength, 1)

      let ext = inferExtension(url: resolved.url, mimeType: response.mimeType, quality: resolved.quality)
      let safeId = song.id.replacingOccurrences(of: "/", with: "_")
      let fileName = "\(safeId).\(ext)"
      let destURL = downloadsDir.appendingPathComponent(fileName)

      if FileManager.default.fileExists(atPath: destURL.path) {
        try? FileManager.default.removeItem(at: destURL)
      }
      FileManager.default.createFile(atPath: destURL.path, contents: nil)
      let handle = try FileHandle(forWritingTo: destURL)
      defer { try? handle.close() }

      var buffer = Data()
      buffer.reserveCapacity(65_536)
      var received: Int64 = 0

      for try await byte in bytes {
        buffer.append(byte)
        received += 1
        if buffer.count >= 65_536 {
          try handle.write(contentsOf: buffer)
          buffer.removeAll(keepingCapacity: true)
          if response.expectedContentLength > 0 {
            activeProgress[song.id] = min(0.99, Double(received) / Double(expectedLength))
          }
        }
      }
      if !buffer.isEmpty {
        try handle.write(contentsOf: buffer)
      }

      let track = DownloadedTrack(
        song: song,
        fileName: fileName,
        quality: resolved.quality,
        fileSize: received,
        downloadedAt: Date()
      )
      tracks.removeAll(where: { $0.song.id == song.id })
      tracks.insert(track, at: 0)
      downloadedIDs.insert(song.id)
      save()
      tasteProfile?.recordPositiveSignal(song: song, weightSeconds: 180)
    } catch {
      lastError = "下载「\(song.name)」失败：\(error.localizedDescription)"
    }
  }

  func delete(_ track: DownloadedTrack) {
    let url = downloadsDir.appendingPathComponent(track.fileName)
    try? FileManager.default.removeItem(at: url)
    tracks.removeAll(where: { $0.id == track.id })
    downloadedIDs.remove(track.song.id)
    save()
  }

  func clearAll() {
    for track in tracks {
      let url = downloadsDir.appendingPathComponent(track.fileName)
      try? FileManager.default.removeItem(at: url)
    }
    tracks.removeAll()
    downloadedIDs.removeAll()
    save()
  }

  private func inferExtension(url: URL, mimeType: String?, quality: AudioQuality) -> String {
    let pathExt = url.pathExtension.lowercased()
    if ["mp3", "flac", "m4a", "aac", "wav"].contains(pathExt) {
      return pathExt
    }
    if let mime = mimeType?.lowercased() {
      if mime.contains("flac") { return "flac" }
      if mime.contains("mp4") || mime.contains("m4a") || mime.contains("aac") { return "m4a" }
      if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
    }
    return quality.fileExtension
  }

  private func load() {
    guard let data = try? Data(contentsOf: indexURL),
          let decoded = try? JSONDecoder().decode([DownloadedTrack].self, from: data) else {
      return
    }
    self.tracks = decoded.filter {
      FileManager.default.fileExists(atPath: downloadsDir.appendingPathComponent($0.fileName).path)
    }
    self.downloadedIDs = Set(self.tracks.map(\.song.id))
  }

  private func save() {
    guard let data = try? JSONEncoder().encode(tracks) else { return }
    try? data.write(to: indexURL, options: .atomic)
  }
}
