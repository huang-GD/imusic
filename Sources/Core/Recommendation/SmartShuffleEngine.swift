import Foundation

enum RoamChannel: String, CaseIterable, Identifiable, Codable, Sendable {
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
    case .comprehensive: return "不重复洗牌 · 融合偏好与精选榜单"
    case .favoriteArtists: return "围绕偏爱歌手及同风格关联歌手联播"
    case .goldenEra: return "重温你偏爱年代的高口碑经典"
    case .freshExplore: return "跨风格宝藏新歌与热榜发现"
    }
  }
}

/// Hard-no-repeat weighted shuffle bag + cross-platform deduplication + diverse roaming expansion.
@MainActor
enum SmartShuffleEngine {
  struct Selection {
    let song: Song
    let reason: String
  }

  /// Related-artist expansion map so roaming never gets trapped in a single singer.
  private static let relatedArtistGraph: [String: [String]] = [
    "周杰伦": ["林俊杰", "陶喆", "王力宏", "方大同", "蔡依林", "潘玮柏", "南拳妈妈"],
    "陈奕迅": ["张学友", "杨千嬅", "古巨基", "李克勤", "容祖儿", "Beyond", "林忆莲"],
    "林俊杰": ["周杰伦", "王力宏", "陶喆", "孙燕姿", "梁静茹", "蔡健雅"],
    "Beyond": ["张国荣", "谭咏麟", "陈奕迅", "许冠杰", "伍佰", "五月天"],
    "王菲": ["莫文蔚", "林忆莲", "孙燕姿", "陈奕迅", "窦唯", "朴树"],
    "五月天": ["苏打绿", "告五人", "草东没有派对", "逃跑计划", "伍佰", "林宥嘉"],
    "毛不易": ["赵雷", "房东的猫", "李荣浩", "许巍", "朴树", "陈粒"],
    "赵雷": ["毛不易", "宋冬野", "陈鸿宇", "许巍", "朴树", "房东的猫"],
    "邓紫棋": ["林俊杰", "张靓颖", "薛之谦", "单依纯", "周深", "A-Lin"],
    "薛之谦": ["李荣浩", "林宥嘉", "毛不易", "许嵩", "周兴哲", "汪苏泷"],
    "许嵩": ["汪苏泷", "徐良", "周杰伦", "薛之谦", "银临", "周深"],
    "周深": ["单依纯", "毛不易", "郁可唯", "张碧晨", "萨顶顶", "林俊杰"],
    "Taylor Swift": ["Adele", "Ed Sheeran", "Lana Del Rey", "Coldplay", "Bruno Mars"],
    "Coldplay": ["Imagine Dragons", "OneRepublic", "Maroon 5", "Ed Sheeran", "Linkin Park"],
    "YOASOBI": ["米津玄师", "Aimer", "Official髭男dism", "RADWIMPS", "宇多田光"]
  ]

  /// Deduplicate identical tracks across Netease / QQ / Kuwo / Kugou using normalized title+artist key.
  /// Prefers entries that have cover artwork and higher quality options.
  static func deduplicate(_ songs: [Song], priority: (Song) -> Int = { _ in 0 }) -> [Song] {
    var bestByKey: [String: Song] = [:]
    var order: [String] = []

    for song in songs {
      let key = song.normalizedTrackKey
      guard !key.isEmpty else { continue }
      if let existing = bestByKey[key] {
        let better = (priority(song), qualityRank(song)) > (priority(existing), qualityRank(existing))
        var best = better ? song : existing
        best.chartRank = [song.chartRank, existing.chartRank].compactMap { $0 }.min()
        if song.artistHit == true || existing.artistHit == true { best.artistHit = true }
        bestByKey[key] = best
      } else {
        bestByKey[key] = song
        order.append(key)
      }
    }
    return order.compactMap { bestByKey[$0] }
  }

