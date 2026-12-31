import SwiftUI

struct MiniPlayerBar: View {
  @EnvironmentObject private var player: AudioPlayerManager
  let onTapExpand: () -> Void

  var body: some View {
    if let song = player.currentSong {
      VStack(spacing: 0) {
        HStack(spacing: 11) {
          ArtworkView(urlString: song.coverURL, title: song.name, size: 42, cornerRadius: 8)

          VStack(alignment: .leading, spacing: 2) {
            Text(song.name)
              .font(.system(size: 14.5, weight: .semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)

            HStack(spacing: 4) {
              if player.isLoadingTrack {
                Text("正在解析落雪音源...")
                  .foregroundStyle(IMusicPalette.accent)
              } else {
                let qualityText = player.currentQuality?.displayName ?? song.bestQualityLabel
                Text("\(song.artist) · \(song.platform.shortName) \(qualityText)")
                  .foregroundStyle(.secondary)
              }
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
          }

          Spacer(minLength: 4)

          if player.isLoadingTrack {
            ProgressView()
              .scaleEffect(0.85)
              .frame(width: 34, height: 34)
          } else {
            Button {
              player.togglePlayPause()
            } label: {
              Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
          }

          Button {
            player.playNext(manualTrigger: true)
          } label: {
            Image(systemName: "forward.fill")
              .font(.system(size: 17, weight: .semibold))
              .foregroundStyle(.primary)
              .frame(width: 34, height: 34)
          }
          .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)

        // Subtle Progress Line
        GeometryReader { geo in
          let ratio = player.duration > 0 ? min(1, max(0, player.currentTime / player.duration)) : 0
          ZStack(alignment: .leading) {
            Rectangle().fill(Color.secondary.opacity(0.16))
            Rectangle()
              .fill(IMusicPalette.accent)
              .frame(width: geo.size.width * ratio)
          }
        }
        .frame(height: 2)
      }
      .background(.ultraThinMaterial)
      .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
      )
      .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
      .padding(.horizontal, 12)
      .contentShape(Rectangle())
      .onTapGesture(perform: onTapExpand)
    }
  }
}
