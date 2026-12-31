import SwiftUI

enum IMusicPalette {
  static let accent = Color(red: 0.980, green: 0.176, blue: 0.282) // #FA2D48

  static func gradient(for seed: String) -> LinearGradient {
    let palettes: [(Color, Color)] = [
      (Color(red: 1.00, green: 0.37, blue: 0.49), Color(red: 0.50, green: 0.24, blue: 1.00)),
      (Color(red: 0.05, green: 0.65, blue: 0.91), Color(red: 0.15, green: 0.39, blue: 0.92)),
      (Color(red: 0.96, green: 0.62, blue: 0.04), Color(red: 0.92, green: 0.35, blue: 0.05)),
      (Color(red: 0.06, green: 0.73, blue: 0.51), Color(red: 0.02, green: 0.47, blue: 0.34)),
      (Color(red: 0.93, green: 0.28, blue: 0.60), Color(red: 0.58, green: 0.20, blue: 0.92)),
      (Color(red: 0.39, green: 0.40, blue: 0.95), Color(red: 0.12, green: 0.11, blue: 0.29))
    ]
    let hash = abs(seed.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
    let pair = palettes[hash % palettes.count]
    return LinearGradient(colors: [pair.0, pair.1], startPoint: .topLeading, endPoint: .bottomTrailing)
  }

  static func ambientBackground(for seed: String) -> LinearGradient {
    let pairs: [(Color, Color)] = [
      (Color(red: 0.46, green: 0.16, blue: 0.34), Color(red: 0.06, green: 0.06, blue: 0.09)),
      (Color(red: 0.08, green: 0.30, blue: 0.47), Color(red: 0.05, green: 0.07, blue: 0.11)),
      (Color(red: 0.06, green: 0.35, blue: 0.27), Color(red: 0.05, green: 0.08, blue: 0.08)),
      (Color(red: 0.24, green: 0.23, blue: 0.49), Color(red: 0.06, green: 0.06, blue: 0.10)),
      (Color(red: 0.49, green: 0.28, blue: 0.11), Color(red: 0.08, green: 0.06, blue: 0.07))
    ]
    let hash = abs(seed.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) })
    let pair = pairs[hash % pairs.count]
    return LinearGradient(colors: [pair.0, pair.1, Color.black], startPoint: .topLeading, endPoint: .bottomTrailing)
  }
}

struct ArtworkView: View {
  let urlString: String?
  let title: String
  let size: CGFloat
  var cornerRadius: CGFloat = 10

