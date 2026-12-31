import SwiftUI

/// Unified Library & Offline hub with 30-day listening heatmap and external playlist import.
struct LibraryView: View {
  let onOpenPlayer: () -> Void

  @EnvironmentObject private var libraryStore: LibraryStore
  @EnvironmentObject private var downloadManager: DownloadManager
  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var tasteProfile: TasteProfileStore

  @State private var showCreatePlaylist = false
  @State private var newPlaylistName = ""
  @State private var showTasteDetail = false
  @State private var showExternalImport = false

  private let gridColumns = [
    GridItem(.flexible(), spacing: 14),
    GridItem(.flexible(), spacing: 14)
  ]

  private let heatmapColumns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 15)

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          tasteHeatmapCard

          // Unified Quick Menu (Favorites + Offline Downloads + Recent)
          VStack(spacing: 0) {
            NavigationLink {
              SongCollectionDetailView(
                title: "我喜欢的音乐",
                songs: libraryStore.favorites,
                playlist: nil,
                onOpenPlayer: onOpenPlayer
              )
            } label: {
              quickRow(
                icon: "heart.fill",
                colors: [Color(red: 1.0, green: 0.30, blue: 0.42), IMusicPalette.accent],
                title: "我喜欢的音乐",
                subtitle: nil,
                count: "\(libraryStore.favorites.count)"
              )
            }
            .buttonStyle(.plain)

            Divider().padding(.leading, 56)

            NavigationLink {
              DownloadsView(onOpenPlayer: onOpenPlayer)
            } label: {
              let activeCount = downloadManager.downloadingSongs.count
              let sub: String = activeCount > 0
                ? "\(downloadManager.formattedTotalSize) · \(activeCount) 首正在下载"
                : "\(downloadManager.formattedTotalSize) · 离线无损优先播"
              quickRow(
                icon: "arrow.down.circle.fill",
                colors: [.green, Color(red: 0.02, green: 0.59, blue: 0.41)],
                title: "已下载 · 离线音乐",
                subtitle: sub,
                count: "\(downloadManager.tracks.count)"
              )
            }
            .buttonStyle(.plain)

            Divider().padding(.leading, 56)

            NavigationLink {
              SongCollectionDetailView(
                title: "最近播放",
                songs: libraryStore.recentHistory,
                playlist: nil,
                onOpenPlayer: onOpenPlayer
              )
            } label: {
              quickRow(
                icon: "clock.fill",
                colors: [.cyan, .blue],
                title: "最近播放",
                subtitle: nil,
                count: "\(libraryStore.recentHistory.count)"
              )
            }
            .buttonStyle(.plain)
          }
          .background(Color(.secondarySystemBackground))
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

          // Playlists Header with External Import
          HStack {
            Text("自建与导入歌单")
              .font(.title3.bold())
            Spacer()
            Button {
              showExternalImport = true
            } label: {
              Label("导入外部歌单", systemImage: "square.and.arrow.down")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(IMusicPalette.accent.opacity(0.12))
                .foregroundStyle(IMusicPalette.accent)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
          }

          if libraryStore.playlists.isEmpty {
            VStack(spacing: 8) {
              Image(systemName: "music.note.list")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
              Text("还没有自建歌单")
                .font(.subheadline.weight(.medium))
              Text("点击右上角 + 新建，或直接粘贴网易云 / QQ 歌单链接一键搬家")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .padding(.horizontal, 16)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
          } else {
            LazyVGrid(columns: gridColumns, spacing: 14) {
              ForEach(libraryStore.playlists) { playlist in
                NavigationLink {
                  SongCollectionDetailView(
                    title: playlist.name,
                    songs: playlist.songs,
                    playlist: playlist,
                    onOpenPlayer: onOpenPlayer
                  )
                } label: {
                  VStack(alignment: .leading, spacing: 6) {
                    ArtworkView(
                      urlString: playlist.songs.first?.coverURL,
                      title: playlist.name,
                      size: 160,
                      cornerRadius: 14
                    )
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fit)

                    Text(playlist.name)
                      .font(.subheadline.weight(.semibold))
                      .foregroundStyle(.primary)
                      .lineLimit(1)

                    Text("\(playlist.songs.count) 首歌曲")
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  }
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 108)
      }
      .navigationTitle("资料库")
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button {
              newPlaylistName = ""
              showCreatePlaylist = true
            } label: {
              Label("新建本地歌单", systemImage: "plus.rectangle.on.folder")
            }
            Button {
              showExternalImport = true
            } label: {
              Label("导入网易云 / QQ 歌单", systemImage: "link.badge.plus")
            }
          } label: {
            Image(systemName: "plus.circle.fill")
              .font(.title3)
              .foregroundStyle(IMusicPalette.accent)
          }
        }
      }
      .alert("新建本地歌单", isPresented: $showCreatePlaylist) {
        TextField("歌单名称", text: $newPlaylistName)
        Button("取消", role: .cancel) {}
        Button("创建") {
          libraryStore.createPlaylist(name: newPlaylistName)
        }
      }
      .sheet(isPresented: $showTasteDetail) {
        TasteProfileDetailSheet(onOpenPlayer: onOpenPlayer)
      }
      .sheet(isPresented: $showExternalImport) {
        ExternalPlaylistImportSheet()
      }
    }
  }

  private var tasteHeatmapCard: some View {
    let summary = tasteProfile.summary
    return VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center) {
        VStack(alignment: .leading, spacing: 2) {
          Text("✦ 我的听歌品味 & 30天热力图")
            .font(.caption.weight(.bold))
            .foregroundStyle(IMusicPalette.accent)

          if summary.isEmpty {
            Text("开始听歌后，纯本地自动归纳你的听歌画像")
              .font(.caption2)
              .foregroundStyle(.secondary)
          } else {
            let hours = summary.totalListeningMinutes / 60.0
            let timeText = hours >= 1
              ? String(format: "%.1f 小时", hours)
              : String(format: "%.0f 分钟", max(1, summary.totalListeningMinutes))
            let clockPart = summary.peakHourLabel.isEmpty ? "" : " (\(summary.peakHourLabel))"
            Text("\(summary.listeningPersona)\(clockPart) · 累计 \(timeText)")
              .font(.caption2)
              .foregroundStyle(.secondary)
          }
        }
        Spacer()
        if let topEra = summary.eraDistribution.max(by: { $0.ratio < $1.ratio }) {
          Text("\(topEra.era.rawValue) \(Int(round(topEra.ratio * 100)))%")
            .font(.caption2.weight(.bold))
            .foregroundStyle(IMusicPalette.accent)
        }
      }

      // 30-Day Heatmap (15 x 2)
      if !summary.last30DaysHeatmap.isEmpty {
        LazyVGrid(columns: heatmapColumns, spacing: 4) {
          ForEach(summary.last30DaysHeatmap) { cell in
            RoundedRectangle(cornerRadius: 3, style: .continuous)
              .fill(heatmapColor(level: cell.level))
              .aspectRatio(1, contentMode: .fit)
          }
        }
      }

      if !summary.isEmpty {
        HStack(spacing: 8) {
          if !summary.topArtists.isEmpty {
            let names = summary.topArtists.prefix(2).map(\.name).joined(separator: " · ")
            tasteTag(label: "歌手", value: names)
          }
          if !summary.topGenres.isEmpty {
            let genres = summary.topGenres.prefix(2).map(\.name).joined(separator: " · ")
            tasteTag(label: "风格", value: genres)
          }
          Spacer(minLength: 0)
        }
      }
    }
    .padding(14)
    .background(
      LinearGradient(
        colors: [IMusicPalette.accent.opacity(0.12), Color.indigo.opacity(0.10)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    )
    .overlay(
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .strokeBorder(IMusicPalette.accent.opacity(0.22), lineWidth: 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    .onTapGesture {
      showTasteDetail = true
    }
  }

  private func heatmapColor(level: Int) -> Color {
    switch level {
    case 1: return IMusicPalette.accent.opacity(0.28)
    case 2: return IMusicPalette.accent.opacity(0.60)
    case 3: return IMusicPalette.accent
    default: return Color.secondary.opacity(0.14)
    }
  }

  private func tasteTag(label: String, value: String) -> some View {
    HStack(spacing: 4) {
      Text(label).foregroundStyle(.secondary)
      Text(value).foregroundStyle(IMusicPalette.accent).lineLimit(1)
    }
    .font(.system(size: 11, weight: .semibold))
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(Color(.systemBackground).opacity(0.85))
    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
  }

  private func quickRow(icon: String, colors: [Color], title: String, subtitle: String?, count: String) -> some View {
    HStack(spacing: 12) {
      Image(systemName: icon)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 30, height: 30)
        .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
        if let sub = subtitle {
          Text(sub)
            .font(.caption2)
            .foregroundStyle(.green)
        }
      }

      Spacer()

      Text(count)
        .font(.subheadline)
        .foregroundStyle(.secondary)
      Image(systemName: "chevron.right")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.tertiary)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
  }
}

