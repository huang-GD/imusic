import AVKit
import SwiftUI

/// Full standalone Player tab with distinct immersive Playing vs Paused visual states.
struct NowPlayingView: View {
  let returnTitle: String
  let isPresented: Bool
  let onBack: () -> Void
  let onJumpToDiscover: () -> Void

  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var libraryStore: LibraryStore
  @EnvironmentObject private var downloadManager: DownloadManager
  @EnvironmentObject private var sourceManager: LXSourceManager
  @EnvironmentObject private var tasteProfile: TasteProfileStore

  @State private var showLyrics = false
  @State private var showQueueSheet = false
  @State private var showAddToPlaylist = false
  @State private var showPosterSheet = false
  @State private var auraPulse = false

  var body: some View {
    let song = player.currentSong
    let playing = player.isPlaying

    ZStack {
      // Base dark backdrop + breathing ambient aura that dims & desaturates when paused
      Color(red: 0.05, green: 0.05, blue: 0.08)
        .ignoresSafeArea()

      IMusicPalette.ambientBackground(for: song?.name ?? "iMusic")
        .opacity((playing && isPresented) ? (auraPulse ? 1.0 : 0.85) : 0.36)
        .saturation(playing ? 1.15 : 0.35)
        .scaleEffect((playing && isPresented) ? (auraPulse ? 1.05 : 1.0) : 0.98)
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.45), value: playing)
        .onAppear {
          withAnimation(.easeInOut(duration: 4.5).repeatForever(autoreverses: true)) {
            auraPulse = true
          }
        }

