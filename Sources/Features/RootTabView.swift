import SwiftUI

enum MainTab: Int, CaseIterable {
  case discover = 0
  case roam = 1
  case player = 2
  case library = 3
  case sources = 4
}

/// 5-Tab Center-C architecture without floating MiniPlayer:
/// [Discover(Search+Charts)] [Roam FM] [Center Music Player] [Library(+Offline)] [Sources]
struct RootTabView: View {
  let searchService: MusicSearchService

  @EnvironmentObject private var player: AudioPlayerManager
  @State private var selectedTab: MainTab = .discover

  var body: some View {
    ZStack(alignment: .bottom) {
      // Keep all 5 tabs alive in ZStack so scroll positions stay preserved with zero reload flicker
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

      CustomFiveTabBar(selectedTab: $selectedTab)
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
  @EnvironmentObject private var player: AudioPlayerManager

  private var isOnPlayer: Bool { selectedTab == .player }

  var body: some View {
    HStack(spacing: 0) {
      tabItem(.discover, icon: "magnifyingglass", title: "发现")
      tabItem(.roam, icon: "sparkles", title: "漫游")
      centerMusicButton
      tabItem(.library, icon: "music.note.house.fill", title: "资料库")
      tabItem(.sources, icon: "slider.horizontal.3", title: "音源")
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

  private func tabItem(_ tab: MainTab, icon: String, title: String) -> some View {
    let active = selectedTab == tab
    let inactiveColor: Color = isOnPlayer ? .white.opacity(0.55) : .secondary
    return Button {
      selectedTab = tab
    } label: {
      VStack(spacing: 3) {
        Image(systemName: icon)
          .font(.system(size: 20, weight: active ? .semibold : .regular))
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

  private var centerMusicButton: some View {
    let song = player.currentSong
    let active = selectedTab == .player
    return Button {
      selectedTab = .player
    } label: {
      VStack(spacing: 2) {
        ZStack {
          Circle()
            .fill(
              LinearGradient(
                colors: (player.isPlaying || active)
                  ? [IMusicPalette.accent, Color(red: 1.0, green: 0.45, blue: 0.56)]
                  : [Color.secondary.opacity(0.45), Color.secondary.opacity(0.25)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              )
            )
            .frame(width: 48, height: 48)
            .shadow(color: (player.isPlaying || active) ? IMusicPalette.accent.opacity(0.36) : .black.opacity(0.15), radius: 8, y: 3)

          if let s = song {
            ArtworkView(urlString: s.coverURL, title: s.name, size: 42, cornerRadius: 21)
              .overlay(
                Circle()
                  .fill(Color.black.opacity(0.45))
                  .frame(width: 9, height: 9)
                  .overlay(Circle().stroke(Color.white.opacity(0.75), lineWidth: 1.2))
              )
          } else {
            Image(systemName: "music.note")
              .font(.system(size: 20, weight: .bold))
              .foregroundStyle(.white)
          }
        }
        .offset(y: -8)

        Text(centerCaption(song: song))
          .font(.system(size: 9.5, weight: .bold))
          .foregroundStyle((active || player.isPlaying) ? IMusicPalette.accent : (isOnPlayer ? .white.opacity(0.7) : .secondary))
          .lineLimit(1)
          .offset(y: -6)
      }
      .frame(maxWidth: .infinity)
      .frame(height: 46)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func centerCaption(song: Song?) -> String {
    guard let name = song?.name, !name.isEmpty else { return "音乐" }
    return name.count > 5 ? String(name.prefix(5)) + "…" : name
  }
}
