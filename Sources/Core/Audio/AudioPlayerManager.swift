import AVFoundation
import Foundation
import MediaPlayer
import UIKit

/// Isolated high-frequency progress store so 0.4s playback ticks NEVER trigger
/// body re-evaluations in Discover / Roam / Library / Settings scrolling views.
@MainActor
final class PlaybackProgressStore: ObservableObject {
  @Published var currentTime: TimeInterval = 0
  @Published var duration: TimeInterval = 0
  @Published var currentLyricIndex: Int = 0
}

@MainActor
final class AudioPlayerManager: ObservableObject {
  let progress = PlaybackProgressStore()

  @Published private(set) var currentSong: Song?
  @Published private(set) var queue: [Song] = []
  @Published private(set) var isPlaying = false
  @Published private(set) var isLoadingTrack = false
  @Published var playMode: PlayMode = .smartShuffle {
    didSet { UserDefaults.standard.set(playMode.rawValue, forKey: Self.playModeKey) }
  }
  @Published var lockScreenLyricsEnabled: Bool = true {
    didSet {
      UserDefaults.standard.set(lockScreenLyricsEnabled, forKey: Self.lockLyricsKey)
      updateNowPlayingInfo(includeArtwork: true)
    }
  }
  @Published var audioFadeEnabled: Bool = true {
    didSet { UserDefaults.standard.set(audioFadeEnabled, forKey: Self.audioFadeKey) }
  }
  @Published private(set) var currentQuality: AudioQuality?
  @Published private(set) var isPlayingOffline = false
  @Published private(set) var lyrics: [LyricLine] = []
  @Published private(set) var currentRecommendReason: String?
  @Published private(set) var roamPreviewSongs: [Song] = []
  @Published private(set) var activeRoamChannel: RoamChannel = .comprehensive
  @Published private(set) var preloadedSongID: String?
  @Published var statusBanner: String?

  // Upgrade to AVQueuePlayer so the upcoming track can be pre-buffered (~1/3 / 90s)
  // in hardware ahead of time for instant zero-stall track skipping.
  private let player = AVQueuePlayer()
  private let sourceManager: LXSourceManager
  private let searchService: MusicSearchService
  private let libraryStore: LibraryStore
  private let downloadManager: DownloadManager
  private let tasteProfile: TasteProfileStore

  private struct PreparedNextTrack {
    let song: Song
    let reason: String
    let quality: AudioQuality
    let isOffline: Bool
    let playerItem: AVPlayerItem
    var lyrics: [LyricLine]
    var coverImage: UIImage?
  }

  private var preparedNext: PreparedNextTrack?
  private var preloadTask: Task<Void, Never>?
  private var isRoamingMode = false
  private var isRefillingRoamPool = false
  private var sessionIntent = SmartShuffleEngine.SessionIntent()

  private var playHistoryStack: [Song] = []
  private var recentTrackKeys: [String] = []
  private var accumulatedListenSeconds: TimeInterval = 0
  private var lastTickDate: Date?
  private var artworkCache: [String: UIImage] = [:]
  private var lastSyncedLyricAt: Date = .distantPast
  private var loadTask: Task<Void, Never>?
  private var fadeTask: Task<Void, Never>?
  private var fadeGeneration: Int = 0
  private var hasLoadedCurrentItem = false

  private let snapshotURL: URL

  nonisolated(unsafe) private var timeObserverToken: Any?
  nonisolated(unsafe) private var timeControlObservation: NSKeyValueObservation?
  nonisolated(unsafe) private var endObserver: NSObjectProtocol?
  nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
  nonisolated(unsafe) private var routeObserver: NSObjectProtocol?

  private static let playModeKey = "imusic.player.playMode"
  private static let lockLyricsKey = "imusic.player.lockScreenLyrics"
  private static let audioFadeKey = "imusic.player.audioFade"

  private struct PlaybackSnapshot: Codable {
    let song: Song
    let queue: [Song]
    let quality: AudioQuality?
    let reason: String?
  }

