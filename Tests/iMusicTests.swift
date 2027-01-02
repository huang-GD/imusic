import XCTest
@testable import iMusic

final class iMusicTests: XCTestCase {
  func testLRCParserMergesTranslation() {
    let lrc = """
    [00:12.50]故事的小黄花
    [00:18.00]从出生那年就飘着
    """
    let trans = """
    [00:12.55]The little yellow flower
    [00:18.10]Floating since birth
    """
    let lines = LRCParser.parse(lrc: lrc, translationLrc: trans)
    XCTAssertEqual(lines.count, 2)
    XCTAssertEqual(lines[0].text, "故事的小黄花")
    XCTAssertEqual(lines[0].translation, "The little yellow flower")
    XCTAssertEqual(lines[1].time, 18.0, accuracy: 0.01)
  }

  func testLXScriptMetadataAndSandboxExecution() async throws {
    let sampleJS = """
    /**
     * @name 测试落雪音源
     * @description 用于验证 JSCore 沙箱
     * @version 2.1.0
     * @author Tester
     */
    const { EVENT_NAMES, on, send, utils } = globalThis.lx;
    on(EVENT_NAMES.request, ({ source, action, info }) => {
      if (action === 'musicUrl') {
        const sig = utils.crypto.md5(info.musicInfo.songmid);
        return Promise.resolve('https://example.com/' + source + '/' + sig + '.mp3');
      }
      return Promise.reject(new Error('unsupported'));
    });
    send(EVENT_NAMES.inited, {
      status: true,
      sources: {
        wy: { qualitys: ['128k', '320k', 'flac'] }
      }
    });
    """

    let meta = LXSourceScript.parseMetadata(from: sampleJS)
    XCTAssertEqual(meta.name, "测试落雪音源")
    XCTAssertEqual(meta.version, "2.1.0")

    let script = LXSourceScript(name: meta.name, version: meta.version, rawScript: sampleJS)
    let engine = LXScriptEngine()
    let supported = try await engine.load(script: script)
    XCTAssertEqual(supported["wy"], ["128k", "320k", "flac"])

    let song = Song(platform: .wy, songmid: "12345", name: "晴天", artist: "周杰伦")
    let url = try await engine.resolveMusicURL(song: song, quality: .flac)
    XCTAssertTrue(url.absoluteString.hasPrefix("https://example.com/wy/"))
    XCTAssertTrue(url.absoluteString.hasSuffix(".mp3"))
  }

  @MainActor
  func testTasteProfileAndSmartShuffle() {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let profile = TasteProfileStore(directory: tempDir)
    let favSong = Song(platform: .wy, songmid: "1", name: "晴天", artist: "周杰伦", duration: 260, publishYear: 2003)
    let skipSong = Song(platform: .kw, songmid: "2", name: "未知曲目", artist: "路人歌手", duration: 200, publishYear: 2023)

    profile.recordListening(song: favSong, listenedSeconds: 250, duration: 260, isRepeatPlay: true)
    profile.recordListening(song: skipSong, listenedSeconds: 8, duration: 200, isRepeatPlay: false)

    XCTAssertEqual(profile.summary.topArtists.first?.name, "周杰伦")
    XCTAssertEqual(profile.summary.last30DaysHeatmap.count, 30)
    XCTAssertTrue(profile.artistAffinity(for: "周杰伦") > profile.artistAffinity(for: "路人歌手"))
    XCTAssertFalse(MusicChart.featured.isEmpty)
    XCTAssertTrue(AppUpdateChecker.isNewer(remote: "1.2.0", than: "1.1.0"))
    XCTAssertFalse(AppUpdateChecker.isNewer(remote: "1.2.0", than: "1.2.0"))

    let next = SmartShuffleEngine.pickNext(
      from: [favSong, skipSong],
      current: skipSong,
      recentTrackKeys: [skipSong.normalizedTrackKey],
      favoriteIDs: [favSong.id],
      profile: profile
    )
    XCTAssertEqual(next?.song.id, favSong.id)

    let dupQQ = Song(platform: .tx, songmid: "tx_99", name: "晴天 (Live)", artist: "周杰伦")
    let deduped = SmartShuffleEngine.deduplicate([favSong, dupQQ])
    XCTAssertEqual(deduped.count, 1)

    let djNoise = Song(platform: .wy, songmid: "999", name: "晴天 (DJ加速版 0.8x)", artist: "未知")
    XCTAssertFalse(SodaRoamService.isCleanOriginalTrack(djNoise))
    XCTAssertTrue(SodaRoamService.isCleanOriginalTrack(favSong))
  }

  func testGitHubSourceDiscoveryAndBackwardCompatibleDecoding() throws {
    let blobURL = "https://github.com/pdone/lx-music-source/blob/main/allinone/latest.js"
    let expectedRaw = "https://raw.githubusercontent.com/pdone/lx-music-source/main/allinone/latest.js"
    XCTAssertEqual(GitHubSourceDiscoveryService.normalizeScriptURL(blobURL), expectedRaw)

    let slug1 = GitHubSourceDiscoveryService.parseRepoSlug("pdone/lx-music-source")
    XCTAssertEqual(slug1?.owner, "pdone")
    XCTAssertEqual(slug1?.repo, "lx-music-source")

    let slug2 = GitHubSourceDiscoveryService.parseRepoSlug("https://github.com/pdone/lx-music-source.git")
    XCTAssertEqual(slug2?.owner, "pdone")
    XCTAssertEqual(slug2?.repo, "lx-music-source")

    let directOnly = GitHubSourceDiscoveryService.candidateURLs(for: blobURL, mirrorPrefix: "")
    XCTAssertEqual(directOnly.map(\.absoluteString), [expectedRaw])

    let withMirror = GitHubSourceDiscoveryService.candidateURLs(for: blobURL, mirrorPrefix: "https://ghproxy.net")
    XCTAssertEqual(withMirror.count, 2)
    XCTAssertEqual(withMirror[0].absoluteString, "https://ghproxy.net/\(expectedRaw)")
    XCTAssertEqual(withMirror[1].absoluteString, expectedRaw)

    // Backward-compatible decoding of legacy v1.5 `LXSourceScript` JSON without new v1.6 fields
    let legacyJSON = """
    {
      "id": "11111111-1111-1111-1111-111111111111",
      "name": "旧版音源",
      "description": "legacy",
      "version": "1.0.0",
      "author": "Tester",
      "homepage": "",
      "rawScript": "console.log('hi')",
      "sourceURL": "\(expectedRaw)",
      "importedAt": 700000000
    }
    """.data(using: .utf8)!
    let decoded = try JSONDecoder().decode(LXSourceScript.self, from: legacyJSON)
    XCTAssertEqual(decoded.name, "旧版音源")
    XCTAssertTrue(decoded.isTrackable)
    XCTAssertTrue(decoded.autoUpdateEnabled)
    XCTAssertNil(decoded.trackedRepo)
    XCTAssertNil(decoded.contentHash)
  }
}
