import SwiftUI

@MainActor
final class DiscoveryState: ObservableObject {
  @Published private(set) var result: DiscoveryResult?
  @Published private(set) var loading = false
  private var request: Task<Void, Never>?
  private var revision = UUID()

  func clear() {
    request?.cancel()
    revision = UUID()
    loading = false
    result = nil
  }

  @discardableResult
  func run(_ fetch: @escaping () async -> DiscoveryResult) -> Task<Void, Never> {
    clear()
    loading = true
    let token = revision
    let task = Task { [weak self] in
      guard !Task.isCancelled else { return }
      let response = await fetch()
      guard !Task.isCancelled, let self, self.revision == token else { return }
      self.result = response
      self.loading = false
    }
    request = task
    return task
  }
}

/// Discover tab combining 4-platform search and live Top Charts.
struct SearchView: View {
  let searchService: MusicSearchService
  let onOpenPlayer: () -> Void

  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var sourceManager: LXSourceManager
  @EnvironmentObject private var libraryStore: LibraryStore

  @State private var query = ""
  @State private var selectedPlatform: MusicPlatform? = nil // nil = 全部平台
  @StateObject private var search = DiscoveryState()
  private var results: [Song] { search.result?.songs ?? [] }
  private var artists: [Artist] { search.result?.artists ?? [] }
  private var hasSearched: Bool { search.result != nil || search.loading }
  @State private var songForPlaylist: Song?

  private let chartColumns = [
    GridItem(.flexible(), spacing: 12),
    GridItem(.flexible(), spacing: 12)
  ]

  private var filteredCharts: [MusicChart] {
    guard let p = selectedPlatform else { return MusicChart.featured }
    return MusicChart.featured.filter { $0.platform == p }
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          // Search Bar
          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
              .foregroundStyle(.secondary)
            TextField("搜索歌曲、歌手或专辑", text: Binding(get: { query }, set: {
              query = $0
              search.clear()
            }))
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .submitLabel(.search)
              .onSubmit { performSearch() }
            if !query.isEmpty {
              Button {
                query = ""
                search.clear()
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .foregroundStyle(.secondary)
              }
            }
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 10)
          .background(Color(.secondarySystemBackground))
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

