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
  @Published private(set) var queueArtist: Artist?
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
  private var roam: RoamSession?
  private var preview: RoamSession?
  private var previewPage = 0
  private var pendingStart: RoamSession?
  @Published private(set) var waitingForNext = false
  @Published private(set) var needsRoamRetry = false
  private var trackID = UUID()
  private var feedbackRecorded = false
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
    var channel: RoamChannel?
    var page: Int?
    var artist: Artist?
  }

  init(
    sourceManager: LXSourceManager,
    searchService: MusicSearchService,
    libraryStore: LibraryStore,
    downloadManager: DownloadManager,
    tasteProfile: TasteProfileStore,
    directory: URL? = nil,
    registerSystemControls: Bool = true
  ) {
    self.sourceManager = sourceManager
    self.searchService = searchService
    self.libraryStore = libraryStore
    self.downloadManager = downloadManager
    self.tasteProfile = tasteProfile

    self.player.actionAtItemEnd = .none
    self.player.automaticallyWaitsToMinimizeStalling = true

    let docs = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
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
    if registerSystemControls {
      configureAudioSession()
      setupRemoteCommands()
      setupPlayerObservers()
    }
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

  var modeDescription: String {
    let mode = queueArtist == nil ? "智能随机" : "歌手顺序播放"
    return playMode == .repeatOne ? "单曲循环 · 点此切\(mode)" : "✦ \(mode) · 点此切单曲循环"
  }

  func togglePlayMode() {
    playMode = (playMode == .smartShuffle) ? .repeatOne : .smartShuffle
    showBanner(modeDescription)
    if playMode == .repeatOne { cancelPreload() }
    if playMode == .smartShuffle && preparedNext == nil {
      schedulePreloadUpcoming()
    }
  }

  func play(song: Song, in newQueue: [Song]? = nil, reason: String? = nil) {
    let ordinary = roam == nil && queueArtist == nil
    replaceQueue(SmartShuffleEngine.deduplicate(newQueue ?? [song]))
    changeTrack(to: song, reason: reason, rememberPrevious: ordinary)
  }

  func playArtist(_ artist: Artist, song: Song, in songs: [Song]) {
    let tracks = artist.tracks(in: songs)
    guard let selected = tracks.first(where: { $0.id == song.id }) else { return }
    replaceQueue(tracks, artist: artist)
    playMode = .smartShuffle
    changeTrack(to: selected, reason: "✦ \(artist.name) · 歌手主页", rememberPrevious: false)
  }

  func playQueued(_ song: Song) {
    guard let selected = queue.first(where: { $0.id == song.id }) else { return }
    changeTrack(to: selected, reason: selected.recommendReason)
  }

  private func replaceQueue(_ songs: [Song], artist: Artist? = nil, session: RoamSession? = nil) {
    cancelPendingStart()
    cancelPreload()
    roam?.cancel()
    waitingForNext = false
    flushListeningSession(isRepeat: false)
    if roam != nil || session != nil || queueArtist != nil || artist != nil {
      playHistoryStack.removeAll()
    }
    sessionIntent = SmartShuffleEngine.SessionIntent()
    queueArtist = artist
    roam = session
    queue = songs
    session?.onRefill = { [weak self, weak session] in
      guard let self, let session, self.roam === session else { return }
      self.queue = session.pending
      self.savePlaybackSnapshot()
      if self.waitingForNext {
        self.waitingForNext = false
        if session.pending.isEmpty {
          self.needsRoamRetry = true
          self.showBanner("未获取到新的漫游歌曲，请检查网络后点「下一首」重试")
        } else {
          self.statusBanner = nil
          self.advance()
        }
      } else if self.preloadedSongID == nil && self.hasLoadedCurrentItem {
        self.schedulePreloadUpcoming()
      }
    }
  }

  private func changeTrack(to raw: Song, reason: String?, prepared: PreparedNextTrack? = nil,
                           rememberPrevious: Bool = true) {
    cancelPendingStart()
    waitingForNext = false
    needsRoamRetry = false
    flushListeningSession(isRepeat: false)
    loadTask?.cancel()
    fadeTask?.cancel()
    fadeGeneration += 1
    isLoadingTrack = false
    if prepared != nil { preparedNext = nil }
    cancelPreload()
    if rememberPrevious, let previous = currentSong, previous.id != raw.id {
      playHistoryStack.append(previous)
      if playHistoryStack.count > 50 { playHistoryStack.removeFirst() }
    }
    let song = SongMetadataClassifier.enrich(raw)
    trackID = UUID()
    currentSong = song
    currentRecommendReason = reason ?? song.recommendReason
    currentQuality = prepared?.quality
    isPlayingOffline = prepared?.isOffline ?? false
    lyrics = prepared?.lyrics ?? []
    progress.currentLyricIndex = 0
    progress.currentTime = 0
    progress.duration = song.duration
    accumulatedListenSeconds = 0
    lastTickDate = nil
    hasLoadedCurrentItem = prepared != nil
    feedbackRecorded = false
    recordPlayedKey(song.normalizedTrackKey)
    if let roam {
      roam.consume(song)
      queue = roam.pending
      roam.refillIfNeeded()
    }
    savePlaybackSnapshot()
    if prepared != nil {
      activateAudioSession()
      player.advanceToNextItem()
      libraryStore.recordPlayed(song)
      resumeWithOptionalFade()
      schedulePreloadUpcoming()
    } else {
      player.pause()
      player.removeAllItems()
      isPlaying = false
      loadTask = Task { [weak self] in
        guard !Task.isCancelled else { return }
        await self?.prepareAndStartPlayback(song: song)
      }
    }
    updateNowPlayingInfo(includeArtwork: true)
  }

  func togglePlayPause() {
    if waitingForNext && !isPlaying { return }
    if isPlaying {
      waitingForNext = false
      pauseWithOptionalFade()
    } else if needsRoamRetry {
      playNext()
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
    let token = trackID
    player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
      Task { @MainActor [weak self] in
        guard self?.trackID == token else { return }
        self?.progress.currentTime = clamped
        self?.updateLyricIndex(for: clamped)
        self?.updateNowPlayingInfo(includeArtwork: false)
      }
    }
  }

  func playNext(manualTrigger: Bool = true) {
    if !manualTrigger && playMode == .repeatOne, currentSong != nil {
      waitingForNext = false
      flushListeningSession(isRepeat: true)
      feedbackRecorded = false
      seek(to: 0)
      resumeWithOptionalFade()
      return
    }
    if !manualTrigger {
      player.pause()
      isPlaying = false
      lastTickDate = nil
      updateNowPlayingInfo(includeArtwork: false)
      if pendingStart != nil { return }
    }
    guard !waitingForNext else { return }
    cancelPendingStart()
    flushListeningSession(isRepeat: false, manualSkip: manualTrigger)
    advance()
  }

  private func advance() {
    if let prepared = preparedNext, player.items().dropFirst().first === prepared.playerItem,
       prepared.playerItem.status != .failed,
       roam == nil || roam?.reserved?.id == prepared.song.id,
       queueArtist?.includes(prepared.song) != false {
      changeTrack(to: prepared.song, reason: prepared.reason, prepared: prepared)
      return
    }
    if let pick = nextSelection() {
      changeTrack(to: pick.song, reason: pick.reason)
    } else if let roam {
      needsRoamRetry = false
      waitingForNext = true
      showBanner("正在补充漫游歌曲…")
      roam.refillIfNeeded()
    } else if queueArtist != nil {
      showBanner("该歌手队列中没有下一首")
    } else {
      let token = trackID
      Task {
        guard token == trackID, pendingStart == nil else { return }
        await startSmartRoaming()
      }
    }
  }

  /// Both the delayed preloader and immediate next/remote/end requests use this policy.
  func nextSelection() -> SmartShuffleEngine.Selection? {
    if let roam {
      return roamSelection(roam)
    }
    if let artist = queueArtist {
      guard let song = artist.next(in: queue, after: currentSong) else { return nil }
      return .init(song: song, reason: "✦ \(artist.name) · 歌手主页")
    }
    var candidates = queue
    if candidates.count <= 1 {
      candidates = SmartShuffleEngine.deduplicate(candidates + libraryStore.favorites + libraryStore.recentHistory)
    }
    guard candidates.count > 1 else { return nil }
    return SmartShuffleEngine.pickNext(
      from: candidates, current: currentSong, recentTrackKeys: recentTrackKeys,
      favoriteIDs: libraryStore.favoriteIDs, profile: tasteProfile, sessionIntent: sessionIntent
    )
  }

  func playPrevious() {
    cancelPendingStart()
    waitingForNext = false
    if progress.currentTime <= 5, let previous = playHistoryStack.popLast() {
      changeTrack(to: previous, reason: "✦ 上一首歌曲", rememberPrevious: false)
    } else {
      needsRoamRetry = false
      seek(to: 0)
    }
  }

  private var taste: RoamTaste {
    RoamTaste(profile: tasteProfile, favorites: libraryStore.favorites, history: libraryStore.recentHistory)
  }

  private func roamSelection(_ session: RoamSession) -> SmartShuffleEngine.Selection? {
    let preferences = taste
    let intent = roam === session ? sessionIntent : SmartShuffleEngine.SessionIntent()
    guard let song = session.reserve(using: {
      preferences.score($0, channel: session.channel, current: currentSong, intent: intent)
    }) else { return nil }
    let label = song.chartRank.map { " · 榜单第 \($0) 名" } ?? (song.artistHit == true ? " · 歌手热门" : "")
    return .init(song: song, reason: "✦ \(session.channel.title)\(label)")
  }

  private func makeSession(_ channel: RoamChannel, initial: [Song] = [], page: Int = 0) -> RoamSession {
    var blocked = taste.recent.union(recentTrackKeys)
    if let currentSong { blocked.insert(currentSong.normalizedTrackKey) }
    let sessionID = UUID()
    return RoamSession(id: sessionID, channel: channel, excluded: blocked, initial: initial, page: page) { [weak self] page, excluded in
      guard let self else { return [] }
      let preferences = self.taste
      let era = self.tasteProfile.summary.eraDistribution.max { $0.ratio < $1.ratio }?.era
      var songs = await SodaRoamService.shared.buildRoamPool(
        channel: channel, seedSongs: preferences.seeds, topArtists: preferences.artists,
        topGenres: preferences.genres, topEra: era, page: page
      )
      guard !Task.isCancelled else { return [] }
      func eligible(_ song: Song) -> Bool {
        SodaRoamService.isCleanOriginalTrack(song) && !excluded.contains(song.normalizedTrackKey)
      }
      songs = songs.filter(eligible)
      let platforms = Set(self.sourceManager.status.supportedPlatforms)
      let downloads = self.downloadManager.downloadedIDs
      func priority(_ song: Song) -> Int {
        if downloads.contains(song.id) { return 2 }
        return platforms.isEmpty || platforms.contains(song.platform.rawValue) ? 1 : 0
      }
      if songs.filter({ priority($0) > 0 }).count < 12 {
        let queries = SmartShuffleEngine.generateRoamQueries(from: self.tasteProfile, channel: channel)
        if !queries.isEmpty {
          let fallback = await self.searchService.search(
            keyword: queries[page % queries.count], platform: nil, page: page % 10 + 1, limit: 24
          )
          songs += fallback.filter(eligible)
        }
      }
      guard !Task.isCancelled else { return [] }
      let unique = SmartShuffleEngine.deduplicate(songs, priority: priority)
        .filter { priority($0) > 0 }
      let updated = self.taste
      let intent = self.roam?.id == sessionID ? self.sessionIntent : SmartShuffleEngine.SessionIntent()
      let ranked = unique.map { raw -> (Song, Double) in
        let song = SongMetadataClassifier.enrich(raw)
        return (song, updated.score(song, channel: channel, current: self.currentSong, intent: intent))
      }.sorted { $0.1 > $1.1 }
      return ranked.prefix(60).map { $0.0 }
    }
  }

  func refreshRoamCandidates(channel: RoamChannel) async {
    preview?.cancel()
    roamPreviewSongs = []
    let session = makeSession(channel, page: previewPage)
    preview = session
    await session.refillIfNeeded()?.value
    guard !Task.isCancelled, preview === session else { return }
    previewPage = session.page
    roamPreviewSongs = session.pending
  }

  func notifySongLiked(_ song: Song) {
    let enriched = SongMetadataClassifier.enrich(song)
    enriched.primaryArtists.forEach { sessionIntent.likedArtists.insert($0) }
    enriched.genreTags.forEach { sessionIntent.likedGenres[$0, default: 0] += 2 }
    if roam != nil {
      cancelPreload()
      schedulePreloadUpcoming()
    }
  }

  func cancelPendingStart() {
    pendingStart?.cancel()
    pendingStart = nil
  }

  @discardableResult
  func startSmartRoaming(channel: RoamChannel = .comprehensive) async -> Bool {
    guard !Task.isCancelled else { return false }
    cancelPendingStart()
    waitingForNext = false
    let session = makeSession(channel)
    pendingStart = session
    showBanner("正在按「\(channel.title)」匹配歌曲…")
    await session.refillIfNeeded()?.value
    guard pendingStart === session else { return false }
    pendingStart = nil
    guard !Task.isCancelled else { return false }
    guard let pick = roamSelection(session) else {
      showBanner("没有获取到新歌，请检查网络或换个频道重试")
      return false
    }
    startRoam(session, song: pick.song, reason: pick.reason)
    return true
  }

  func playPreview(_ song: Song, channel: RoamChannel) {
    guard preview?.channel == channel, roamPreviewSongs.contains(where: { $0.id == song.id }) else { return }
    let session = makeSession(channel, initial: roamPreviewSongs, page: previewPage)
    startRoam(session, song: song, reason: "✦ \(channel.title)")
  }

  func startRoam(_ session: RoamSession, song: Song, reason: String) {
    replaceQueue(session.pending, session: session)
    playMode = .smartShuffle
    changeTrack(to: song, reason: reason, rememberPrevious: false)
  }

  func removeFromQueue(_ song: Song) {
    cancelPreload()
    if let roam {
      roam.consume(song)
      queue = roam.pending
      roam.refillIfNeeded()
    } else {
      queue.removeAll { $0.id == song.id }
    }
    playHistoryStack.removeAll { $0.id == song.id }
    schedulePreloadUpcoming()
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
    roam?.release()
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
    cancelPreload()
    guard currentSong != nil, hasLoadedCurrentItem, playMode != .repeatOne else { return }

    preloadTask = Task { [weak self] in
      // Wait 2.5s after track start so current song gets full initial bandwidth first
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      guard !Task.isCancelled, let self = self else { return }

      await self.preloadNextTrackInBackground()
    }
  }

  private func preloadNextTrackInBackground() async {
    let token = trackID
    guard let pick = nextSelection() else { return }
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

    guard !Task.isCancelled, trackID == token else { return }

    // Configure AVPlayerItem to buffer ~1/3 of the song (approx 90 seconds) ahead of time
    let targetBufferSec = max(45.0, min(110.0, (nextSong.duration > 30 ? nextSong.duration / 3.0 : 90.0)))
    let nextItem = AVPlayerItem(url: resolvedURL)
    nextItem.preferredForwardBufferDuration = targetBufferSec
    nextItem.canUseNetworkResourcesForLiveStreamingWhilePaused = true

    // Concurrently pre-fetch lyrics & artwork for the upcoming track so switching is 100% instant
    async let lyricTask: [LyricLine] = fetchParsedLyrics(for: nextSong)
    async let coverTask: UIImage? = {
      guard let str = nextSong.coverURL, !str.isEmpty else { return nil }
      return await ArtworkImageCache.shared.loadImage(from: str, targetPixelSize: 512)
    }()

    let (prefetchedLyrics, prefetchedCover) = await (lyricTask, coverTask)
    guard !Task.isCancelled, trackID == token, let item = player.currentItem,
          player.canInsert(nextItem, after: item) else { return }
    player.insert(nextItem, after: item)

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
    guard !Task.isCancelled else { return }
    let token = trackID
    isLoadingTrack = true
    defer { if trackID == token && !Task.isCancelled { isLoadingTrack = false } }

    Task { [weak self] in
      await self?.loadLyricsAndArtwork(for: song, token: token)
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
      if !waitingForNext { showBanner("请先在「设置」页导入并启用落雪 .js 自定义音源") }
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
    roam?.refillIfNeeded()
    if let currentSong { libraryStore.recordPlayed(currentSong) }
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

  private func loadLyricsAndArtwork(for song: Song, token: UUID) async {
    if song.coverURL == nil || song.coverURL?.isEmpty == true {
      if let pic = await sourceManager.resolvePicFallback(for: song), trackID == token {
        currentSong?.coverURL = pic
        savePlaybackSnapshot()
      }
    }

    if let coverStr = currentSong?.coverURL, !coverStr.isEmpty {
      if artworkCache[coverStr] == nil,
         let img = await ArtworkImageCache.shared.loadImage(from: coverStr, targetPixelSize: 512) {
        artworkCache[coverStr] = img
      }
      if trackID == token {
        updateNowPlayingInfo(includeArtwork: true)
      }
    }

    let parsed = await fetchParsedLyrics(for: song)
    guard trackID == token else { return }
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

  private func flushListeningSession(isRepeat: Bool, manualSkip: Bool = false) {
    guard !feedbackRecorded, hasLoadedCurrentItem, let song = currentSong,
          player.currentItem?.status != .failed,
          accumulatedListenSeconds >= 2 || (manualSkip && player.currentItem?.status == .readyToPlay)
    else { return }
    feedbackRecorded = true
    let effDur = max(progress.duration, song.duration, 1)
    let ratio = accumulatedListenSeconds / effDur

    // Soda-style real-time Session Intent steering
    if !isRepeat && accumulatedListenSeconds <= 15 && (effDur <= 1 || ratio < 0.4) {
      song.primaryArtists.forEach { sessionIntent.skippedArtists.insert($0) }
      song.genreTags.forEach { sessionIntent.skippedGenres[$0, default: 0] += 1 }
    } else if isRepeat || ratio >= 0.75 || accumulatedListenSeconds >= 120 {
      song.primaryArtists.forEach { sessionIntent.likedArtists.insert($0) }
      song.genreTags.forEach { sessionIntent.likedGenres[$0, default: 0] += 1 }
    }

    tasteProfile.recordListening(
      song: song,
      listenedSeconds: accumulatedListenSeconds,
      duration: effDur,
      isRepeatPlay: isRepeat,
      manualSkip: manualSkip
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
      reason: currentRecommendReason,
      channel: roam?.channel,
      page: roam?.page,
      artist: queueArtist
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
    if let channel = snap.channel {
      let session = makeSession(channel, initial: snap.queue, page: snap.page ?? 0)
      replaceQueue(session.pending, session: session)
    } else if let artist = snap.artist {
      queueArtist = artist
      queue = artist.tracks(in: snap.queue)
    } else {
      queue = snap.queue.isEmpty ? [snap.song] : snap.queue
    }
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
      let observed = playerObj.currentItem
      Task { @MainActor [weak self] in
        guard let self, observed === self.player.currentItem else { return }
        let status = self.player.timeControlStatus
        let exactTime = self.player.currentTime().seconds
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
          self.waitingForNext = false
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
          self.waitingForNext = false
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
