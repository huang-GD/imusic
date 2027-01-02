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
  private var player: AVQueuePlayer
  private let sourceManager: LXSourceManager
  private let searchService: MusicSearchService
  private let libraryStore: LibraryStore
  private let downloadManager: DownloadManager
  private let tasteProfile: TasteProfileStore

  private struct PreparedNextTrack {
    let track: PlaybackTrack
    let reason: String
    var lyrics: [LyricLine]?
  }

  private let output: any PlaybackOutput
  private static let maxAttempts = 3
  // The budget is per advance. Exclusions survive retries until all eligible
  // tracks have been visited, or a new track is confirmed.
  private var failuresThisAttempt = 0
  private var usedRecoveryBatch = false
  private var failedKeys = Set<String>()
  private var deferredEnd: UUID?
  private(set) var advanceTask: Task<Void, Never>?
  private var itemObservation: NSKeyValueObservation?
  private var preparedNext: PreparedNextTrack?
  private var preloadTask: Task<Void, Never>?
  private var roam: RoamSession?
  private var preview: RoamSession?
  private var previewPage = 0
  private var pendingStart: RoamSession?
  private var pendingStage: Task<StagedPlayback?, Never>?
  @Published private(set) var waitingForNext = false
  @Published private(set) var needsRoamRetry = false
  private var trackID = UUID()
  // Playback intent survives buffering and handoffs. Pausing invalidates
  // callbacks even while the same item is still fading out.
  private var playbackIntent: UUID?
  private var resumeAfterInterruption = false
  private let registerSystemControls: Bool
  private var feedbackRecorded = false
  private var sessionIntent = SmartShuffleEngine.SessionIntent()

  private var playHistoryStack: [Song] = []
  private var recentTrackKeys: [String] = []
  private var accumulatedListenSeconds: TimeInterval = 0
  private var lastTickDate: Date?
  private var artworkCache: [String: UIImage] = [:]
  private var lastSyncedLyricAt: Date = .distantPast
  private(set) var loadTask: Task<Void, Never>?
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
    registerSystemControls: Bool = true,
    output: (any PlaybackOutput)? = nil
  ) {
    self.sourceManager = sourceManager
    self.searchService = searchService
    self.libraryStore = libraryStore
    self.downloadManager = downloadManager
    self.tasteProfile = tasteProfile
    self.registerSystemControls = registerSystemControls
    let player = AVQueuePlayer()
    self.player = player
    self.output = output ?? QueuePlaybackOutput(player: player, downloads: downloadManager, source: sourceManager)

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
    abandonStart()
    cancelPreload()
    roam?.cancel()
    stopAdvancing()
    failedKeys.removeAll()
    failuresThisAttempt = 0
    usedRecoveryBatch = false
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
      if self.hasLoadedCurrentItem { self.savePlaybackSnapshot() }
      if !self.waitingForNext && !self.needsRoamRetry && self.preloadTask == nil && self.preparedNext == nil && self.hasLoadedCurrentItem {
        self.schedulePreloadUpcoming()
      }
    }
  }

  private func changeTrack(to raw: Song, reason: String?, prepared: PreparedNextTrack? = nil,
                           rememberPrevious: Bool = true) {
    abandonStart()
    stopAdvancing()
    needsRoamRetry = false
    flushListeningSession(isRepeat: false)
    loadTask?.cancel()
    fadeTask?.cancel()
    fadeGeneration += 1
    isLoadingTrack = false
    stopObservingCurrentItem()
    cancelPreload()
    if rememberPrevious, hasLoadedCurrentItem, let previous = currentSong, previous.id != raw.id {
      playHistoryStack.append(previous)
      if playHistoryStack.count > 50 { playHistoryStack.removeFirst() }
    }
    let song = SongMetadataClassifier.enrich(raw)
    trackID = UUID()
    playbackIntent = UUID()
    resumeAfterInterruption = false
    currentSong = song
    currentRecommendReason = reason ?? song.recommendReason
    currentQuality = prepared?.track.quality
    isPlayingOffline = prepared?.track.isOffline ?? false
    lyrics = prepared?.lyrics ?? []
    progress.currentLyricIndex = 0
    progress.currentTime = 0
    progress.duration = song.duration
    accumulatedListenSeconds = 0
    lastTickDate = nil
    hasLoadedCurrentItem = false
    feedbackRecorded = false
    if let prepared {
      finishActivation(prepared.track, loadMetadata: prepared.lyrics == nil)
    } else {
      failedKeys.removeAll()
      failuresThisAttempt = 0
      usedRecoveryBatch = false
      player.pause()
      player.removeAllItems()
      isPlaying = false
      loadCurrentTrack(song)
    }
    updateNowPlayingInfo(includeArtwork: true)
  }

  func pausePlayback() {
    suspendPlayback(fade: audioFadeEnabled)
  }

  private func suspendPlayback(fade: Bool) {
    playbackIntent = nil
    resumeAfterInterruption = false
    abandonStart()
    stopAdvancing()
    loadTask?.cancel()
    isLoadingTrack = false
    stopObservingCurrentItem()
    cancelPreload()
    pauseWithOptionalFade(enabled: fade)
  }

  func togglePlayPause() {
    if waitingForNext || pendingStart != nil || isLoadingTrack || isPlaying {
      pausePlayback()
    } else {
      resumePlayback()
    }
  }

  private func resumePlayback() {
    if needsRoamRetry {
      playNext()
    } else if let song = currentSong {
      playbackIntent = UUID()
      resumeAfterInterruption = false
      if let item = player.currentItem, item.status != .failed {
        observeCurrentItem(item, song: song)
        let duration = item.duration.seconds
        if duration.isFinite, duration > 0, player.currentTime().seconds >= duration {
          playNext(manualTrigger: false)
        } else {
          activateAudioSession()
          resumeWithOptionalFade()
          schedulePreloadUpcoming()
        }
      } else {
        loadCurrentTrack(song)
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
    if !manualTrigger {
      guard playbackIntent != nil else { return }
      if playMode == .repeatOne, currentSong != nil {
        flushListeningSession(isRepeat: true)
        feedbackRecorded = false
        seek(to: 0)
        resumeWithOptionalFade()
        return
      }
      player.pause()
      isPlaying = false
      lastTickDate = nil
      updateNowPlayingInfo(includeArtwork: false)
      if pendingStart != nil {
        deferredEnd = trackID
        return
      }
    }
    guard !waitingForNext else { return }
    if manualTrigger {
      if playbackIntent == nil { playbackIntent = UUID() }
      resumeAfterInterruption = false
    }
    if !hasLoadedCurrentItem, !needsRoamRetry, let currentSong, roam != nil {
      // A direct pick can still be resolving when the user skips it.
      reject(currentSong)
    }
    loadTask?.cancel()
    isLoadingTrack = false
    abandonStart()
    let retrying = needsRoamRetry
    needsRoamRetry = false
    failuresThisAttempt = 0
    usedRecoveryBatch = false
    if retrying, let artist = queueArtist,
       artist.next(in: queue, after: currentSong, avoiding: failedKeys) == nil {
      failedKeys.removeAll()
    }
    flushListeningSession(isRepeat: false, manualSkip: manualTrigger)
    advance(retrying: retrying)
  }

  private func reject(_ song: Song) {
    failuresThisAttempt += 1
    failedKeys.insert(song.normalizedTrackKey)
    roam?.release()
  }

  private func stopAdvancing() {
    advanceTask?.cancel()
    advanceTask = nil
    waitingForNext = false
  }

  private func advance(retrying: Bool = false) {
    guard let intent = playbackIntent else { return }
    // A resolver which has not yet enqueued an item must not insert it after
    // the foreground handoff. Keep its reservation for the foreground attempt.
    preloadTask?.cancel()
    preloadTask = nil
    if let prepared = preparedNext {
      let song = prepared.track.song
      if (roam == nil || roam?.reserved?.id == song.id),
         queueArtist?.includes(song) != false,
         output.activate(prepared.track, queued: true) {
        preparedNext = nil
        changeTrack(to: song, reason: prepared.reason, prepared: prepared)
        return
      }
      cancelPreload()
      reject(song)
    }
    if roam == nil && queueArtist == nil {
      if let pick = nextSelection() {
        changeTrack(to: pick.song, reason: pick.reason)
      } else {
        let token = trackID
        Task {
          guard token == trackID, playbackIntent == intent, pendingStart == nil else { return }
          await startSmartRoaming()
        }
      }
      return
    }

    let token = trackID
    waitingForNext = true
    let session = roam
    // Capture the in-flight request before yielding, even if the queue still
    // contains rows rejected by the preloader.
    let refill = refillIfExhausted()
    advanceTask = Task { [weak self] in
      guard let self, self.isCurrent(token, intent: intent), self.roam === session else { return }
      defer { if self.isCurrent(token, intent: intent) { self.waitingForNext = false } }
      if let refill {
        await refill.value
        guard self.isCurrent(token, intent: intent), self.roam === session else { return }
        // Only an explicit retry can revisit failed candidates. Give fresh
        // results priority, even when the old batch has one broken row left.
        if retrying, let session, session.eligibleCount(avoiding: self.failedKeys) == 0 {
          self.failedKeys.removeAll()
        }
      }
      var next = await self.resolveNext(token: token, preload: false)
      guard self.isCurrent(token, intent: intent), self.roam === session else { return }
      // The last eligible track may have failed in the foreground. Allow one
      // refill for this advance, never recursively refill a broken batch.
      if next == nil, refill == nil, let recovery = self.refillIfExhausted() {
        await recovery.value
        guard self.isCurrent(token, intent: intent), self.roam === session else { return }
        next = await self.resolveNext(token: token, preload: false)
        guard self.isCurrent(token, intent: intent), self.roam === session else { return }
      }
      if let next {
        self.changeTrack(to: next.track.song, reason: next.reason, prepared: next)
      } else {
        self.needsRoamRetry = true
        let message = self.failedKeys.isEmpty ? "没有可用的新歌" : "下一首加载失败"
        self.showBanner("\(message)，请检查网络和音源后点「下一首」重试")
      }
    }
  }

  private func refillIfExhausted() -> Task<Void, Never>? {
    guard !usedRecoveryBatch, let roam, roam.eligibleCount(avoiding: failedKeys) == 0,
          let refill = roam.refillIfNeeded(avoiding: failedKeys) else { return nil }
    usedRecoveryBatch = true
    failuresThisAttempt = 0
    return refill
  }

  private func isCurrent(_ token: UUID) -> Bool {
    !Task.isCancelled && trackID == token
  }

  private func isCurrent(_ token: UUID, intent: UUID) -> Bool {
    isCurrent(token) && playbackIntent == intent
  }

  /// Resolve and insert/activate in the same bounded loop. Failed tracks stay
  /// out of this attempt, but remain available for an explicit retry.
  private func resolveNext(token: UUID, preload: Bool) async -> PreparedNextTrack? {
    guard let intent = playbackIntent else { return nil }
    let scoped = roam != nil || queueArtist != nil
    let session = roam
    while isCurrent(token, intent: intent), failuresThisAttempt < Self.maxAttempts, let pick = nextSelection() {
      let resolved = try? await output.resolve(pick.song)
      guard isCurrent(token, intent: intent), roam === session else { return nil }
      if let resolved, (preload ? output.enqueue(resolved) : output.activate(resolved, queued: false)) {
        return PreparedNextTrack(track: resolved, reason: pick.reason)
      }
      reject(pick.song)
      if !scoped { break }
    }
    return nil
  }

  /// Both the delayed preloader and immediate next/remote/end requests use this policy.
  func nextSelection() -> SmartShuffleEngine.Selection? {
    if let roam {
      return roamSelection(roam, avoiding: failedKeys)
    }
    if let artist = queueArtist {
      guard let song = artist.next(in: queue, after: currentSong, avoiding: failedKeys) else { return nil }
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
    abandonStart()
    stopAdvancing()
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

  private func roamSelection(_ session: RoamSession, avoiding blocked: Set<String>) -> SmartShuffleEngine.Selection? {
    let preferences = taste
    let intent = roam === session ? sessionIntent : SmartShuffleEngine.SessionIntent()
    var unavailable = blocked
    if let currentSong, hasLoadedCurrentItem || session !== roam { unavailable.insert(currentSong.normalizedTrackKey) }
    guard let song = session.reserve(avoiding: unavailable, using: {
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
      let platforms = Set(self.sourceManager.status.supportedPlatforms)
      var songs = await SodaRoamService.shared.buildRoamPool(
        channel: channel, seedSongs: preferences.seeds, topArtists: preferences.artists,
        topGenres: preferences.genres, topEra: era, page: page, platforms: platforms
      )
      guard !Task.isCancelled else { return [] }
      func eligible(_ song: Song) -> Bool {
        SodaRoamService.isCleanOriginalTrack(song) && !excluded.contains(song.normalizedTrackKey)
      }
      songs = songs.filter(eligible)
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
    if roam != nil && !waitingForNext {
      schedulePreloadUpcoming()
    }
  }

  private func abandonStart() {
    deferredEnd = nil
    pendingStage?.cancel()
    pendingStage = nil
    pendingStart?.cancel()
    pendingStart = nil
  }

  func cancelPendingStart() {
    let resumeEnd = deferredEnd == trackID
    abandonStart()
    if resumeEnd { playNext(manualTrigger: false) }
  }

  @discardableResult
  func startSmartRoaming(channel: RoamChannel = .comprehensive) async -> Bool {
    await beginRoam(makeSession(channel))
  }

  /// The original queue retains ownership until a replacement can actually
  /// start. An end notification belongs to the original track, even if a
  /// second channel request supersedes the first one.
  func beginRoam(_ session: RoamSession, selected: Song? = nil) async -> Bool {
    guard !Task.isCancelled else { return false }
    pendingStage?.cancel()
    pendingStage = nil
    pendingStart?.cancel()
    if waitingForNext { deferredEnd = trackID }
    stopAdvancing()
    pendingStart = session
    let token = trackID
    showBanner("正在按「\(session.channel.title)」匹配歌曲…")
    defer {
      if pendingStart === session { cancelPendingStart() }
    }
    return await withTaskCancellationHandler {
      await resolveStart(session, selected: selected, token: token)
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, self.pendingStart === session else { return }
        self.cancelPendingStart()
      }
    }
  }

  private func resolveStart(_ session: RoamSession, selected: Song?, token: UUID) async -> Bool {
    if selected == nil { await session.refillIfNeeded()?.value }
    guard isCurrent(token), pendingStart === session else { return false }
    var failed = Set<String>()
    var requested = selected.map { SmartShuffleEngine.Selection(song: $0, reason: "✦ \(session.channel.title)") }
    while failed.count < Self.maxAttempts,
          let pick = requested ?? roamSelection(session, avoiding: failed) {
      requested = nil
      let resolved = try? await output.resolve(pick.song)
      guard isCurrent(token), pendingStart === session else { return false }
      if let resolved {
        let task = Task { [output] in await output.stageChannel(resolved) }
        pendingStage = task
        let staged = await task.value
        guard isCurrent(token), pendingStart === session else { return false }
        pendingStage = nil
        if let staged, output.commitChannel(staged) {
          pendingStart = nil
          deferredEnd = nil
          replaceQueue(session.pending, session: session)
          if let candidate = staged.player { adoptPlayer(candidate) }
          playMode = .smartShuffle
          let prepared = PreparedNextTrack(track: staged.track, reason: pick.reason)
          changeTrack(to: pick.song, reason: pick.reason, prepared: prepared, rememberPrevious: false)
          return true
        }
      }
      failed.insert(pick.song.normalizedTrackKey)
      session.release()
    }
    showBanner(failed.isEmpty ? "没有获取到新歌，请检查网络或换个频道重试" : "漫游歌曲无法播放，请检查音源后重试")
    return false
  }

  func playPreview(_ song: Song, channel: RoamChannel) async -> Bool {
    guard preview?.channel == channel,
          let selected = roamPreviewSongs.first(where: { $0.id == song.id }) else { return false }
    let session = makeSession(channel, initial: roamPreviewSongs, page: previewPage)
    return await beginRoam(session, selected: selected)
  }

  func removeFromQueue(_ song: Song) {
    let resume = waitingForNext
    stopAdvancing()
    cancelPreload()
    if let roam {
      roam.consume(song)
      queue = roam.pending
      roam.refillIfNeeded()
    } else {
      queue.removeAll { $0.id == song.id }
    }
    playHistoryStack.removeAll { $0.id == song.id }
    if resume { advance() } else { schedulePreloadUpcoming() }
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
    if let preparedNext { output.discard(preparedNext.track) }
    preparedNext = nil
    preloadedSongID = nil
  }

  @discardableResult
  func schedulePreloadUpcoming(delay: UInt64 = 2_500_000_000) -> Task<Void, Never>? {
    guard !waitingForNext else { return nil }
    cancelPreload()
    guard let intent = playbackIntent, currentSong != nil, hasLoadedCurrentItem, playMode != .repeatOne else { return nil }
    let token = trackID
    let task = Task { [weak self] in
      try? await Task.sleep(nanoseconds: delay)
      guard let self, self.isCurrent(token, intent: intent) else { return }
      defer { if self.isCurrent(token, intent: intent) { self.preloadTask = nil } }
      guard let prepared = await self.resolveNext(token: token, preload: true),
            self.isCurrent(token, intent: intent) else { return }
      // Own the inserted item immediately, even while metadata is in flight.
      self.preparedNext = prepared
      let song = prepared.track.song
      self.preloadedSongID = song.id
      async let lines = self.fetchParsedLyrics(for: song)
      if let url = song.coverURL, !url.isEmpty,
         let cover = await ArtworkImageCache.shared.loadImage(from: url, targetPixelSize: 512) {
        self.artworkCache[url] = cover
      }
      let parsed = await lines
      guard self.isCurrent(token, intent: intent), self.preparedNext?.track.song.id == song.id else { return }
      self.preparedNext?.lyrics = parsed
    }
    preloadTask = task
    return task
  }

  // MARK: - Atomic Smooth Audio Fade (Prevents CarPlay / Bluetooth Race Conditions)

  private func resumeWithOptionalFade() {
    guard playbackIntent != nil else { return }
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

  private func pauseWithOptionalFade(enabled: Bool) {
    fadeTask?.cancel()
    fadeGeneration += 1
    let gen = fadeGeneration
    isPlaying = false
    lastTickDate = nil
    updateNowPlayingInfo(includeArtwork: false)

    if !enabled {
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

  private func loadCurrentTrack(_ song: Song) {
    guard let intent = playbackIntent else { return }
    let token = trackID
    loadTask?.cancel()
    isLoadingTrack = true
    loadTask = Task { [weak self] in
      guard let self, self.isCurrent(token, intent: intent) else { return }
      defer { if self.isCurrent(token, intent: intent) { self.isLoadingTrack = false } }
      do {
        let resolved = try await self.output.resolve(song)
        guard self.isCurrent(token, intent: intent) else { return }
        guard self.output.activate(resolved, queued: false) else { throw URLError(.cannotDecodeContentData) }
        self.finishActivation(resolved, loadMetadata: true)
      } catch {
        guard self.isCurrent(token, intent: intent) else { return }
        self.handleLoadFailure(song, message: error.localizedDescription)
      }
    }
  }

  private func finishActivation(_ track: PlaybackTrack, loadMetadata: Bool) {
    let token = trackID
    currentQuality = track.quality
    isPlayingOffline = track.isOffline
    guard playbackIntent != nil else { return }
    if loadMetadata {
      Task { [weak self] in await self?.loadLyricsAndArtwork(for: track.song, token: token) }
    }
    if let item = track.item {
      observeCurrentItem(item, song: track.song)
      activateAudioSession()
      resumeWithOptionalFade()
    } else {
      // An output without an AVPlayerItem confirms playback synchronously.
      isPlaying = true
      confirmPlayback()
    }
  }

  private func stopObservingCurrentItem() {
    itemObservation = nil
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
  }

  private func observeCurrentItem(_ item: AVPlayerItem, song: Song) {
    stopObservingCurrentItem()
    guard let intent = playbackIntent else { return }
    let token = trackID
    itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
      Task { @MainActor [weak self] in
        guard let self, self.isCurrent(token, intent: intent), item === self.player.currentItem else { return }
        switch item.status {
        case .readyToPlay: self.confirmPlayback()
        case .failed:
          self.stopObservingCurrentItem()
          self.handleLoadFailure(song, message: item.error?.localizedDescription ?? "音频不可用")
        default: break
        }
      }
    }
    if registerSystemControls {
      endObserver = NotificationCenter.default.addObserver(
        forName: .AVPlayerItemDidPlayToEndTime,
        object: item,
        queue: .main
      ) { [weak self, weak item] _ in
        Task { @MainActor [weak self, weak item] in
          guard let self, let item, self.isCurrent(token, intent: intent),
                item === self.player.currentItem else { return }
          self.playNext(manualTrigger: false)
        }
      }
    }
    if item.status == .readyToPlay { confirmPlayback() }
  }

  private func confirmPlayback() {
    guard playbackIntent != nil, !hasLoadedCurrentItem, let song = currentSong else { return }
    hasLoadedCurrentItem = true
    failedKeys.removeAll()
    failuresThisAttempt = 0
    usedRecoveryBatch = false
    recordPlayedKey(song.normalizedTrackKey)
    libraryStore.recordPlayed(song)
    if let roam {
      roam.consume(song)
      queue = roam.pending
      roam.refillIfNeeded()
    }
    savePlaybackSnapshot()
    schedulePreloadUpcoming()
  }

  private func handleLoadFailure(_ song: Song, message: String) {
    guard playbackIntent != nil, currentSong?.id == song.id else { return }
    isPlaying = false
    hasLoadedCurrentItem = false
    guard roam != nil || queueArtist != nil else {
      showBanner(sourceManager.status.isReady ? "播放失败：\(message)" : "请先在「设置」页启用音源")
      return
    }
    guard !waitingForNext else { return }
    reject(song)
    if pendingStart != nil {
      deferredEnd = trackID
    } else {
      advance()
    }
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

  private func adoptPlayer(_ candidate: AVQueuePlayer) {
    let observing = timeObserverToken != nil
    timeControlObservation?.invalidate()
    stopObservingCurrentItem()
    if let token = timeObserverToken {
      player.removeTimeObserver(token)
      timeObserverToken = nil
    }
    player.pause()
    player.removeAllItems()
    player = candidate
    if observing { observeActivePlayer() }
  }

  private func observeActivePlayer() {
    // KVO on timeControlStatus: Single Source of Truth for car head-unit playback sync!
    timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] playerObj, _ in
      let observed = playerObj.currentItem
      Task { @MainActor [weak self] in
        guard let self, playerObj === self.player, observed === self.player.currentItem else { return }
        let status = self.player.timeControlStatus
        let exactTime = self.player.currentTime().seconds
        if exactTime.isFinite && exactTime >= 0 {
          self.progress.currentTime = exactTime
        }
        switch status {
        case .playing:
          guard self.playbackIntent != nil else { return }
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
    let observedPlayer = player
    timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self, weak observedPlayer] cmTime in
      Task { @MainActor [weak self, weak observedPlayer] in
        guard let self, observedPlayer === self.player else { return }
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
  }

  private func setupPlayerObservers() {
    observeActivePlayer()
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
          let wasPlaying = self.resumeAfterInterruption || self.playbackIntent != nil
          self.suspendPlayback(fade: false)
          self.resumeAfterInterruption = wasPlaying
        } else if type == .ended {
          let shouldResume = self.resumeAfterInterruption
          self.resumeAfterInterruption = false
          if shouldResume, let optRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt,
             AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume) {
            self.resumePlayback()
          }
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
          self?.suspendPlayback(fade: false)
        }
      }
    }
  }

  private func setupRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()

    center.playCommand.isEnabled = true
    center.playCommand.addTarget { [weak self] _ in
      Task { @MainActor [weak self] in
        guard let self, !self.isPlaying, !self.isLoadingTrack, !self.waitingForNext,
              self.pendingStart == nil else { return }
        self.resumePlayback()
      }
      return .success
    }

    center.pauseCommand.isEnabled = true
    center.pauseCommand.addTarget { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.pausePlayback()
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
