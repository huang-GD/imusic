import SwiftUI

enum MainTab: Int, CaseIterable {
  case discover = 0
  case roam = 1
  case player = 2
  case library = 3
  case sources = 4

  var displayTitle: String {
    switch self {
    case .discover: return "发现"
    case .roam: return "漫游"
    case .player: return "音乐"
    case .library: return "资料库"
    case .sources: return "设置"
    }
  }
}

/// 5-Tab Center-C architecture with 1:1 interactive edge-swipe Player dismissal
/// using single-layer GPU compositing so artwork posters close with ZERO lag.
struct RootTabView: View {
  let searchService: MusicSearchService

  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var sourceManager: LXSourceManager
  @EnvironmentObject private var updateChecker: AppUpdateChecker
  @State private var selectedTab: MainTab = .discover
  @State private var returnTab: MainTab = .discover
  @State private var playerDragOffset: CGFloat = 0

  private var isPlayerOpen: Bool { selectedTab == .player }

  var body: some View {
    GeometryReader { geo in
      let screenW = max(geo.size.width, 320)
      let revealFraction = isPlayerOpen ? min(1, max(0, playerDragOffset / screenW)) : 1.0

      ZStack(alignment: .bottom) {
        // Underlying 4 main tabs (visible immediately as player slides right)
        ZStack {
          SearchView(searchService: searchService, onOpenPlayer: { openPlayer(from: .discover) })
            .opacity(activeBaseTab == .discover ? 1 : 0)
            .allowsHitTesting(!isPlayerOpen && activeBaseTab == .discover)

          RoamView(onOpenPlayer: { openPlayer(from: .roam) })
            .opacity(activeBaseTab == .roam ? 1 : 0)
            .allowsHitTesting(!isPlayerOpen && activeBaseTab == .roam)

          LibraryView(onOpenPlayer: { openPlayer(from: .library) })
            .opacity(activeBaseTab == .library ? 1 : 0)
            .allowsHitTesting(!isPlayerOpen && activeBaseTab == .library)

          SourcesView()
            .opacity(activeBaseTab == .sources ? 1 : 0)
            .allowsHitTesting(!isPlayerOpen && activeBaseTab == .sources)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        // Bottom 5-key navigation bar slides seamlessly back in sync with player dismissal
        CustomFiveTabBar(
          selectedTab: Binding(
            get: { activeBaseTab },
            set: { newTab in
              returnTab = newTab
              selectedTab = newTab
            }
          ),
          hasUpdateBadge: updateChecker.hasUpdate,
          onTapCenterPlayer: { openPlayer(from: activeBaseTab) }
        )
        .offset(y: (1.0 - revealFraction) * 115)
        .opacity(revealFraction)
        .allowsHitTesting(!isPlayerOpen)

        // Fullscreen Player slides as ONE unified GPU layer — zero artwork shadow lag!
        NowPlayingView(
          returnTitle: returnTab.displayTitle,
          isPresented: isPlayerOpen,
          onBack: { closePlayer() },
          onJumpToDiscover: {
            returnTab = .discover
            closePlayer()
          }
        )
        .compositingGroup()
        .frame(width: geo.size.width, height: geo.size.height)
        .offset(x: isPlayerOpen ? max(0, playerDragOffset) : screenW)
        .allowsHitTesting(isPlayerOpen)
        .simultaneousGesture(
          DragGesture(minimumDistance: 12)
            .onChanged { value in
              guard isPlayerOpen, value.startLocation.x < 44 else { return }
              if value.translation.width > 0 && abs(value.translation.width) > abs(value.translation.height) * 0.75 {
                playerDragOffset = value.translation.width
              }
            }
            .onEnded { value in
              guard isPlayerOpen, playerDragOffset > 0 else { return }
              let shouldClose = value.translation.width > 82 || value.predictedEndTranslation.width > 165
              if shouldClose {
                closePlayer()
              } else {
                withAnimation(.easeOut(duration: 0.20)) {
                  playerDragOffset = 0
                }
              }
            }
        )
      }
      .frame(width: geo.size.width, height: geo.size.height)
    }
    .ignoresSafeArea(.keyboard, edges: .bottom)
    .overlay(alignment: .top) {
      if let banner = activeBannerText {
        Text(banner)
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.white)
          .padding(.horizontal, 16)
          .padding(.vertical, 9)
          .background(Color.black.opacity(0.84))
          .clipShape(Capsule())
          .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
          .padding(.top, 8)
          .transition(.move(edge: .top).combined(with: .opacity))
      }
    }
    .animation(.easeOut(duration: 0.24), value: activeBannerText)
  }

  private var activeBannerText: String? {
    player.statusBanner ?? sourceManager.updateNoticeBanner
  }

  private var activeBaseTab: MainTab {
    selectedTab == .player ? returnTab : selectedTab
  }

