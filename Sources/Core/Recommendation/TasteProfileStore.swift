import Foundation

struct ListeningEvent: Codable, Sendable {
  let songId: String
  let songName: String
  let artists: [String]
  let genres: [String]
  let era: MusicEra
  let listenedSeconds: TimeInterval
  let songDuration: TimeInterval
  let completionRatio: Double
  let isRepeatPlay: Bool
  let timestamp: Date
}

struct TasteMetricItem: Identifiable, Sendable {
  let id: String
  let name: String
  let score: Double
  let minutes: Double
  let ratio: Double
}

struct TasteSummary: Sendable {
  let totalListeningMinutes: Double
  let totalTracksListened: Int
  let topArtists: [TasteMetricItem]
  let topGenres: [TasteMetricItem]
  let eraDistribution: [(era: MusicEra, ratio: Double)]

  var isEmpty: Bool {
    totalTracksListened == 0
  }

  static let empty = TasteSummary(
    totalListeningMinutes: 0,
    totalTracksListened: 0,
    topArtists: [],
    topGenres: [],
    eraDistribution: []
  )
}

/// On-device taste profiling engine: summarizes preferred artists, music styles/genres,
/// and release eras from actual listening duration, completion ratio, skips, and likes.
@MainActor
final class TasteProfileStore: ObservableObject {
  @Published private(set) var events: [ListeningEvent] = []
  @Published private(set) var summary: TasteSummary = .empty

  private let storeURL: URL
  private var artistScoreCache: [String: Double] = [:]
  private var genreScoreCache: [String: Double] = [:]
  private var eraScoreCache: [MusicEra: Double] = [:]
  private var songScoreCache: [String: Double] = [:]

  init(directory: URL? = nil) {
    let baseDir = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    self.storeURL = baseDir.appendingPathComponent("taste_profile.json")
    load()
    recomputeSummary()
  }

  /// Record listening session when a track finishes, loops, or gets skipped.
  func recordListening(
    song: Song,
    listenedSeconds: TimeInterval,
    duration: TimeInterval,
    isRepeatPlay: Bool = false
  ) {
    guard listenedSeconds >= 3 else { return }
    let enriched = SongMetadataClassifier.enrich(song)
    let effectiveDuration = max(duration, song.duration, listenedSeconds, 1)
    let ratio = min(1.0, max(0.0, listenedSeconds / effectiveDuration))

    let event = ListeningEvent(
      songId: enriched.id,
      songName: enriched.name,
      artists: enriched.primaryArtists,
      genres: enriched.genreTags,
      era: MusicEra.from(year: enriched.publishYear),
      listenedSeconds: listenedSeconds,
      songDuration: effectiveDuration,
      completionRatio: ratio,
      isRepeatPlay: isRepeatPlay,
      timestamp: Date()
    )

    events.append(event)
    if events.count > 1500 {
      events.removeFirst(events.count - 1500)
    }
    save()
    recomputeSummary()
  }

  /// Boost affinity when the user explicitly favorites or downloads a song.
  func recordPositiveSignal(song: Song, weightSeconds: TimeInterval) {
    let enriched = SongMetadataClassifier.enrich(song)
    let event = ListeningEvent(
      songId: enriched.id,
      songName: enriched.name,
      artists: enriched.primaryArtists,
      genres: enriched.genreTags,
      era: MusicEra.from(year: enriched.publishYear),
      listenedSeconds: weightSeconds,
      songDuration: max(enriched.duration, weightSeconds, 180),
      completionRatio: 1.0,
      isRepeatPlay: false,
      timestamp: Date()
    )
    events.append(event)
    save()
    recomputeSummary()
  }

  func resetProfile() {
    events.removeAll()
    save()
    recomputeSummary()
  }

  func artistAffinity(for artist: String) -> Double {
    artistScoreCache[artist] ?? 0
  }

  func genreAffinity(for genre: String) -> Double {
    genreScoreCache[genre] ?? 0
  }

  func eraAffinity(for era: MusicEra) -> Double {
    eraScoreCache[era] ?? 0
  }

  func songAffinity(for songId: String) -> Double {
    songScoreCache[songId] ?? 0
  }

