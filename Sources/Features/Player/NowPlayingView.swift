import AVKit
import SwiftUI

struct NowPlayingView: View {
  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var libraryStore: LibraryStore
  @EnvironmentObject private var downloadManager: DownloadManager
  @EnvironmentObject private var sourceManager: LXSourceManager
  @EnvironmentObject private var tasteProfile: TasteProfileStore
  @Environment(\.dismiss) private var dismiss

  @State private var showLyrics = false
  @State private var showQueueSheet = false
  @State private var showAddToPlaylist = false
  @State private var isDraggingSlider = false
  @State private var dragProgress: Double = 0

  var body: some View {
    let song = player.currentSong
    ZStack {
      IMusicPalette.ambientBackground(for: song?.name ?? "iMusic")
        .ignoresSafeArea()

      VStack(spacing: 0) {
        // Grabber & Top Bar
        Capsule()
          .fill(Color.white.opacity(0.32))
          .frame(width: 40, height: 5)
          .padding(.top, 10)

        HStack {
          if let s = song {
            Text("落雪音源 · \(s.platform.displayName)")
              .font(.caption.weight(.medium))
              .foregroundStyle(.white.opacity(0.72))
          }
          Spacer()
          Button {
            dismiss()
          } label: {
            Image(systemName: "chevron.down")
              .font(.system(size: 14, weight: .bold))
              .foregroundStyle(.white)
              .frame(width: 30, height: 30)
              .background(Color.white.opacity(0.14))
              .clipShape(Circle())
          }
        }
        .padding(.horizontal, 24)
        .padding(.top, 6)

        // Stage: Artwork or Apple Music Fullscreen Scrolling Lyrics
        if showLyrics {
          lyricsStage
            .transition(.opacity)
        } else {
          artworkStage(song: song)
            .transition(.opacity)
        }

        // Song Info & Actions
        if let s = song {
          VStack(spacing: 12) {
            HStack(alignment: .center) {
              VStack(alignment: .leading, spacing: 3) {
                Text(s.name)
                  .font(.title2.bold())
                  .foregroundStyle(.white)
                  .lineLimit(1)
                Text(s.artist)
                  .font(.body)
                  .foregroundStyle(.white.opacity(0.7))
                  .lineLimit(1)
              }
              Spacer()
              HStack(spacing: 12) {
                Button {
                  let liked = libraryStore.toggleFavorite(s)
                  if liked { tasteProfile.recordPositiveSignal(song: s, weightSeconds: 240) }
                } label: {
                  Image(systemName: libraryStore.isFavorite(s) ? "heart.fill" : "heart")
                    .font(.system(size: 20))
                    .foregroundStyle(libraryStore.isFavorite(s) ? IMusicPalette.accent : .white.opacity(0.75))
                }

                Button {
                  Task {
                    await downloadManager.download(song: s, sourceManager: sourceManager, tasteProfile: tasteProfile)
                  }
                } label: {
                  Image(systemName: downloadManager.isDownloaded(s) ? "checkmark.circle.fill" : "arrow.down.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(downloadManager.isDownloaded(s) ? .green : .white.opacity(0.75))
                }

                Button {
                  showAddToPlaylist = true
                } label: {
                  Image(systemName: "text.badge.plus")
                    .font(.system(size: 19))
                    .foregroundStyle(.white.opacity(0.75))
                }
              }
            }

            // Badges: Quality + Smart Shuffle Reason + Offline
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 8) {
                badge((player.currentQuality ?? .flac).badgeTitle, bg: Color.white.opacity(0.14), fg: .white)

                if player.playMode == .repeatOne {
                  badge("单曲循环中", bg: IMusicPalette.accent.opacity(0.32), fg: Color(red: 1, green: 0.85, blue: 0.88))
                } else if let reason = player.currentRecommendReason {
                  badge(reason, bg: IMusicPalette.accent.opacity(0.28), fg: Color(red: 1, green: 0.89, blue: 0.91))
                }

                if player.isPlayingOffline {
                  badge("已离线缓存", bg: Color.green.opacity(0.25), fg: Color(red: 0.65, green: 0.98, blue: 0.78))
                }
              }
            }

            // Progress Slider
            VStack(spacing: 5) {
              Slider(
                value: Binding(
                  get: {
                    if isDraggingSlider { return dragProgress }
                    return player.duration > 0 ? min(player.currentTime, player.duration) : 0
                  },
                  set: { newVal in
                    dragProgress = newVal
                  }
                ),
                in: 0...max(player.duration, 1),
                onEditingChanged: { editing in
                  isDraggingSlider = editing
                  if !editing {
                    player.seek(to: dragProgress)
                  }
                }
              )
              .tint(.white)

              HStack {
                Text(formatTime(isDraggingSlider ? dragProgress : player.currentTime))
                Spacer()
                Text(formatTime(player.duration))
              }
              .font(.caption2.monospacedDigit())
              .foregroundStyle(.white.opacity(0.6))
            }

            // Transport Controls (Only 2 Play Modes: Smart Shuffle <-> Repeat One)
            HStack {
              Button {
                player.togglePlayMode()
              } label: {
                Image(systemName: player.playMode == .repeatOne ? "repeat.1" : "shuffle")
                  .font(.system(size: 18, weight: .semibold))
                  .foregroundStyle(player.playMode == .repeatOne ? IMusicPalette.accent : .white)
                  .frame(width: 40, height: 40)
                  .background(Color.white.opacity(0.14))
                  .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
              }

              Spacer()

              Button {
                player.playPrevious()
              } label: {
                Image(systemName: "backward.fill")
                  .font(.system(size: 28))
                  .foregroundStyle(.white)
              }

              Spacer()

              Button {
                player.togglePlayPause()
              } label: {
                ZStack {
                  Circle()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 68, height: 68)
                  if player.isLoadingTrack {
                    ProgressView().tint(.white)
                  } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                      .font(.system(size: 30, weight: .bold))
                      .foregroundStyle(.white)
                      .offset(x: player.isPlaying ? 0 : 2)
                  }
                }
              }

              Spacer()

              Button {
                player.playNext(manualTrigger: true)
              } label: {
                Image(systemName: "forward.fill")
                  .font(.system(size: 28))
                  .foregroundStyle(.white)
              }

              Spacer()

              Button {
                showQueueSheet = true
              } label: {
                Image(systemName: "list.bullet")
                  .font(.system(size: 19, weight: .semibold))
                  .foregroundStyle(.white.opacity(0.85))
                  .frame(width: 40, height: 40)
              }
            }
            .padding(.vertical, 6)

            // Bottom Footer Tools
            HStack {
              Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                  showLyrics.toggle()
                }
              } label: {
                Image(systemName: "quote.bubble.fill")
                  .font(.system(size: 19))
                  .foregroundStyle(showLyrics ? .white : .white.opacity(0.65))
                  .frame(width: 40, height: 40)
                  .background(showLyrics ? Color.white.opacity(0.22) : Color.clear)
                  .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
              }

              Spacer()

              Button {
                player.togglePlayMode()
              } label: {
                Text(player.playMode == .repeatOne ? "单曲循环中 · 点此切智能随机" : "✦ 智能随机中 · 点此切单曲循环")
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(player.playMode == .repeatOne ? Color(red: 1, green: 0.82, blue: 0.85) : .white.opacity(0.88))
                  .padding(.horizontal, 12)
                  .padding(.vertical, 7)
                  .background(player.playMode == .repeatOne ? IMusicPalette.accent.opacity(0.32) : Color.white.opacity(0.14))
                  .clipShape(Capsule())
              }

              Spacer()

              AirPlayRouteButton()
                .frame(width: 40, height: 40)
            }
          }
          .padding(.horizontal, 26)
          .padding(.bottom, 22)
        }
      }
    }
    .sheet(isPresented: $showQueueSheet) {
      PlayQueueSheet()
    }
    .sheet(isPresented: $showAddToPlaylist) {
      if let s = song {
        AddToPlaylistSheet(song: s)
      }
    }
  }

  private func artworkStage(song: Song?) -> some View {
    VStack {
      Spacer()
      ArtworkView(
        urlString: song?.coverURL,
        title: song?.name ?? "iMusic",
        size: 280,
        cornerRadius: 20
      )
      .shadow(color: .black.opacity(0.45), radius: 28, y: 14)
      .scaleEffect(player.isPlaying ? 1.0 : 0.86)
      .animation(.spring(response: 0.45, dampingFraction: 0.78), value: player.isPlaying)
      .onTapGesture {
        withAnimation(.easeInOut(duration: 0.25)) {
          showLyrics = true
        }
      }
      Spacer()
    }
  }

  private var lyricsStage: some View {
    Group {
      if player.lyrics.isEmpty {
        VStack(spacing: 10) {
          Spacer()
          Image(systemName: "text.quote")
            .font(.system(size: 32))
            .foregroundStyle(.white.opacity(0.45))
          Text("暂无同步歌词")
            .font(.headline)
            .foregroundStyle(.white.opacity(0.65))
          Text("点击返回封面")
            .font(.caption)
            .foregroundStyle(.white.opacity(0.4))
          Spacer()
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
          withAnimation { showLyrics = false }
        }
      } else {
        ScrollViewReader { proxy in
          ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 20) {
              ForEach(Array(player.lyrics.enumerated()), id: \.element.id) { index, line in
                let isActive = index == player.currentLyricIndex
                VStack(alignment: .leading, spacing: 4) {
                  Text(line.text)
                    .font(.system(size: isActive ? 23 : 19, weight: .bold))
                    .foregroundStyle(isActive ? .white : .white.opacity(0.35))
                  if let trans = line.translation, !trans.isEmpty {
                    Text(trans)
                      .font(.system(size: isActive ? 15 : 13.5, weight: .medium))
                      .foregroundStyle(isActive ? .white.opacity(0.85) : .white.opacity(0.28))
                  }
                }
                .id(index)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                  player.seek(to: line.time)
                }
                .animation(.easeOut(duration: 0.22), value: isActive)
              }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 48)
          }
          .onChange(of: player.currentLyricIndex) { _, newIdx in
            withAnimation(.easeInOut(duration: 0.35)) {
              proxy.scrollTo(newIdx, anchor: .center)
            }
          }
          .onAppear {
            proxy.scrollTo(player.currentLyricIndex, anchor: .center)
          }
        }
      }
    }
  }

  private func badge(_ text: String, bg: Color, fg: Color) -> some View {
    Text(text)
      .font(.system(size: 10.5, weight: .bold))
      .padding(.horizontal, 9)
      .padding(.vertical, 4)
      .background(bg)
      .foregroundStyle(fg)
      .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
  }

  private func formatTime(_ sec: TimeInterval) -> String {
    guard sec.isFinite && sec >= 0 else { return "0:00" }
    let total = Int(sec)
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

private struct PlayQueueSheet: View {
  @EnvironmentObject private var player: AudioPlayerManager
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section("当前播放池 (\(player.queue.count) 首 · 智能随机按品味抽选)") {
          ForEach(player.queue) { song in
            HStack(spacing: 10) {
              ArtworkView(urlString: song.coverURL, title: song.name, size: 40, cornerRadius: 7)
              VStack(alignment: .leading, spacing: 2) {
                Text(song.name)
                  .font(.subheadline.weight(.semibold))
                  .foregroundStyle(player.currentSong?.id == song.id ? IMusicPalette.accent : .primary)
                  .lineLimit(1)
                Text("\(song.artist) · \(song.platform.shortName)")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              Spacer()
              if player.currentSong?.id == song.id {
                Image(systemName: "waveform")
                  .foregroundStyle(IMusicPalette.accent)
              }
            }
            .contentShape(Rectangle())
            .onTapGesture {
              player.play(song: song, in: player.queue)
            }
            .swipeActions(edge: .trailing) {
              Button(role: .destructive) {
                player.removeFromQueue(song)
              } label: {
                Label("移除", systemImage: "trash")
              }
            }
          }
        }
      }
      .navigationTitle("播放队列")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}

private struct AirPlayRouteButton: UIViewRepresentable {
  func makeUIView(context: Context) -> AVRoutePickerView {
    let view = AVRoutePickerView()
    view.tintColor = UIColor.white.withAlphaComponent(0.75)
    view.activeTintColor = UIColor(red: 0.98, green: 0.176, blue: 0.282, alpha: 1.0)
    view.prioritizesVideoDevices = false
    return view
  }

  func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
