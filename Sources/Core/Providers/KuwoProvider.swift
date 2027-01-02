import Foundation

struct KuwoProvider: MusicProvider {
  let platform: MusicPlatform = .kw

  func search(keyword: String, page: Int, limit: Int) async throws -> [Song] {
    let pn = max(0, page - 1)
    let encoded = keyword.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? keyword
    let urlStr = "https://search.kuwo.cn/r.s?client=kt&all=\(encoded)&pn=\(pn)&rn=\(limit)&uid=794762570&ver=kwplayer_ar_9.2.2.1&vipver=1&show_copyright_off=1&newver=1&ft=music&cluster=0&strategy=2012&encoding=utf8&rformat=json&vermerge=1&mobi=1&issubtitle=1"
    guard let url = URL(string: urlStr) else { throw URLError(.badURL) }

    var req = URLRequest(url: url)
    req.timeoutInterval = 12
    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

    let data = try await searchData(for: req)
    // Kuwo occasionally returns single-quoted keys; handle standard JSON first.
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let abslist = root["abslist"] as? [[String: Any]] else {
      throw URLError(.cannotParseResponse)
    }

    return abslist.compactMap { item -> Song? in
      guard let rawRid = item["MUSICRID"] as? String else { return nil }
      let rid = rawRid.replacingOccurrences(of: "MUSIC_", with: "")
      guard !rid.isEmpty else { return nil }

      let name = decodeHTML((item["SONGNAME"] as? String) ?? (item["NAME"] as? String) ?? "未知歌曲")
      let artist = decodeHTML((item["ARTIST"] as? String) ?? "未知歌手").replacingOccurrences(of: "&", with: " / ")
      let albumName = decodeHTML((item["ALBUM"] as? String) ?? "")
      let albumId = item["ALBUMID"].map { String(describing: $0) }
      let duration = Double((item["DURATION"] as? String) ?? "") ?? (item["DURATION"] as? Double) ?? 0

      var coverURL: String?
      if let pic = item["hts_MVPIC"] as? String, !pic.isEmpty {
        coverURL = pic.replacingOccurrences(of: "http://", with: "https://")
      } else if let shortPic = item["web_albumpic_short"] as? String, !shortPic.isEmpty {
        coverURL = "https://img4.kuwo.cn/star/albumcover/\(shortPic)"
      }

      var publishYear: Int?
      if let dateStr = item["RELEASEDATE"] as? String, dateStr.count >= 4,
         let year = Int(dateStr.prefix(4)) {
        publishYear = year
      }

      var qualities = ["128k", "320k", "flac"]
      if let info = item["N_MINFO"] as? String, info.contains("2000kflac") || info.contains("flac") {
        if !qualities.contains("flac") { qualities.append("flac") }
      }

      return Song(
        platform: .kw,
        songmid: rid,
        name: name,
        artist: artist,
        albumName: albumName,
        albumId: albumId,
        duration: duration,
        coverURL: coverURL,
        publishYear: publishYear,
        qualities: qualities,
        credits: Artist.fromText(artist, platform: .kw, soloID: item["ARTISTID"])
      )
    }
  }

  func fetchLyric(for song: Song) async throws -> (lyric: String, tlyric: String?) {
    guard let url = URL(string: "https://m.kuwo.cn/newh5/singles/songinfoandlrc?musicId=\(song.songmid)&httpsStatus=1") else {
      return ("", nil)
    }
    var req = URLRequest(url: url)
    req.timeoutInterval = 10
    let (data, _) = try await URLSession.shared.data(for: req)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let dataDict = root["data"] as? [String: Any],
          let lrcList = dataDict["lrclist"] as? [[String: Any]] else {
      return ("", nil)
    }

    var lines: [String] = []
    for entry in lrcList {
      guard let text = entry["lineLyric"] as? String,
            let timeStr = entry["time"] as? String,
            let sec = Double(timeStr) else { continue }
      let mins = Int(sec) / 60
      let rem = sec - Double(mins * 60)
      lines.append(String(format: "[%02d:%05.2f]%@", mins, rem, text))
    }
    return (lines.joined(separator: "\n"), nil)
  }

  private func decodeHTML(_ str: String) -> String {
    str
      .replacingOccurrences(of: "&nbsp;", with: " ")
      .replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&apos;", with: "'")
      .replacingOccurrences(of: "&#39;", with: "'")
  }
}
