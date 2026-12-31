import SwiftUI

struct LibraryView: View {
  @EnvironmentObject private var libraryStore: LibraryStore
  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var tasteProfile: TasteProfileStore

  @State private var showCreatePlaylist = false
  @State private var newPlaylistName = ""
  @State private var showTasteDetail = false

  private let gridColumns = [
    GridItem(.flexible(), spacing: 14),
    GridItem(.flexible(), spacing: 14)
  ]

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          tasteProfileCard

          // Quick Menu
          VStack(spacing: 0) {
            NavigationLink {
              SongCollectionDetailView(
                title: "我喜欢的音乐",
                songs: libraryStore.favorites,
                playlist: nil
              )
            } label: {
              quickRow(
                icon: "heart.fill",
                colors: [Color(red: 1.0, green: 0.30, blue: 0.42), IMusicPalette.accent],
                title: "我喜欢的音乐",
                count: libraryStore.favorites.count
              )
            }
            .buttonStyle(.plain)

            Divider().padding(.leading, 56)

            NavigationLink {
              SongCollectionDetailView(
                title: "最近播放",
                songs: libraryStore.recentHistory,
                playlist: nil
              )
            } label: {
              quickRow(
                icon: "clock.fill",
                colors: [.cyan, .blue],
                title: "最近播放",
                count: libraryStore.recentHistory.count
              )
            }
            .buttonStyle(.plain)
          }
          .background(Color(.secondarySystemBackground))
          .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

          // Playlists Section
          HStack {
            Text("自建歌单")
              .font(.title3.bold())
            Spacer()
            Button("新建") {
              newPlaylistName = ""
              showCreatePlaylist = true
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(IMusicPalette.accent)
          }

          if libraryStore.playlists.isEmpty {
            VStack(spacing: 8) {
              Image(systemName: "music.note.list")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
              Text("还没有自建歌单")
                .font(.subheadline.weight(.medium))
              Text("点击右上角 + 创建歌单，收集你的心头好")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 32)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
          } else {
            LazyVGrid(columns: gridColumns, spacing: 16) {
              ForEach(libraryStore.playlists) { playlist in
                NavigationLink {
                  SongCollectionDetailView(
                    title: playlist.name,
                    songs: playlist.songs,
                    playlist: playlist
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
        .padding(.bottom, 120)
      }
      .navigationTitle("资料库")
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            newPlaylistName = ""
            showCreatePlaylist = true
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
        TasteProfileDetailSheet()
      }
    }
  }

  private var tasteProfileCard: some View {
    let summary = tasteProfile.summary
    return VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center) {
        VStack(alignment: .leading, spacing: 3) {
          Text("✦ 我的听歌品味画像")
            .font(.caption.weight(.bold))
            .foregroundStyle(IMusicPalette.accent)
          if summary.isEmpty {
            Text("开始听歌后，纯本地自动总结你的偏好")
              .font(.caption)
              .foregroundStyle(.secondary)
          } else {
            let hours = summary.totalListeningMinutes / 60.0
            let timeText = hours >= 1
              ? String(format: "%.1f 小时", hours)
              : String(format: "%.0f 分钟", max(1, summary.totalListeningMinutes))
            Text("累计有效收听 \(timeText) · 纯本地计算")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        Spacer()
        Button {
          Task { await player.startSmartRoaming() }
        } label: {
          Label("智能漫游", systemImage: "sparkles")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(IMusicPalette.accent)
            .foregroundStyle(.white)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
      }

      if !summary.isEmpty {
        HStack(spacing: 8) {
          if !summary.topArtists.isEmpty {
            let names = summary.topArtists.prefix(2).map(\.name).joined(separator: " · ")
            tasteTag(label: "偏爱歌手", value: names)
          }
          if !summary.topGenres.isEmpty {
            let genres = summary.topGenres.prefix(2).map(\.name).joined(separator: " · ")
            tasteTag(label: "风格", value: genres)
          }
        }

        if !summary.eraDistribution.isEmpty {
          Divider()
          HStack(spacing: 10) {
            ForEach(summary.eraDistribution.prefix(4), id: \.era) { item in
              VStack(alignment: .leading, spacing: 4) {
                HStack {
                  Text(item.era.rawValue)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                  Spacer()
                  Text("\(Int(round(item.ratio * 100)))%")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(IMusicPalette.accent)
                }
                GeometryReader { geo in
                  ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.16))
                    Capsule()
                      .fill(IMusicPalette.accent)
                      .frame(width: max(4, geo.size.width * item.ratio))
                  }
                }
                .frame(height: 5)
              }
            }
          }
        }
      }
    }
    .padding(15)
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

  private func tasteTag(label: String, value: String) -> some View {
    HStack(spacing: 4) {
      Text(label)
        .foregroundStyle(.secondary)
      Text(value)
        .foregroundStyle(IMusicPalette.accent)
        .lineLimit(1)
    }
    .font(.system(size: 11.5, weight: .semibold))
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .background(Color(.systemBackground).opacity(0.85))
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  private func quickRow(icon: String, colors: [Color], title: String, count: Int) -> some View {
    HStack(spacing: 12) {
      Image(systemName: icon)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 30, height: 30)
        .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

      Text(title)
        .font(.body.weight(.medium))
        .foregroundStyle(.primary)

      Spacer()

      Text("\(count)")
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

struct SongCollectionDetailView: View {
  let title: String
  let songs: [Song]
  let playlist: UserPlaylist?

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
          ContentUnavailableView("暂无歌曲", systemImage: "music.note", description: Text("去搜索喜欢的歌曲并添加进来吧"))
        } else {
          ForEach(liveSongs) { song in
            SongRowView(
              song: song,
              isPlayingCurrent: player.currentSong?.id == song.id,
              onPlay: {
                player.play(song: song, in: liveSongs)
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
              Text("累计有效收听")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text(String(format: "%.1f 分钟", tasteProfile.summary.totalListeningMinutes))
                .font(.title2.bold())
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
              Text("有效收听次数")
                .font(.caption)
                .foregroundStyle(.secondary)
              Text("\(tasteProfile.summary.totalTracksListened) 次")
                .font(.title2.bold())
                .foregroundStyle(IMusicPalette.accent)
            }
          }
          .padding(.vertical, 4)

          Button {
            dismiss()
            Task { await player.startSmartRoaming() }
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
