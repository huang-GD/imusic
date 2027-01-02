import Foundation

struct KugouProvider: MusicProvider {
  let platform: MusicPlatform = .kg

  func search(keyword: String, page: Int, limit: Int) async throws -> [Song] {
    let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? keyword
    let urlStr = "https://mobilecdn.kugou.com/api/v3/search/song?format=json&keyword=\(encoded)&page=\(page)&pagesize=\(limit)&showtype=1"
    guard let url = URL(string: urlStr) else { throw URLError(.badURL) }

    var req = URLRequest(url: url)
    req.timeoutInterval = 12
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

    let data = try await searchData(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let dataDict = root["data"] as? [String: Any],
          let infoList = dataDict["info"] as? [[String: Any]] else {
      throw URLError(.cannotParseResponse)
    }

    return infoList.compactMap { item -> Song? in
      guard let hash128 = item["hash"] as? String, !hash128.isEmpty else { return nil }
      let name = (item["songname"] as? String) ?? (item["filename"] as? String) ?? "未知歌曲"
      let artist = ((item["singername"] as? String) ?? "未知歌手").replacingOccurrences(of: "、", with: " / ")
      let albumName = (item["album_name"] as? String) ?? ""
      let albumId = item["album_id"].map { String(describing: $0) }
      let duration = (item["duration"] as? Double) ?? Double((item["duration"] as? Int) ?? 0)

      var qualityHashes: [String: String] = ["128k": hash128]
      var qualities = ["128k"]
      if let h320 = item["320hash"] as? String, !h320.isEmpty {
        qualityHashes["320k"] = h320
        qualities.append("320k")
      }
      if let sqHash = item["sqhash"] as? String, !sqHash.isEmpty {
        qualityHashes["flac"] = sqHash
        qualities.append("flac")
      }
      if let hiResHash = item["highhash"] as? String, !hiResHash.isEmpty {
        qualityHashes["flac24bit"] = hiResHash
        qualities.append("flac24bit")
      }

      return Song(
        platform: .kg,
        songmid: hash128,
        name: name,
        artist: artist,
        albumName: albumName,
        albumId: albumId,
        duration: duration,
        coverURL: nil,
        publishYear: nil,
        hash: hash128,
        qualityHashes: qualityHashes,
        qualities: qualities,
        credits: Artist.fromText(artist, platform: .kg, soloID: item["singerid"])
      )
    }
  }

  func fetchLyric(for song: Song) async throws -> (lyric: String, tlyric: String?) {
    let hash = song.hash ?? song.songmid
    guard let searchURL = URL(string: "https://krcs.kugou.com/search?ver=1&man=yes&client=mobi&hash=\(hash)") else {
      return ("", nil)
    }
    let (searchData, _) = try await URLSession.shared.data(from: searchURL)
    guard let searchRoot = try JSONSerialization.jsonObject(with: searchData) as? [String: Any],
          let candidates = searchRoot["candidates"] as? [[String: Any]],
          let first = candidates.first,
          let id = first["id"].map({ String(describing: $0) }),
          let accesskey = first["accesskey"] as? String,
          let dlURL = URL(string: "https://lyrics.kugou.com/download?ver=1&client=pc&id=\(id)&accesskey=\(accesskey)&fmt=lrc&charset=utf8") else {
      return ("", nil)
    }

    let (dlData, _) = try await URLSession.shared.data(from: dlURL)
    guard let dlRoot = try JSONSerialization.jsonObject(with: dlData) as? [String: Any],
          let contentB64 = dlRoot["content"] as? String,
          let decoded = Data(base64Encoded: contentB64),
          let lrc = String(data: decoded, encoding: .utf8) else {
      return ("", nil)
    }
    return (lrc, nil)
  }
}
