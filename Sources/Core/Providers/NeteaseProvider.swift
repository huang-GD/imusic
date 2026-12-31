import Foundation

struct NeteaseProvider: MusicProvider {
  let platform: MusicPlatform = .wy

  func search(keyword: String, page: Int, limit: Int) async throws -> [Song] {
    let offset = max(0, (page - 1) * limit)
    guard let url = URL(string: "https://music.163.com/api/cloudsearch/pc") else { return [] }

    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 12
    req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

    let encodedKeyword = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
    let bodyStr = "s=\(encodedKeyword)&type=1&offset=\(offset)&limit=\(limit)&total=true"
    req.httpBody = Data(bodyStr.utf8)

    let (data, _) = try await URLSession.shared.data(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let result = root["result"] as? [String: Any],
          let rawSongs = result["songs"] as? [[String: Any]] else {
      return []
    }

    return rawSongs.compactMap { item -> Song? in
      guard let idNum = item["id"] else { return nil }
      let songmid = String(describing: idNum)
      let name = (item["name"] as? String) ?? "未知歌曲"

      let artistsArr = (item["ar"] as? [[String: Any]]) ?? (item["artists"] as? [[String: Any]]) ?? []
      let artistName = artistsArr.compactMap { $0["name"] as? String }.joined(separator: " / ")

      let albumDict = (item["al"] as? [String: Any]) ?? (item["album"] as? [String: Any])
      let albumName = (albumDict?["name"] as? String) ?? ""
      let albumId = albumDict?["id"].map { String(describing: $0) }
      var coverURL = albumDict?["picUrl"] as? String
      if let c = coverURL, c.hasPrefix("http://") {
        coverURL = c.replacingOccurrences(of: "http://", with: "https://")
      }

      let dtMs = (item["dt"] as? Double) ?? (item["duration"] as? Double) ?? 0
      let duration = dtMs > 1000 ? dtMs / 1000.0 : dtMs

      var publishYear: Int?
      if let pubMs = item["publishTime"] as? Double, pubMs > 0 {
        let date = Date(timeIntervalSince1970: pubMs / 1000.0)
        publishYear = Calendar.current.component(.year, from: date)
      }

      var qualities = ["128k"]
      if item["h"] != nil || item["m"] != nil { qualities.append("320k") }
      if item["sq"] != nil { qualities.append("flac") }
      if item["hr"] != nil { qualities.append("flac24bit") }
      if qualities.count == 1 { qualities = ["128k", "320k", "flac"] }

      return Song(
        platform: .wy,
        songmid: songmid,
        name: name,
        artist: artistName.isEmpty ? "未知歌手" : artistName,
        albumName: albumName,
        albumId: albumId,
        duration: duration,
        coverURL: coverURL,
        publishYear: publishYear,
        qualities: qualities
      )
    }
  }

  func fetchLyric(for song: Song) async throws -> (lyric: String, tlyric: String?) {
    guard let url = URL(string: "https://music.163.com/api/song/lyric?id=\(song.songmid)&lv=1&kv=1&tv=-1") else {
      return ("", nil)
    }
    var req = URLRequest(url: url)
    req.timeoutInterval = 10
    req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
    let (data, _) = try await URLSession.shared.data(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return ("", nil)
    }
    let lrc = (root["lrc"] as? [String: Any])?["lyric"] as? String ?? ""
    let tlyric = (root["tlyric"] as? [String: Any])?["lyric"] as? String
    return (lrc, tlyric)
  }
}