struct ExternalPlaylistImportSheet: View {
  @EnvironmentObject private var libraryStore: LibraryStore
  @EnvironmentObject private var player: AudioPlayerManager
  @Environment(\.dismiss) private var dismiss

  @State private var inputText = ""
  @State private var fallbackPlatform: MusicPlatform = .wy
  @State private var isImporting = false
  @State private var errorMsg: String?

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("粘贴网易云 / QQ 歌单分享链接或歌单 ID", text: $inputText, axis: .vertical)
            .lineLimit(2...4)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()

          Picker("纯数字 ID 默认平台", selection: $fallbackPlatform) {
            Text("网易云音乐").tag(MusicPlatform.wy)
            Text("QQ 音乐").tag(MusicPlatform.tx)
          }
        } header: {
          Text("外部歌单链接")
        } footer: {
          Text("直接复制 App 里的歌单分享文案粘贴进来即可，会自动识别链接并抓取歌单曲目到本地资料库。")
        }

        if let err = errorMsg {
          Section {
            Text(err)
              .font(.footnote)
              .foregroundStyle(.red)
          }
        }

        Section {
          Button {
            startImport()
          } label: {
            HStack {
              Spacer()
              if isImporting {
                ProgressView().padding(.trailing, 6)
                Text("正在解析歌单...")
              } else {
                Text("解析并导入到本地歌单")
                  .fontWeight(.semibold)
              }
              Spacer()
            }
            .foregroundStyle(IMusicPalette.accent)
          }
          .disabled(isImporting || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .navigationTitle("导入外部歌单")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium])
  }

  private func startImport() {
    isImporting = true
    errorMsg = nil
    let raw = inputText
    let plat = fallbackPlatform
    Task {
      defer { isImporting = false }
      do {
        let imported = try await ExternalPlaylistImporter.importPlaylist(from: raw, preferredPlatform: plat)
        libraryStore.importPlaylist(name: imported.name, songs: imported.songs)
        player.showBanner("已导入「\(imported.name)」共 \(imported.songs.count) 首")
        dismiss()
      } catch {
        errorMsg = error.localizedDescription
      }
    }
  }
}