  init(
    sourceManager: LXSourceManager,
    searchService: MusicSearchService,
    libraryStore: LibraryStore,
    downloadManager: DownloadManager,
    tasteProfile: TasteProfileStore
  ) {
    self.sourceManager = sourceManager
    self.searchService = searchService
    self.libraryStore = libraryStore
    self.downloadManager = downloadManager
    self.tasteProfile = tasteProfile

    self.player.actionAtItemEnd = .none
    self.player.automaticallyWaitsToMinimizeStalling = true

    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    self.snapshotURL = docs.appendingPathComponent("last_playback_snapshot.json")

    if let raw = UserDefaults.standard.string(forKey: Self.playModeKey),
       let saved = PlayMode(rawValue: raw) {
      self.playMode = saved
    }
    if UserDefaults.standard.object(forKey: Self.lockLyricsKey) != nil {
      self.lockScreenLyricsEnabled = UserDefaults.standard.bool(forKey: Self.lockLyricsKey)
    }
    if UserDefaults.standard.object(forKey: Self.audioFadeKey) != nil {
      self.audioFadeEnabled = UserDefaults.standard.bool(forKey: Self.audioFadeKey)
    }

    restoreLastPlaybackSnapshot()
    configureAudioSession()
    setupRemoteCommands()
    setupPlayerObservers()
  }

  deinit {
    if let token = timeObserverToken {
      player.removeTimeObserver(token)
    }
    timeControlObservation?.invalidate()
    if let obs = endObserver { NotificationCenter.default.removeObserver(obs) }
    if let obs = interruptionObserver { NotificationCenter.default.removeObserver(obs) }
    if let obs = routeObserver { NotificationCenter.default.removeObserver(obs) }
  }

  // MARK: - Playback Public API

  func togglePlayMode() {
    playMode = (playMode == .smartShuffle) ? .repeatOne : .smartShuffle
    showBanner(playMode == .repeatOne ? "已切换：单曲循环" : "已切换：智能随机（不重复洗牌）")
    if playMode == .smartShuffle && preparedNext == nil {
      schedulePreloadUpcoming()
    }
  }

  func play(song: Song, in newQueue: [Song]? = nil, reason: String? = nil, roaming: Bool = false) {
    flushListeningSession(isRepeat: false)
    cancelPreload()

    if let previous = currentSong, previous.id != song.id {
      playHistoryStack.append(previous)
      if playHistoryStack.count > 50 { playHistoryStack.removeFirst() }
    }

    if let newQueue = newQueue, !newQueue.isEmpty {
      self.queue = SmartShuffleEngine.deduplicate(newQueue)
      self.isRoamingMode = roaming
    } else if !queue.contains(where: { $0.normalizedTrackKey == song.normalizedTrackKey }) {
      self.queue.append(song)
    }

    let enriched = SongMetadataClassifier.enrich(song)
    self.currentSong = enriched
    self.currentRecommendReason = reason ?? enriched.recommendReason
    recordPlayedKey(enriched.normalizedTrackKey)

    self.lyrics = []
    self.progress.currentLyricIndex = 0
    self.progress.currentTime = 0
    self.progress.duration = enriched.duration
    self.accumulatedListenSeconds = 0
    self.lastTickDate = nil
    self.hasLoadedCurrentItem = false
    self.libraryStore.recordPlayed(enriched)
    savePlaybackSnapshot()

    // Immediately notify car head unit of the new track so old track/lyrics never linger
    updateNowPlayingInfo(includeArtwork: true)

    loadTask?.cancel()
    loadTask = Task { [weak self] in
      await self?.prepareAndStartPlayback(song: enriched)
    }
  }

  func togglePlayPause() {
    if isPlaying {
      pauseWithOptionalFade()
    } else if let song = currentSong {
      if hasLoadedCurrentItem && player.currentItem != nil {
        activateAudioSession()
        resumeWithOptionalFade()
      } else {
        loadTask?.cancel()
        loadTask = Task { [weak self] in
          await self?.prepareAndStartPlayback(song: song)
        }
      }
    } else if let first = queue.first ?? libraryStore.favorites.first ?? libraryStore.recentHistory.first {
      play(song: first)
    }
  }

