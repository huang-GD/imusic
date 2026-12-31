import SwiftUI

struct RootTabView: View {
  let searchService: MusicSearchService

  @EnvironmentObject private var player: AudioPlayerManager
  @State private var selectedTab = 0
  @State private var showNowPlaying = false

  var body: some View {
    ZStack(alignment: .bottom) {
      TabView(selection: $selectedTab) {
        SearchView(searchService: searchService)
          .tabItem {
            Label("搜索", systemImage: "magnifyingglass")
          }
          .tag(0)

        LibraryView()
          .tabItem {
            Label("资料库", systemImage: "music.note.house.fill")
          }
          .tag(1)

        DownloadsView()
          .tabItem {
            Label("离线", systemImage: "arrow.down.circle.fill")
          }
          .tag(2)

        SourcesView()
          .tabItem {
            Label("音源", systemImage: "slider.horizontal.3")
          }
          .tag(3)
      }
      .tint(IMusicPalette.accent)

      // Floating Apple Music Glass MiniPlayer above TabBar
      if player.currentSong != nil {
        MiniPlayerBar {
          showNowPlaying = true
        }
        .padding(.bottom, 56)
        .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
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
    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: player.statusBanner)
    .animation(.spring(response: 0.35, dampingFraction: 0.85), value: player.currentSong?.id)
    .sheet(isPresented: $showNowPlaying) {
      NowPlayingView()
    }
  }
}
