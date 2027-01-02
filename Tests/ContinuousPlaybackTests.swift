import XCTest
@testable import iMusic

private struct FixtureProvider: MusicProvider {
  let platform: MusicPlatform
  var songs: [Song] = []
  var artists: [Artist] = []
  var hot: [Song] = []
  var fails = false

  func search(keyword: String, page: Int, limit: Int) async throws -> [Song] {
    if fails { throw URLError(.timedOut) }
    return songs
  }

  func searchArtists(keyword: String) async throws -> [Artist] { artists }
  func topSongs(for artist: Artist) async throws -> [Song] { hot }
  func fetchLyric(for song: Song) async throws -> (lyric: String, tlyric: String?) { ("", nil) }
}

/// Deliberately ignores cancellation to simulate a late provider response.
@MainActor
private final class ResponseGate {
  private var continuation: CheckedContinuation<Void, Never>?
  private var finished = false

  func wait() async {
    guard !finished else { return }
    await withCheckedContinuation { continuation = $0 }
  }

  func waitForRequest() async {
    for _ in 0..<1000 {
      if continuation != nil { return }
      await Task.yield()
    }
    XCTFail("Expected a pending request")
  }

  func finish() {
    finished = true
    continuation?.resume()
    continuation = nil
  }
}

@MainActor
private final class FixtureOutput: PlaybackOutput {
  var blocked = Set<String>()
  var brokenQueue = Set<String>()
  var delays: [String: ResponseGate] = [:]
  var readinessGates: [String: ResponseGate] = [:]
  var failedBeforeReady = Set<String>()
  var staged: [String] = []
  var attempts: [String] = []
  var started: [String] = []
  var handoffs: [String] = []
  var queued: String?

  func resolve(_ song: Song) async throws -> PlaybackTrack {
    attempts.append(song.id)
    let fails = blocked.contains(song.id)
    if let gate = delays[song.id] { await gate.wait() }
    if fails { throw URLError(.cannotLoadFromNetwork) }
    return PlaybackTrack(song: song, quality: .q320k, isOffline: false, item: nil)
  }

  func stageChannel(_ track: PlaybackTrack) async -> StagedPlayback? {
    staged.append(track.song.id)
    // The candidate has been inserted on its own output but is not ready yet.
    // Ignore cancellation to exercise the manager's ownership check on return.
    if let gate = readinessGates[track.song.id] { await gate.wait() }
    if failedBeforeReady.contains(track.song.id) { return nil }
    return StagedPlayback(track: track, player: nil)
  }

  func commitChannel(_ staged: StagedPlayback) -> Bool {
    activate(staged.track, queued: false)
  }

  func enqueue(_ track: PlaybackTrack) -> Bool {
    guard queued == nil else { return false }
    queued = track.song.id
    return true
  }

  func discard(_ track: PlaybackTrack) {
    if queued == track.song.id { queued = nil }
  }

  func activate(_ track: PlaybackTrack, queued: Bool) -> Bool {
    if queued {
      guard self.queued == track.song.id, !brokenQueue.contains(track.song.id) else { return false }
      handoffs.append(track.song.id)
    }
    self.queued = nil
    started.append(track.song.id)
    return true
  }
}

final class ContinuousPlaybackTests: XCTestCase {
  private func song(_ n: Int, platform: MusicPlatform = .wy) -> Song {
    Song(platform: platform, songmid: String(n), name: "曲目\(n)", artist: "歌手\(n)", duration: 200)
  }

