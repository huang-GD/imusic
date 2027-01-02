import AVFoundation
import Foundation

struct PlaybackTrack {
  let song: Song
  let quality: AudioQuality
  let isOffline: Bool
  let item: AVPlayerItem?
}

/// Staging keeps the real AVPlayerItem on the player which made it ready.
/// The live queue remains untouched until a synchronous, generation-checked commit.
struct StagedPlayback {
  let track: PlaybackTrack
  let player: AVQueuePlayer?
}

/// Keep resolution and AVQueuePlayer mutations separate. A late resolution
/// must pass the manager's generation check before it touches the player.
@MainActor
protocol PlaybackOutput: AnyObject {
  func resolve(_ song: Song) async throws -> PlaybackTrack
  func stageChannel(_ track: PlaybackTrack) async -> StagedPlayback?
  func commitChannel(_ staged: StagedPlayback) -> Bool
  func enqueue(_ track: PlaybackTrack) -> Bool
  func discard(_ track: PlaybackTrack)
  func activate(_ track: PlaybackTrack, queued: Bool) -> Bool
}

@MainActor
final class QueuePlaybackOutput: PlaybackOutput {
  private var player: AVQueuePlayer
  private let downloads: DownloadManager
  private let source: LXSourceManager

  init(player: AVQueuePlayer, downloads: DownloadManager, source: LXSourceManager) {
    self.player = player
    self.downloads = downloads
    self.source = source
  }

  func resolve(_ song: Song) async throws -> PlaybackTrack {
    let local = downloads.localFileURL(for: song)
    let url: URL
    let quality: AudioQuality
    if let local {
      url = local
      quality = downloads.downloadedQuality(for: song) ?? .flac
    } else {
      let resolved = try await source.resolvePlayableURL(for: song)
      url = resolved.url
      quality = resolved.quality
    }
    try Task.checkCancellation()
    let asset = AVURLAsset(url: url)
    guard try await asset.load(.isPlayable) else { throw URLError(.cannotDecodeContentData) }
    let item = AVPlayerItem(asset: asset)
    item.preferredForwardBufferDuration = max(45, min(110, song.duration > 30 ? song.duration / 3 : 90))
    item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
    return PlaybackTrack(song: song, quality: quality, isOffline: local != nil, item: item)
  }

  func stageChannel(_ track: PlaybackTrack) async -> StagedPlayback? {
    guard let item = track.item, !Task.isCancelled else { return nil }
    let candidate = AVQueuePlayer(items: [item])
    candidate.actionAtItemEnd = .none
    candidate.automaticallyWaitsToMinimizeStalling = true
    // A playable asset can still fail when the player opens its first stream.
    // Bound the wait even if the server stops responding in .unknown.
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(15))
    while item.status == .unknown {
      guard candidate.status != .failed, clock.now < deadline else { return nil }
      do { try await Task.sleep(nanoseconds: 50_000_000) }
      catch { return nil }
    }
    guard !Task.isCancelled, item.status == .readyToPlay else { return nil }
    return StagedPlayback(track: track, player: candidate)
  }

  func commitChannel(_ staged: StagedPlayback) -> Bool {
    guard let candidate = staged.player, let item = staged.track.item,
          candidate.currentItem === item, candidate.status != .failed,
          item.status == .readyToPlay else { return false }
    player = candidate
    return true
  }

  func enqueue(_ track: PlaybackTrack) -> Bool {
    guard let item = track.item, item.status != .failed, let current = player.currentItem,
          player.canInsert(item, after: current) else { return false }
    player.insert(item, after: current)
    return true
  }

  func discard(_ track: PlaybackTrack) {
    if let item = track.item, player.items().dropFirst().contains(where: { $0 === item }) {
      player.remove(item)
    }
  }

  func activate(_ track: PlaybackTrack, queued: Bool) -> Bool {
    guard let item = track.item, item.status != .failed else { return false }
    if queued {
      guard player.items().dropFirst().first === item else { return false }
      player.advanceToNextItem()
    } else {
      player.removeAllItems()
      player.insert(item, after: nil)
    }
    return player.currentItem === item
  }
}
