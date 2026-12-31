import Foundation

enum ExternalPlaylistError: LocalizedError {
  case invalidInput
  case emptyPlaylist
  case networkFailed(String)

  var errorDescription: String? {
    switch self {
    case .invalidInput: return "无法识别该链接，请粘贴网易云或 QQ 音乐的歌单分享链接或歌单 ID"
    case .emptyPlaylist: return "歌单中未获取到可导入的歌曲（可能是私密歌单）"
    case .networkFailed(let msg): return "导入失败：\(msg)"
    }
  }
}

/// Imports external playlists from Netease Cloud Music or QQ Music share URLs / IDs.
enum ExternalPlaylistImporter {
  static func importPlaylist(from rawInput: String, preferredPlatform: MusicPlatform = .wy) async throws -> (name: String, songs: [Song]) {
    let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw ExternalPlaylistError.invalidInput }

    // Resolve short URL redirects if present (e.g. 163cn.tv / c6.y.qq.com)
    var text = trimmed
    if let extractedURL = extractFirstURL(from: trimmed),
       extractedURL.host?.contains("163cn.tv") == true || extractedURL.host?.contains("c6.y.qq.com") == true || extractedURL.host?.contains("t.cn") == true {
      if let resolved = await resolveRedirectURL(extractedURL) {
        text = resolved.absoluteString
      }
    }

    // Detect platform & playlist ID
    if text.contains("163.com") || text.contains("music.163") {
      guard let id = extractNumericID(from: text, patterns: [#"[?&]id=(\d+)"#, #"playlist/(\d+)"#]) else {
        throw ExternalPlaylistError.invalidInput
      }
      let result = try await MusicChartService.shared.fetchNeteasePlaylistOrChart(id: id, limit: 150)
      guard !result.songs.isEmpty else { throw ExternalPlaylistError.emptyPlaylist }
      return (result.name, result.songs.map { SongMetadataClassifier.enrich($0) })
    }

    if text.contains("y.qq.com") || text.contains("qq.com") {
      guard let id = extractNumericID(from: text, patterns: [#"[?&](?:id|disstid)=(\d+)"#, #"playlist/(\d+)"#, #"details/(\d+)"#]) else {
        throw ExternalPlaylistError.invalidInput
      }
      let result = try await fetchQQPlaylist(disstid: id)
      guard !result.songs.isEmpty else { throw ExternalPlaylistError.emptyPlaylist }
      return (result.name, result.songs.map { SongMetadataClassifier.enrich($0) })
    }

    // Pure numeric ID fallback using selected platform
    if text.allSatisfy(\.isNumber), text.count >= 5 {
      if preferredPlatform == .tx {
        let result = try await fetchQQPlaylist(disstid: text)
        guard !result.songs.isEmpty else { throw ExternalPlaylistError.emptyPlaylist }
        return (result.name, result.songs.map { SongMetadataClassifier.enrich($0) })
      } else {
        let result = try await MusicChartService.shared.fetchNeteasePlaylistOrChart(id: text, limit: 150)
        guard !result.songs.isEmpty else { throw ExternalPlaylistError.emptyPlaylist }
        return (result.name, result.songs.map { SongMetadataClassifier.enrich($0) })
      }
    }

    throw ExternalPlaylistError.invalidInput
  }

  private static func fetchQQPlaylist(disstid: String) async throws -> (name: String, songs: [Song]) {
    guard let url = URL(string: "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&disstid=\(disstid)&format=json") else {
      throw ExternalPlaylistError.invalidInput
    }
    var req = URLRequest(url: url)
    req.timeoutInterval = 15
    req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

    let (data, _) = try await URLSession.shared.data(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let cdlist = root["cdlist"] as? [[String: Any]],
          let first = cdlist.first else {
      throw ExternalPlaylistError.networkFailed("未能解析 QQ 歌单响应")
    }
    let name = (first["dissname"] as? String) ?? "QQ 导入歌单"
    let songlist = (first["songlist"] as? [[String: Any]]) ?? []

    let songs = songlist.prefix(150).compactMap { item -> Song? in
      guard let mid = item["songmid"] as? String, !mid.isEmpty else { return nil }
      let title = (item["songname"] as? String) ?? "未知歌曲"
      let singers = (item["singer"] as? [[String: Any]]) ?? []
      let artist = singers.compactMap { $0["name"] as? String }.joined(separator: " / ")
      let albumName = (item["albumname"] as? String) ?? ""
      let albumMid = (item["albummid"] as? String) ?? ""
      let cover = albumMid.isEmpty ? nil : "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albumMid).jpg"
      let duration = (item["interval"] as? Double) ?? Double((item["interval"] as? Int) ?? 0)
      let mediaMid = (item["strMediaMid"] as? String) ?? mid
      return Song(
        platform: .tx,
        songmid: mid,
        name: title,
        artist: artist.isEmpty ? "未知歌手" : artist,
        albumName: albumName,
        duration: duration,
        coverURL: cover,
        strMediaMid: mediaMid,
        qualities: ["128k", "320k", "flac"]
      )
    }
    return (name, songs)
  }

  private static func extractFirstURL(from text: String) -> URL? {
    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    let range = NSRange(text.startIndex..., in: text)
    return detector?.firstMatch(in: text, options: [], range: range)?.url
  }

  private static func resolveRedirectURL(_ url: URL) async -> URL? {
    var req = URLRequest(url: url)
    req.timeoutInterval = 10
    guard let (_, response) = try? await URLSession.shared.data(for: req) else { return nil }
    return response.url
  }

  private static func extractNumericID(from text: String, patterns: [String]) -> String? {
    for pattern in patterns {
      guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
      let range = NSRange(text.startIndex..., in: text)
      if let match = regex.firstMatch(in: text, range: range),
         match.numberOfRanges > 1,
         let r = Range(match.range(at: 1), in: text) {
        return String(text[r])
      }
    }
    return nil
  }
}