  @MainActor
  private func makePlayer(at directory: URL, output: FixtureOutput? = nil) -> AudioPlayerManager {
    let key = "imusic.player.playMode"
    let old = UserDefaults.standard.string(forKey: key)
    addTeardownBlock { UserDefaults.standard.set(old, forKey: key) }
    return AudioPlayerManager(sourceManager: LXSourceManager(directory: directory),
                       searchService: MusicSearchService(providers: [:]),
                       libraryStore: LibraryStore(directory: directory),
                       downloadManager: DownloadManager(directory: directory),
                       tasteProfile: TasteProfileStore(directory: directory),
                       directory: directory, registerSystemControls: false, output: output ?? FixtureOutput())
  }

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    addTeardownBlock { try FileManager.default.removeItem(at: url) }
    return url
  }

  @MainActor
  func testManualAndEndAdvanceBeyondFirstSixtyWithoutPreloadDelay() async throws {
    let player = makePlayer(at: try temporaryDirectory())
    let first = (0..<60).map { song($0) }
    var requests = 0
    let gate = ResponseGate()
    let session = RoamSession(channel: .comprehensive, excluded: [], initial: first) { _, _ in
      requests += 1
      await gate.wait()
      return (40..<110).map { self.song($0, platform: .tx) }
    }
    let began = await player.beginRoam(session, selected: first[0])
    XCTAssertTrue(began)
    var heard = Set([first[0].normalizedTrackKey])
    for step in 1...85 {
      if step == 53 {
        XCTAssertEqual(session.pending.count, 7)
        gate.finish()
        await session.refillIfNeeded()?.value
      }
      if step.isMultiple(of: 3) {
        await player.schedulePreloadUpcoming(delay: 0)?.value
        let reserved = try XCTUnwrap(player.nextSelection()?.song)
        XCTAssertEqual(player.nextSelection()?.song.id, reserved.id)
        XCTAssertEqual(player.preloadedSongID, reserved.id)
        if step.isMultiple(of: 6) {
          player.togglePlayMode()
          XCTAssertNil(session.reserved)
          player.togglePlayMode()
        }
      }
      let expected = session.reserved
      player.playNext(manualTrigger: step.isMultiple(of: 2))
      await player.advanceTask?.value
      let current = try XCTUnwrap(player.currentSong)
      if let expected { XCTAssertEqual(current.id, expected.id) }
      XCTAssertTrue(heard.insert(current.normalizedTrackKey).inserted)
      XCTAssertFalse(player.queue.contains { $0.normalizedTrackKey == current.normalizedTrackKey })
    }
    XCTAssertEqual(requests, 1)
    XCTAssertEqual(heard.count, 86)
    XCTAssertGreaterThanOrEqual(heard.subtracting(first.map(\.normalizedTrackKey)).count, 26)
  }

  @MainActor
  func testEmptyDuplicateRetryAndConcurrentNext() async throws {
    let player = makePlayer(at: try temporaryDirectory())
    let current = song(0)
    var requests = 0
    let gate = ResponseGate()
    let session = RoamSession(channel: .goldenEra, excluded: [], initial: [current]) { page, _ in
      requests += 1
      await gate.wait()
      if page == 0 { return [] }
      if page == 1 { return [self.song(0, platform: .tx)] }
      return (1...10).map { self.song($0) }
    }
    let began = await player.beginRoam(session, selected: current)
    XCTAssertTrue(began)
    player.playNext()
    player.playNext(manualTrigger: false)
    gate.finish()
    await player.advanceTask?.value
    XCTAssertEqual(requests, 2)
    XCTAssertTrue(player.queue.isEmpty)
    XCTAssertEqual(player.currentSong?.id, current.id)
    XCTAssertTrue(player.needsRoamRetry)
    player.playNext()
    player.playNext()
    await player.advanceTask?.value
    XCTAssertEqual(requests, 3)
    XCTAssertFalse(player.needsRoamRetry)
    XCTAssertEqual(player.queue.count, 9)
    XCTAssertNotEqual(player.currentSong?.id, current.id)
  }

  @MainActor
  func testOldRefillCannotWriteIntoReplacementOrPlaylist() async throws {
    let player = makePlayer(at: try temporaryDirectory())
    let gate = ResponseGate()
    let old = RoamSession(channel: .favoriteArtists, excluded: []) { _, _ in
      await gate.wait()
      return [self.song(9)]
    }
    let beganOld = await player.beginRoam(old, selected: song(0))
    XCTAssertTrue(beganOld)
    let task = old.refillIfNeeded()
    await gate.waitForRequest()
    let replacement = RoamSession(channel: .freshExplore, excluded: [], initial: [song(2)]) { _, _ in
      await Task.yield()
      return [self.song(10)]
    }
    let beganReplacement = await player.beginRoam(replacement, selected: song(1))
    XCTAssertTrue(beganReplacement)
    let second = replacement.refillIfNeeded()
    gate.finish()
    await task?.value
    XCTAssertFalse(player.queue.contains { $0.id == self.song(9).id })
    player.play(song: song(3), in: [song(3), song(4)])
    await second?.value
    XCTAssertEqual(player.queue.map(\.id), [song(3).id, song(4).id])
    player.playNext()
    await player.advanceTask?.value
    XCTAssertEqual(player.currentSong?.id, song(4).id)
  }

  @MainActor
  func testLegacySnapshotWithoutSourceOrCredits() throws {
    let dir = try temporaryDirectory()
    let old = song(12)
    let row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old))
    let data = try JSONSerialization.data(withJSONObject: ["song": row, "queue": [row]])
    try data.write(to: dir.appendingPathComponent("last_playback_snapshot.json"))
    let player = makePlayer(at: dir)
    XCTAssertEqual(player.currentSong?.id, old.id)
    XCTAssertNil(player.queueArtist)
    XCTAssertEqual(player.queue.map(\.id), [old.id])
  }

  @MainActor
  func testRankPreferenceSkipAndCrossPlatformMerge() throws {
    let profile = TasteProfileStore(directory: try temporaryDirectory())
    let liked = Song(platform: .wy, songmid: "x", name: "样本", artist: "甲", duration: 200, genreTags: ["民谣"])
    let skipped = song(1)
    profile.recordListening(song: liked, listenedSeconds: 195, duration: 200)
    profile.recordListening(song: skipped, listenedSeconds: 0.5, duration: 200, manualSkip: true)
    let taste = RoamTaste(profile: profile, favorites: [skipped, song(2)], history: [skipped, liked])
    XCTAssertEqual(taste.seeds.map(\.id), [liked.id, song(2).id])
    XCTAssertTrue(taste.recent.contains(song(1, platform: .tx).normalizedTrackKey))
    XCTAssertLessThan(profile.songAffinity(for: skipped.id), 0)
    let score: (Song) -> Double = {
      taste.score($0, channel: .comprehensive, current: nil, intent: .init())
    }
    let match = Song(platform: .wy, songmid: "a", name: "甲曲", artist: "甲")
    let genre = Song(platform: .wy, songmid: "b", name: "乙曲", artist: "乙", genreTags: ["民谣"])
    XCTAssertGreaterThan(score(match), score(song(3)))
    XCTAssertGreaterThan(score(genre), score(song(3)))
    XCTAssertGreaterThan(score(song(2)), score(song(3)))
    XCTAssertLessThan(score(skipped), score(song(3)))
    var hot = match
    hot.chartRank = 1
    var lower = match
    lower.chartRank = 55
    XCTAssertGreaterThan(score(hot), score(lower))
    XCTAssertGreaterThan(score(lower), score(match))
    let copy = Song(platform: .tx, songmid: "b", name: "甲曲 (Live)", artist: "甲", coverURL: "fixture")
    let merged = SmartShuffleEngine.deduplicate([hot, copy])
    XCTAssertEqual(merged.map(\.id), [copy.id])
    XCTAssertEqual(merged.first?.chartRank, 1)
    let bag = RoamSession(channel: .comprehensive, excluded: taste.recent,
                          initial: [skipped, liked, match, song(3), song(4), song(5)]) { _, _ in [] }
    XCTAssertEqual(bag.pending.count, 4)
    XCTAssertEqual(bag.reserve(using: score, random: { 0.11 })?.id, match.id)
  }

  @MainActor
  func testJaySearchToArtistPageQueueAndSnapshot() async throws {
    let jay = Artist(platform: .wy, platformID: "100", name: "周杰伦")
    let other = Artist(platform: .wy, platformID: "101", name: jay.name)
    let similar = Artist(platform: .wy, platformID: "102", name: "小周杰伦")
    let partner = Artist(platform: .wy, platformID: "103", name: "合作者")
    let solo = Song(platform: .wy, songmid: "1", name: "晴天", artist: jay.name, credits: [jay])
    let wrong = Song(platform: .wy, songmid: "2", name: "晴天", artist: other.name, credits: [other])
    let duet = Song(platform: .wy, songmid: "3", name: "合作曲", artist: "合作者 / 周杰伦", credits: [partner, jay])
    let titleOnly = Song(platform: .wy, songmid: "4", name: jay.name, artist: partner.name, credits: [partner])
    let provider = FixtureProvider(platform: .wy, songs: [wrong, solo, duet, titleOnly],
                                   artists: [similar, jay, other], hot: [wrong, solo])
    let service = MusicSearchService(providers: [.wy: provider, .tx: FixtureProvider(platform: .tx, fails: true)])
    let result = await service.discover(keyword: "周杰伦", platform: nil)
    XCTAssertTrue(result.hadFailure)
    XCTAssertEqual(result.songs.count, 4)
    XCTAssertEqual(result.artists.map(\.id), [jay.id, other.id, similar.id])
    let selected = try XCTUnwrap(result.artists.first)
    let page = await service.artistPage(selected, known: result.songs)
    XCTAssertFalse(page.hadFailure)
    XCTAssertEqual(page.songs.map(\.id), [solo.id, duet.id])
    let dir = try temporaryDirectory()
    let player = makePlayer(at: dir)
    player.play(song: titleOnly, in: [titleOnly, wrong])
    player.playArtist(selected, song: solo, in: page.songs)
    await player.loadTask?.value
    player.playPrevious()
    XCTAssertEqual(player.currentSong?.id, solo.id)
    XCTAssertEqual(player.nextSelection()?.song.id, duet.id)
    await player.schedulePreloadUpcoming(delay: 0)?.value
    player.playNext(manualTrigger: false)
    await player.advanceTask?.value
    XCTAssertEqual(player.currentSong?.id, duet.id)
    player.playNext()
    await player.advanceTask?.value
    XCTAssertEqual(player.currentSong?.id, solo.id)
    player.playMode = .repeatOne
    player.playNext(manualTrigger: false)
    XCTAssertEqual(player.currentSong?.id, solo.id)
    player.playNext()
    await player.advanceTask?.value
    XCTAssertEqual(player.currentSong?.id, duet.id)
    player.playMode = .smartShuffle
    player.removeFromQueue(solo)
    player.playNext()
    await player.advanceTask?.value
    XCTAssertEqual(player.currentSong?.id, duet.id)
    let restored = makePlayer(at: dir)
    XCTAssertEqual(restored.queueArtist?.id, selected.id)
    XCTAssertEqual(restored.nextSelection()?.song.id, duet.id)
  }

  @MainActor
  func testFallbackNameAndFailureEmptyAndObsoleteRequests() async throws {
    let named = Artist(platform: .kw, platformID: nil, name: "周杰伦")
    XCTAssertTrue(named.includes(Song(platform: .kw, songmid: "1", name: "合唱", artist: "甲 / 周杰伦")))
    XCTAssertFalse(named.includes(Song(platform: .kw, songmid: "2", name: "周杰伦", artist: "小周杰伦")))
    XCTAssertFalse(named.includes(Song(platform: .tx, songmid: "3", name: "同名", artist: "周杰伦")))
    let service = MusicSearchService(providers: [.kw: FixtureProvider(platform: .kw),
                                                 .tx: FixtureProvider(platform: .tx, fails: true)])
    let state = DiscoveryState()
    await state.run { await service.discover(keyword: "失败", platform: .tx) }.value
    XCTAssertTrue(state.result?.hadFailure == true)
    let gate = ResponseGate()
    let old = state.run {
      await gate.wait()
      return DiscoveryResult(artists: [named])
    }
    await gate.waitForRequest()
    await state.run { await service.discover(keyword: "空", platform: .kw) }.value
    gate.finish()
    await old.value
    XCTAssertFalse(try XCTUnwrap(state.result).hadFailure)
    XCTAssertTrue(state.result?.artists.isEmpty == true)
    let cleared = state.run { DiscoveryResult(artists: [named]) }
    state.clear()
    await cleared.value
    XCTAssertNil(state.result)
    XCTAssertFalse(state.loading)
  }

  private var singer: Artist { Artist(platform: .wy, platformID: "100", name: "周杰伦") }

  private func artistSongs(_ count: Int) -> [Song] {
    (0..<count).map {
      Song(platform: .wy, songmid: String($0), name: "专辑曲目\($0)", artist: singer.name, credits: [singer])
    }
  }

  @MainActor
  func testArtistHandoffSkipsBadResolutionAndFailedQueuedItem() async throws {
    let tracks = artistSongs(3)
    let a = tracks[0], b = tracks[1], c = tracks[2]
    for failAfterInsert in [false, true] {
      let directory = try temporaryDirectory()
      let output = FixtureOutput()
      let player = makePlayer(at: directory, output: output)
      if failAfterInsert { output.brokenQueue.insert(b.id) } else { output.blocked.insert(b.id) }
      player.playArtist(singer, song: a, in: [a, b, song(99), c])
      await player.loadTask?.value
      await player.schedulePreloadUpcoming(delay: 0)?.value
      XCTAssertEqual(output.queued, failAfterInsert ? b.id : c.id)
      player.playNext(manualTrigger: false)
      await player.advanceTask?.value
      XCTAssertEqual(output.attempts, [a.id, b.id, c.id])
      XCTAssertEqual(output.started, [a.id, c.id])
      XCTAssertEqual(output.handoffs, failAfterInsert ? [] : [c.id])
      XCTAssertNil(output.queued)
      XCTAssertEqual(player.currentSong?.id, c.id)
      XCTAssertEqual(LibraryStore(directory: directory).recentHistory.map(\.id), [c.id, a.id])
      XCTAssertFalse(TasteProfileStore(directory: directory).events.contains { $0.songId == b.id })
    }
  }

  @MainActor
  func testRoamForegroundFailureAdvancesWithoutConsumingFailedTrack() async throws {
    let output = FixtureOutput()
    let player = makePlayer(at: try temporaryDirectory(), output: output)
    let a = song(0), b = song(1), c = song(2)
    let session = RoamSession(channel: .comprehensive, excluded: [], initial: [a, b, c]) { _, _ in [] }
    let began = await player.beginRoam(session, selected: a)
    XCTAssertTrue(began)
    output.blocked.insert(b.id)
    let first = session.reserve(using: { $0.id == b.id ? 1 : 0 }, random: { 0.2 })
    XCTAssertEqual(first?.id, b.id)
    player.playNext(manualTrigger: false)
    await player.advanceTask?.value
    XCTAssertEqual(output.attempts, [a.id, b.id, c.id])
    XCTAssertEqual(output.started, [a.id, c.id])
    XCTAssertEqual(session.excluded, [a.normalizedTrackKey, c.normalizedTrackKey])
    XCTAssertNil(session.reserved)
  }

  @MainActor
  func testRoamFailedReservationAndManualRetryStayInSession() async throws {
    let directory = try temporaryDirectory()
    let output = FixtureOutput()
    let player = makePlayer(at: directory, output: output)
    let a = song(0), b = song(1), c = song(2)
    let session = RoamSession(channel: .comprehensive, excluded: [], initial: [a, b, c]) { _, _ in [] }
    let began = await player.beginRoam(session, selected: a)
    XCTAssertTrue(began)
    output.blocked = [b.id, c.id]
    await player.schedulePreloadUpcoming(delay: 0)?.value
    XCTAssertNil(session.reserved)
    XCTAssertEqual(session.excluded, [a.normalizedTrackKey])
    player.playNext(manualTrigger: false)
    await player.advanceTask?.value
    XCTAssertTrue(player.needsRoamRetry)
    XCTAssertEqual(output.attempts.count, 3)
    XCTAssertEqual(output.started, [a.id])
    XCTAssertEqual(player.currentSong?.id, a.id)
    XCTAssertEqual(LibraryStore(directory: directory).recentHistory.map(\.id), [a.id])
    output.blocked.remove(c.id)
    player.playNext()
    await player.advanceTask?.value
    XCTAssertFalse(player.needsRoamRetry)
    XCTAssertEqual(output.started, [a.id, c.id])
    XCTAssertFalse(session.excluded.contains(b.normalizedTrackKey))
  }

  @MainActor
  func testSingleFailedArtistSongDoesNotLoopOrEscape() async throws {
    let output = FixtureOutput()
    let player = makePlayer(at: try temporaryDirectory(), output: output)
    let only = artistSongs(1)[0]
    output.blocked = [only.id]
    player.playArtist(singer, song: only, in: [only, song(3)])
    await player.loadTask?.value
    await player.advanceTask?.value
    XCTAssertEqual(output.attempts, [only.id])
    XCTAssertTrue(player.needsRoamRetry)
    output.blocked.removeAll()
    player.playNext()
    await player.advanceTask?.value
    XCTAssertEqual(output.started, [only.id])
  }

  @MainActor
  func testLateFailedPreloadDoesNotRejectNewQueueReservation() async throws {
    let output = FixtureOutput()
    let player = makePlayer(at: try temporaryDirectory(), output: output)
    let tracks = artistSongs(3)
    let gate = ResponseGate()
    output.blocked.insert(tracks[1].id)
    output.delays[tracks[1].id] = gate
    player.playArtist(singer, song: tracks[0], in: tracks)
    await player.loadTask?.value
    let oldTask = player.schedulePreloadUpcoming(delay: 0)
    await gate.waitForRequest()
    output.blocked.removeAll()
    output.delays.removeAll()
    let session = RoamSession(channel: .freshExplore, excluded: [], initial: [tracks[1]]) { _, _ in [] }
    let began = await player.beginRoam(session, selected: song(12))
    XCTAssertTrue(began)
    await player.schedulePreloadUpcoming(delay: 0)?.value
    gate.finish()
    await oldTask?.value
    XCTAssertEqual(session.reserved?.id, tracks[1].id)
    XCTAssertEqual(player.preloadedSongID, tracks[1].id)
    player.playNext()
    await player.advanceTask?.value
    XCTAssertEqual(output.handoffs, [tracks[1].id])
    XCTAssertEqual(output.started, [tracks[0].id, song(12).id, tracks[1].id])
  }

  @MainActor
  func testEndDuringChannelChangeHasExactlyOneOwner() async throws {
    enum Outcome: CaseIterable { case empty, unavailable, cancel, cancelTask, success, manual, pause }
    for outcome in Outcome.allCases {
      let output = FixtureOutput()
      let player = makePlayer(at: try temporaryDirectory(), output: output)
      let tracks = artistSongs(3)
      player.playArtist(singer, song: tracks[0], in: tracks)
      await player.loadTask?.value
      await player.schedulePreloadUpcoming(delay: 0)?.value
      let gate = ResponseGate()
      let replacement = song(42)
      if outcome == .unavailable { output.blocked.insert(replacement.id) }
      let session = RoamSession(channel: .goldenEra, excluded: []) { _, _ in
        await gate.wait()
        return outcome == .empty ? [] : [replacement]
      }
      let start = Task { await player.beginRoam(session) }
      await gate.waitForRequest()
      player.playNext(manualTrigger: false)
      XCTAssertEqual(output.started, [tracks[0].id])
      switch outcome {
      case .cancel: player.cancelPendingStart()
      case .cancelTask: start.cancel()
      case .manual: player.playNext()
      case .pause: player.pausePlayback()
      default: break
      }
      gate.finish()
      let success = await start.value
      await player.advanceTask?.value
      XCTAssertEqual(success, outcome == .success)
      let next = outcome == .success ? replacement : tracks[1]
      let expected = outcome == .pause ? [tracks[0].id] : [tracks[0].id, next.id]
      XCTAssertEqual(output.started, expected, "\(outcome)")
      XCTAssertEqual(player.currentSong?.id, expected.last)
    }
  }

  @MainActor
  func testLastBrokenRoamCandidateWaitsForInFlightRefill() async throws {
    for preload in [true, false] {
      let output = FixtureOutput()
      let player = makePlayer(at: try temporaryDirectory(), output: output)
      let a = song(0), b = song(1), c = song(2)
      let refill = ResponseGate()
      let session = RoamSession(channel: .comprehensive, excluded: [], initial: [a, b]) { page, _ in
        guard page == 0 else { return [] }
        await refill.wait()
        return [c]
      }
      let began = await player.beginRoam(session, selected: a)
      XCTAssertTrue(began)
      await refill.waitForRequest()
      output.blocked = [b.id]
      if preload {
        await player.schedulePreloadUpcoming(delay: 0)?.value
        XCTAssertNil(player.preloadedSongID)
      }
      player.playNext(manualTrigger: false)
      for _ in 0..<100 where !output.attempts.contains(b.id) { await Task.yield() }
      XCTAssertEqual(output.attempts, [a.id, b.id])
      XCTAssertEqual(session.pending.map(\.id), [b.id])
      XCTAssertEqual(session.page, 1)
      XCTAssertTrue(player.waitingForNext)
      XCTAssertFalse(player.needsRoamRetry)
      player.playNext() // Same handoff while the request is outstanding.
      refill.finish()
      await player.advanceTask?.value
      XCTAssertEqual(output.attempts, [a.id, b.id, c.id])
      XCTAssertEqual(output.started, [a.id, c.id])
      XCTAssertEqual(player.currentSong?.id, c.id)
      XCTAssertFalse(player.needsRoamRetry)
      XCTAssertFalse(session.excluded.contains(b.normalizedTrackKey))
    }
  }

  @MainActor
  func testRoamRetryFetchesAnotherBatchBeforeRetryingBrokenSong() async throws {
    let output = FixtureOutput()
    let player = makePlayer(at: try temporaryDirectory(), output: output)
    let a = song(0), b = song(1), c = song(2)
    let outage = ResponseGate(), restored = ResponseGate()
    let session = RoamSession(channel: .comprehensive, excluded: [], initial: [a, b]) { page, _ in
      if page < 2 { await outage.wait(); return [] }
      guard page == 2 else { return [] }
      await restored.wait()
      return [b, c]
    }
    let began = await player.beginRoam(session, selected: a)
    XCTAssertTrue(began)
    await outage.waitForRequest()
    output.blocked = [b.id]
    await player.schedulePreloadUpcoming(delay: 0)?.value
    player.playNext(manualTrigger: false)
    outage.finish()
    await player.advanceTask?.value
    XCTAssertEqual(session.page, 2)
    XCTAssertTrue(player.needsRoamRetry)
    XCTAssertEqual(output.started, [a.id])
    player.playNext()
    await restored.waitForRequest()
    XCTAssertTrue(player.waitingForNext)
    XCTAssertEqual(session.page, 3)
    XCTAssertEqual(output.attempts, [a.id, b.id])
    restored.finish()
    await player.advanceTask?.value
    XCTAssertEqual(output.attempts, [a.id, b.id, c.id])
    XCTAssertEqual(output.started, [a.id, c.id])
    XCTAssertFalse(player.needsRoamRetry)
  }

  @MainActor
  func testRefillThresholdUsesEligibleCount() async throws {
    let broken = (1...8).map { song($0) }
    let blocked = Set(broken.map(\.normalizedTrackKey))
    let fresh = song(9)
    let session = RoamSession(channel: .comprehensive, excluded: [], initial: broken) { _, _ in [fresh] }
    XCTAssertNil(session.refillIfNeeded())
    XCTAssertEqual(session.eligibleCount(avoiding: blocked), 0)
    await session.refillIfNeeded(avoiding: blocked)?.value
    XCTAssertEqual(session.eligibleCount(avoiding: blocked), 1)
    XCTAssertEqual(session.reserve(avoiding: blocked, using: { _ in 0 })?.id, fresh.id)
  }

  @MainActor
  func testArtistRetriesContinueAfterThreeBrokenTracks() async throws {
    for preload in [false, true] {
      let output = FixtureOutput()
      let player = makePlayer(at: try temporaryDirectory(), output: output)
      let tracks = artistSongs(5)
      let bad = tracks[1...3].map(\.id)
      output.blocked = Set(bad)
      var mixed = tracks
      mixed.insert(song(99), at: 4)
      player.playArtist(singer, song: tracks[0], in: mixed)
      await player.loadTask?.value
      if preload {
        await player.schedulePreloadUpcoming(delay: 0)?.value
        XCTAssertEqual(output.attempts, [tracks[0].id] + bad)
        XCTAssertNil(output.queued)
      }
      player.playNext(manualTrigger: false)
      await player.advanceTask?.value
      if !preload {
        XCTAssertTrue(player.needsRoamRetry)
        XCTAssertEqual(output.attempts, [tracks[0].id] + bad)
        player.playNext()
        await player.advanceTask?.value
      }
      XCTAssertEqual(output.attempts, tracks.map(\.id))
      XCTAssertEqual(output.started, [tracks[0].id, tracks[4].id])
      XCTAssertEqual(player.queueArtist, singer)
      XCTAssertFalse(player.needsRoamRetry)
    }
  }

  @MainActor
  func testArtistRetriesWrapOnlyAfterFullFailedPass() async throws {
    let output = FixtureOutput()
    let player = makePlayer(at: try temporaryDirectory(), output: output)
    let tracks = artistSongs(5)
    output.blocked = Set(tracks.dropFirst().map(\.id))
    player.playArtist(singer, song: tracks[0], in: tracks)
    await player.loadTask?.value
    for _ in 0..<2 {
      player.playNext()
      await player.advanceTask?.value
      XCTAssertTrue(player.needsRoamRetry)
    }
    XCTAssertEqual(output.attempts, tracks.map(\.id))
    XCTAssertEqual(output.started, [tracks[0].id])
    output.blocked.remove(tracks[1].id)
    player.playNext()
    await player.advanceTask?.value
    XCTAssertEqual(output.started, [tracks[0].id, tracks[1].id])
    XCTAssertFalse(player.needsRoamRetry)
  }

  @MainActor
  func testChannelTakeoverWaitsForFirstReadyAndIgnoresLateResults() async throws {
    enum Outcome: CaseIterable { case ready, failed, failedWhilePlaying, cancel, pause, lateReady, lateFailure }
    for outcome in Outcome.allCases {
      let directory = try temporaryDirectory()
      let output = FixtureOutput()
      let player = makePlayer(at: directory, output: output)
      let tracks = artistSongs(3)
      player.playArtist(singer, song: tracks[0], in: tracks)
      await player.loadTask?.value
      await player.schedulePreloadUpcoming(delay: 0)?.value
      let candidate = song(42), manual = song(99)
      let gate = ResponseGate()
      output.readinessGates[candidate.id] = gate
      if [Outcome.failed, .failedWhilePlaying, .lateFailure].contains(outcome) {
        output.failedBeforeReady.insert(candidate.id)
      }
      let session = RoamSession(channel: .freshExplore, excluded: [], initial: [candidate]) { _, _ in [] }
      let start = Task { await player.beginRoam(session, selected: candidate) }
      await gate.waitForRequest()
      XCTAssertEqual(output.staged, [candidate.id])
      XCTAssertEqual(output.queued, tracks[1].id)
      XCTAssertEqual(player.currentSong?.id, tracks[0].id)
      XCTAssertEqual(player.queueArtist, singer)
      if outcome != .failedWhilePlaying { player.playNext(manualTrigger: false) }
      XCTAssertEqual(output.started, [tracks[0].id])
      switch outcome {
      case .cancel: player.cancelPendingStart()
      case .pause: player.pausePlayback()
      case .lateReady, .lateFailure:
        player.play(song: manual, in: [manual, song(100)])
        await player.loadTask?.value
      default: break
      }
      gate.finish()
      let success = await start.value
      await player.advanceTask?.value
      XCTAssertEqual(success, outcome == .ready)
      let expected: [String]
      switch outcome {
      case .ready:
        expected = [tracks[0].id, candidate.id]
        XCTAssertNil(player.queueArtist)
      case .failed, .cancel:
        expected = [tracks[0].id, tracks[1].id]
        XCTAssertEqual(output.handoffs, [tracks[1].id])
        XCTAssertEqual(player.queueArtist, singer)
      case .failedWhilePlaying:
        expected = [tracks[0].id]
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.queueArtist, singer)
        XCTAssertEqual(output.queued, tracks[1].id)
      case .pause:
        expected = [tracks[0].id]
        XCTAssertFalse(player.isPlaying)
      case .lateReady, .lateFailure:
        expected = [tracks[0].id, manual.id]
        XCTAssertEqual(player.queue.map(\.id), [manual.id, song(100).id])
      }
      XCTAssertEqual(output.started, expected, "\(outcome)")
      XCTAssertEqual(player.currentSong?.id, expected.last)
      XCTAssertEqual(LibraryStore(directory: directory).recentHistory.map(\.id), Array(expected.reversed()))
    }
  }

  @MainActor
  func testEndArrivingAfterPauseDoesNotRestartPlaybackDuringChannelPreparation() async throws {
    let output = FixtureOutput()
    let player = makePlayer(at: try temporaryDirectory(), output: output)
    let tracks = artistSongs(3)
    player.playArtist(singer, song: tracks[0], in: tracks)
    await player.loadTask?.value
    await player.schedulePreloadUpcoming(delay: 0)?.value

    let candidate = song(42)
    let gate = ResponseGate()
    output.readinessGates[candidate.id] = gate
    let session = RoamSession(channel: .freshExplore, excluded: [], initial: [candidate]) { _, _ in [] }
    let start = Task { await player.beginRoam(session, selected: candidate) }
    await gate.waitForRequest()
    player.pausePlayback()

    // The end callback can run during the fade or after the observer is removed.
    player.playNext(manualTrigger: false)
    await player.advanceTask?.value
    gate.finish()
    let tookOver = await start.value
    XCTAssertFalse(tookOver)
    XCTAssertFalse(player.isPlaying)
    XCTAssertFalse(player.waitingForNext)
    XCTAssertEqual(player.currentSong?.id, tracks[0].id)
    XCTAssertEqual(player.queueArtist, singer)
    XCTAssertEqual(output.started, [tracks[0].id])

    player.playMode = .repeatOne
    player.playNext(manualTrigger: false)
    XCTAssertFalse(player.isPlaying)
    player.playNext()
    await player.advanceTask?.value
    XCTAssertTrue(player.isPlaying)
    XCTAssertEqual(output.started, [tracks[0].id, tracks[1].id])
  }

  @MainActor
  func testPausedDirectResolutionIgnoresLateSuccessAndFailure() async throws {
    for fails in [false, true] {
      let directory = try temporaryDirectory()
      let output = FixtureOutput()
      let player = makePlayer(at: directory, output: output)
      let tracks = artistSongs(2)
      let first = tracks[0]
      let old = ResponseGate()
      output.delays[first.id] = old
      if fails { output.blocked.insert(first.id) }
      player.playArtist(singer, song: first, in: tracks)
      await old.waitForRequest()
      let oldLoad = player.loadTask

      // Exercise the user-facing toggle while the initial load is pending.
      player.togglePlayPause()
      XCTAssertFalse(player.isLoadingTrack)
      XCTAssertTrue(oldLoad?.isCancelled == true)
      old.finish()
      await oldLoad?.value
      await player.advanceTask?.value
      XCTAssertFalse(player.isPlaying)
      XCTAssertFalse(player.waitingForNext)
      XCTAssertFalse(player.needsRoamRetry)
      XCTAssertEqual(player.currentSong?.id, first.id)
      XCTAssertEqual(output.attempts, [first.id])
      XCTAssertTrue(output.started.isEmpty)
      XCTAssertTrue(LibraryStore(directory: directory).recentHistory.isEmpty)

      output.delays.removeAll()
      output.blocked.removeAll()
      player.togglePlayPause()
      await player.loadTask?.value
      XCTAssertTrue(player.isPlaying)
      XCTAssertEqual(output.started, [first.id])
    }
  }

  @MainActor
  func testCancelledResolutionCannotFinishNewLoadOfSameSong() async throws {
    let output = FixtureOutput()
    let player = makePlayer(at: try temporaryDirectory(), output: output)
    let tracks = artistSongs(2)
    let first = tracks[0]
    let old = ResponseGate(), current = ResponseGate()
    output.delays[first.id] = old
    player.playArtist(singer, song: first, in: tracks)
    await old.waitForRequest()
    let oldLoad = player.loadTask
    player.pausePlayback()
    output.delays[first.id] = current
    player.togglePlayPause()
    await current.waitForRequest()

    old.finish()
    await oldLoad?.value
    XCTAssertTrue(player.isLoadingTrack)
    XCTAssertFalse(player.isPlaying)
    XCTAssertTrue(output.started.isEmpty)
    current.finish()
    await player.loadTask?.value
    XCTAssertFalse(player.isLoadingTrack)
    XCTAssertTrue(player.isPlaying)
    XCTAssertEqual(output.started, [first.id])
  }

  @MainActor
  func testSingleSupportedChartStartsAndRefillsWithoutSearchHits() async throws {
    for platform in [MusicPlatform.kw, .kg] {
      let output = FixtureOutput()
      let player = makePlayer(at: try temporaryDirectory(), output: output)
      let empty = MusicSearchService(providers: [platform: FixtureProvider(platform: platform)])
      let session = RoamSession(channel: .comprehensive, excluded: []) { page, _ in
        guard page < 2 else { return [] }
        let hits = await SodaRoamService.rankedChart(
          channel: .comprehensive, platforms: [platform.rawValue], page: page
        ) { chart in
          guard chart.platform == platform else { return [] }
          return [Song(platform: platform, songmid: chart.id, name: chart.name, artist: "歌手")]
        }
        let fallback = await empty.search(keyword: "热门", platform: platform)
        return hits + fallback
      }
      let began = await player.beginRoam(session)
      XCTAssertTrue(began)
      let first = try XCTUnwrap(player.currentSong)
      XCTAssertEqual(first.songmid, platform == .kw ? "kw_16" : "kg_8888")
      XCTAssertEqual(first.chartRank, 1)
      player.playNext(manualTrigger: false)
      await player.advanceTask?.value
      XCTAssertEqual(output.started.count, 2)
      XCTAssertNotEqual(player.currentSong?.id, first.id)
      XCTAssertEqual(player.currentSong?.platform, platform)
      XCTAssertEqual(player.currentSong?.chartRank, 1)
    }
  }

  @MainActor
  func testGroupNamesAndCollaboratorsAcrossCreditFormats() throws {
    for name in ["AC/DC", "Simon & Garfunkel"] {
      let credit = Artist(platform: .wy, platformID: "55", name: name)
      let structured = Song(platform: .wy, songmid: "1", name: "同曲", artist: name, credits: [credit])
      let text = Song(platform: .kg, songmid: "2", name: "同曲", artist: name)
      let parsed = Artist.fromText(name, platform: .kw, soloID: 123)
      XCTAssertEqual(parsed.map(\.name), [name])
      XCTAssertEqual(parsed.first?.platformID, "123")
      XCTAssertEqual(text.artists.map(\.name), [name])
      XCTAssertEqual(text.normalizedTrackKey, structured.normalizedTrackKey)
      XCTAssertEqual(SmartShuffleEngine.deduplicate([text, structured]).count, 1)
      let profile = TasteProfileStore(directory: try temporaryDirectory())
      profile.recordListening(song: structured, listenedSeconds: 1, duration: 200, manualSkip: true)
      let taste = RoamTaste(profile: profile, favorites: [text], history: [])
      XCTAssertTrue(taste.recent.contains(text.normalizedTrackKey))
      XCTAssertTrue(taste.seeds.isEmpty)
    }
    let credits = [singer, Artist(platform: .wy, platformID: "200", name: "合作者")]
    let duet = Song(platform: .wy, songmid: "3", name: "合唱", artist: "周杰伦 / 合作者", credits: credits)
    for label in ["周杰伦&合作者", "周杰伦、合作者", "周杰伦 / 合作者"] {
      let text = Song(platform: .kw, songmid: "4", name: "合唱", artist: label)
      XCTAssertEqual(text.primaryArtists, credits.map(\.name))
      XCTAssertEqual(duet.normalizedTrackKey, text.normalizedTrackKey)
    }
    let pair = [Artist(platform: .wy, platformID: "1", name: "Alice"),
                Artist(platform: .wy, platformID: "2", name: "Bob")]
    let english = Song(platform: .wy, songmid: "5", name: "合作", artist: "Alice / Bob", credits: pair)
    let ambiguous = Song(platform: .kw, songmid: "6", name: "合作", artist: "Alice & Bob")
    XCTAssertEqual(english.normalizedTrackKey, ambiguous.normalizedTrackKey)
    XCTAssertEqual(ambiguous.artists.count, 1)
    XCTAssertTrue(pair[1].includes(english))
    XCTAssertTrue(credits[1].includes(duet))
    XCTAssertFalse(Artist(platform: .wy, platformID: "201", name: "合作者").includes(duet))
  }
}