          // Platform Filter Pills (drives both Search and Charts)
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              platformPill(title: "全部平台", platform: nil)
              ForEach(MusicPlatform.allCases) { p in
                platformPill(title: p.displayName, platform: p)
              }
            }
          }

          if !sourceManager.status.isReady {
            HStack(spacing: 10) {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
              VStack(alignment: .leading, spacing: 2) {
                Text("尚未启用落雪音源")
                  .font(.subheadline.weight(.semibold))
                Text("可先浏览各大榜单或搜索，播放前请在「音源」页导入 .js 脚本。")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              Spacer()
            }
            .padding(12)
            .background(Color.orange.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
          }

          if search.loading {
            VStack(spacing: 12) {
              ProgressView()
              Text("正在检索曲库...")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
          } else if hasSearched {
            searchResultsSection
          } else {
            chartsDiscoverySection
          }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 108)
      }
      .navigationTitle("发现")
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          HStack(spacing: 5) {
            Circle()
              .fill(sourceManager.status.isReady ? Color.green : Color.orange)
              .frame(width: 7, height: 7)
            Text(sourceManager.status.isReady ? "音源就绪" : "未导入音源")
              .font(.caption.weight(.semibold))
              .foregroundStyle(sourceManager.status.isReady ? .green : .orange)
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 5)
          .background((sourceManager.status.isReady ? Color.green : Color.orange).opacity(0.12))
          .clipShape(Capsule())
        }
      }
      .sheet(item: $songForPlaylist) { song in
        AddToPlaylistSheet(song: song)
      }
    }
  }

  @ViewBuilder
  private var searchResultsSection: some View {
    if search.result?.hadFailure == true {
      Button(action: performSearch) {
        Label(results.isEmpty && artists.isEmpty ? "搜索失败，点击重试" : "部分结果加载失败，点击重试",
              systemImage: "arrow.clockwise")
          .font(.subheadline)
      }
    }
    if !artists.isEmpty {
      Text("歌手").font(.headline)
      LazyVStack(spacing: 8) {
        ForEach(artists) { artist in
          NavigationLink {
            ArtistDetailView(artist: artist, known: results, service: searchService, onOpenPlayer: onOpenPlayer)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "person.crop.circle.fill")
                .font(.largeTitle)
                .foregroundStyle(IMusicPalette.accent)
              VStack(alignment: .leading, spacing: 4) {
                Text(artist.name).font(.subheadline.bold())
                Text(artist.subtitle).font(.caption).foregroundStyle(.secondary)
                if let example = results.first(where: artist.includes) {
                  Text(example.name).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                }
              }
              Spacer()
              Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
          }
          .buttonStyle(.plain)
        }
      }
    }
    if results.isEmpty {
      if search.result?.hadFailure != true {
        ContentUnavailableView(
          artists.isEmpty ? "未找到相关歌手或歌曲" : "未找到相关歌曲",
          systemImage: "music.note.list",
          description: Text("换个关键词或切换其他音乐平台试试")
        )
        .padding(.top, 36)
      }
    } else {
      HStack {
        Text("歌曲")
          .font(.headline)
        Spacer()
        Text("\(results.count) 首")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }

      LazyVStack(spacing: 2) {
        ForEach(results) { song in
          SongRowView(
            song: song,
            isPlayingCurrent: player.currentSong?.id == song.id,
            onPlay: {
              player.play(song: song, in: results)
              onOpenPlayer()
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

  private var chartsDiscoverySection: some View {
    VStack(alignment: .leading, spacing: 16) {
      if !libraryStore.searchHistory.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("最近搜索")
              .font(.subheadline.weight(.bold))
              .foregroundStyle(.secondary)
            Spacer()
            Button("清空") {
              libraryStore.clearSearchHistory()
            }
            .font(.caption)
            .foregroundStyle(IMusicPalette.accent)
          }

          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
              ForEach(libraryStore.searchHistory, id: \.self) { item in
                Button {
                  query = item
                  performSearch()
                } label: {
                  Text(item)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color(.secondarySystemBackground))
                    .foregroundStyle(.primary)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
      }

      HStack {
        Text("各大平台排行榜")
          .font(.title3.bold())
        Spacer()
        Text("\(filteredCharts.count) 个榜单")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      LazyVGrid(columns: chartColumns, spacing: 12) {
        ForEach(filteredCharts) { chart in
          NavigationLink {
            ChartDetailView(chart: chart, onOpenPlayer: onOpenPlayer)
          } label: {
            VStack(alignment: .leading, spacing: 8) {
              HStack {
                Text(chart.platform.displayName)
                  .font(.system(size: 10, weight: .bold))
                  .padding(.horizontal, 8)
                  .padding(.vertical, 3)
                  .background(.white.opacity(0.22))
                  .foregroundStyle(.white)
                  .clipShape(Capsule())
                Spacer()
                Image(systemName: "chart.line.uptrend.xyaxis")
                  .font(.caption)
                  .foregroundStyle(.white.opacity(0.85))
              }

              Spacer(minLength: 10)

              Text(chart.name)
                .font(.system(size: 16.5, weight: .heavy))
                .foregroundStyle(.white)
                .lineLimit(1)

              Text(chart.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 116, alignment: .leading)
            .background(IMusicPalette.gradient(for: chart.gradientSeed))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(.plain)
        }
      }
    }
  }

  private func platformPill(title: String, platform: MusicPlatform?) -> some View {
    let isSelected = selectedPlatform == platform
    return Button {
      selectedPlatform = platform
      if hasSearched && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        performSearch()
      }
    } label: {
      Text(title)
        .font(.system(size: 13.5, weight: .semibold))
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(isSelected ? IMusicPalette.accent : Color(.secondarySystemBackground))
        .foregroundStyle(isSelected ? .white : .secondary)
        .clipShape(Capsule())
    }
    .buttonStyle(.plain)
  }

  private func performSearch() {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { search.clear(); return }
    libraryStore.addSearchQuery(trimmed)
    let platform = selectedPlatform
    search.run { [searchService] in
      await searchService.discover(keyword: trimmed, platform: platform)
    }
  }
}

private extension Artist {
  var subtitle: String {
    platform.displayName + (platformID.map { " · ID \($0)" } ?? " · 按署名匹配，可能有同名歌手")
  }
}

private struct ArtistDetailView: View {
  let artist: Artist
  let known: [Song]
  let service: MusicSearchService
  let onOpenPlayer: () -> Void

  @EnvironmentObject private var player: AudioPlayerManager
  @StateObject private var page = DiscoveryState()
  @State private var songForPlaylist: Song?

  private var songs: [Song] { page.result?.songs ?? [] }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        VStack(alignment: .leading, spacing: 10) {
          Text(artist.subtitle).font(.caption.weight(.semibold))
          Text(artist.name).font(.title.bold())
          if let first = songs.first {
            Button { play(first) } label: {
              Label("播放全部 · \(songs.count) 首", systemImage: "play.fill")
                .font(.subheadline.bold())
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(.white, in: Capsule())
                .foregroundStyle(IMusicPalette.accent)
            }
            .buttonStyle(.plain)
          }
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(IMusicPalette.gradient(for: artist.id))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

        if page.loading {
          ProgressView("正在加载歌手歌曲…").frame(maxWidth: .infinity)
        } else if page.result?.hadFailure == true {
          Button(action: load) {
            Label(songs.isEmpty ? "加载失败，点击重试" : "部分歌曲加载失败，点击重试", systemImage: "arrow.clockwise")
          }
        } else if songs.isEmpty {
          ContentUnavailableView("暂无该歌手的歌曲", systemImage: "music.note.list")
          Button("重新加载", action: load).frame(maxWidth: .infinity)
        }

        LazyVStack(spacing: 2) {
          ForEach(songs) { song in
            SongRowView(song: song, isPlayingCurrent: player.currentSong?.id == song.id,
                        onPlay: { play(song) }, onAddToPlaylist: { songForPlaylist = song })
            Divider().padding(.leading, 60)
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 108)
    }
    .navigationTitle("歌手主页")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear(perform: load)
    .onDisappear { page.clear() }
    .sheet(item: $songForPlaylist) { song in AddToPlaylistSheet(song: song) }
  }

  private func load() {
    page.run { [service, artist, known] in await service.artistPage(artist, known: known) }
  }

  private func play(_ song: Song) {
    player.playArtist(artist, song: song, in: songs)
    onOpenPlayer()
  }
}

struct ChartDetailView: View {
  let chart: MusicChart
  let onOpenPlayer: () -> Void

  @EnvironmentObject private var player: AudioPlayerManager

  @State private var songs: [Song] = []
  @State private var isLoading = true
  @State private var errorMsg: String?
  @State private var songForPlaylist: Song?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        // Header Banner
        VStack(alignment: .leading, spacing: 8) {
          Text("\(chart.platform.displayName) · 实时热门榜单")
            .font(.caption.weight(.bold))
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(.white.opacity(0.22))
            .foregroundStyle(.white)
            .clipShape(Capsule())

          Text(chart.name)
            .font(.title.bold())
            .foregroundStyle(.white)

          HStack {
            Text(songs.isEmpty ? chart.subtitle : "共 \(songs.count) 首热门曲目")
              .font(.caption)
              .foregroundStyle(.white.opacity(0.88))
            Spacer()
            if !songs.isEmpty {
              Button {
                player.playMode = .smartShuffle
                if let first = songs.first {
                  player.play(song: first, in: songs, reason: "✦ \(chart.name)")
                  onOpenPlayer()
                }
              } label: {
                Label("随机畅听", systemImage: "shuffle")
                  .font(.caption.weight(.bold))
                  .padding(.horizontal, 13)
                  .padding(.vertical, 7)
                  .background(.white)
                  .foregroundStyle(IMusicPalette.accent)
                  .clipShape(Capsule())
              }
              .buttonStyle(.plain)
            }
          }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(IMusicPalette.gradient(for: chart.gradientSeed))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

        if isLoading {
          VStack(spacing: 10) {
            ProgressView()
            Text("正在加载榜单歌曲...")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 44)
        } else if let err = errorMsg {
          ContentUnavailableView(
            "榜单加载失败",
            systemImage: "wifi.exclamationmark",
            description: Text(err)
          )
          .padding(.top, 24)
        } else if songs.isEmpty {
          ContentUnavailableView("暂无榜单数据", systemImage: "music.note.list")
            .padding(.top, 24)
        } else {
          LazyVStack(spacing: 2) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { idx, song in
              HStack(spacing: 8) {
                Text("\(idx + 1)")
                  .font(.system(size: 14, weight: .heavy, design: .rounded))
                  .foregroundStyle(rankColor(for: idx))
                  .frame(width: 26, alignment: .center)

                SongRowView(
                  song: song,
                  isPlayingCurrent: player.currentSong?.id == song.id,
                  onPlay: {
                    player.play(song: song, in: songs, reason: "✦ \(chart.name) Top \(idx + 1)")
                    onOpenPlayer()
                  },
                  onAddToPlaylist: {
                    songForPlaylist = song
                  }
                )
              }
              Divider().padding(.leading, 86)
            }
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 108)
    }
    .navigationTitle(chart.name)
    .navigationBarTitleDisplayMode(.inline)
    .task {
      await loadChart()
    }
    .sheet(item: $songForPlaylist) { song in
      AddToPlaylistSheet(song: song)
    }
  }

  private func rankColor(for index: Int) -> Color {
    switch index {
    case 0: return Color(red: 0.96, green: 0.62, blue: 0.04)
    case 1: return Color(red: 0.61, green: 0.64, blue: 0.69)
    case 2: return Color(red: 0.85, green: 0.47, blue: 0.02)
    default: return .secondary
    }
  }

  private func loadChart() async {
    isLoading = true
    errorMsg = nil
    do {
      songs = try await MusicChartService.shared.fetchSongs(for: chart)
    } catch {
      errorMsg = error.localizedDescription
    }
    isLoading = false
  }
}