  private static func qualityRank(_ song: Song) -> Int {
    var rank = 0
    if let cover = song.coverURL, !cover.isEmpty { rank += 10 }
    if song.qualities.contains("flac24bit") { rank += 4 }
    else if song.qualities.contains("flac") { rank += 3 }
    else if song.qualities.contains("320k") { rank += 2 }
    if song.publishYear != nil { rank += 2 }
    return rank
  }

  /// Real-time Session Intent (Soda Music style): captures what you're vibing with RIGHT NOW.
  struct SessionIntent {
    var skippedArtists: Set<String> = []
    var skippedGenres: [String: Int] = [:]
    var likedArtists: Set<String> = []
    var likedGenres: [String: Int] = [:]
  }

  /// True hard-no-repeat weighted shuffle bag with Soda-style real-time Session Intent.
  static func pickNext(
    from rawCandidates: [Song],
    current: Song?,
    recentTrackKeys: [String],
    favoriteIDs: Set<String>,
    profile: TasteProfileStore,
    sessionIntent: SessionIntent = SessionIntent()
  ) -> Selection? {
    let uniquePool = deduplicate(rawCandidates)
    guard !uniquePool.isEmpty else { return nil }

    let currentKey = current?.normalizedTrackKey
    let currentArtists = Set(current?.primaryArtists ?? [])

    // 1. Hard exclusion of all tracks played in the current shuffle bag (last 35 tracks)
    let hardCooldown = Set(recentTrackKeys.suffix(35))
    var eligible = uniquePool.filter { song in
      let k = song.normalizedTrackKey
      return k != currentKey && !hardCooldown.contains(k)
    }

    // If the entire bag has been exhausted, start a fresh bag excluding only the last 3 songs
    if eligible.isEmpty {
      let miniCooldown = Set(recentTrackKeys.suffix(3))
      eligible = uniquePool.filter { song in
        let k = song.normalizedTrackKey
        return k != currentKey && !miniCooldown.contains(k)
      }
    }
    if eligible.isEmpty {
      eligible = uniquePool.filter { $0.normalizedTrackKey != currentKey }
    }
    if eligible.isEmpty {
      return current.map { Selection(song: $0, reason: "✦ 继续聆听") }
    }

    // 2. Enforce artist diversity (avoid back-to-back songs by the exact same artist if others exist)
    if !currentArtists.isEmpty {
      let differentArtistPool = eligible.filter { currentArtists.isDisjoint(with: Set($0.primaryArtists)) }
      if !differentArtistPool.isEmpty {
        eligible = differentArtistPool
      }
    }

    // 3. 30% true uniform exploration so shuffle genuinely feels fresh & unpredictable
    let isPureExplore = Double.random(in: 0..<1) < 0.30 && eligible.count > 2

    var scored: [(song: Song, weight: Double, reason: String)] = []
    for rawSong in eligible {
      let song = SongMetadataClassifier.enrich(rawSong)
      let artistScore = song.primaryArtists.map { profile.artistAffinity(for: $0) }.max() ?? 0
      let genreScore = song.genreTags.map { profile.genreAffinity(for: $0) }.max() ?? 0
      let era = MusicEra.from(year: song.publishYear)
      let eraScore = profile.eraAffinity(for: era)
      let historyScore = max(-0.5, min(1.0, profile.songAffinity(for: song.id) / 10.0))
      let favBonus = favoriteIDs.contains(song.id) ? 0.25 : 0.0

      // Gentle linear preference + real-time Session Intent steering
      var composite = 0.35 * artistScore
        + 0.25 * genreScore
        + 0.20 * eraScore
        + 0.20 * min(1.0, historyScore + favBonus)

      // Immediate negative feedback if user quick-skipped same artist/vibe in this session
      let isSessionSkippedArtist = !sessionIntent.skippedArtists.isDisjoint(with: Set(song.primaryArtists))
      let skipGenreHits = song.genreTags.reduce(0) { $0 + (sessionIntent.skippedGenres[$1] ?? 0) }
      let likeGenreHits = song.genreTags.reduce(0) { $0 + (sessionIntent.likedGenres[$1] ?? 0) }
      let isSessionLikedArtist = !sessionIntent.likedArtists.isDisjoint(with: Set(song.primaryArtists))

      if isSessionSkippedArtist { composite -= 0.80 }
      if skipGenreHits > 0 { composite -= min(0.65, Double(skipGenreHits) * 0.28) }
      if isSessionLikedArtist { composite += 0.35 }
      if likeGenreHits > 0 { composite += min(0.45, Double(likeGenreHits) * 0.18) }

      let weight: Double
      if isPureExplore {
        weight = (historyScore < -0.25 || isSessionSkippedArtist) ? 0.15 : 1.0
      } else {
        weight = max(0.15, 1.0 + composite * 1.25)
      }

      let reason = buildReason(
        song: song,
        era: era,
        artistScore: artistScore,
        genreScore: genreScore,
        eraScore: eraScore,
        isFav: favoriteIDs.contains(song.id),
        isExplore: isPureExplore
      )
      scored.append((song, weight, reason))
    }

    let totalWeight = scored.map(\.weight).reduce(0, +)
    var threshold = Double.random(in: 0..<max(totalWeight, 0.0001))
    for item in scored {
      threshold -= item.weight
      if threshold <= 0 {
        return Selection(song: item.song, reason: item.reason)
      }
    }
    if let fallback = scored.randomElement() {
      return Selection(song: fallback.song, reason: fallback.reason)
    }
    return nil
  }

