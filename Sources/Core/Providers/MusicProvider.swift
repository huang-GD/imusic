import Foundation

protocol MusicProvider: Sendable {
  var platform: MusicPlatform { get }
  func search(keyword: String, page: Int, limit: Int) async throws -> [Song]
  func fetchLyric(for song: Song) async throws -> (lyric: String, tlyric: String?)
}

final class MusicSearchService: Sendable {
  private let providers: [MusicPlatform: any MusicProvider]

  init() {
    self.providers = [
      .wy: NeteaseProvider(),
      .kw: KuwoProvider(),
      .tx: QQMusicProvider(),
      .kg: KugouProvider()
    ]
  }

  func search(keyword: String, platform: MusicPlatform?, page: Int = 1, limit: Int = 20) async -> [Song] {
    let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }

    if let target = platform, let provider = providers[target] {
      let songs = (try? await provider.search(keyword: trimmed, page: page, limit: limit)) ?? []
      return songs.map { SongMetadataClassifier.enrich($0) }
    }

    // Aggregate across all 4 platforms concurrently, isolating failures per platform.
    let allPlatforms = MusicPlatform.allCases
    let grouped = await withTaskGroup(of: (MusicPlatform, [Song]).self) { group in
      for p in allPlatforms {
        guard let provider = providers[p] else { continue }
        group.addTask {
          let result = (try? await provider.search(keyword: trimmed, page: page, limit: max(8, limit / 2))) ?? []
          return (p, result.map { SongMetadataClassifier.enrich($0) })
        }
      }
      var map: [MusicPlatform: [Song]] = [:]
      for await (p, songs) in group {
        map[p] = songs
      }
      return map
    }

    // Interleave results across platforms so the user gets balanced coverage.
    var merged: [Song] = []
    let maxLen = grouped.values.map(\.count).max() ?? 0
    for idx in 0..<maxLen {
      for p in allPlatforms {
        if let list = grouped[p], idx < list.count {
          merged.append(list[idx])
        }
      }
    }
    return merged
  }

  func fetchLyric(for song: Song) async -> (lyric: String, tlyric: String?)? {
    guard let provider = providers[song.platform] else { return nil }
    return try? await provider.fetchLyric(for: song)
  }
}
