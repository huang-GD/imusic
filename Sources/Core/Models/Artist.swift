import Foundation

struct Artist: Identifiable, Hashable, Codable, Sendable {
  let platform: MusicPlatform
  let platformID: String?
  let name: String

  var id: String { platform.rawValue + (platformID.map { ":id:" + $0 } ?? ":name:" + normalizedName) }
  var normalizedName: String { Self.normalize(name) }

  static func normalize(_ name: String) -> String {
    name.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
      .components(separatedBy: .whitespacesAndNewlines).joined()
  }

  static func parse(_ rows: [[String: Any]], platform: MusicPlatform) -> [Artist] {
    rows.compactMap { row in
      guard let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !name.isEmpty, name != "未知歌手" else { return nil }
      let mid = identifier(row["mid"]) ?? identifier(row["id"])
      return Artist(platform: platform, platformID: mid, name: name)
    }
  }

  static func identifier(_ raw: Any?) -> String? {
    let value = (raw as? String) ?? (raw as? NSNumber)?.stringValue ?? ""
    guard value != "0", !value.isEmpty, value.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
    return value
  }

  static func fromText(_ text: String, platform: MusicPlatform, soloID: Any? = nil) -> [Artist] {
    let names = Song.splitArtists(text).filter { !$0.isEmpty && $0 != "未知歌手" }
    let id = names.count == 1 ? identifier(soloID) : nil
    return names.map { Artist(platform: platform, platformID: id, name: $0) }
  }

  func includes(_ song: Song) -> Bool {
    guard platform == song.platform else { return false }
    return song.artists.contains { credit in
      guard credit.platform == platform else { return false }
      if let platformID { return credit.platformID == platformID }
      return credit.platformID == nil && credit.normalizedName == normalizedName
    }
  }

  func tracks(in songs: [Song]) -> [Song] {
    var keys = Set<String>()
    return songs.filter { includes($0) && keys.insert($0.normalizedTrackKey).inserted }
  }

  func next(in songs: [Song], after current: Song?, avoiding blocked: Set<String> = []) -> Song? {
    let list = tracks(in: songs)
    guard !list.isEmpty else { return nil }
    let index = list.firstIndex(where: { $0.id == current?.id }) ?? -1
    for offset in 1...list.count {
      let candidate = list[(index + offset) % list.count]
      if list.count > 1 && candidate.id == current?.id { continue }
      if !blocked.contains(candidate.normalizedTrackKey) { return candidate }
    }
    return nil
  }
}

extension Song {
  var artists: [Artist] {
    if let credits, !credits.isEmpty { return credits }
    return Artist.fromText(artist, platform: platform)
  }
}
