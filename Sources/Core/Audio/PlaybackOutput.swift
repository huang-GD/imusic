import AVFoundation
import Foundation

struct PlaybackTrack {
  let song: Song
  let quality: AudioQuality
  let isOffline: Bool
  let item: AVPlayerItem?
}

/// Keep resolution and AVQueuePlayer mutations separate. A late resolution
/// must pass the manager's generation check before it touches the player.
@MainActor
protocol PlaybackOutput: AnyObject {
  func resolve(_ song: Song) async throws -> PlaybackTrack
  func enqueue(_ track: PlaybackTrack) -> Bool
  func discard(_ track: PlaybackTrack)
  func activate(_ track: PlaybackTrack, queued: Bool) -> Bool
}

@MainActor
final class QueuePlaybackOutput: PlaybackOutput {
  private let player: AVQueuePlayer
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
