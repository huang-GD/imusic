import AVFoundation
import Foundation
import MediaPlayer
import UIKit

/// Isolated high-frequency progress store so 0.4s playback ticks NEVER trigger
/// body re-evaluations in Search / Discover / Library / Sources scrolling views.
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
      updateNowPlayingInfo()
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
  @Published var statusBanner: String?

  private let player = AVPlayer()
  private let sourceManager: LXSourceManager
  private let searchService: MusicSearchService
  private let libraryStore: LibraryStore
  private let downloadManager: DownloadManager
  private let tasteProfile: TasteProfileStore

  private var playHistoryStack: [Song] = []
  private var recentPlayedIDs: [String] = []
  private var accumulatedListenSeconds: TimeInterval = 0
  private var lastTickDate: Date?
  private var artworkCache: [String: UIImage] = [:]
  private var loadTask: Task<Void, Never>?
  private var fadeTask: Task<Void, Never>?
  private var hasLoadedCurrentItem = false

  private let snapshotURL: URL

  nonisolated(unsafe) private var timeObserverToken: Any?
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
    if let obs = endObserver { NotificationCenter.default.removeObserver(obs) }
    if let obs = interruptionObserver { NotificationCenter.default.removeObserver(obs) }
    if let obs = routeObserver { NotificationCenter.default.removeObserver(obs) }
  }

  // MARK: - Playback Public API

  func togglePlayMode() {
    playMode = (playMode == .smartShuffle) ? .repeatOne : .smartShuffle
    showBanner(playMode == .repeatOne ? "已切换：单曲循环" : "已切换：智能随机（按品味加权）")
  }

  func play(song: Song, in newQueue: [Song]? = nil, reason: String? = nil) {
    flushListeningSession(isRepeat: false)

    if let previous = currentSong, previous.id != song.id {
      playHistoryStack.append(previous)
      if playHistoryStack.count > 50 { playHistoryStack.removeFirst() }
    }

    if let newQueue = newQueue, !newQueue.isEmpty {
      self.queue = newQueue
    } else if !queue.contains(where: { $0.id == song.id }) {
      self.queue.append(song)
    }

    let enriched = SongMetadataClassifier.enrich(song)
    self.currentSong = enriched
    self.currentRecommendReason = reason ?? enriched.recommendReason
    self.recentPlayedIDs.append(enriched.id)
    if recentPlayedIDs.count > 30 { recentPlayedIDs.removeFirst() }

    self.lyrics = []
    self.progress.currentLyricIndex = 0
    self.progress.currentTime = 0
    self.progress.duration = enriched.duration
    self.accumulatedListenSeconds = 0
    self.lastTickDate = nil
    self.hasLoadedCurrentItem = false
    self.libraryStore.recordPlayed(enriched)
    savePlaybackSnapshot()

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
        // Cold-start restored song: resolve stream or local file and start playing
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
        self?.updateNowPlayingInfo()
      }
    }
  }

  func playNext(manualTrigger: Bool = true) {
    if !manualTrigger && playMode == .repeatOne, currentSong != nil {
      flushListeningSession(isRepeat: true)
      accumulatedListenSeconds = 0
      lastTickDate = Date()
      seek(to: 0)
      player.play()
      isPlaying = true
      return
    }

    var candidatePool = queue
    if candidatePool.count <= 1 {
      let extra = (libraryStore.favorites + libraryStore.recentHistory).filter { s in
        !candidatePool.contains(where: { $0.id == s.id })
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
      recentSongIDs: recentPlayedIDs,
      favoriteIDs: libraryStore.favoriteIDs,
      profile: tasteProfile
    ) {
      play(song: pick.song, in: candidatePool, reason: pick.reason)
    }
  }

  func playPrevious() {
    if progress.currentTime > 5 {
      seek(to: 0)
      return
    }
    if let prev = playHistoryStack.popLast() {
      flushListeningSession(isRepeat: false)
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
      loadTask?.cancel()
      loadTask = Task { [weak self] in
        await self?.prepareAndStartPlayback(song: prev)
      }
    } else {
      seek(to: 0)
    }
  }

  func refreshRoamCandidates(channel: RoamChannel) async {
    activeRoamChannel = channel
    let queries = SmartShuffleEngine.generateRoamQueries(from: tasteProfile, channel: channel)
    var discovered: [Song] = []
    for query in queries.prefix(2) {
      let results = await searchService.search(keyword: query, platform: nil, page: 1, limit: 12)
      discovered.append(contentsOf: results)
    }

    var mergedPool = (channel == .freshExplore ? discovered : libraryStore.favorites + discovered)
    var seen = Set<String>()
    mergedPool = mergedPool.filter { seen.insert($0.id).inserted }
    roamPreviewSongs = Array(mergedPool.prefix(24))
  }

  func startSmartRoaming(channel: RoamChannel = .comprehensive) async {
    playMode = .smartShuffle
    activeRoamChannel = channel
    showBanner("正在按「\(channel.title)」生成智能漫游...")

    await refreshRoamCandidates(channel: channel)
    let mergedPool = roamPreviewSongs.isEmpty ? libraryStore.favorites : roamPreviewSongs

    guard !mergedPool.isEmpty else {
      showBanner("暂无可漫游曲目，请先在发现页搜索或点开榜单")
      return
    }

    if let pick = SmartShuffleEngine.pickNext(
      from: mergedPool,
      current: currentSong,
      recentSongIDs: recentPlayedIDs,
      favoriteIDs: libraryStore.favoriteIDs,
      profile: tasteProfile
    ) {
      play(song: pick.song, in: mergedPool, reason: pick.reason)
    }
  }

  func removeFromQueue(_ song: Song) {
    queue.removeAll(where: { $0.id == song.id })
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

  // MARK: - Smooth Audio Fade

  private func resumeWithOptionalFade() {
    fadeTask?.cancel()
    if !audioFadeEnabled {
      player.volume = 1.0
      player.play()
      isPlaying = true
      lastTickDate = Date()
      updateNowPlayingInfo()
      return
    }
    player.volume = 0.0
    player.play()
    isPlaying = true
    lastTickDate = Date()
    updateNowPlayingInfo()

    fadeTask = Task { @MainActor [weak self] in
      guard let self = self else { return }
      let steps = 10
      for i in 1...steps {
        if Task.isCancelled { return }
        self.player.volume = Float(i) / Float(steps)
        try? await Task.sleep(nanoseconds: 35_000_000)
      }
      self.player.volume = 1.0
    }
  }

  private func pauseWithOptionalFade() {
    fadeTask?.cancel()
    isPlaying = false
    lastTickDate = nil
    updateNowPlayingInfo()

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
        if Task.isCancelled { return }
        self.player.volume = max(0, startVol * Float(steps - i) / Float(steps))
        try? await Task.sleep(nanoseconds: 32_000_000)
      }
      self.player.pause()
      self.player.volume = 1.0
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
      showBanner("请先在「音源」页导入并启用落雪 .js 自定义音源")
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
    let item = AVPlayerItem(url: url)
    player.replaceCurrentItem(with: item)
    hasLoadedCurrentItem = true
    resumeWithOptionalFade()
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
      updateNowPlayingInfo()
    }

    var rawLrc = ""
    var rawTrans: String?
    if let fetched = await searchService.fetchLyric(for: song), !fetched.lyric.isEmpty {
      rawLrc = fetched.lyric
      rawTrans = fetched.tlyric
    } else if let fallback = await sourceManager.resolveLyricFallback(for: song) {
      rawLrc = fallback.lyric
      rawTrans = fallback.tlyric
    }

    guard currentSong?.id == song.id else { return }
    let parsed = LRCParser.parse(lrc: rawLrc, translationLrc: rawTrans)
    self.lyrics = parsed
    updateLyricIndex(for: progress.currentTime)
  }

  private func flushListeningSession(isRepeat: Bool) {
    guard let song = currentSong, accumulatedListenSeconds >= 3 else { return }
    tasteProfile.recordListening(
      song: song,
      listenedSeconds: accumulatedListenSeconds,
      duration: max(progress.duration, song.duration),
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
      if lockScreenLyricsEnabled {
        updateNowPlayingInfo()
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

  // MARK: - Audio Session & System Lock Screen / CarPlay / Bluetooth Controls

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
          }
        }
        if self.isPlaying {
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
        if let item = note.object as? AVPlayerItem, item == self.player.currentItem {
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
          self.player.pause()
          self.isPlaying = false
          self.lastTickDate = nil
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
          self?.player.pause()
          self?.isPlaying = false
          self?.lastTickDate = nil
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

  private func updateNowPlayingInfo() {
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

    var info: [String: Any] = [
      MPMediaItemPropertyTitle: displayTitle,
      MPMediaItemPropertyArtist: displayArtist,
      MPMediaItemPropertyAlbumTitle: song.albumName,
      MPMediaItemPropertyPlaybackDuration: max(progress.duration, song.duration),
      MPNowPlayingInfoPropertyElapsedPlaybackTime: progress.currentTime,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
    ]
    if let coverStr = song.coverURL, let img = artworkCache[coverStr] {
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }
}