struct SongCollectionDetailView: View {
  let title: String
  let songs: [Song]
  let playlist: UserPlaylist?
  let onOpenPlayer: () -> Void

  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var libraryStore: LibraryStore
  @Environment(\.dismiss) private var dismiss

  @State private var songForPlaylist: Song?
  @State private var showRenameAlert = false
  @State private var renameText = ""

  private var liveSongs: [Song] {
    if let pl = playlist {
      return libraryStore.playlists.first(where: { $0.id == pl.id })?.songs ?? []
    }
    if title == "我喜欢的音乐" { return libraryStore.favorites }
    if title == "最近播放" { return libraryStore.recentHistory }
    return songs
  }

  var body: some View {
    List {
      if !liveSongs.isEmpty {
        Section {
          Button {
            if let first = liveSongs.first {
              player.playMode = .smartShuffle
              player.play(song: first, in: liveSongs)
              onOpenPlayer()
            }
          } label: {
            Label("智能随机播放全部 (\(liveSongs.count) 首)", systemImage: "shuffle")
              .font(.headline)
              .foregroundStyle(IMusicPalette.accent)
              .frame(maxWidth: .infinity, alignment: .center)
              .padding(.vertical, 4)
          }
        }
      }

      Section {
        if liveSongs.isEmpty {
          ContentUnavailableView("暂无歌曲", systemImage: "music.note", description: Text("去发现页搜歌或逛逛排行榜吧"))
        } else {
          ForEach(liveSongs) { song in
            SongRowView(
              song: song,
              isPlayingCurrent: player.currentSong?.id == song.id,
              onPlay: {
                player.play(song: song, in: liveSongs)
                onOpenPlayer()
              },
              onAddToPlaylist: {
                songForPlaylist = song
              }
            )
            .swipeActions(edge: .trailing) {
              if let pl = playlist {
                Button(role: .destructive) {
                  libraryStore.removeSong(song, from: pl)
                } label: {
                  Label("移除", systemImage: "trash")
                }
              }
            }
          }
        }
      }
    }
    .contentMargins(.bottom, 96, for: .scrollContent)
    .navigationTitle(playlist.flatMap { pl in libraryStore.playlists.first(where: { $0.id == pl.id })?.name } ?? title)
    .toolbar {
      if let pl = playlist {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("重命名歌单") {
              renameText = pl.name
              showRenameAlert = true
            }
            Button("删除歌单", role: .destructive) {
              libraryStore.deletePlaylist(pl)
              dismiss()
            }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
        }
      }
    }
    .alert("重命名歌单", isPresented: $showRenameAlert) {
      TextField("新名称", text: $renameText)
      Button("取消", role: .cancel) {}
      Button("保存") {
        if let pl = playlist {
          libraryStore.renamePlaylist(pl, to: renameText)
        }
      }
    }
    .sheet(item: $songForPlaylist) { song in
      AddToPlaylistSheet(song: song)
    }
  }
}

