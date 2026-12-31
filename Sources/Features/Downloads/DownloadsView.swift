import SwiftUI

struct DownloadsView: View {
  @EnvironmentObject private var downloadManager: DownloadManager
  @EnvironmentObject private var player: AudioPlayerManager

  @State private var showClearConfirm = false
  @State private var songForPlaylist: Song?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          // Storage Card
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Text("已缓存本地音频")
                .font(.subheadline.weight(.semibold))
              Spacer()
              Text("\(downloadManager.formattedTotalSize) · \(downloadManager.tracks.count) 首")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
              let fillRatio = min(1.0, Double(downloadManager.tracks.count) / 50.0)
              ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.16))
                Capsule()
                  .fill(LinearGradient(colors: [IMusicPalette.accent, .pink], startPoint: .leading, endPoint: .trailing))
                  .frame(width: downloadManager.tracks.isEmpty ? 0 : max(12, geo.size.width * fillRatio))
              }
            }
            .frame(height: 7)

            HStack {
              Text("无网时自动优先播放本地离线文件")
                .font(.caption)
                .foregroundStyle(.secondary)
              Spacer()
              if !downloadManager.tracks.isEmpty {
                Button("清空缓存") {
                  showClearConfirm = true
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(IMusicPalette.accent)
              }
            }
          }
          .padding(15)
          .background(Color(.secondarySystemBackground))
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

          if let err = downloadManager.lastError {
            Text(err)
              .font(.caption)
              .foregroundStyle(.red)
              .padding(10)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Color.red.opacity(0.1))
              .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
          }

          // Active Downloads
          if !downloadManager.downloadingSongs.isEmpty {
            Text("正在下载 (\(downloadManager.downloadingSongs.count))")
              .font(.headline)

            ForEach(downloadManager.downloadingSongs) { song in
              let progress = downloadManager.activeProgress[song.id] ?? 0
              HStack(spacing: 12) {
                ArtworkView(urlString: song.coverURL, title: song.name, size: 42, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 6) {
                  HStack {
                    Text(song.name)
                      .font(.subheadline.weight(.semibold))
                      .lineLimit(1)
                    Spacer()
                    Text("\(Int(progress * 100))%")
                      .font(.caption.monospacedDigit().weight(.semibold))
                      .foregroundStyle(IMusicPalette.accent)
                  }
                  ProgressView(value: progress)
                    .tint(IMusicPalette.accent)
                }
              }
              .padding(12)
              .background(Color(.secondarySystemBackground))
              .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
          }

          // Completed Downloads
          HStack {
            Text("已下载歌曲")
              .font(.headline)
            Spacer()
            if !downloadManager.tracks.isEmpty {
              Button("全部播放") {
                let songs = downloadManager.tracks.map(\.song)
                if let first = songs.first {
                  player.play(song: first, in: songs)
                }
              }
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(IMusicPalette.accent)
            }
          }

          if downloadManager.tracks.isEmpty {
            ContentUnavailableView(
              "暂无离线歌曲",
              systemImage: "arrow.down.circle",
              description: Text("在搜索结果或播放页点击下载，即可离线无损畅听")
            )
            .padding(.top, 36)
          } else {
            LazyVStack(spacing: 2) {
              ForEach(downloadManager.tracks) { track in
                HStack {
                  SongRowView(
                    song: track.song,
                    isPlayingCurrent: player.currentSong?.id == track.song.id,
                    onPlay: {
                      let songs = downloadManager.tracks.map(\.song)
                      player.play(song: track.song, in: songs)
                    },
                    onAddToPlaylist: {
                      songForPlaylist = track.song
                    }
                  )
                  Button(role: .destructive) {
                    downloadManager.delete(track)
                  } label: {
                    Image(systemName: "trash")
                      .font(.footnote)
                      .foregroundStyle(.secondary)
                      .padding(6)
                  }
                  .buttonStyle(.plain)
                }
                Divider().padding(.leading, 60)
              }
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 120)
      }
      .navigationTitle("离线")
      .confirmationDialog("确定清空全部离线缓存？", isPresented: $showClearConfirm, titleVisibility: .visible) {
        Button("清空全部缓存", role: .destructive) {
          downloadManager.clearAll()
        }
      }
      .sheet(item: $songForPlaylist) { song in
        AddToPlaylistSheet(song: song)
      }
    }
  }
}