  func seek(to seconds: TimeInterval) {
    let clamped = max(0, min(seconds, max(progress.duration, 1)))
    let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
    player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.progress.currentTime = clamped
        self?.updateLyricIndex(for: clamped)
        self?.updateNowPlayingInfo(includeArtwork: false)
      }
    }
  }

  func playNext(manualTrigger: Bool = true) {
    if !manualTrigger && playMode == .repeatOne, currentSong != nil {
      flushListeningSession(isRepeat: true)
      accumulatedListenSeconds = 0
      lastTickDate = Date()
      seek(to: 0)
      resumeWithOptionalFade()
      return
    }

    // Fast path: instantaneously switch to the pre-buffered AVQueuePlayer item (~1/3 already cached!)
    if let prepared = preparedNext,
       player.items().contains(where: { $0 === prepared.playerItem }) {
      transitionToPreparedTrack(prepared)
      return
    }

    // Fallback path: pick fresh track from hard-no-repeat shuffle bag
    var candidatePool = queue
    if candidatePool.count <= 1 {
      let extra = (libraryStore.favorites + libraryStore.recentHistory).filter { s in
        !candidatePool.contains(where: { $0.normalizedTrackKey == s.normalizedTrackKey })
      }
      candidatePool.append(contentsOf: extra)
    }

    if candidatePool.count <= 1 {
      Task { await startSmartRoaming(channel: activeRoamChannel) }
      return
    }

    if let pick = SmartShuffleEngine.pickNext(
      from: candidatePool,
      current: currentSong,
      recentTrackKeys: recentTrackKeys,
      favoriteIDs: libraryStore.favoriteIDs,
      profile: tasteProfile,
      sessionIntent: sessionIntent
    ) {
      play(song: pick.song, in: candidatePool, reason: pick.reason, roaming: isRoamingMode)
    }
  }

  func playPrevious() {
    if progress.currentTime > 5 {
      seek(to: 0)
      return
    }
    if let prev = playHistoryStack.popLast() {
      flushListeningSession(isRepeat: false)
      cancelPreload()
      self.currentSong = prev
      self.currentRecommendReason = "✦ 上一首歌曲"
      self.lyrics = []
      self.progress.currentLyricIndex = 0
      self.progress.currentTime = 0
      self.progress.duration = prev.duration
      self.accumulatedListenSeconds = 0
      self.lastTickDate = nil
      self.hasLoadedCurrentItem = false
      savePlaybackSnapshot()
      updateNowPlayingInfo(includeArtwork: true)
      loadTask?.cancel()
      loadTask = Task { [weak self] in
        await self?.prepareAndStartPlayback(song: prev)
      }
    } else {
      seek(to: 0)
    }
  }

  /// Soda-Music-grade roaming pool built via collaborative filtering (simiSong + simiPlaylist + curated playlists).
  func refreshRoamCandidates(channel: RoamChannel) async {
    activeRoamChannel = channel
    var seeds: [Song] = []
    if let cur = currentSong { seeds.append(cur) }
    seeds.append(contentsOf: libraryStore.favorites.shuffled().prefix(4))
    seeds.append(contentsOf: libraryStore.recentHistory.prefix(4))

    let topArtists = tasteProfile.summary.topArtists.map(\.name)
    let topGenres = tasteProfile.summary.topGenres.map(\.name)
    let topEra = tasteProfile.summary.eraDistribution.max(by: { $0.ratio < $1.ratio })?.era

    let sodaPool = await SodaRoamService.shared.buildRoamPool(
      channel: channel,
      seedSongs: SmartShuffleEngine.deduplicate(seeds),
      topArtists: topArtists,
      topGenres: topGenres,
      topEra: topEra,
      recentTrackKeys: Set(recentTrackKeys.suffix(35))
    )

    if !sodaPool.isEmpty {
      roamPreviewSongs = sodaPool
      return
    }

    // Fallback to keyword queries only if all collaborative filtering endpoints fail
    let queries = SmartShuffleEngine.generateRoamQueries(from: tasteProfile, channel: channel)
    var discovered: [Song] = []
    for query in queries.prefix(2) {
      let results = await searchService.search(keyword: query, platform: nil, page: Int.random(in: 1...3), limit: 14)
      discovered.append(contentsOf: results.filter { SodaRoamService.isCleanOriginalTrack($0) })
    }
    roamPreviewSongs = Array(SmartShuffleEngine.deduplicate(discovered).prefix(45))
  }

  /// Called when user likes a song: immediately feeds Soda-style positive session intent
  /// and injects similar collaborative-filtering tracks into the live roaming pool.
  func notifySongLiked(_ song: Song) {
    let enriched = SongMetadataClassifier.enrich(song)
    enriched.primaryArtists.forEach { sessionIntent.likedArtists.insert($0) }
    enriched.genreTags.forEach { sessionIntent.likedGenres[$0, default: 0] += 2 }
    if isRoamingMode {
      expandSeedInBackground(enriched)
    }
  }

  private func expandSeedInBackground(_ seed: Song) {
    Task { [weak self] in
      let similar = await SodaRoamService.shared.fetchSimilarTracks(for: seed, includePlaylistCF: true)
      guard !similar.isEmpty else { return }
      await MainActor.run { [weak self] in
        guard let self = self else { return }
        let existingKeys = Set(self.queue.map(\.normalizedTrackKey))
        let fresh = similar.filter { !existingKeys.contains($0.normalizedTrackKey) }.prefix(10)
        if !fresh.isEmpty {
          self.queue = SmartShuffleEngine.deduplicate(Array(fresh) + self.queue)
        }
      }
    }
  }

  func startSmartRoaming(channel: RoamChannel = .comprehensive) async {
    playMode = .smartShuffle
    activeRoamChannel = channel
    isRoamingMode = true
    sessionIntent = SmartShuffleEngine.SessionIntent()
    showBanner("正在按「\(channel.title)」匹配同味原唱曲池...")

    await refreshRoamCandidates(channel: channel)
    let mergedPool = roamPreviewSongs.isEmpty ? libraryStore.favorites : roamPreviewSongs

    guard !mergedPool.isEmpty else {
      showBanner("暂无可漫游曲目，请先在发现页搜索或点开榜单")
      return
    }

    if let pick = SmartShuffleEngine.pickNext(
      from: mergedPool,
      current: currentSong,
      recentTrackKeys: recentTrackKeys,
      favoriteIDs: libraryStore.favoriteIDs,
      profile: tasteProfile,
      sessionIntent: sessionIntent
    ) {
      play(song: pick.song, in: mergedPool, reason: pick.reason, roaming: true)
    }
  }

  func removeFromQueue(_ song: Song) {
    queue.removeAll(where: { $0.id == song.id })
    if preparedNext?.song.id == song.id {
      cancelPreload()
      schedulePreloadUpcoming()
    }
    savePlaybackSnapshot()
  }

  func showBanner(_ message: String) {
    statusBanner = message
    Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 2_600_000_000)
      if self?.statusBanner == message {
        self?.statusBanner = nil
      }
    }
  }

  // MARK: - Upcoming Track Pre-Buffering (~1/3 Song Ahead via AVQueuePlayer)

  private func cancelPreload() {
    preloadTask?.cancel()
    preloadTask = nil
    if let oldNext = preparedNext {
      if player.items().contains(where: { $0 === oldNext.playerItem }) {
        player.remove(oldNext.playerItem)
      }
      preparedNext = nil
    }
    preloadedSongID = nil
  }

  private func schedulePreloadUpcoming() {
    preloadTask?.cancel()
    guard currentSong != nil else { return }

    preloadTask = Task { [weak self] in
      // Wait 2.5s after track start so current song gets full initial bandwidth first
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      guard !Task.isCancelled, let self = self else { return }

      // Auto-expand roam pool in background when unplayed tracks run low (< 6)
      await self.refillRoamPoolIfNeeded()
      guard !Task.isCancelled else { return }

      await self.preloadNextTrackInBackground()
    }
  }

  private func refillRoamPoolIfNeeded() async {
    guard isRoamingMode, !isRefillingRoamPool else { return }
    let recentSet = Set(recentTrackKeys.suffix(35))
    let unplayedCount = queue.filter { !recentSet.contains($0.normalizedTrackKey) }.count
    guard unplayedCount < 8 else { return }

    isRefillingRoamPool = true
    defer { isRefillingRoamPool = false }

    var seeds: [Song] = []
    if let cur = currentSong { seeds.append(cur) }
    seeds.append(contentsOf: libraryStore.favorites.shuffled().prefix(2))

    let more = await SodaRoamService.shared.buildRoamPool(
      channel: activeRoamChannel,
      seedSongs: seeds,
      topArtists: tasteProfile.summary.topArtists.map(\.name),
      topGenres: tasteProfile.summary.topGenres.map(\.name),
      topEra: tasteProfile.summary.eraDistribution.max(by: { $0.ratio < $1.ratio })?.era,
      recentTrackKeys: recentSet
    )
    if !more.isEmpty {
      self.queue = SmartShuffleEngine.deduplicate(queue + more)
    }
  }

  private func preloadNextTrackInBackground() async {
    let candidatePool = queue.count > 1 ? queue : SmartShuffleEngine.deduplicate(queue + libraryStore.favorites)
    guard candidatePool.count > 1,
          let pick = SmartShuffleEngine.pickNext(
            from: candidatePool,
            current: currentSong,
            recentTrackKeys: recentTrackKeys,
            favoriteIDs: libraryStore.favoriteIDs,
            profile: tasteProfile,
            sessionIntent: sessionIntent
          ) else { return }

    let nextSong = pick.song
    guard preparedNext?.song.id != nextSong.id else { return }

    // Resolve local offline file or LX source URL
    let resolvedURL: URL
    let resolvedQuality: AudioQuality
    let isOffline: Bool

    if let localURL = downloadManager.localFileURL(for: nextSong) {
      resolvedURL = localURL
      resolvedQuality = downloadManager.downloadedQuality(for: nextSong) ?? .flac
      isOffline = true
    } else {
      guard sourceManager.status.isReady else { return }
      guard let res = try? await sourceManager.resolvePlayableURL(for: nextSong) else { return }
      resolvedURL = res.url
      resolvedQuality = res.quality
      isOffline = false
    }

    guard !Task.isCancelled else { return }

    // Configure AVPlayerItem to buffer ~1/3 of the song (approx 90 seconds) ahead of time
    let targetBufferSec = max(45.0, min(110.0, (nextSong.duration > 30 ? nextSong.duration / 3.0 : 90.0)))
    let nextItem = AVPlayerItem(url: resolvedURL)
    nextItem.preferredForwardBufferDuration = targetBufferSec
    nextItem.canUseNetworkResourcesForLiveStreamingWhilePaused = true

    // Remove any stale queued item after currentItem and insert our freshly prepared item
    if let old = preparedNext, player.items().contains(where: { $0 === old.playerItem }) {
      player.remove(old.playerItem)
    }
    if let currentItem = player.currentItem {
      player.insert(nextItem, after: currentItem)
    }

    // Concurrently pre-fetch lyrics & artwork for the upcoming track so switching is 100% instant
    async let lyricTask: [LyricLine] = fetchParsedLyrics(for: nextSong)
    async let coverTask: UIImage? = {
      guard let str = nextSong.coverURL, !str.isEmpty else { return nil }
      return await ArtworkImageCache.shared.loadImage(from: str, targetPixelSize: 512)
    }()

    let (prefetchedLyrics, prefetchedCover) = await (lyricTask, coverTask)
    guard !Task.isCancelled else {
      if player.items().contains(where: { $0 === nextItem }) {
        player.remove(nextItem)
      }
      return
    }

    if let str = nextSong.coverURL, let img = prefetchedCover {
      artworkCache[str] = img
    }

    preparedNext = PreparedNextTrack(
      song: nextSong,
      reason: pick.reason,
      quality: resolvedQuality,
      isOffline: isOffline,
      playerItem: nextItem,
      lyrics: prefetchedLyrics,
      coverImage: prefetchedCover
    )
    preloadedSongID = nextSong.id
  }

  private func transitionToPreparedTrack(_ prepared: PreparedNextTrack) {
    flushListeningSession(isRepeat: false)
    loadTask?.cancel()
    preloadTask?.cancel()

    if let prev = currentSong, prev.id != prepared.song.id {
      playHistoryStack.append(prev)
      if playHistoryStack.count > 50 { playHistoryStack.removeFirst() }
    }

    self.preparedNext = nil
    self.preloadedSongID = nil

    self.currentSong = prepared.song
    self.currentRecommendReason = prepared.reason
    self.currentQuality = prepared.quality
    self.isPlayingOffline = prepared.isOffline
    self.lyrics = prepared.lyrics
    self.progress.currentLyricIndex = 0
    self.progress.currentTime = 0
    self.progress.duration = prepared.song.duration
    self.accumulatedListenSeconds = 0
    self.lastTickDate = Date()
    self.hasLoadedCurrentItem = true
    recordPlayedKey(prepared.song.normalizedTrackKey)
    libraryStore.recordPlayed(prepared.song)
    savePlaybackSnapshot()

    // Instant hardware handoff in AVQueuePlayer — zero network resolution wait!
    activateAudioSession()
    while let cur = player.currentItem, cur !== prepared.playerItem {
      player.advanceToNextItem()
    }
    resumeWithOptionalFade()
    updateNowPlayingInfo(includeArtwork: true)

    // Immediately kick off preloading for the track after this one
    schedulePreloadUpcoming()
  }

  // MARK: - Atomic Smooth Audio Fade (Prevents CarPlay / Bluetooth Race Conditions)

  private func resumeWithOptionalFade() {
    fadeTask?.cancel()
    fadeGeneration += 1
    let gen = fadeGeneration

    if !audioFadeEnabled {
      player.volume = 1.0
      player.play()
      isPlaying = true
      lastTickDate = Date()
      updateNowPlayingInfo(includeArtwork: false)
      return
    }
    player.volume = 0.0
    player.play()
    isPlaying = true
    lastTickDate = Date()
    updateNowPlayingInfo(includeArtwork: false)

    fadeTask = Task { @MainActor [weak self] in
      guard let self = self else { return }
      let steps = 10
      for i in 1...steps {
        if Task.isCancelled || self.fadeGeneration != gen { return }
        self.player.volume = Float(i) / Float(steps)
        try? await Task.sleep(nanoseconds: 32_000_000)
      }
      if self.fadeGeneration == gen {
        self.player.volume = 1.0
      }
    }
  }

  private func pauseWithOptionalFade() {
    fadeTask?.cancel()
    fadeGeneration += 1
    let gen = fadeGeneration
    isPlaying = false
    lastTickDate = nil
    updateNowPlayingInfo(includeArtwork: false)

    if !audioFadeEnabled {
      player.pause()
      player.volume = 1.0
      return
    }

    let startVol = player.volume
    fadeTask = Task { @MainActor [weak self] in
      guard let self = self else { return }
      let steps = 8
      for i in 1...steps {
        if Task.isCancelled || self.fadeGeneration != gen { return }
        self.player.volume = max(0, startVol * Float(steps - i) / Float(steps))
        try? await Task.sleep(nanoseconds: 28_000_000)
      }
      if self.fadeGeneration == gen {
        self.player.pause()
        self.player.volume = 1.0
      }
    }
  }

  // MARK: - Internal Playback Preparation

  private func prepareAndStartPlayback(song: Song) async {
    isLoadingTrack = true
    defer { isLoadingTrack = false }

    Task { [weak self] in
      await self?.loadLyricsAndArtwork(for: song)
    }

    if let localURL = downloadManager.localFileURL(for: song) {
      guard !Task.isCancelled else { return }
      isPlayingOffline = true
      currentQuality = downloadManager.downloadedQuality(for: song) ?? .flac
      startPlayer(with: localURL)
      return
    }

    isPlayingOffline = false
    guard sourceManager.status.isReady else {
      isPlaying = false
      showBanner("请先在「设置」页导入并启用落雪 .js 自定义音源")
      return
    }

    do {
      let resolved = try await sourceManager.resolvePlayableURL(for: song)
      guard !Task.isCancelled else { return }
      currentQuality = resolved.quality
      savePlaybackSnapshot()
      startPlayer(with: resolved.url)
    } catch {
      guard !Task.isCancelled else { return }
      isPlaying = false
      showBanner("播放失败：\(error.localizedDescription)")
    }
  }

  private func startPlayer(with url: URL) {
    activateAudioSession()
    player.removeAllItems()
    let item = AVPlayerItem(url: url)
    item.preferredForwardBufferDuration = 90.0
    player.insert(item, after: nil)
    hasLoadedCurrentItem = true
    resumeWithOptionalFade()
    schedulePreloadUpcoming()
  }

  private func fetchParsedLyrics(for song: Song) async -> [LyricLine] {
    var rawLrc = ""
    var rawTrans: String?
    if let fetched = await searchService.fetchLyric(for: song), !fetched.lyric.isEmpty {
      rawLrc = fetched.lyric
      rawTrans = fetched.tlyric
    } else if let fallback = await sourceManager.resolveLyricFallback(for: song) {
      rawLrc = fallback.lyric
      rawTrans = fallback.tlyric
    }
    return LRCParser.parse(lrc: rawLrc, translationLrc: rawTrans)
  }

  private func loadLyricsAndArtwork(for song: Song) async {
    if song.coverURL == nil || song.coverURL?.isEmpty == true {
      if let pic = await sourceManager.resolvePicFallback(for: song), currentSong?.id == song.id {
        currentSong?.coverURL = pic
        savePlaybackSnapshot()
      }
    }

    if let coverStr = currentSong?.coverURL, !coverStr.isEmpty {
      if artworkCache[coverStr] == nil,
         let img = await ArtworkImageCache.shared.loadImage(from: coverStr, targetPixelSize: 512) {
        artworkCache[coverStr] = img
      }
      if currentSong?.id == song.id {
        updateNowPlayingInfo(includeArtwork: true)
      }
    }

    let parsed = await fetchParsedLyrics(for: song)
    guard currentSong?.id == song.id else { return }
    self.lyrics = parsed
    updateLyricIndex(for: progress.currentTime)
  }

  private func recordPlayedKey(_ key: String) {
    recentTrackKeys.removeAll(where: { $0 == key })
    recentTrackKeys.append(key)
    if recentTrackKeys.count > 60 {
      recentTrackKeys.removeFirst(recentTrackKeys.count - 60)
    }
  }

  private func flushListeningSession(isRepeat: Bool) {
    guard let song = currentSong, accumulatedListenSeconds >= 2 else { return }
    let effDur = max(progress.duration, song.duration, 1)
    let ratio = accumulatedListenSeconds / effDur

    // Soda-style real-time Session Intent steering
    if !isRepeat && accumulatedListenSeconds <= 12 {
      song.primaryArtists.forEach { sessionIntent.skippedArtists.insert($0) }
      song.genreTags.forEach { sessionIntent.skippedGenres[$0, default: 0] += 1 }
    } else if isRepeat || ratio >= 0.75 || accumulatedListenSeconds >= 120 {
      song.primaryArtists.forEach { sessionIntent.likedArtists.insert($0) }
      song.genreTags.forEach { sessionIntent.likedGenres[$0, default: 0] += 1 }
      if isRoamingMode {
        expandSeedInBackground(song)
      }
    }

    tasteProfile.recordListening(
      song: song,
      listenedSeconds: accumulatedListenSeconds,
      duration: effDur,
      isRepeatPlay: isRepeat
    )
    accumulatedListenSeconds = 0
  }

  private func updateLyricIndex(for time: TimeInterval) {
    guard !lyrics.isEmpty else {
      if progress.currentLyricIndex != 0 { progress.currentLyricIndex = 0 }
      return
    }
    var idx = 0
    for i in lyrics.indices {
      if lyrics[i].time <= time + 0.15 {
        idx = i
      } else {
        break
      }
    }
    if progress.currentLyricIndex != idx {
      progress.currentLyricIndex = idx
      // Throttle car AVRCP lyric updates to >= 1.0s & omit heavy artwork re-uploads
      if lockScreenLyricsEnabled, Date().timeIntervalSince(lastSyncedLyricAt) >= 1.0 {
        lastSyncedLyricAt = Date()
        updateNowPlayingInfo(includeArtwork: false)
      }
    }
  }

  // MARK: - Persistence of Last Played Song

  private func savePlaybackSnapshot() {
    guard let song = currentSong else { return }
    let snap = PlaybackSnapshot(
      song: song,
      queue: Array(queue.prefix(60)),
      quality: currentQuality,
      reason: currentRecommendReason
    )
    if let data = try? JSONEncoder().encode(snap) {
      try? data.write(to: snapshotURL, options: .atomic)
    }
  }

  private func restoreLastPlaybackSnapshot() {
    guard let data = try? Data(contentsOf: snapshotURL),
          let snap = try? JSONDecoder().decode(PlaybackSnapshot.self, from: data) else {
      return
    }
    self.currentSong = snap.song
    self.queue = snap.queue.isEmpty ? [snap.song] : snap.queue
    self.currentQuality = snap.quality
    self.currentRecommendReason = snap.reason ?? "✦ 上次播放"
    self.progress.duration = snap.song.duration
    self.isPlayingOffline = downloadManager.isDownloaded(snap.song)
  }

  // MARK: - Audio Session, KVO Sync & CarPlay / Bluetooth Controls

  private func configureAudioSession() {
    do {
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
    } catch {}
  }

  private func activateAudioSession() {
    do {
      try AVAudioSession.sharedInstance().setActive(true)
    } catch {}
  }

  private func setupPlayerObservers() {
    // KVO on timeControlStatus: Single Source of Truth for car head-unit playback sync!
    timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] playerObj, _ in
      let status = playerObj.timeControlStatus
      let exactTime = playerObj.currentTime().seconds
      Task { @MainActor [weak self] in
        guard let self = self else { return }
        if exactTime.isFinite && exactTime >= 0 {
          self.progress.currentTime = exactTime
        }
        switch status {
        case .playing:
          self.isPlaying = true
          self.updateNowPlayingInfo(includeArtwork: false, explicitRate: 1.0)
        case .waitingToPlayAtSpecifiedRate:
          // Buffering: tell car head unit rate = 0 so its progress bar does NOT drift ahead!
          self.updateNowPlayingInfo(includeArtwork: false, explicitRate: 0.0)
        case .paused:
          if self.fadeTask == nil || self.fadeTask?.isCancelled == true {
            self.isPlaying = false
          }
          self.updateNowPlayingInfo(includeArtwork: false, explicitRate: 0.0)
        @unknown default:
          break
        }
      }
    }

    let interval = CMTime(seconds: 0.4, preferredTimescale: 600)
    timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
      Task { @MainActor [weak self] in
        guard let self = self else { return }
        let sec = cmTime.seconds
        if sec.isFinite && sec >= 0 {
          self.progress.currentTime = sec
          self.updateLyricIndex(for: sec)
        }
        if let itemDur = self.player.currentItem?.duration.seconds, itemDur.isFinite && itemDur > 0 {
          if abs(self.progress.duration - itemDur) > 0.5 {
            self.progress.duration = itemDur
            self.updateNowPlayingInfo(includeArtwork: false)
          }
        }
        if self.isPlaying && self.player.timeControlStatus == .playing {
          let now = Date()
          if let last = self.lastTickDate {
            let delta = now.timeIntervalSince(last)
            if delta > 0 && delta < 3 {
              self.accumulatedListenSeconds += delta
            }
          }
          self.lastTickDate = now
        }
      }
    }

    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: nil,
      queue: .main
    ) { [weak self] note in
      Task { @MainActor [weak self] in
        guard let self = self else { return }
        if let item = note.object as? AVPlayerItem, item === self.player.currentItem {
          self.playNext(manualTrigger: false)
        }
      }
    }

    interruptionObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: nil,
      queue: .main
    ) { [weak self] note in
      guard let info = note.userInfo,
            let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
      Task { @MainActor [weak self] in
        guard let self = self else { return }
        if type == .began {
          self.fadeTask?.cancel()
          self.fadeGeneration += 1
          self.player.pause()
          self.isPlaying = false
          self.lastTickDate = nil
          self.updateNowPlayingInfo(includeArtwork: false, explicitRate: 0.0)
        } else if type == .ended,
                  let optRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt,
                  AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume) {
          self.resumeWithOptionalFade()
        }
      }
    }

    routeObserver = NotificationCenter.default.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] note in
      guard let info = note.userInfo,
            let reasonRaw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
            let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
      if reason == .oldDeviceUnavailable {
        Task { @MainActor [weak self] in
          guard let self = self else { return }
          self.fadeTask?.cancel()
          self.fadeGeneration += 1
          self.player.pause()
          self.isPlaying = false
          self.lastTickDate = nil
          self.updateNowPlayingInfo(includeArtwork: false, explicitRate: 0.0)
        }
      }
    }
  }

  private func setupRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()

    center.playCommand.isEnabled = true
    center.playCommand.addTarget { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self = self, !self.isPlaying else { return }
        self.togglePlayPause()
      }
      return .success
    }

    center.pauseCommand.isEnabled = true
    center.pauseCommand.addTarget { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self = self, self.isPlaying else { return }
        self.togglePlayPause()
      }
      return .success
    }

    center.togglePlayPauseCommand.isEnabled = true
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.togglePlayPause()
      }
      return .success
    }

    center.nextTrackCommand.isEnabled = true
    center.nextTrackCommand.addTarget { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.playNext(manualTrigger: true)
      }
      return .success
    }

    center.previousTrackCommand.isEnabled = true
    center.previousTrackCommand.addTarget { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.playPrevious()
      }
      return .success
    }

    center.changePlaybackPositionCommand.isEnabled = true
    center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
      Task { @MainActor [weak self] in
        self?.seek(to: posEvent.positionTime)
      }
      return .success
    }
  }

  /// Incremental NowPlaying sync: avoids re-sending large artwork blobs on every lyric tick
  /// so car Bluetooth AVRCP head units stay 100% responsive and synchronized.
  private func updateNowPlayingInfo(includeArtwork: Bool, explicitRate: Double? = nil) {
    guard let song = currentSong else { return }

    var displayTitle = song.name
    var displayArtist = song.artist
    if lockScreenLyricsEnabled,
       !lyrics.isEmpty,
       lyrics.indices.contains(progress.currentLyricIndex) {
      let activeLine = lyrics[progress.currentLyricIndex].text
      if !activeLine.isEmpty {
        displayTitle = activeLine
        displayArtist = "\(song.name) - \(song.artist)"
      }
    }

    let rate: Double
    if let explicit = explicitRate {
      rate = explicit
    } else {
      rate = (isPlaying && player.timeControlStatus == .playing) ? 1.0 : 0.0
    }

    let exactElapsed: Double
    let ct = player.currentTime().seconds
    if ct.isFinite && ct >= 0 && hasLoadedCurrentItem {
      exactElapsed = ct
    } else {
      exactElapsed = progress.currentTime
    }

    var info = includeArtwork ? [String: Any]() : (MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:])
    info[MPMediaItemPropertyTitle] = displayTitle
    info[MPMediaItemPropertyArtist] = displayArtist
    info[MPMediaItemPropertyAlbumTitle] = song.albumName
    info[MPMediaItemPropertyPlaybackDuration] = max(progress.duration, song.duration)
    info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = exactElapsed
    info[MPNowPlayingInfoPropertyPlaybackRate] = rate
    info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
    info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue

    if includeArtwork, let coverStr = song.coverURL, let img = artworkCache[coverStr] {
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }
}
