import SwiftUI

enum MainTab: Int, CaseIterable {
  case discover = 0
  case roam = 1
  case player = 2
  case library = 3
  case sources = 4
}

/// 5-Tab Center-C architecture without floating MiniPlayer:
/// [Discover(Search+Charts)] [Roam FM] [Center Music Player] [Library(+Offline)] [Settings & Sources]
struct RootTabView: View {
  let searchService: MusicSearchService

  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var updateChecker: AppUpdateChecker
  @State private var selectedTab: MainTab = .discover

  var body: some View {
    ZStack(alignment: .bottom) {
      ZStack {
        SearchView(searchService: searchService, onOpenPlayer: { selectedTab = .player })
          .opacity(selectedTab == .discover ? 1 : 0)
          .allowsHitTesting(selectedTab == .discover)

        RoamView(onOpenPlayer: { selectedTab = .player })
          .opacity(selectedTab == .roam ? 1 : 0)
          .allowsHitTesting(selectedTab == .roam)

        NowPlayingView(onJumpToDiscover: { selectedTab = .discover })
          .opacity(selectedTab == .player ? 1 : 0)
          .allowsHitTesting(selectedTab == .player)

        LibraryView(onOpenPlayer: { selectedTab = .player })
          .opacity(selectedTab == .library ? 1 : 0)
          .allowsHitTesting(selectedTab == .library)

        SourcesView()
          .opacity(selectedTab == .sources ? 1 : 0)
          .allowsHitTesting(selectedTab == .sources)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      CustomFiveTabBar(selectedTab: $selectedTab, hasUpdateBadge: updateChecker.hasUpdate)
    }
    .ignoresSafeArea(.keyboard, edges: .bottom)
    .overlay(alignment: .top) {
      if let banner = player.statusBanner {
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
    .animation(.spring(response: 0.3, dampingFraction: 0.85), value: player.statusBanner)
  }
}

private struct CustomFiveTabBar: View {
  @Binding var selectedTab: MainTab
  let hasUpdateBadge: Bool

  @EnvironmentObject private var player: AudioPlayerManager

  private var isOnPlayer: Bool { selectedTab == .player }

  var body: some View {
    HStack(spacing: 0) {
      tabItem(.discover, icon: "magnifyingglass", title: "发现")
      tabItem(.roam, icon: "sparkles", title: "漫游")
      CenterDiscTabButton(
        song: player.currentSong,
        isPlaying: player.isPlaying,
        isSelected: selectedTab == .player,
        isOnPlayer: isOnPlayer
      ) {
        selectedTab = .player
      }
      tabItem(.library, icon: "music.note.house.fill", title: "资料库")
      tabItem(.sources, icon: "gearshape.fill", title: "设置", showDot: hasUpdateBadge)
    }
    .padding(.horizontal, 6)
    .padding(.top, 7)
    .padding(.bottom, 6)
    .background {
      if isOnPlayer {
        Color(red: 0.06, green: 0.06, blue: 0.09).opacity(0.86)
          .ignoresSafeArea(edges: .bottom)
      } else {
        Rectangle()
          .fill(.ultraThinMaterial)
          .ignoresSafeArea(edges: .bottom)
      }
    }
    .overlay(alignment: .top) {
      Divider()
        .background(isOnPlayer ? Color.white.opacity(0.14) : Color.secondary.opacity(0.2))
    }
  }

  private func tabItem(_ tab: MainTab, icon: String, title: String, showDot: Bool = false) -> some View {
    let active = selectedTab == tab
    let inactiveColor: Color = isOnPlayer ? .white.opacity(0.55) : .secondary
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
      .foregroundStyle(active ? IMusicPalette.accent : inactiveColor)
      .frame(maxWidth: .infinity)
      .frame(height: 46)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// Center spinning disc button that clearly distinguishes Playing (spinning + crimson halo)
/// vs Paused (still + muted ring + mini play overlay).
private struct CenterDiscTabButton: View {
  let song: Song?
  let isPlaying: Bool
  let isSelected: Bool
  let isOnPlayer: Bool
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
                  : [Color.secondary.opacity(isSelected ? 0.55 : 0.35), Color.secondary.opacity(0.20)],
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
          .foregroundStyle(isPlaying ? IMusicPalette.accent : (isSelected ? (isOnPlayer ? .white : .primary) : (isOnPlayer ? .white.opacity(0.6) : .secondary)))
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