  /// Build rich, varied search queries + related-artist expansion so every roam batch feels fresh.
  static func generateRoamQueries(from profile: TasteProfileStore, channel: RoamChannel = .comprehensive) -> [String] {
    var queries: [String] = []
    let topArtists = profile.summary.topArtists.map(\.name)
    let topGenres = profile.summary.topGenres.map(\.name)
    let topEra = profile.summary.eraDistribution.max(by: { $0.ratio < $1.ratio })?.era

    // Collect related artists for diversity
    var relatedPool: [String] = []
    for artist in topArtists.prefix(3) {
      for (key, neighbors) in relatedArtistGraph {
        if artist.localizedCaseInsensitiveContains(key) {
          relatedPool.append(contentsOf: neighbors)
        }
      }
    }
    relatedPool.shuffle()

    switch channel {
    case .favoriteArtists:
      queries.append(contentsOf: topArtists.prefix(2))
      queries.append(contentsOf: relatedPool.prefix(2))
    case .goldenEra:
      let eraLabel = topEra?.rawValue ?? ["90年代", "00年代", "10年代"].randomElement()!
      let genre = topGenres.first ?? "华语流行"
      queries = ["\(eraLabel) \(genre)", "\(eraLabel) 经典金曲", "\(eraLabel) 粤语"]
      if let rel = relatedPool.first { queries.append(rel) }
    case .freshExplore:
      let freshPool = [
        "宝藏单曲", "独立流行", "华语新歌", "治愈民谣", "氛围 R&B",
        "都市轻音乐", "欧美热单", "粤语冷门好歌", "深夜循环"
      ].shuffled()
      if let g = topGenres.first { queries.append("\(g) 宝藏") }
      queries.append(contentsOf: freshPool.prefix(3))
    case .comprehensive:
      if let a1 = topArtists.randomElement() { queries.append(a1) }
      if let rel = relatedPool.first { queries.append(rel) }
      if let era = topEra, let g = topGenres.first {
        queries.append("\(era.rawValue) \(g)")
      } else if let g = topGenres.randomElement() {
        queries.append("\(g) 经典")
      }
      queries.append(["华语金曲", "粤语经典", "口碑热歌", "氛围流行", "治愈情歌"].randomElement()!)
    }

    if queries.isEmpty {
      queries = ["华语经典", "粤语金曲", "口碑热歌", "独立流行", "民谣精选", "欧美流行"].shuffled()
    }
    return Array(NSOrderedSet(array: queries)) as? [String] ?? queries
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
      return era == .unknown ? "✦ 灵感探索 · \(tag)" : "✦ 灵感探索 · \(era.rawValue)\(tag)"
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
