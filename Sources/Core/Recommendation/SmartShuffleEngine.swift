import Foundation

enum RoamChannel: String, CaseIterable, Identifiable, Sendable {
  case comprehensive
  case favoriteArtists
  case goldenEra
  case freshExplore

  var id: String { rawValue }

  var title: String {
    switch self {
    case .comprehensive: return "✦ 综合品味漫游"
    case .favoriteArtists: return "偏爱歌手专场"
    case .goldenEra: return "黄金年代怀旧"
    case .freshExplore: return "灵感新歌探索"
    }
  }

  var subtitle: String {
    switch self {
    case .comprehensive: return "歌手 + 风格 + 年代 综合加权"
    case .favoriteArtists: return "围绕你听得最久的歌手联播"
    case .goldenEra: return "重温你最偏爱年代的经典曲目"
    case .freshExplore: return "同风格高匹配未听好歌发现"
    }
  }
}

/// Taste-aware smart shuffle algorithm combining artist, genre, era, completion history,
/// cooldown diversity, and 20% exploration.
@MainActor
enum SmartShuffleEngine {
  struct Selection {
    let song: Song
    let reason: String
  }

  static func pickNext(
    from candidates: [Song],
    current: Song?,
    recentSongIDs: [String],
    favoriteIDs: Set<String>,
    profile: TasteProfileStore
  ) -> Selection? {
    let pool = candidates.filter { $0.id != current?.id }
    guard !pool.isEmpty else { return current.map { Selection(song: $0, reason: "✦ 继续聆听") } }

    // 20% exploration chance when pool is sufficiently large
    let explore = Double.random(in: 0..<1) < 0.20 && pool.count > 3

    let recentSet = Set(recentSongIDs.suffix(8))
    let currentArtists = Set(current?.primaryArtists ?? [])

    var scored: [(song: Song, weight: Double, reason: String)] = []
    for rawSong in pool {
      let song = SongMetadataClassifier.enrich(rawSong)
      let artistScore = song.primaryArtists.map { profile.artistAffinity(for: $0) }.max() ?? 0
      let genreScore = song.genreTags.map { profile.genreAffinity(for: $0) }.max() ?? 0
      let era = MusicEra.from(year: song.publishYear)
      let eraScore = profile.eraAffinity(for: era)
      let historyScore = max(-0.5, min(1.0, profile.songAffinity(for: song.id) / 8.0))
      let favBonus = favoriteIDs.contains(song.id) ? 0.35 : 0.0

      // Core taste score: 40% Artist + 25% Genre + 15% Era + 20% History & Favorites
      var composite = 0.40 * artistScore
        + 0.25 * genreScore
        + 0.15 * eraScore
        + 0.20 * min(1.0, historyScore + favBonus)

      // Cooldown penalties to prevent immediate repetition or artist fatigue
      if recentSet.contains(song.id) {
        composite -= 0.75
      }
      if !currentArtists.isEmpty && !currentArtists.isDisjoint(with: Set(song.primaryArtists)) {
        composite -= 0.30
      }

      let weight: Double
      if explore {
        // Exploration favors less-recently-played items while avoiding strongly disliked tracks
        let novelty = recentSet.contains(song.id) ? 0.15 : 1.0
        weight = max(0.05, novelty * (historyScore < -0.2 ? 0.2 : 1.0))
      } else {
        weight = max(0.05, exp(composite * 2.2))
      }

      let reason = buildReason(
        song: song,
        era: era,
        artistScore: artistScore,
        genreScore: genreScore,
        eraScore: eraScore,
        isFav: favoriteIDs.contains(song.id),
        isExplore: explore
      )
      scored.append((song, weight, reason))
    }

    // Weighted roulette selection
    let totalWeight = scored.map(\.weight).reduce(0, +)
    var threshold = Double.random(in: 0..<max(totalWeight, 0.0001))
    for item in scored {
      threshold -= item.weight
      if threshold <= 0 {
        return Selection(song: item.song, reason: item.reason)
      }
    }
    if let best = scored.max(by: { $0.weight < $1.weight }) {
      return Selection(song: best.song, reason: best.reason)
    }
    return nil
  }

  /// Build search queries for infinite Smart Roaming based on channel & taste profile.
  static func generateRoamQueries(from profile: TasteProfileStore, channel: RoamChannel = .comprehensive) -> [String] {
    var queries: [String] = []
    switch channel {
    case .favoriteArtists:
      queries = profile.summary.topArtists.prefix(3).map(\.name)
    case .goldenEra:
      if let topEra = profile.summary.eraDistribution.max(by: { $0.ratio < $1.ratio })?.era {
        let genre = profile.summary.topGenres.first?.name ?? "经典"
        queries = ["\(topEra.rawValue) \(genre)", "\(topEra.rawValue) 经典老歌"]
      }
    case .freshExplore:
      if let topGenre = profile.summary.topGenres.first?.name {
        queries = ["\(topGenre) 宝藏", "\(topGenre) 精选"]
      }
    case .comprehensive:
      for artist in profile.summary.topArtists.prefix(2) {
        queries.append(artist.name)
      }
      if let topEra = profile.summary.eraDistribution.max(by: { $0.ratio < $1.ratio })?.era,
         let topGenre = profile.summary.topGenres.first?.name {
        queries.append("\(topEra.rawValue) \(topGenre)")
      } else if let topGenre = profile.summary.topGenres.first?.name {
        queries.append("\(topGenre) 经典")
      }
    }
    if queries.isEmpty {
      queries = ["华语经典", "周杰伦", "陈奕迅", "粤语经典"]
    }
    return queries.shuffled()
  }

  private static func buildReason(
    song: Song,
    era: MusicEra,
    artistScore: Double,
    genreScore: Double,
    eraScore: Double,
    isFav: Bool,
    isExplore: Bool
  ) -> String {
    if isExplore {
      let tag = song.genreTags.first ?? "音乐"
      return era == .unknown ? "✦ 探索发现 · \(tag)" : "✦ 探索发现 · \(era.rawValue)\(tag)"
    }
    if artistScore >= 0.45, let primary = song.primaryArtists.first {
      return era == .unknown ? "✦ 偏爱歌手 \(primary)" : "✦ 偏爱歌手 \(primary) · \(era.rawValue)"
    }
    if genreScore >= 0.35, let tag = song.genreTags.first {
      return era == .unknown ? "✦ 偏爱风格 · \(tag)" : "✦ 偏好 \(era.rawValue) · \(tag)"
    }
    if eraScore >= 0.35 && era != .unknown {
      return "✦ 偏好 \(era.rawValue) 经典"
    }
    if isFav {
      return "✦ 来自你喜欢的音乐"
    }
    return "✦ 智能随机推荐"
  }
}