struct TasteProfileDetailSheet: View {
  let onOpenPlayer: () -> Void

  @EnvironmentObject private var tasteProfile: TasteProfileStore
  @EnvironmentObject private var player: AudioPlayerManager
  @Environment(\.dismiss) private var dismiss
  @State private var showResetConfirm = false

  var body: some View {
    NavigationStack {
      List {
        Section {
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Text("听歌生物钟")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(tasteProfile.summary.listeningPersona)
                .font(.headline.bold())
              if !tasteProfile.summary.peakHourLabel.isEmpty {
                Text(tasteProfile.summary.peakHourLabel)
                  .font(.caption)
                  .foregroundStyle(IMusicPalette.accent)
              }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
              Text("累计有效收听")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(String(format: "%.1f 分钟", tasteProfile.summary.totalListeningMinutes))
                .font(.title3.bold())
                .foregroundStyle(IMusicPalette.accent)
            }
          }
          .padding(.vertical, 4)

          Button {
            dismiss()
            Task {
              await player.startSmartRoaming()
              onOpenPlayer()
            }
          } label: {
            Label("按当前品味开启智能随机漫游", systemImage: "sparkles")
              .foregroundStyle(IMusicPalette.accent)
              .font(.headline)
          }
        } header: {
          Text("智能随机算法依据（完全本地计算，不上传云端）")
        } footer: {
          Text("听完 ≥80% 或单曲重播/收藏/下载会显著加权；播放 ≤15 秒快切会自动降权。")
        }

        if !tasteProfile.summary.topArtists.isEmpty {
          Section("偏爱歌手排行") {
            ForEach(tasteProfile.summary.topArtists) { item in
              HStack {
                Text(item.name).font(.body.weight(.medium))
                Spacer()
                Text(String(format: "%.0f 分钟 · %d%%", item.minutes, Int(round(item.ratio * 100))))
                  .font(.footnote)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }

        if !tasteProfile.summary.topGenres.isEmpty {
          Section("常听音乐类型") {
            ForEach(tasteProfile.summary.topGenres) { item in
              HStack {
                Text(item.name).font(.body.weight(.medium))
                Spacer()
                Text("\(Int(round(item.ratio * 100)))%")
                  .font(.footnote.weight(.semibold))
                  .foregroundStyle(IMusicPalette.accent)
              }
            }
          }
        }

        if !tasteProfile.summary.eraDistribution.isEmpty {
          Section("歌曲年代分布") {
            ForEach(tasteProfile.summary.eraDistribution, id: \.era) { item in
              HStack {
                Text(item.era.rawValue)
                Spacer()
                Text("\(Int(round(item.ratio * 100)))%")
                  .foregroundStyle(.secondary)
              }
            }
          }
        }

        Section {
          Button("清空收听记录并重置品味画像", role: .destructive) {
            showResetConfirm = true
          }
        }
      }
      .navigationTitle("听歌品味画像")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { dismiss() }
        }
      }
      .confirmationDialog("确定重置品味画像？", isPresented: $showResetConfirm, titleVisibility: .visible) {
        Button("重置", role: .destructive) {
          tasteProfile.resetProfile()
        }
      }
    }
  }
}
