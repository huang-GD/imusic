import Foundation

enum MusicPlatform: String, CaseIterable, Codable, Identifiable, Sendable {
  case wy
  case kw
  case tx
  case kg

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .wy: return "网易云"
    case .kw: return "酷我"
    case .tx: return "QQ音乐"
    case .kg: return "酷狗"
    }
  }

  var shortName: String {
    switch self {
    case .wy: return "网易"
    case .kw: return "酷我"
    case .tx: return "QQ"
    case .kg: return "酷狗"
    }
  }
}

enum AudioQuality: String, CaseIterable, Codable, Identifiable, Sendable {
  case q128k = "128k"
  case q320k = "320k"
  case flac = "flac"
  case flac24bit = "flac24bit"

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .q128k: return "128K"
    case .q320k: return "320K"
    case .flac: return "FLAC"
    case .flac24bit: return "Hi-Res"
    }
  }

  var badgeTitle: String {
    switch self {
    case .q128k: return "标准 · 128kbps"
    case .q320k: return "HQ 高品质 · 320kbps"
    case .flac: return "FLAC 无损"
    case .flac24bit: return "Hi-Res 24bit 无损"
    }
  }

  var fileExtension: String {
    switch self {
    case .q128k, .q320k: return "mp3"
    case .flac, .flac24bit: return "flac"
    }
  }

  var fallbackChain: [AudioQuality] {
    switch self {
    case .flac24bit: return [.flac24bit, .flac, .q320k, .q128k]
    case .flac: return [.flac, .q320k, .q128k]
    case .q320k: return [.q320k, .q128k]
    case .q128k: return [.q128k, .q320k]
    }
  }
}

enum PlayMode: String, Codable, Sendable {
  case smartShuffle
  case repeatOne

  var title: String {
    switch self {
    case .smartShuffle: return "智能随机"
    case .repeatOne: return "单曲循环"
    }
  }
}

enum MusicEra: String, CaseIterable, Codable, Identifiable, Sendable {
  case era80s = "80年代"
  case era90s = "90年代"
  case era00s = "00年代"
  case era10s = "10年代"
  case era20s = "20年代"
  case unknown = "经典"

  var id: String { rawValue }

  static func from(year: Int?) -> MusicEra {
    guard let year = year, year >= 1950 else { return .unknown }
    switch year {
    case ..<1990: return .era80s
    case 1990..<2000: return .era90s
    case 2000..<2010: return .era00s
    case 2010..<2020: return .era10s
    default: return .era20s
    }
  }
}

struct Song: Identifiable, Codable, Hashable, Sendable {
  let id: String
  let platform: MusicPlatform
  let songmid: String
  let name: String
  let artist: String
  let albumName: String
  let albumId: String?
  let duration: TimeInterval
  var coverURL: String?
  var publishYear: Int?
  var genreTags: [String]
  var strMediaMid: String?
  var hash: String?
  var qualityHashes: [String: String]
  var qualities: [String]
  var recommendReason: String?
  var chartRank: Int?
  var artistHit: Bool?
  var credits: [Artist]?

  init(
    platform: MusicPlatform,
    songmid: String,
    name: String,
    artist: String,
    albumName: String = "",
    albumId: String? = nil,
    duration: TimeInterval = 0,
    coverURL: String? = nil,
    publishYear: Int? = nil,
    genreTags: [String] = [],
    strMediaMid: String? = nil,
    hash: String? = nil,
    qualityHashes: [String: String] = [:],
    qualities: [String] = ["128k", "320k", "flac"],
    recommendReason: String? = nil,
    credits: [Artist]? = nil
  ) {
    self.id = "\(platform.rawValue)_\(songmid)"
    self.platform = platform
    self.songmid = songmid
    self.name = name
    self.artist = artist
    self.albumName = albumName
    self.albumId = albumId
    self.duration = duration
    self.coverURL = coverURL
    self.publishYear = publishYear
    self.genreTags = genreTags
    self.strMediaMid = strMediaMid
    self.hash = hash
    self.qualityHashes = qualityHashes
    self.qualities = qualities
    self.recommendReason = recommendReason
    self.credits = credits
  }

