import Foundation

protocol MusicProvider: Sendable {
  var platform: MusicPlatform { get }
  func search(keyword: String, page: Int, limit: Int) async throws -> [Song]
  func searchArtists(keyword: String) async throws -> [Artist]
  func topSongs(for artist: Artist) async throws -> [Song]
  func fetchLyric(for song: Song) async throws -> (lyric: String, tlyric: String?)
}

extension MusicProvider {
  // Other providers can still expose artist pages through structured credits.
  func searchArtists(keyword: String) async throws -> [Artist] { [] }
  func topSongs(for artist: Artist) async throws -> [Song] { [] }

  func searchData(for request: URLRequest) async throws -> Data {
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
    else { throw URLError(.badServerResponse) }
    return data
  }
}

struct DiscoveryResult: Sendable {
  var songs: [Song] = []
  var artists: [Artist] = []
  var hadFailure = false
}

final class MusicSearchService: Sendable {
  private let providers: [MusicPlatform: any MusicProvider]

  init(providers: [MusicPlatform: any MusicProvider] = [
    .wy: NeteaseProvider(), .kw: KuwoProvider(), .tx: QQMusicProvider(), .kg: KugouProvider()
  ]) {
    self.providers = providers
  }

  func search(keyword: String, platform: MusicPlatform?, page: Int = 1, limit: Int = 20) async -> [Song] {
    await discover(keyword: keyword, platform: platform, page: page, limit: limit, includeArtists: false).songs
  }

  func discover(keyword: String, platform: MusicPlatform?, page: Int = 1,
                limit: Int = 24, includeArtists: Bool = true) async -> DiscoveryResult {
    let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return DiscoveryResult() }
    let targets = MusicPlatform.allCases.filter { platform == nil || $0 == platform }
    let count = platform == nil ? max(8, limit / 2) : limit
    var songsByPlatform: [MusicPlatform: [Song]] = [:]
    var response = DiscoveryResult()
    await withTaskGroup(of: DiscoveryResult.self) { group in
      for target in targets {
        guard let provider = providers[target] else { continue }
        group.addTask {
          do {
            let songs = try await provider.search(keyword: trimmed, page: page, limit: count)
            return DiscoveryResult(songs: songs.map(SongMetadataClassifier.enrich))
          } catch { return DiscoveryResult(hadFailure: true) }
        }
        if includeArtists {
          group.addTask {
            do { return DiscoveryResult(artists: try await provider.searchArtists(keyword: trimmed)) }
            catch { return DiscoveryResult(hadFailure: true) }
          }
        }
      }
      for await partial in group {
        if partial.hadFailure { response.hadFailure = true }
        response.artists += partial.artists
        for song in partial.songs { songsByPlatform[song.platform, default: []].append(song) }
      }
    }

    var ids = Set<String>()
    for index in 0..<(songsByPlatform.values.map(\.count).max() ?? 0) {
      for target in targets {
        if let list = songsByPlatform[target], index < list.count, ids.insert(list[index].id).inserted {
          response.songs.append(list[index])
        }
      }
    }
    if includeArtists {
      let query = Artist.normalize(trimmed)
      let candidates = response.artists + response.songs.flatMap(\.artists)
      var seen = Set<String>()
      let matching = candidates.filter {
        targets.contains($0.platform) && $0.normalizedName.contains(query) && seen.insert($0.id).inserted
      }
      response.artists = matching.filter { artist in
        artist.platformID != nil || !matching.contains {
          $0.platform == artist.platform && $0.normalizedName == artist.normalizedName && $0.platformID != nil
        }
      }.sorted { a, b in
        if (a.normalizedName == query) != (b.normalizedName == query) { return a.normalizedName == query }
        if (a.platformID != nil) != (b.platformID != nil) { return a.platformID != nil }
        return false
      }
    }
    return response
  }

  func artistPage(_ artist: Artist, known: [Song]) async -> DiscoveryResult {
    guard let provider = providers[artist.platform] else { return DiscoveryResult(hadFailure: true) }
    async let hot = try? provider.topSongs(for: artist)
    let first = try? await provider.search(keyword: artist.name, page: 1, limit: 30)
    let top = await hot
    var songs = (top ?? []) + (first ?? [])
    var failed = first == nil || top == nil
    if !Task.isCancelled, let first, first.count >= 30, artist.tracks(in: songs).count < 40 {
      do { songs += try await provider.search(keyword: artist.name, page: 2, limit: 30) }
      catch { failed = true }
    }
    let tracks = artist.tracks(in: songs + known)
    return DiscoveryResult(songs: tracks.map(SongMetadataClassifier.enrich), hadFailure: failed)
  }

  func fetchLyric(for song: Song) async -> (lyric: String, tlyric: String?)? {
    guard let provider = providers[song.platform] else { return nil }
    return try? await provider.fetchLyric(for: song)
  }
}