  private func recomputeSummary() {
    var artistScores: [String: Double] = [:]
    var artistMinutes: [String: Double] = [:]
    var genreScores: [String: Double] = [:]
    var genreMinutes: [String: Double] = [:]
    var eraScores: [MusicEra: Double] = [:]
    var songScores: [String: Double] = [:]

    var totalSeconds: TimeInterval = 0
    let now = Date()

    for ev in events {
      let daysAgo = max(0, now.timeIntervalSince(ev.timestamp) / 86_400.0)
      let decay = exp(-daysAgo / 30.0)

      // Positive reward for long dwell & completion; negative penalty for quick skips.
      var baseWeight: Double
      if ev.completionRatio >= 0.80 || ev.listenedSeconds >= 120 {
        baseWeight = 3.0 + min(ev.listenedSeconds / 60.0, 5.0) * 0.5
      } else if ev.completionRatio >= 0.40 || ev.listenedSeconds >= 45 {
        baseWeight = 1.2 + (ev.listenedSeconds / 60.0) * 0.3
      } else if ev.listenedSeconds <= 15 && !ev.isRepeatPlay {
        baseWeight = -1.5
      } else {
        baseWeight = 0.3
      }

      if ev.isRepeatPlay {
        baseWeight += 2.0
      }

      let weighted = baseWeight * decay
      let mins = ev.listenedSeconds / 60.0
      if ev.listenedSeconds >= 15 {
        totalSeconds += ev.listenedSeconds
      }

      songScores[ev.songId, default: 0] += weighted
      for artist in ev.artists {
        artistScores[artist, default: 0] += weighted
        if ev.listenedSeconds >= 15 { artistMinutes[artist, default: 0] += mins }
      }
      for genre in ev.genres {
        genreScores[genre, default: 0] += weighted
        if ev.listenedSeconds >= 15 { genreMinutes[genre, default: 0] += mins }
      }
      if ev.era != .unknown {
        eraScores[ev.era, default: 0] += max(0, weighted)
      }
    }

    self.artistScoreCache = normalizePositive(artistScores)
    self.genreScoreCache = normalizePositive(genreScores)
    self.eraScoreCache = normalizePositiveEra(eraScores)
    self.songScoreCache = songScores

    let sortedArtists = artistScores
      .filter { $0.value > 0 }
      .sorted { $0.value > $1.value }
    let totalArtistScore = max(sortedArtists.map(\.value).reduce(0, +), 0.001)
    let topArtists = sortedArtists.prefix(5).map { k, v in
      TasteMetricItem(id: k, name: k, score: v, minutes: artistMinutes[k] ?? 0, ratio: v / totalArtistScore)
    }

    let sortedGenres = genreScores
      .filter { $0.value > 0 }
      .sorted { $0.value > $1.value }
    let totalGenreScore = max(sortedGenres.map(\.value).reduce(0, +), 0.001)
    let topGenres = sortedGenres.prefix(5).map { k, v in
      TasteMetricItem(id: k, name: k, score: v, minutes: genreMinutes[k] ?? 0, ratio: v / totalGenreScore)
    }

    let trackedEras: [MusicEra] = [.era80s, .era90s, .era00s, .era10s, .era20s]
    let totalEraScore = max(trackedEras.map { eraScores[$0] ?? 0 }.reduce(0, +), 0.001)
    let eraDist = trackedEras.compactMap { era -> (MusicEra, Double)? in
      let s = eraScores[era] ?? 0
      guard s > 0 else { return nil }
      return (era, s / totalEraScore)
    }

    self.summary = TasteSummary(
      totalListeningMinutes: totalSeconds / 60.0,
      totalTracksListened: events.filter { $0.listenedSeconds >= 15 }.count,
      topArtists: topArtists,
      topGenres: topGenres,
      eraDistribution: eraDist
    )
  }

  private func normalizePositive(_ map: [String: Double]) -> [String: Double] {
    let maxVal = map.values.filter { $0 > 0 }.max() ?? 1.0
    guard maxVal > 0 else { return [:] }
    var out: [String: Double] = [:]
    for (k, v) in map {
      out[k] = max(-0.5, min(1.0, v / maxVal))
    }
    return out
  }

  private func normalizePositiveEra(_ map: [MusicEra: Double]) -> [MusicEra: Double] {
    let maxVal = map.values.filter { $0 > 0 }.max() ?? 1.0
    guard maxVal > 0 else { return [:] }
    var out: [MusicEra: Double] = [:]
    for (k, v) in map {
      out[k] = max(0, min(1.0, v / maxVal))
    }
    return out
  }

  private func load() {
    guard let data = try? Data(contentsOf: storeURL),
          let decoded = try? JSONDecoder().decode([ListeningEvent].self, from: data) else {
      return
    }
    events = decoded
  }

  private func save() {
    guard let data = try? JSONEncoder().encode(events) else { return }
    try? data.write(to: storeURL, options: .atomic)
  }
}
