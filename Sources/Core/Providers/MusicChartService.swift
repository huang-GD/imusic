import Foundation

struct MusicChart: Identifiable, Hashable, Sendable {
  let id: String
  let platform: MusicPlatform
  let chartId: String
  let name: String
  let subtitle: String
  let gradientSeed: String

  static let featured: [MusicChart] = [
    MusicChart(id: "wy_19723756", platform: .wy, chartId: "19723756", name: "云音乐飙升榜", subtitle: "每日实时更新 · 热度飙升", gradientSeed: "wy_soar"),
    MusicChart(id: "wy_3778678", platform: .wy, chartId: "3778678", name: "云音乐热歌榜", subtitle: "全网流行热播精选", gradientSeed: "wy_hot"),
    MusicChart(id: "wy_3779629", platform: .wy, chartId: "3779629", name: "云音乐新歌榜", subtitle: "近期上线口碑新作", gradientSeed: "wy_new"),
    MusicChart(id: "wy_2884035", platform: .wy, chartId: "2884035", name: "网易原创榜", subtitle: "宝藏独立原创音乐", gradientSeed: "wy_orig"),
    MusicChart(id: "tx_4", platform: .tx, chartId: "4", name: "QQ 流行指数榜", subtitle: "日播放涨幅最快", gradientSeed: "tx_pop"),
    MusicChart(id: "tx_26", platform: .tx, chartId: "26", name: "QQ 热歌榜", subtitle: "QQ 音乐全站热曲", gradientSeed: "tx_hot"),
    MusicChart(id: "tx_27", platform: .tx, chartId: "27", name: "QQ 新歌榜", subtitle: "最新首发单曲风向", gradientSeed: "tx_new"),
    MusicChart(id: "tx_62", platform: .tx, chartId: "62", name: "QQ 飙升榜", subtitle: "急速蹿红热曲", gradientSeed: "tx_soar"),
    MusicChart(id: "kw_93", platform: .kw, chartId: "93", name: "酷我飙升榜", subtitle: "实时人气冲榜", gradientSeed: "kw_soar"),
    MusicChart(id: "kw_16", platform: .kw, chartId: "16", name: "酷我热歌榜", subtitle: "全民单曲循环热歌", gradientSeed: "kw_hot"),
    MusicChart(id: "kw_17", platform: .kw, chartId: "17", name: "酷我新歌榜", subtitle: "新歌热播速递", gradientSeed: "kw_new"),
    MusicChart(id: "kg_8888", platform: .kg, chartId: "8888", name: "酷狗 TOP500", subtitle: "经典耐听全民榜单", gradientSeed: "kg_500"),
    MusicChart(id: "kg_6666", platform: .kg, chartId: "6666", name: "酷狗飙升榜", subtitle: "今日极速升温单曲", gradientSeed: "kg_soar")
  ]
}

