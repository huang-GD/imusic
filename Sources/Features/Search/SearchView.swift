import SwiftUI

struct SearchView: View {
  let searchService: MusicSearchService

  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var sourceManager: LXSourceManager
  @EnvironmentObject private var libraryStore: LibraryStore

  @State private var query = ""
  @State private var selectedPlatform: MusicPlatform? = nil // nil = 全部平台
  @State private var results: [Song] = []
  @State private var isSearching = false
  @State private var hasSearched = false
  @State private var songForPlaylist: Song?

  private let suggestedKeywords = ["周杰伦", "陈奕迅", "Beyond", "林俊杰", "邓紫棋", "毛不易", "粤语经典"]

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          // Search Bar
          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
              .foregroundStyle(.secondary)
            TextField("搜索歌曲、歌手或专辑", text: $query)
              .textInputAutocapitalization(.never)
              .autocorrectionDisabled()
              .submitLabel(.search)
              .onSubmit { performSearch() }
            if !query.isEmpty {
              Button {
                query = ""
                results = []
                hasSearched = false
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

          // Platform Pills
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
                Text("可先搜索歌曲，播放或下载前请在底部「音源」页导入 .js 脚本。")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
              Spacer()
            }
            .padding(12)
            .background(Color.orange.opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
          }

          if isSearching {
            VStack(spacing: 12) {
              ProgressView()
              Text("正在检索曲库...")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
          } else if hasSearched {
            if results.isEmpty {
              ContentUnavailableView(
                "未找到相关歌曲",
                systemImage: "music.note.list",
                description: Text("换个关键词或切换其他音乐平台试试")
              )
              .padding(.top, 36)
            } else {
              HStack {
                Text("搜索结果")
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
                    },
                    onAddToPlaylist: {
                      songForPlaylist = song
                    }
                  )
                  Divider().padding(.leading, 60)
                }
              }
            }
          } else {
            emptyDiscoverySection
          }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 120)
      }
      .navigationTitle("搜索")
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

  private var emptyDiscoverySection: some View {
    VStack(alignment: .leading, spacing: 18) {
      if !libraryStore.searchHistory.isEmpty {
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text("最近搜索")
              .font(.headline)
            Spacer()
            Button("清空") {
              libraryStore.clearSearchHistory()
            }
            .font(.footnote)
            .foregroundStyle(IMusicPalette.accent)
          }

          FlowChipGrid(items: libraryStore.searchHistory) { item in
            query = item
            performSearch()
          }
        }
      }

      VStack(alignment: .leading, spacing: 10) {
        Text("快速试搜")
          .font(.headline)
        FlowChipGrid(items: suggestedKeywords) { item in
          query = item
          performSearch()
        }
      }
    }
    .padding(.top, 8)
  }

  private func platformPill(title: String, platform: MusicPlatform?) -> some View {
    let isSelected = selectedPlatform == platform
    return Button {
      selectedPlatform = platform
      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
    guard !trimmed.isEmpty else { return }
    libraryStore.addSearchQuery(trimmed)
    isSearching = true
    hasSearched = true
    Task {
      let songs = await searchService.search(keyword: trimmed, platform: selectedPlatform, page: 1, limit: 24)
      results = songs
      isSearching = false
    }
  }
}

private struct FlowChipGrid: View {
  let items: [String]
  let onTap: (String) -> Void

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 8)], alignment: .leading, spacing: 8) {
      ForEach(items, id: \.self) { item in
        Button {
          onTap(item)
        } label: {
          Text(item)
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemBackground))
            .foregroundStyle(.primary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
      }
    }
  }
}