  var formattedDuration: String {
    guard duration.isFinite && duration > 0 else { return "--:--" }
    let total = Int(duration)
    return String(format: "%d:%02d", total / 60, total % 60)
  }

  var primaryArtists: [String] {
    if let credits, !credits.isEmpty { return credits.map(\.name) }
    return Self.splitArtists(artist)
  }

  static func splitArtists(_ artist: String) -> [String] {
    // Bare slashes and ampersands occur inside artist names. Do not manufacture
    // separate credits for AC/DC or Simon & Garfunkel from ambiguous Latin text.
    let range = NSRange(artist.startIndex..., in: artist)
    let separated = collaboration?.stringByReplacingMatches(
      in: artist, range: range, withTemplate: "、"
    ) ?? artist
    let parts = separated.components(separatedBy: CharacterSet(charactersIn: "、,，;；"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    return parts.isEmpty ? [artist] : parts
  }

  private static let collaboration = try? NSRegularExpression(
    pattern: #"(?i)\s+/\s+|\s+(?:feat\.?|ft\.?|featuring)\s+|(?<=\p{Han})\s*[/&＆]\s*(?=\p{Han})"#
  )

  /// Compare the full credit, independent of token boundaries. An ambiguous
  /// "A & B" string and two structured credits have the same fingerprint,
  /// without turning text fragments into artist identities.
  var normalizedTrackKey: String {
    let cleanTitle = Self.normalizeText(stripBracketedSuffix(name))
    let cleanArtist = Self.normalizeText(primaryArtists.joined())
    return "\(cleanTitle)|\(cleanArtist)"
  }

  private static let bracketed = try? NSRegularExpression(
    pattern: #"\([^)]*\)|（[^）]*）|\[[^\]]*\]|【[^】]*】"#
  )

  private func stripBracketedSuffix(_ input: String) -> String {
    Self.bracketed?.stringByReplacingMatches(
      in: input, range: NSRange(input.startIndex..., in: input), withTemplate: ""
    ) ?? input
  }

  private static func normalizeText(_ input: String) -> String {
    input
      .lowercased()
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .joined()
  }

  var bestQualityLabel: String {
    if qualities.contains("flac24bit") { return "Hi-Res" }
    if qualities.contains("flac") { return "FLAC" }
    if qualities.contains("320k") { return "320K" }
    return "128K"
  }

  /// Build LX Music v1/v2 compatible `musicInfo` payload.
  func toLXMusicInfo() -> [String: Any] {
    var typesArray: [[String: Any]] = []
    var typesMap: [String: [String: Any]] = [:]

    let effectiveQualities = qualities.isEmpty ? ["128k", "320k", "flac"] : qualities
    for q in effectiveQualities {
      var item: [String: Any] = ["type": q, "size": ""]
      var mapItem: [String: Any] = ["size": ""]
      if let h = qualityHashes[q], !h.isEmpty {
        item["hash"] = h
        mapItem["hash"] = h
      }
      typesArray.append(item)
      typesMap[q] = mapItem
    }

    var dict: [String: Any] = [
      "id": songmid,
      "songmid": songmid,
      "name": name,
      "singer": artist,
      "albumName": albumName,
      "interval": formattedDuration,
      "source": platform.rawValue,
      "img": coverURL ?? "",
      "types": typesArray,
      "_types": typesMap
    ]

    if let albumId = albumId {
      dict["albumId"] = albumId
    }
    if let mediaMid = strMediaMid {
      dict["strMediaMid"] = mediaMid
      dict["mediaMid"] = mediaMid
    }
    if let hash = hash {
      dict["hash"] = hash
    } else if platform == .kg {
      dict["hash"] = songmid
    }
    return dict
  }
}