actor MusicChartService {
  static let shared = MusicChartService()

  private struct CacheEntry {
    let songs: [Song]
    let fetchedAt: Date
  }

  private var cache: [String: CacheEntry] = [:]

  func fetchSongs(for chart: MusicChart) async throws -> [Song] {
    if let hit = cache[chart.id], Date().timeIntervalSince(hit.fetchedAt) < 600 {
      return hit.songs
    }
    let songs: [Song]
    switch chart.platform {
    case .wy:
      songs = try await fetchNeteasePlaylistOrChart(id: chart.chartId, limit: 60).songs
    case .tx:
      songs = try await fetchQQChart(topId: Int(chart.chartId) ?? 26)
    case .kw:
      songs = try await fetchKuwoChart(bangId: chart.chartId)
    case .kg:
      songs = try await fetchKugouChart(rankId: chart.chartId)
    }
    let enriched = songs.map { SongMetadataClassifier.enrich($0) }
    if !enriched.isEmpty { cache[chart.id] = CacheEntry(songs: enriched, fetchedAt: Date()) }
    return enriched
  }

  // MARK: - Netease (Charts & Playlists share identical API)

  func fetchNeteasePlaylistOrChart(id: String, limit: Int = 100) async throws -> (name: String, songs: [Song]) {
    guard let url = URL(string: "https://music.163.com/api/v6/playlist/detail?id=\(id)&n=\(limit)&s=0") else {
      return ("网易云歌单", [])
    }
    var req = URLRequest(url: url)
    req.timeoutInterval = 14
    req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

    let (data, _) = try await URLSession.shared.data(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let playlist = root["playlist"] as? [String: Any] else {
      throw NSError(domain: "Chart", code: -1, userInfo: [NSLocalizedDescriptionKey: "未能解析网易云榜单/歌单数据"])
    }
    let title = (playlist["name"] as? String) ?? "网易云歌单"
    let rawTracks = (playlist["tracks"] as? [[String: Any]]) ?? []
    let songs = rawTracks.prefix(limit).compactMap { item -> Song? in
      guard let idVal = item["id"] else { return nil }
      let songmid = String(describing: idVal)
      let name = (item["name"] as? String) ?? "未知歌曲"
      let ar = (item["ar"] as? [[String: Any]]) ?? []
      let artist = ar.compactMap { $0["name"] as? String }.joined(separator: " / ")
      let al = item["al"] as? [String: Any]
      let albumName = (al?["name"] as? String) ?? ""
      let albumId = al?["id"].map { String(describing: $0) }
      var cover = al?["picUrl"] as? String
      if let c = cover, c.hasPrefix("http://") {
        cover = c.replacingOccurrences(of: "http://", with: "https://")
      }
      let dtMs = (item["dt"] as? Double) ?? 0
      var publishYear: Int?
      if let pubMs = item["publishTime"] as? Double, pubMs > 0 {
        publishYear = Calendar.current.component(.year, from: Date(timeIntervalSince1970: pubMs / 1000.0))
      }
      return Song(
        platform: .wy,
        songmid: songmid,
        name: name,
        artist: artist.isEmpty ? "未知歌手" : artist,
        albumName: albumName,
        albumId: albumId,
        duration: dtMs / 1000.0,
        coverURL: cover,
        publishYear: publishYear,
        qualities: ["128k", "320k", "flac"],
        credits: Artist.parse(ar, platform: .wy)
      )
    }
    return (title, songs)
  }

  // MARK: - QQ Music Chart

  private func fetchQQChart(topId: Int) async throws -> [Song] {
    guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else { return [] }
    let payload: [String: Any] = [
      "comm": ["ct": 24, "cv": 0],
      "toplist": [
        "module": "musicToplist.ToplistInfoServer",
        "method": "GetDetail",
        "param": [
          "topId": topId,
          "offset": 0,
          "num": 50
        ]
      ]
    ]
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 14
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)

    let (data, _) = try await URLSession.shared.data(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let top = root["toplist"] as? [String: Any],
          let dataDict = top["data"] as? [String: Any],
          let list = dataDict["songInfoList"] as? [[String: Any]] else {
      return []
    }

    return list.compactMap { item -> Song? in
      guard let mid = item["mid"] as? String, !mid.isEmpty else { return nil }
      let name = (item["name"] as? String) ?? (item["title"] as? String) ?? "未知歌曲"
      let singers = (item["singer"] as? [[String: Any]]) ?? []
      let artist = singers.compactMap { $0["name"] as? String }.joined(separator: " / ")
      let album = item["album"] as? [String: Any]
      let albumName = (album?["name"] as? String) ?? ""
      let albumMid = (album?["mid"] as? String) ?? ""
      let cover = albumMid.isEmpty ? nil : "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albumMid).jpg"
      let duration = (item["interval"] as? Double) ?? Double((item["interval"] as? Int) ?? 0)
      var publishYear: Int?
      if let pub = item["time_public"] as? String, pub.count >= 4, let y = Int(pub.prefix(4)) {
        publishYear = y
      }
      let file = item["file"] as? [String: Any]
      let mediaMid = (file?["media_mid"] as? String) ?? mid
      return Song(
        platform: .tx,
        songmid: mid,
        name: name,
        artist: artist.isEmpty ? "未知歌手" : artist,
        albumName: albumName,
        duration: duration,
        coverURL: cover,
        publishYear: publishYear,
        strMediaMid: mediaMid,
        qualities: ["128k", "320k", "flac"],
        credits: Artist.parse(singers, platform: .tx)
      )
    }
  }

  // MARK: - Kuwo Chart

  private func fetchKuwoChart(bangId: String) async throws -> [Song] {
    let urlStr = "https://kbangserver.kuwo.cn/ksong.s?from=pc&fmt=json&pn=0&rn=50&type=bang&data=content&id=\(bangId)&show_copyright_off=0&pcmp4=1&isbang=1"
    guard let url = URL(string: urlStr) else { return [] }
    var req = URLRequest(url: url)
    req.timeoutInterval = 14
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

    let (data, _) = try await URLSession.shared.data(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let list = root["musiclist"] as? [[String: Any]] else {
      return []
    }

    return list.compactMap { item -> Song? in
      guard let ridVal = item["id"] else { return nil }
      let rid = String(describing: ridVal)
      let name = (item["name"] as? String) ?? "未知歌曲"
      let artist = ((item["artist"] as? String) ?? "未知歌手").replacingOccurrences(of: "&", with: " / ")
      let album = (item["album"] as? String) ?? ""
      let duration = Double((item["duration"] as? String) ?? "") ?? (item["duration"] as? Double) ?? 0
      var cover = (item["pic"] as? String) ?? (item["albumpic"] as? String)
      if let c = cover, c.hasPrefix("http://") {
        cover = c.replacingOccurrences(of: "http://", with: "https://")
      }
      return Song(
        platform: .kw,
        songmid: rid,
        name: name,
        artist: artist,
        albumName: album,
        duration: duration,
        coverURL: cover,
        qualities: ["128k", "320k", "flac"]
      )
    }
  }

  // MARK: - Kugou Chart

  private func fetchKugouChart(rankId: String) async throws -> [Song] {
    let urlStr = "https://mobilecdnbj.kugou.com/api/v3/rank/song?version=9108&ranktype=1&plat=0&pagesize=50&area_code=1&page=1&rankid=\(rankId)&with_res_tag=0"
    guard let url = URL(string: urlStr) else { return [] }
    var req = URLRequest(url: url)
    req.timeoutInterval = 14
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

    let (data, _) = try await URLSession.shared.data(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let dataDict = root["data"] as? [String: Any],
          let list = dataDict["info"] as? [[String: Any]] else {
      return []
    }

    return list.compactMap { item -> Song? in
      guard let hash128 = item["hash"] as? String, !hash128.isEmpty else { return nil }
      let filename = (item["filename"] as? String) ?? ""
      let parts = filename.components(separatedBy: " - ")
      let artist = parts.count >= 2 ? parts[0].trimmingCharacters(in: .whitespaces) : "未知歌手"
      let name = parts.count >= 2 ? parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespaces) : filename
      let albumId = item["album_id"].map { String(describing: $0) }
      let duration = (item["duration"] as? Double) ?? Double((item["duration"] as? Int) ?? 0)

      var hashes: [String: String] = ["128k": hash128]
      var qualities = ["128k"]
      if let h320 = item["320hash"] as? String, !h320.isEmpty {
        hashes["320k"] = h320
        qualities.append("320k")
      }
      if let sq = item["sqhash"] as? String, !sq.isEmpty {
        hashes["flac"] = sq
        qualities.append("flac")
      }

      return Song(
        platform: .kg,
        songmid: hash128,
        name: name.isEmpty ? "未知歌曲" : name,
        artist: artist,
        albumName: (item["remark"] as? String) ?? "",
        albumId: albumId,
        duration: duration,
        hash: hash128,
        qualityHashes: hashes,
        qualities: qualities
      )
    }
  }
}
