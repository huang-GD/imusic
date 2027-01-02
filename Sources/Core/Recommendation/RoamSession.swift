import Foundation

/// A session owns its cursor and exclusions. Preloading only reserves a song.
/// Dropping a reservation never puts a consumed song back in the bag.
@MainActor
final class RoamSession {
  typealias Loader = @MainActor (Int, Set<String>) async -> [Song]
  let id: UUID
  let channel: RoamChannel
  private(set) var pending: [Song] = []
  private(set) var excluded: Set<String>
  private(set) var reserved: Song?
  private(set) var page: Int
  private var refill: Task<Void, Never>?
  private let load: Loader
  var onRefill: (() -> Void)?

  init(id: UUID = UUID(), channel: RoamChannel, excluded: Set<String>, initial: [Song] = [],
       page: Int = 0, load: @escaping Loader) {
    self.id = id
    self.channel = channel
    self.excluded = excluded
    self.page = page
    self.load = load
    append(initial)
  }

  private func append(_ songs: [Song]) {
    var keys = excluded.union(pending.map(\.normalizedTrackKey))
    for song in songs where SodaRoamService.isCleanOriginalTrack(song) {
      if keys.insert(song.normalizedTrackKey).inserted { pending.append(song) }
    }
  }

  func eligibleCount(avoiding blocked: Set<String>) -> Int {
    pending.lazy.filter { !blocked.contains($0.normalizedTrackKey) }.count
  }

  func reserve(avoiding blocked: Set<String> = [], using score: (Song) -> Double,
               random: () -> Double = { Double.random(in: 0..<1) }) -> Song? {
    if let reserved, !blocked.contains(reserved.normalizedTrackKey) { return reserved }
    release()
    let eligible = pending.filter { !blocked.contains($0.normalizedTrackKey) }
    guard !eligible.isEmpty else { return nil }
    let ranked = eligible.map { ($0, score($0)) }.sorted { $0.1 > $1.1 }
    let explore = random() < 0.1
    let range = explore ? ranked.count : min(3, ranked.count)
    let draw = random()
    let index = Int((explore ? draw : draw * draw) * Double(range))
    reserved = ranked[min(range - 1, index)].0
    return reserved
  }

  func release() { reserved = nil }

  func consume(_ song: Song) {
    let key = song.normalizedTrackKey
    excluded.insert(key)
    pending.removeAll { $0.normalizedTrackKey == key }
    if reserved?.normalizedTrackKey == key { release() }
  }

  @discardableResult
  func refillIfNeeded(avoiding blocked: Set<String> = []) -> Task<Void, Never>? {
    if let refill { return refill }
    guard eligibleCount(avoiding: blocked) < 8 else { return nil }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.refill = nil }
      for _ in 0..<2 {
        guard !Task.isCancelled else { return }
        let cursor = self.page
        self.page += 1
        let blocked = self.excluded.union(self.pending.map(\.normalizedTrackKey))
        let batch = await self.load(cursor, blocked)
        guard !Task.isCancelled else { return }
        let before = self.pending.count
        self.append(batch)
        if self.pending.count > before { break }
      }
      self.onRefill?()
    }
    refill = task
    return task
  }

  func cancel() {
    refill?.cancel()
    onRefill = nil
    release()
  }
}

@MainActor
struct RoamTaste {
  let seeds: [Song]
  let artists: [String]
  let genres: [String]
  let recent: Set<String>
  private let favoriteKeys: Set<String>
  private let favoriteArtists: Set<String>
  private let skippedArtists: Set<String>
  private let profile: TasteProfileStore

  init(profile: TasteProfileStore, favorites: [Song], history: [Song]) {
    self.profile = profile
    let events = profile.events.suffix(100).reversed().filter { $0.positiveSignal != true }
    var seen = Set<String>()
    let latest = events.filter { seen.insert($0.key).inserted }
    let skips = latest.filter(\.quickSkip)
    let skipKeys = Set(skips.map(\.key))
    let disliked = Set(skips.prefix(8).flatMap(\.artists))
    skippedArtists = disliked
    recent = Set(history.prefix(60).map(\.normalizedTrackKey))
      .union(latest.prefix(60).map(\.key)).union(skipKeys)

    let completed = Set(latest.filter {
      $0.completionRatio >= 0.75 || $0.listenedSeconds >= 120
    }.map(\.key))
    let liked = favorites.filter { !skipKeys.contains($0.normalizedTrackKey) }
    favoriteKeys = Set(liked.map(\.normalizedTrackKey))
    favoriteArtists = Set(liked.flatMap(\.primaryArtists))
    let listened = history.filter { completed.contains($0.normalizedTrackKey) }
    let positive = SmartShuffleEngine.deduplicate(Array(listened.prefix(5)) + Array(liked.prefix(12)))
    seeds = positive
    var names = Set<String>()
    artists = (profile.summary.topArtists.map(\.name) + positive.flatMap(\.primaryArtists))
      .filter { !disliked.contains($0) && names.insert($0).inserted }
    genres = profile.summary.topGenres.map(\.name) + positive.prefix(3).flatMap {
      SongMetadataClassifier.enrich($0).genreTags
    }
  }

  func score(_ song: Song, channel: RoamChannel, current: Song?,
             intent: SmartShuffleEngine.SessionIntent) -> Double {
    let names = Set(song.primaryArtists)
    let affinity = names.map { profile.artistAffinity(for: $0) }.max() ?? 0
    let genre = song.genreTags.map { profile.genreAffinity(for: $0) }.max() ?? 0
    let era = profile.eraAffinity(for: MusicEra.from(year: song.publishYear))
    let chartHeat = song.chartRank.map { 1 / (1 + Double($0 - 1) / 25) } ?? 0
    let heat = max(chartHeat, song.artistHit == true ? 0.65 : 0)
    var value = (channel == .favoriteArtists ? 4 : 2) * affinity + 1.3 * genre
    value += (channel == .goldenEra ? 3 : 0.5) * era
    value += heat * (2 + max(0, affinity + genre))
    if favoriteKeys.contains(song.normalizedTrackKey) { value += 1 }
    if !names.isDisjoint(with: favoriteArtists) { value += channel == .favoriteArtists ? 3 : 1 }
    if !names.isDisjoint(with: intent.likedArtists) { value += 1 }
    if !names.isDisjoint(with: skippedArtists) || !names.isDisjoint(with: intent.skippedArtists) {
      value -= 4
    }
    for tag in song.genreTags {
      value += min(0.6, Double(intent.likedGenres[tag, default: 0]) * 0.2)
      value -= min(1, Double(intent.skippedGenres[tag, default: 0]) * 0.3)
    }
    if !names.isDisjoint(with: current?.primaryArtists ?? []) { value -= 2 }
    return value
  }
}
