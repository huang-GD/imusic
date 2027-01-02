import Foundation

struct QQMusicProvider: MusicProvider {
  let platform: MusicPlatform = .tx

  func search(keyword: String, page: Int, limit: Int) async throws -> [Song] {
    guard let url = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg") else { return [] }

    let payload: [String: Any] = [
      "comm": [
        "ct": "19",
        "cv": "1859",
        "uin": "0"
      ],
      "req": [
        "method": "DoSearchForQQMusicDesktop",
        "module": "music.search.SearchCgiService",
        "param": [
          "grp": 1,
          "num_per_page": limit,
          "page_num": page,
          "query": keyword,
          "search_type": 0
        ]
      ]
    ]

    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 12
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
    req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)

    let data = try await searchData(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          (root["code"] as? Int ?? 0) == 0,
          let reqDict = root["req"] as? [String: Any],
          (reqDict["code"] as? Int ?? 0) == 0,
          let dataDict = reqDict["data"] as? [String: Any],
          let bodyDict = dataDict["body"] as? [String: Any],
          let songDict = bodyDict["song"] as? [String: Any],
          let list = songDict["list"] as? [[String: Any]] else {
      throw URLError(.cannotParseResponse)
    }

    return list.compactMap { item -> Song? in
      guard let mid = item["mid"] as? String, !mid.isEmpty else { return nil }
      let name = (item["name"] as? String) ?? (item["title"] as? String) ?? "未知歌曲"

      let singers = (item["singer"] as? [[String: Any]]) ?? []
      let artist = singers.compactMap { $0["name"] as? String }.joined(separator: " / ")

      let album = item["album"] as? [String: Any]
      let albumName = (album?["name"] as? String) ?? ""
      let albumMid = (album?["mid"] as? String) ?? ""
      let albumId = album?["id"].map { String(describing: $0) }
      let coverURL = albumMid.isEmpty
        ? nil
        : "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albumMid).jpg"

      let duration = (item["interval"] as? Double) ?? Double((item["interval"] as? Int) ?? 0)
      var publishYear: Int?
      if let pub = item["time_public"] as? String, pub.count >= 4, let y = Int(pub.prefix(4)) {
        publishYear = y
      }

      let fileDict = item["file"] as? [String: Any]
      let mediaMid = (fileDict?["media_mid"] as? String) ?? mid
      var qualities = ["128k"]
      if ((fileDict?["size_320mp3"] as? Int) ?? 0) > 0 { qualities.append("320k") }
      if ((fileDict?["size_flac"] as? Int) ?? 0) > 0 { qualities.append("flac") }
      if ((fileDict?["size_hires"] as? Int) ?? 0) > 0 { qualities.append("flac24bit") }
      if qualities.count == 1 { qualities = ["128k", "320k", "flac"] }

      return Song(
        platform: .tx,
        songmid: mid,
        name: name,
        artist: artist.isEmpty ? "未知歌手" : artist,
        albumName: albumName,
        albumId: albumId,
        duration: duration,
        coverURL: coverURL,
        publishYear: publishYear,
        strMediaMid: mediaMid,
        qualities: qualities,
        credits: Artist.parse(singers, platform: .tx)
      )
    }
  }

  func fetchLyric(for song: Song) async throws -> (lyric: String, tlyric: String?) {
    guard let url = URL(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=\(song.songmid)&format=json&nobase64=1") else {
      return ("", nil)
    }
    var req = URLRequest(url: url)
    req.timeoutInterval = 10
    req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
    let (data, _) = try await URLSession.shared.data(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return ("", nil)
    }
    let lyric = (root["lyric"] as? String) ?? ""
    let trans = root["trans"] as? String
    return (lyric, trans?.isEmpty == true ? nil : trans)
  }
}