      if let s = song {
        VStack(spacing: 0) {
          // Top Bar: Subtle Return Capsule + Live Animated EQ Pill + Car Lyrics & Poster
          HStack(spacing: 8) {
            Button(action: onBack) {
              HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                  .font(.system(size: 12, weight: .bold))
                Text(returnTitle)
                  .font(.system(size: 12.5, weight: .semibold))
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 6)
              .background(Color.white.opacity(0.14))
              .foregroundStyle(.white.opacity(0.92))
              .clipShape(Capsule())
            }

            HStack(spacing: 5) {
              MiniEqualizerBars(isAnimating: playing)
              Text(playing ? "播放中" : "已暂停")
                .font(.system(size: 11, weight: .bold))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(playing ? IMusicPalette.accent.opacity(0.28) : Color.white.opacity(0.10))
            .foregroundStyle(playing ? Color(red: 1, green: 0.89, blue: 0.91) : .white.opacity(0.62))
            .clipShape(Capsule())
            .animation(.easeInOut(duration: 0.3), value: playing)

            Spacer()

            Button {
              player.lockScreenLyricsEnabled.toggle()
              player.showBanner(player.lockScreenLyricsEnabled ? "已开启锁屏/车载实时歌词" : "已关闭锁屏/车载实时歌词")
            } label: {
              HStack(spacing: 4) {
                Image(systemName: "car.fill")
                  .font(.system(size: 11))
                Text("车载词")
                  .font(.system(size: 11, weight: .semibold))
              }
              .padding(.horizontal, 9)
              .padding(.vertical, 5)
              .background(player.lockScreenLyricsEnabled ? Color.green.opacity(0.28) : Color.white.opacity(0.12))
              .foregroundStyle(player.lockScreenLyricsEnabled ? Color(red: 0.65, green: 0.98, blue: 0.78) : .white.opacity(0.75))
              .clipShape(Capsule())
            }

            Button {
              showPosterSheet = true
            } label: {
              HStack(spacing: 4) {
                Image(systemName: "photo.artframe")
                  .font(.system(size: 11))
                Text("海报")
                  .font(.system(size: 11, weight: .semibold))
              }
              .padding(.horizontal, 9)
              .padding(.vertical, 5)
              .background(Color.white.opacity(0.13))
              .foregroundStyle(.white.opacity(0.9))
              .clipShape(Capsule())
            }
          }
          .padding(.horizontal, 20)
          .padding(.top, 12)

          // Stage: Artwork or Isolated Lyrics
          if showLyrics {
            PlayerLyricsScrollView(
              lyrics: player.lyrics,
              progress: player.progress,
              onSeek: { player.seek(to: $0) },
              onTapEmpty: { withAnimation { showLyrics = false } }
            )
            .transition(.opacity)
          } else {
            artworkStage(song: s, playing: playing)
              .transition(.opacity)
          }

          // Song Info + Badges + Isolated Progress + Transport
          VStack(spacing: 11) {
            HStack(alignment: .center) {
              VStack(alignment: .leading, spacing: 3) {
                Text(s.name)
                  .font(.title2.bold())
                  .foregroundStyle(playing ? .white : .white.opacity(0.84))
                  .lineLimit(1)
                Text(s.artist)
                  .font(.body)
                  .foregroundStyle(.white.opacity(playing ? 0.74 : 0.56))
                  .lineLimit(1)
              }
              Spacer()
              HStack(spacing: 14) {
                Button {
                  let liked = libraryStore.toggleFavorite(s)
                  if liked {
                    tasteProfile.recordPositiveSignal(song: s, weightSeconds: 240)
                    player.notifySongLiked(s)
                  }
                } label: {
                  Image(systemName: libraryStore.isFavorite(s) ? "heart.fill" : "heart")
                    .font(.system(size: 20))
                    .foregroundStyle(libraryStore.isFavorite(s) ? IMusicPalette.accent : .white.opacity(0.76))
                }

                Button {
                  Task {
                    await downloadManager.download(song: s, sourceManager: sourceManager, tasteProfile: tasteProfile)
                  }
                } label: {
                  Image(systemName: downloadManager.isDownloaded(s) ? "checkmark.circle.fill" : "arrow.down.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(downloadManager.isDownloaded(s) ? .green : .white.opacity(0.76))
                }

                Button {
                  showAddToPlaylist = true
                } label: {
                  Image(systemName: "text.badge.plus")
                    .font(.system(size: 19))
                    .foregroundStyle(.white.opacity(0.76))
                }
              }
            }

            // Badges
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 8) {
                badge((player.currentQuality ?? .flac).badgeTitle, bg: Color.white.opacity(0.14), fg: .white)

                if player.waitingForNext {
                  badge("正在补充漫游歌曲…", bg: IMusicPalette.accent.opacity(0.32), fg: .white)
                } else if player.needsRoamRetry {
                  Button { player.playNext() } label: {
                    badge("补歌失败 · 点此重试", bg: IMusicPalette.accent.opacity(0.32), fg: .white)
                  }
                } else if player.playMode == .repeatOne {
                  badge("单曲循环中", bg: IMusicPalette.accent.opacity(0.32), fg: Color(red: 1, green: 0.85, blue: 0.88))
                } else if let reason = player.currentRecommendReason {
                  badge(reason, bg: IMusicPalette.accent.opacity(0.28), fg: Color(red: 1, green: 0.89, blue: 0.91))
                }

                if player.isPlayingOffline {
                  badge("已离线缓存", bg: Color.green.opacity(0.25), fg: Color(red: 0.65, green: 0.98, blue: 0.78))
                }
              }
            }

            PlayerProgressBarView(progress: player.progress) { target in
              player.seek(to: target)
            }

            // Transport Controls (Main Play Button visually shifts between Active Glass & Paused Crimson Call-to-Action)
            HStack {
              Button {
                player.togglePlayMode()
              } label: {
                Image(systemName: player.playMode == .repeatOne ? "repeat.1" : (player.queueArtist == nil ? "shuffle" : "repeat"))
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
                  .font(.system(size: 27))
                  .foregroundStyle(.white)
              }

              Spacer()

              Button {
                player.togglePlayPause()
              } label: {
                ZStack {
                  if !playing && !player.isLoadingTrack {
                    Circle()
                      .fill(IMusicPalette.accent.opacity(0.26))
                      .frame(width: 80, height: 80)
                  }
                  Circle()
                    .fill(playing ? Color.white.opacity(0.18) : IMusicPalette.accent)
                    .frame(width: 66, height: 66)
                    .shadow(color: playing ? .clear : IMusicPalette.accent.opacity(0.45), radius: 14, y: 4)
                  if player.isLoadingTrack {
                    ProgressView().tint(.white)
                  } else {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                      .font(.system(size: 28, weight: .bold))
                      .foregroundStyle(.white)
                      .offset(x: playing ? 0 : 2)
                  }
                }
                .animation(.spring(response: 0.35, dampingFraction: 0.78), value: playing)
              }

              Spacer()

              Button {
                player.playNext(manualTrigger: true)
              } label: {
                Image(systemName: "forward.fill")
                  .font(.system(size: 27))
                  .foregroundStyle(.white)
              }

              Spacer()

              Button {
                showQueueSheet = true
              } label: {
                Image(systemName: "list.bullet")
                  .font(.system(size: 19, weight: .semibold))
                  .foregroundStyle(.white.opacity(0.86))
                  .frame(width: 40, height: 40)
              }
            }
            .padding(.vertical, 4)

            // Bottom Footer Tools
            HStack {
              Button {
                withAnimation(.easeInOut(duration: 0.24)) {
                  showLyrics.toggle()
                }
              } label: {
                Image(systemName: "quote.bubble.fill")
                  .font(.system(size: 18))
                  .foregroundStyle(showLyrics ? .white : .white.opacity(0.68))
                  .frame(width: 38, height: 38)
                  .background(showLyrics ? Color.white.opacity(0.22) : Color.clear)
                  .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
              }

              Spacer()

              Button {
                player.togglePlayMode()
              } label: {
                Text(player.modeDescription)
                  .font(.caption.weight(.semibold))
                  .foregroundStyle(player.playMode == .repeatOne ? Color(red: 1, green: 0.82, blue: 0.85) : .white.opacity(0.88))
                  .padding(.horizontal, 12)
                  .padding(.vertical, 6)
                  .background(player.playMode == .repeatOne ? IMusicPalette.accent.opacity(0.32) : Color.white.opacity(0.14))
                  .clipShape(Capsule())
              }

              Spacer()

              AirPlayRouteButton()
                .frame(width: 38, height: 38)
            }
          }
          .padding(.horizontal, 24)
          .padding(.bottom, 26)
        }
      } else {
        emptyPlayerState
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
    .sheet(isPresented: $showPosterSheet) {
      if let s = song {
        LyricPosterSheet(song: s, lyrics: player.lyrics, initialIndex: player.progress.currentLyricIndex)
      }
    }
  }

  private var emptyPlayerState: some View {
    VStack {
      HStack {
        Button(action: onBack) {
          HStack(spacing: 4) {
            Image(systemName: "chevron.left")
              .font(.system(size: 12, weight: .bold))
            Text(returnTitle)
              .font(.system(size: 12.5, weight: .semibold))
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
          .background(Color.white.opacity(0.14))
          .foregroundStyle(.white.opacity(0.92))
          .clipShape(Capsule())
        }
        Spacer()
      }
      .padding(.horizontal, 20)
      .padding(.top, 12)

      Spacer()

      VStack(spacing: 18) {
        Image(systemName: "snowflake")
          .font(.system(size: 56, weight: .light))
          .foregroundStyle(.white.opacity(0.85))
        Text("还没有正在播放的歌曲")
          .font(.title3.bold())
          .foregroundStyle(.white)
        Text("去「发现」逛逛各大榜单，或直接开启私人智能漫游")
          .font(.subheadline)
          .foregroundStyle(.white.opacity(0.68))
          .multilineTextAlignment(.center)
          .padding(.horizontal, 36)

        HStack(spacing: 12) {
          Button {
            onJumpToDiscover()
          } label: {
            Text("逛排行榜")
              .font(.subheadline.weight(.semibold))
              .padding(.horizontal, 18)
              .padding(.vertical, 10)
              .background(Color.white.opacity(0.18))
              .foregroundStyle(.white)
              .clipShape(Capsule())
          }

          Button {
            Task { await player.startSmartRoaming() }
          } label: {
            Label("智能漫游", systemImage: "sparkles")
              .font(.subheadline.weight(.semibold))
              .padding(.horizontal, 18)
              .padding(.vertical, 10)
              .background(IMusicPalette.accent)
              .foregroundStyle(.white)
              .clipShape(Capsule())
          }
        }
      }

      Spacer()
    }
  }

  private func artworkStage(song: Song, playing: Bool) -> some View {
    VStack {
      Spacer(minLength: 8)
      ZStack {
        ArtworkView(
          urlString: song.coverURL,
          title: song.name,
          size: 262,
          cornerRadius: 22
        )
        .brightness(playing ? 0 : -0.14)
        .saturation(playing ? 1.04 : 0.72)
        .shadow(
          color: playing ? IMusicPalette.accent.opacity(0.32) : .black.opacity(0.30),
          radius: playing ? 22 : 10,
          y: playing ? 12 : 5
        )

        // Subtle frosted resume overlay when paused
        if !playing && !player.isLoadingTrack {
          RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(Color.black.opacity(0.24))
            .frame(width: 262, height: 262)
            .overlay {
              ZStack {
                Circle()
                  .fill(.ultraThinMaterial)
                  .frame(width: 68, height: 68)
                  .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                Image(systemName: "play.fill")
                  .font(.system(size: 26, weight: .bold))
                  .foregroundStyle(.white)
                  .offset(x: 2)
              }
            }
            .transition(.opacity)
        }
      }
      .scaleEffect(playing ? 1.0 : 0.83)
      .animation(.spring(response: 0.45, dampingFraction: 0.78), value: playing)
      .onTapGesture {
        if playing {
          withAnimation(.easeInOut(duration: 0.24)) { showLyrics = true }
        } else {
          player.togglePlayPause()
        }
      }
      Spacer(minLength: 8)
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
}

/// Animated 3-bar equalizer indicator for Playing vs static flat dots when Paused.
private struct MiniEqualizerBars: View {
  let isAnimating: Bool
  @State private var phase = false

  var body: some View {
    HStack(alignment: .bottom, spacing: 2) {
      bar(minH: 4, maxH: 11, delay: 0.0)
      bar(minH: 5, maxH: 13, delay: 0.16)
      bar(minH: 3, maxH: 9, delay: 0.30)
    }
    .frame(height: 13)
    .onAppear {
      withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
        phase = true
      }
    }
  }

  private func bar(minH: CGFloat, maxH: CGFloat, delay: Double) -> some View {
    Capsule()
      .fill(isAnimating ? IMusicPalette.accent : Color.white.opacity(0.45))
      .frame(width: 2.4, height: isAnimating ? (phase ? maxH : minH) : 3.5)
      .animation(
        isAnimating
          ? .easeInOut(duration: 0.48).repeatForever(autoreverses: true).delay(delay)
          : .easeOut(duration: 0.2),
        value: phase
      )
      .animation(.easeOut(duration: 0.2), value: isAnimating)
  }
}

private struct PlayerProgressBarView: View {
  @ObservedObject var progress: PlaybackProgressStore
  let onSeek: (TimeInterval) -> Void

  @State private var isDragging = false
  @State private var dragValue: Double = 0

  var body: some View {
    VStack(spacing: 4) {
      Slider(
        value: Binding(
          get: {
            if isDragging { return dragValue }
            return progress.duration > 0 ? min(progress.currentTime, progress.duration) : 0
          },
          set: { dragValue = $0 }
        ),
        in: 0...max(progress.duration, 1),
        onEditingChanged: { editing in
          isDragging = editing
          if !editing { onSeek(dragValue) }
        }
      )
      .tint(.white)

      HStack {
        Text(formatTime(isDragging ? dragValue : progress.currentTime))
        Spacer()
        Text(formatTime(progress.duration))
      }
      .font(.caption2.monospacedDigit())
      .foregroundStyle(.white.opacity(0.6))
    }
  }

  private func formatTime(_ sec: TimeInterval) -> String {
    guard sec.isFinite && sec >= 0 else { return "0:00" }
    let total = Int(sec)
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

private struct PlayerLyricsScrollView: View {
  let lyrics: [LyricLine]
  @ObservedObject var progress: PlaybackProgressStore
  let onSeek: (TimeInterval) -> Void
  let onTapEmpty: () -> Void

  var body: some View {
    if lyrics.isEmpty {
      VStack(spacing: 10) {
        Spacer()
        Image(systemName: "text.quote")
          .font(.system(size: 30))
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
      .onTapGesture(perform: onTapEmpty)
    } else {
      ScrollViewReader { proxy in
        ScrollView(showsIndicators: false) {
          LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(Array(lyrics.enumerated()), id: \.element.id) { index, line in
              let isActive = index == progress.currentLyricIndex
              VStack(alignment: .leading, spacing: 4) {
                Text(line.text)
                  .font(.system(size: isActive ? 22 : 18, weight: .bold))
                  .foregroundStyle(isActive ? .white : .white.opacity(0.35))
                if let trans = line.translation, !trans.isEmpty {
                  Text(trans)
                    .font(.system(size: isActive ? 14.5 : 13, weight: .medium))
                    .foregroundStyle(isActive ? .white.opacity(0.85) : .white.opacity(0.28))
                }
              }
              .id(index)
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
              .onTapGesture { onSeek(line.time) }
              .animation(.easeOut(duration: 0.2), value: isActive)
            }
          }
          .padding(.horizontal, 24)
          .padding(.vertical, 36)
        }
        .onChange(of: progress.currentLyricIndex) { _, newIdx in
          withAnimation(.easeInOut(duration: 0.32)) {
            proxy.scrollTo(newIdx, anchor: .center)
          }
        }
        .onAppear {
          proxy.scrollTo(progress.currentLyricIndex, anchor: .center)
        }
      }
    }
  }
}

private struct PlayQueueSheet: View {
  @EnvironmentObject private var player: AudioPlayerManager
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section("当前播放池 (\(player.queue.count) 首)") {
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
              } else if player.preloadedSongID == song.id {
                Text("下一首 · 已预缓存")
                  .font(.system(size: 10, weight: .bold))
                  .padding(.horizontal, 7)
                  .padding(.vertical, 3)
                  .background(Color.green.opacity(0.16))
                  .foregroundStyle(.green)
                  .clipShape(Capsule())
              }
            }
            .contentShape(Rectangle())
            .onTapGesture {
              player.playQueued(song)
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
