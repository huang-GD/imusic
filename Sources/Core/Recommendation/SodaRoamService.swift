import Foundation

/// Soda-Music-style multi-channel collaborative filtering recommendation engine:
/// Channel 1 (50%): Item-to-Item (`simiSong`) + Playlist CF (`simiPlaylist` -> real curated human playlists)
/// Channel 2 (25%): High-playcount curated genre/era playlists (`top/playlist`)
/// Channel 3 (15%): Related/favorite artist top tracks
/// Channel 4 (10%): Live charts exploration
/// Plus strict original-track noise filtering (removes DJ / Cover / 0.8x / Speedup / Karaoke junk).
actor SodaRoamService {
  static let shared = SodaRoamService()

  private let netease = NeteaseProvider()
  private var mappedNeteaseIDCache: [String: String] = [:]

  // Noise keywords that pollute keyword-search recommendations with non-original junk
  private static let noiseKeywords: [String] = [
    "dj版", "dj ", " dj", "伴奏", "纯伴奏", "翻唱", "cover", "0.8x", "0.9x", "1.1x", "1.2x",
    "加速版", "降调", "升调", "串烧", "铃声", "remix", "卡点", "喊麦", "教学", "纯念白",
    "live版伴奏", "和声伴奏", "消音", "变调", "女生版翻唱", "男生版翻唱", "抖音热播版", "完整dj"
  ]

  /// Filter out low-quality covers, DJ remixes, speed-ups, and karaoke tracks.
  nonisolated static func isCleanOriginalTrack(_ song: Song) -> Bool {
    let lowerName = song.name.lowercased()
    let lowerAlbum = song.albumName.lowercased()
    let lowerArtist = song.artist.lowercased()

    for kw in noiseKeywords {
      if lowerName.contains(kw) || lowerAlbum.contains(kw) || lowerArtist.contains(kw) {
        return false
      }
    }
    // Reject ultra-short ringtones (< 45s) or long DJ mashup mixes (> 10 min) when duration is known
    if song.duration > 0 && (song.duration < 45 || song.duration > 600) {
      return false
    }
    return true
  }

  /// Build a rich, Soda-Music-grade curated roaming pool (~55 clean original tracks).
  func buildRoamPool(
    channel: RoamChannel,
    seedSongs: [Song],
    topArtists: [String],
    topGenres: [String],
    topEra: MusicEra?,
    recentTrackKeys: Set<String>
  ) async -> [Song] {
    var collected: [Song] = []

    // 1. Collaborative Filtering from seed songs (50% weight — highest quality!)
    let validSeeds = Array(seedSongs.shuffled().prefix(3))
    if !validSeeds.isEmpty && channel != .freshExplore {
      for seed in validSeeds {
        let cfTracks = await fetchSimilarTracks(for: seed, includePlaylistCF: true)
        collected.append(contentsOf: cfTracks)
      }
    }

    // 2. Curated high-playcount human playlists by genre / era tag (replaces noisy keyword search!)
    let categories = mapToCuratedCategories(channel: channel, genres: topGenres, era: topEra)
    for cat in categories.prefix(2) {
      let curated = await fetchCuratedCategoryPlaylistSongs(category: cat)
      collected.append(contentsOf: curated)
    }

    // 3. Favorite artist / related artist clean tracks (especially for Favorite Artists channel)
    if channel == .favoriteArtists || collected.count < 25 {
      let artistTargets = Array(topArtists.shuffled().prefix(2))
      for artist in artistTargets {
        if let found = try? await netease.search(keyword: artist, page: Int.random(in: 1...2), limit: 16) {
          let exactArtist = found.filter {
            $0.artist.localizedCaseInsensitiveContains(artist) && Self.isCleanOriginalTrack($0)
          }
          collected.append(contentsOf: exactArtist.prefix(8))
        }
      }
    }

    // 4. 10% live chart exploration so feed always feels alive & current
    if let randomChart = MusicChart.featured.randomElement(),
       let chartSongs = try? await MusicChartService.shared.fetchSongs(for: randomChart) {
      collected.append(contentsOf: chartSongs.filter { Self.isCleanOriginalTrack($0) }.shuffled().prefix(10))
    }

    // Clean, enrich, deduplicate, and prioritize unplayed tracks
    let cleaned = collected
      .filter { Self.isCleanOriginalTrack($0) }
      .map { SongMetadataClassifier.enrich($0) }
    let deduped = await MainActor.run {
      SmartShuffleEngine.deduplicate(cleaned)
    }

    let unplayed = deduped.filter { !recentTrackKeys.contains($0.normalizedTrackKey) }.shuffled()
    let played = deduped.filter { recentTrackKeys.contains($0.normalizedTrackKey) }.shuffled()
    return Array((unplayed + played).prefix(60))
  }

  /// Real-time Soda-style seed expansion: called when user completes (>=75%) or likes a song.
  func fetchSimilarTracks(for seed: Song, includePlaylistCF: Bool = true) async -> [Song] {
    guard let wyId = await resolveNeteaseSongID(for: seed) else { return [] }
    var result: [Song] = []

    // 1. Item-to-Item similar songs (exact mood & acoustic match)
    let simiSongs = await fetchSimiSongs(wySongId: wyId)
    result.append(contentsOf: simiSongs)

    // 2. Playlist-based Collaborative Filtering: songs from high-playcount playlists containing this seed
    if includePlaylistCF {
      let playlistIDs = await fetchSimiPlaylistIDs(wySongId: wyId)
      for pid in playlistIDs.prefix(2) {
        if let detail = try? await MusicChartService.shared.fetchNeteasePlaylistOrChart(id: pid, limit: 40) {
          let filtered = detail.songs
            .filter { $0.normalizedTrackKey != seed.normalizedTrackKey && Self.isCleanOriginalTrack($0) }
            .shuffled()
            .prefix(12)
          result.append(contentsOf: filtered)
        }
      }
    }

    return result
      .filter { Self.isCleanOriginalTrack($0) }
      .map { SongMetadataClassifier.enrich($0) }
  }

  // MARK: - Netease Collaborative Filtering Endpoints

  private func resolveNeteaseSongID(for song: Song) async -> String? {
    if song.platform == .wy { return song.songmid }
    let key = song.normalizedTrackKey
    if let hit = mappedNeteaseIDCache[key] { return hit }

    let query = "\(song.name) \(song.primaryArtists.first ?? "")"
    guard let matches = try? await netease.search(keyword: query, page: 1, limit: 5),
          let best = matches.first(where: { $0.normalizedTrackKey == key }) ?? matches.first else {
      return nil
    }
    mappedNeteaseIDCache[key] = best.songmid
    return best.songmid
  }

  private func fetchSimiSongs(wySongId: String) async -> [Song] {
    guard let url = URL(string: "https://music.163.com/api/v1/discovery/simiSong?songid=\(wySongId)") else { return [] }
    var req = URLRequest(url: url)
    req.timeoutInterval = 10
    req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

    guard let (data, _) = try? await URLSession.shared.data(for: req),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rawSongs = root["songs"] as? [[String: Any]] else {
      return []
    }
    return rawSongs.compactMap { parseNeteaseSong($0) }
  }

  private func fetchSimiPlaylistIDs(wySongId: String) async -> [String] {
    guard let url = URL(string: "https://music.163.com/api/discovery/simiPlaylist?songid=\(wySongId)") else { return [] }
    var req = URLRequest(url: url)
    req.timeoutInterval = 10
    req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

    guard let (data, _) = try? await URLSession.shared.data(for: req),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let playlists = root["playlists"] as? [[String: Any]] else {
      return []
    }
    // Sort by playCount descending to pick the highest-quality human-curated playlists
    let sorted = playlists.sorted {
      (($0["playCount"] as? Int) ?? 0) > (($1["playCount"] as? Int) ?? 0)
    }
    return sorted.compactMap { $0["id"].map { String(describing: $0) } }
  }

  private func fetchCuratedCategoryPlaylistSongs(category: String) async -> [Song] {
    let encodedCat = category.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? category
    let offset = Int.random(in: 0...4) * 8
    guard let url = URL(string: "https://music.163.com/api/playlist/list?cat=\(encodedCat)&order=hot&limit=10&offset=\(offset)") else {
      return []
    }
    var req = URLRequest(url: url)
    req.timeoutInterval = 10
    req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

    guard let (data, _) = try? await URLSession.shared.data(for: req),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let playlists = root["playlists"] as? [[String: Any]] else {
      return []
    }
    let pickedIDs = playlists.shuffled().prefix(2).compactMap { $0["id"].map { String(describing: $0) } }
    var out: [Song] = []
    for pid in pickedIDs {
      if let detail = try? await MusicChartService.shared.fetchNeteasePlaylistOrChart(id: pid, limit: 35) {
        out.append(contentsOf: detail.songs.filter { Self.isCleanOriginalTrack($0) }.shuffled().prefix(12))
      }
    }
    return out
  }

  private func mapToCuratedCategories(channel: RoamChannel, genres: [String], era: MusicEra?) -> [String] {
    switch channel {
    case .goldenEra:
      return ["怀旧", "华语", "粤语"].shuffled()
    case .freshExplore:
      return ["流行", "另类/独立", "R&B/Soul", "民谣", "欧美"].shuffled()
    case .favoriteArtists:
      return ["华语", "流行"]
    case .comprehensive:
      var cats: [String] = []
      for g in genres.prefix(2) {
        if g.contains("粤语") { cats.append("粤语") }
        else if g.contains("R&B") { cats.append("R&B/Soul") }
        else if g.contains("摇滚") { cats.append("摇滚") }
        else if g.contains("民谣") { cats.append("民谣") }
        else if g.contains("欧美") { cats.append("欧美") }
        else if g.contains("轻音乐") { cats.append("轻音乐") }
        else if g.contains("国风") { cats.append("古风") }
        else { cats.append("华语") }
      }
      if era == .era80s || era == .era90s || era == .era00s {
        cats.append("怀旧")
      }
      if cats.isEmpty { cats = ["华语", "流行", "怀旧"] }
      return Array(Set(cats)).shuffled()
    }
  }

  private func parseNeteaseSong(_ item: [String: Any]) -> Song? {
    guard let idNum = item["id"] else { return nil }
    let songmid = String(describing: idNum)
    let name = (item["name"] as? String) ?? "未知歌曲"
    let ar = (item["artists"] as? [[String: Any]]) ?? (item["ar"] as? [[String: Any]]) ?? []
    let artist = ar.compactMap { $0["name"] as? String }.joined(separator: " / ")
    let al = (item["album"] as? [String: Any]) ?? (item["al"] as? [String: Any])
    let albumName = (al?["name"] as? String) ?? ""
    let albumId = al?["id"].map { String(describing: $0) }
    var cover = al?["picUrl"] as? String
    if let c = cover, c.hasPrefix("http://") {
      cover = c.replacingOccurrences(of: "http://", with: "https://")
    }
    let dtMs = (item["duration"] as? Double) ?? (item["dt"] as? Double) ?? 0
    var publishYear: Int?
    if let pubMs = (al?["publishTime"] as? Double) ?? (item["publishTime"] as? Double), pubMs > 0 {
      publishYear = Calendar.current.component(.year, from: Date(timeIntervalSince1970: pubMs / 1000.0))
    }
    return Song(
      platform: .wy,
      songmid: songmid,
      name: name,
      artist: artist.isEmpty ? "未知歌手" : artist,
      albumName: albumName,
      albumId: albumId,
      duration: dtMs > 1000 ? dtMs / 1000.0 : dtMs,
      coverURL: cover,
      publishYear: publishYear,
      qualities: ["128k", "320k", "flac"]
    )
  }
}
