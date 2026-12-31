import Foundation

/// On-device rule-based classifier that infers music genre tags and approximate era
/// whenever platform search endpoints omit them.
enum SongMetadataClassifier {
  private struct ArtistHint {
    let genres: [String]
    let defaultYear: Int
  }

  private static let artistHints: [String: ArtistHint] = [
    "周杰伦": ArtistHint(genres: ["华语流行", "R&B"], defaultYear: 2005),
    "陈奕迅": ArtistHint(genres: ["粤语流行", "华语流行"], defaultYear: 2006),
    "林俊杰": ArtistHint(genres: ["华语流行", "R&B"], defaultYear: 2007),
    "王菲": ArtistHint(genres: ["华语流行", "另类流行"], defaultYear: 1998),
    "Beyond": ArtistHint(genres: ["粤语摇滚", "摇滚"], defaultYear: 1993),
    "张学友": ArtistHint(genres: ["粤语流行", "经典老歌"], defaultYear: 1994),
    "张国荣": ArtistHint(genres: ["粤语流行", "经典老歌"], defaultYear: 1989),
    "邓丽君": ArtistHint(genres: ["经典老歌", "华语流行"], defaultYear: 1984),
    "五月天": ArtistHint(genres: ["华语摇滚", "流行摇滚"], defaultYear: 2008),
    "陶喆": ArtistHint(genres: ["R&B", "华语流行"], defaultYear: 2002),
    "方大同": ArtistHint(genres: ["R&B", "灵魂乐"], defaultYear: 2009),
    "王力宏": ArtistHint(genres: ["华语流行", "R&B"], defaultYear: 2005),
    "孙燕姿": ArtistHint(genres: ["华语流行", "抒情"], defaultYear: 2003),
    "梁静茹": ArtistHint(genres: ["华语流行", "抒情"], defaultYear: 2005),
    "蔡依林": ArtistHint(genres: ["华语流行", "舞曲"], defaultYear: 2006),
    "邓紫棋": ArtistHint(genres: ["华语流行", "摇滚"], defaultYear: 2016),
    "薛之谦": ArtistHint(genres: ["华语流行", "抒情"], defaultYear: 2016),
    "毛不易": ArtistHint(genres: ["民谣", "华语流行"], defaultYear: 2018),
    "赵雷": ArtistHint(genres: ["民谣"], defaultYear: 2016),
    "李荣浩": ArtistHint(genres: ["华语流行", "民谣"], defaultYear: 2015),
    "许嵩": ArtistHint(genres: ["国风", "华语流行"], defaultYear: 2010),
    "林宥嘉": ArtistHint(genres: ["华语流行", "抒情"], defaultYear: 2011),
    "莫文蔚": ArtistHint(genres: ["华语流行", "抒情"], defaultYear: 2003),
    "告五人": ArtistHint(genres: ["独立流行", "华语摇滚"], defaultYear: 2021),
    "万能青年旅店": ArtistHint(genres: ["独立摇滚"], defaultYear: 2012),
    "草东没有派对": ArtistHint(genres: ["独立摇滚"], defaultYear: 2017),
    "周深": ArtistHint(genres: ["国风", "OST"], defaultYear: 2020),
    "单依纯": ArtistHint(genres: ["华语流行", "R&B"], defaultYear: 2022),
    "Taylor Swift": ArtistHint(genres: ["欧美流行"], defaultYear: 2019),
    "Coldplay": ArtistHint(genres: ["欧美摇滚", "流行摇滚"], defaultYear: 2008),
    "Adele": ArtistHint(genres: ["欧美流行", "灵魂乐"], defaultYear: 2015),
    "Ed Sheeran": ArtistHint(genres: ["欧美流行", "民谣"], defaultYear: 2017),
    "Bruno Mars": ArtistHint(genres: ["欧美流行", "R&B"], defaultYear: 2014),
    "The Weeknd": ArtistHint(genres: ["欧美流行", "R&B"], defaultYear: 2020),
    "YOASOBI": ArtistHint(genres: ["日系流行", "二次元"], defaultYear: 2021),
    "米津玄师": ArtistHint(genres: ["日系流行", "日系摇滚"], defaultYear: 2018),
    "久石让": ArtistHint(genres: ["轻音乐", "OST"], defaultYear: 2001)
  ]

  static func enrich(_ song: Song) -> Song {
    var updated = song
    var tags = Set(song.genreTags)

    for artist in song.primaryArtists {
      for (key, hint) in artistHints {
        if artist.localizedCaseInsensitiveContains(key) {
          hint.genres.forEach { tags.insert($0) }
          if updated.publishYear == nil {
            updated.publishYear = hint.defaultYear
          }
        }
      }
    }

    let combined = "\(song.name) \(song.albumName) \(song.artist)".lowercased()
    if combined.contains("粤语") || combined.contains("cantonese") { tags.insert("粤语流行") }
    if combined.contains("live") || combined.contains("现场") { tags.insert("Live现场") }
    if combined.contains("ost") || combined.contains("主题曲") || combined.contains("插曲") || combined.contains("片尾曲") { tags.insert("OST") }
    if combined.contains("dj") || combined.contains("remix") || combined.contains("电音") { tags.insert("电子") }
    if combined.contains("钢琴") || combined.contains("纯音乐") || combined.contains("轻音乐") || combined.contains("piano") { tags.insert("轻音乐") }
    if combined.contains("rap") || combined.contains("说唱") || combined.contains("hiphop") { tags.insert("说唱") }
    if combined.contains("摇滚") || combined.contains("rock") { tags.insert("摇滚") }
    if combined.contains("民谣") || combined.contains("folk") { tags.insert("民谣") }
    if combined.contains("r&b") || combined.contains("rnb") { tags.insert("R&B") }

    if tags.isEmpty {
      // Detect script language for fallback genre classification
      if isMostlyASCII(song.name) && isMostlyASCII(song.artist) {
        tags.insert("欧美流行")
      } else {
        tags.insert("华语流行")
      }
    }

    updated.genreTags = Array(tags).sorted()
    return updated
  }

  private static func isMostlyASCII(_ text: String) -> Bool {
    let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
    guard !letters.isEmpty else { return false }
    let asciiLetters = letters.filter { $0.isASCII }
    return Double(asciiLetters.count) / Double(letters.count) > 0.75
  }
}