  var body: some View {
    Group {
      if let str = urlString, let url = URL(string: str) {
        AsyncImage(url: url) { phase in
          switch phase {
          case .success(let image):
            image.resizable().scaledToFill()
          default:
            placeholder
          }
        }
      } else {
        placeholder
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
  }

  private var placeholder: some View {
    ZStack {
      IMusicPalette.gradient(for: title)
      Text(String(title.prefix(1)))
        .font(.system(size: max(14, size * 0.36), weight: .bold, design: .rounded))
        .foregroundStyle(.white.opacity(0.92))
    }
  }
}

struct SongRowView: View {
  let song: Song
  let isPlayingCurrent: Bool
  let onPlay: () -> Void
  var onAddToPlaylist: (() -> Void)?

  @EnvironmentObject private var libraryStore: LibraryStore
  @EnvironmentObject private var downloadManager: DownloadManager
  @EnvironmentObject private var sourceManager: LXSourceManager
  @EnvironmentObject private var tasteProfile: TasteProfileStore

  var body: some View {
    HStack(spacing: 12) {
      ZStack {
        ArtworkView(urlString: song.coverURL, title: song.name, size: 48, cornerRadius: 9)
        if isPlayingCurrent {
          RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(.black.opacity(0.38))
          Image(systemName: "waveform")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(IMusicPalette.accent)
        }
      }
      .frame(width: 48, height: 48)

      VStack(alignment: .leading, spacing: 4) {
        Text(song.name)
          .font(.system(size: 15.5, weight: .semibold))
          .foregroundStyle(isPlayingCurrent ? IMusicPalette.accent : .primary)
          .lineLimit(1)

        HStack(spacing: 5) {
          Text(song.bestQualityLabel)
            .font(.system(size: 9.5, weight: .bold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(song.bestQualityLabel == "FLAC" || song.bestQualityLabel == "Hi-Res"
                        ? IMusicPalette.accent.opacity(0.14)
                        : Color.secondary.opacity(0.14))
            .foregroundStyle(song.bestQualityLabel == "FLAC" || song.bestQualityLabel == "Hi-Res"
                             ? IMusicPalette.accent
                             : .secondary)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

          if downloadManager.isDownloaded(song) {
            Text("离线")
              .font(.system(size: 9.5, weight: .bold))
              .padding(.horizontal, 5)
              .padding(.vertical, 1.5)
              .background(Color.green.opacity(0.16))
              .foregroundStyle(.green)
              .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
          }

          Text("\(song.artist) · \(song.platform.shortName)")
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }

      Spacer(minLength: 4)

      HStack(spacing: 2) {
        Button {
          let liked = libraryStore.toggleFavorite(song)
          if liked {
            tasteProfile.recordPositiveSignal(song: song, weightSeconds: 240)
          }
        } label: {
          Image(systemName: libraryStore.isFavorite(song) ? "heart.fill" : "heart")
            .font(.system(size: 15))
            .foregroundStyle(libraryStore.isFavorite(song) ? IMusicPalette.accent : .secondary)
            .frame(width: 32, height: 32)
        }
        .buttonStyle(.plain)

        if let progress = downloadManager.activeProgress[song.id] {
          ProgressView(value: progress)
            .progressViewStyle(.circular)
            .scaleEffect(0.75)
            .frame(width: 32, height: 32)
        } else {
          Menu {
            Button {
              Task {
                await downloadManager.download(song: song, sourceManager: sourceManager, tasteProfile: tasteProfile)
              }
            } label: {
              Label(downloadManager.isDownloaded(song) ? "已离线缓存" : "离线下载", systemImage: "arrow.down.circle")
            }
            .disabled(downloadManager.isDownloaded(song))

            if let onAdd = onAddToPlaylist {
              Button {
                onAdd()
              } label: {
                Label("添加到歌单...", systemImage: "text.badge.plus")
              }
            }
          } label: {
            Image(systemName: "ellipsis")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 30, height: 32)
          }
        }
      }
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
    .onTapGesture(perform: onPlay)
  }
}

struct AddToPlaylistSheet: View {
  let song: Song
  @EnvironmentObject private var libraryStore: LibraryStore
  @Environment(\.dismiss) private var dismiss
  @State private var newName = ""

  var body: some View {
    NavigationStack {
      List {
        Section("快速新建并加入") {
          HStack {
            TextField("输入新歌单名称", text: $newName)
            Button("创建") {
              let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
              guard !trimmed.isEmpty else { return }
              libraryStore.createPlaylist(name: trimmed)
              if let created = libraryStore.playlists.first {
                libraryStore.addSong(song, to: created)
              }
              dismiss()
            }
            .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }

        Section("添加到已有歌单") {
          if libraryStore.playlists.isEmpty {
            Text("还没有自建歌单")
              .foregroundStyle(.secondary)
          } else {
            ForEach(libraryStore.playlists) { playlist in
              Button {
                libraryStore.addSong(song, to: playlist)
                dismiss()
              } label: {
                HStack {
                  Image(systemName: "music.note.list")
                    .foregroundStyle(IMusicPalette.accent)
                  Text(playlist.name)
                    .foregroundStyle(.primary)
                  Spacer()
                  Text("\(playlist.songs.count) 首")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }
            }
          }
        }
      }
      .navigationTitle("加入歌单")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium])
  }
}