  private func openPlayer(from tab: MainTab) {
    if tab != .player {
      returnTab = tab
    }
    playerDragOffset = 0
    withAnimation(.easeOut(duration: 0.24)) {
      selectedTab = .player
    }
  }

  private func closePlayer() {
    withAnimation(.easeOut(duration: 0.22)) {
      selectedTab = returnTab
      playerDragOffset = 0
    }
  }
}

private struct CustomFiveTabBar: View {
  @Binding var selectedTab: MainTab
  let hasUpdateBadge: Bool
  let onTapCenterPlayer: () -> Void

  @EnvironmentObject private var player: AudioPlayerManager

  var body: some View {
    HStack(spacing: 0) {
      tabItem(.discover, icon: "magnifyingglass", title: "发现")
      tabItem(.roam, icon: "sparkles", title: "漫游")
      CenterDiscTabButton(
        song: player.currentSong,
        isPlaying: player.isPlaying,
        action: onTapCenterPlayer
      )
      tabItem(.library, icon: "music.note.house.fill", title: "资料库")
      tabItem(.sources, icon: "gearshape.fill", title: "设置", showDot: hasUpdateBadge)
    }
    .padding(.horizontal, 6)
    .padding(.top, 7)
    .padding(.bottom, 6)
    .background {
      Rectangle()
        .fill(.ultraThinMaterial)
        .ignoresSafeArea(edges: .bottom)
    }
    .overlay(alignment: .top) {
      Divider()
        .background(Color.secondary.opacity(0.2))
    }
  }

  private func tabItem(_ tab: MainTab, icon: String, title: String, showDot: Bool = false) -> some View {
    let active = selectedTab == tab
    return Button {
      selectedTab = tab
    } label: {
      VStack(spacing: 3) {
        ZStack(alignment: .topTrailing) {
          Image(systemName: icon)
            .font(.system(size: 20, weight: active ? .semibold : .regular))
          if showDot {
            Circle()
              .fill(IMusicPalette.accent)
              .frame(width: 7, height: 7)
              .offset(x: 4, y: -2)
          }
        }
        Text(title)
          .font(.system(size: 10, weight: active ? .bold : .medium))
      }
      .foregroundStyle(active ? IMusicPalette.accent : .secondary)
      .frame(maxWidth: .infinity)
      .frame(height: 46)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

private struct CenterDiscTabButton: View {
  let song: Song?
  let isPlaying: Bool
  let action: () -> Void

  @State private var spinAngle: Double = 0

  var body: some View {
    Button(action: action) {
      VStack(spacing: 2) {
        ZStack {
          Circle()
            .fill(
              LinearGradient(
                colors: isPlaying
                  ? [IMusicPalette.accent, Color(red: 1.0, green: 0.48, blue: 0.58)]
                  : [Color.secondary.opacity(0.40), Color.secondary.opacity(0.22)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              )
            )
            .frame(width: 48, height: 48)
            .shadow(color: isPlaying ? IMusicPalette.accent.opacity(0.42) : .black.opacity(0.14), radius: isPlaying ? 10 : 4, y: 3)

          if let s = song {
            ArtworkView(urlString: s.coverURL, title: s.name, size: 42, cornerRadius: 21)
              .brightness(isPlaying ? 0 : -0.15)
              .rotationEffect(.degrees(spinAngle))
              .overlay {
                if isPlaying {
                  Circle()
                    .fill(Color.black.opacity(0.45))
                    .frame(width: 9, height: 9)
                    .overlay(Circle().stroke(Color.white.opacity(0.75), lineWidth: 1.2))
                } else {
                  ZStack {
                    Circle()
                      .fill(Color.black.opacity(0.42))
                      .frame(width: 42, height: 42)
                    Image(systemName: "play.fill")
                      .font(.system(size: 13, weight: .bold))
                      .foregroundStyle(.white.opacity(0.92))
                      .offset(x: 1)
                  }
                }
              }
          } else {
            Image(systemName: "music.note")
              .font(.system(size: 20, weight: .bold))
              .foregroundStyle(.white)
          }
        }
        .offset(y: -8)

        Text(caption)
          .font(.system(size: 9.5, weight: .bold))
          .foregroundStyle(isPlaying ? IMusicPalette.accent : .secondary)
          .lineLimit(1)
          .offset(y: -6)
      }
      .frame(maxWidth: .infinity)
      .frame(height: 46)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onChange(of: isPlaying) { _, playing in
      updateSpin(playing: playing)
    }
    .onAppear {
      updateSpin(playing: isPlaying)
    }
  }

  private func updateSpin(playing: Bool) {
    if playing {
      withAnimation(.linear(duration: 12).repeatForever(autoreverses: false)) {
        spinAngle = 360
      }
    } else {
      withAnimation(.easeOut(duration: 0.25)) {
        spinAngle = 0
      }
    }
  }

  private var caption: String {
    guard let name = song?.name, !name.isEmpty else { return "音乐" }
    return name.count > 5 ? String(name.prefix(5)) + "…" : name
  }
}
