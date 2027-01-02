import SwiftUI

/// Dedicated Smart Roaming FM tab driven by on-device taste profiling.
struct RoamView: View {
  let onOpenPlayer: () -> Void

  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var tasteProfile: TasteProfileStore

  @State private var selectedChannel: RoamChannel = .comprehensive
  @State private var isRefreshing = false
  @State private var refreshTask: Task<Void, Never>?
  @State private var startTask: Task<Void, Never>?
  @State private var songForPlaylist: Song?

  private let columns = [
    GridItem(.flexible(), spacing: 10),
    GridItem(.flexible(), spacing: 10)
  ]

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          // Hero Card
          VStack(alignment: .leading, spacing: 10) {
            Text("✦ 纯本地智能随机 FM")
              .font(.caption.weight(.bold))
              .foregroundStyle(.white.opacity(0.88))

            Text("越听越懂你的私人电台")
              .font(.title2.bold())
              .foregroundStyle(.white)

            Text(heroSubtitle)
              .font(.caption)
              .foregroundStyle(.white.opacity(0.85))
              .lineLimit(2)

            HStack(spacing: 10) {
              Button {
                startTask?.cancel()
                let channel = selectedChannel
                startTask = Task {
                  if await player.startSmartRoaming(channel: channel) { onOpenPlayer() }
                }
              } label: {
                Label("立即开启漫游", systemImage: "play.fill")
                  .font(.subheadline.weight(.bold))
                  .padding(.horizontal, 16)
                  .padding(.vertical, 9)
                  .background(.white)
                  .foregroundStyle(IMusicPalette.accent)
                  .clipShape(Capsule())
              }
              .buttonStyle(.plain)

              Button {
                loadCandidates()
              } label: {
                Label("换一批", systemImage: "arrow.triangle.2.circlepath")
                  .font(.caption.weight(.semibold))
                  .padding(.horizontal, 12)
                  .padding(.vertical, 9)
                  .background(.white.opacity(0.2))
                  .foregroundStyle(.white)
                  .clipShape(Capsule())
              }
              .buttonStyle(.plain)
            }
            .padding(.top, 4)
          }
          .padding(18)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            LinearGradient(
              colors: [IMusicPalette.accent, Color.purple, Color(red: 0.14, green: 0.12, blue: 0.34)],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

          // Channels Grid
          Text("切换漫游频道")
            .font(.headline)

          LazyVGrid(columns: columns, spacing: 10) {
            ForEach(RoamChannel.allCases) { channel in
              let isSelected = selectedChannel == channel
              VStack(alignment: .leading, spacing: 4) {
                Text(channel.title)
                  .font(.subheadline.weight(.bold))
                  .foregroundStyle(isSelected ? IMusicPalette.accent : .primary)
                Text(channel.subtitle)
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
              }
              .padding(12)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(isSelected ? IMusicPalette.accent.opacity(0.11) : Color(.secondarySystemBackground))
              .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                  .strokeBorder(isSelected ? IMusicPalette.accent : Color.clear, lineWidth: 1.5)
              )
              .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
              .onTapGesture {
                startTask?.cancel()
                player.cancelPendingStart()
                selectedChannel = channel
                loadCandidates()
              }
            }
          }

          // Preview Pool
          HStack {
            Text("为你匹配的漫游曲池")
              .font(.headline)
            Spacer()
            if isRefreshing {
              ProgressView().scaleEffect(0.8)
            } else {
              Text("\(player.roamPreviewSongs.count) 首")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }

          if player.roamPreviewSongs.isEmpty && !isRefreshing {
            VStack(spacing: 8) {
              Image(systemName: "sparkles")
                .font(.title2)
                .foregroundStyle(.secondary)
              Text("暂未获取到新歌，请检查网络或点「换一批」重试")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
          } else {
            LazyVStack(spacing: 2) {
              ForEach(player.roamPreviewSongs) { song in
                SongRowView(
                  song: song,
                  isPlayingCurrent: player.currentSong?.id == song.id,
                  onPlay: {
                    startTask?.cancel()
                    let channel = selectedChannel
                    startTask = Task {
                      if await player.playPreview(song, channel: channel) { onOpenPlayer() }
                    }
                  },
                  onAddToPlaylist: {
                    songForPlaylist = song
                  }
                )
                Divider().padding(.leading, 60)
              }
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 108)
      }
      .navigationTitle("漫游")
      .task {
        if player.roamPreviewSongs.isEmpty {
          loadCandidates()
        }
      }
      .sheet(item: $songForPlaylist) { song in
        AddToPlaylistSheet(song: song)
      }
    }
  }

  private var heroSubtitle: String {
    let s = tasteProfile.summary
    if s.isEmpty {
      return "基于完播时长、单曲循环与跳过记录本地加权，越听越懂你"
    }
    let artists = s.topArtists.prefix(2).map(\.name).joined(separator: " / ")
    let era = s.eraDistribution.max(by: { $0.ratio < $1.ratio })?.era.rawValue ?? "经典"
    return "当前画像：\(s.listeningPersona) · 偏爱 \(artists.isEmpty ? "华语流行" : artists) · \(era)"
  }

  private func loadCandidates() {
    refreshTask?.cancel()
    let channel = selectedChannel
    isRefreshing = true
    refreshTask = Task {
      guard !Task.isCancelled else { return }
      await player.refreshRoamCandidates(channel: channel)
      guard !Task.isCancelled, channel == selectedChannel else { return }
      isRefreshing = false
    }
  }
}
