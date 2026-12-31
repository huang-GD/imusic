import Photos
import SwiftUI
import UIKit

/// Generates and saves an Apple Music style frosted lyric poster card to Photos.
struct LyricPosterSheet: View {
  let song: Song
  let lyrics: [LyricLine]
  let initialIndex: Int

  @Environment(\.dismiss) private var dismiss
  @State private var selectedIndices: Set<Int> = []
  @State private var coverUIImage: UIImage?
  @State private var saveMessage: String?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 18) {
          posterPreviewCard
            .padding(.horizontal, 18)
            .padding(.top, 8)

          HStack(spacing: 12) {
            Button {
              savePosterToPhotos()
            } label: {
              Label("保存到系统相册", systemImage: "square.and.arrow.down")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(IMusicPalette.accent)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
          }
          .padding(.horizontal, 18)

          if !lyrics.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              HStack {
                Text("选择展示歌词（1 ~ 4 句）")
                  .font(.headline)
                Spacer()
                Text("已选 \(selectedIndices.count)/4")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }

              LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(Array(lyrics.enumerated()), id: \.element.id) { idx, line in
                  let isSelected = selectedIndices.contains(idx)
                  HStack {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                      .foregroundStyle(isSelected ? IMusicPalette.accent : .secondary)
                    Text(line.text)
                      .font(.subheadline)
                      .foregroundStyle(isSelected ? .primary : .secondary)
                      .lineLimit(2)
                    Spacer()
                  }
                  .padding(.vertical, 7)
                  .padding(.horizontal, 10)
                  .background(isSelected ? IMusicPalette.accent.opacity(0.10) : Color(.secondarySystemBackground))
                  .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                  .onTapGesture {
                    toggleLine(idx)
                  }
                }
              }
            }
            .padding(.horizontal, 18)
          }
        }
        .padding(.bottom, 28)
      }
      .navigationTitle("生成歌词海报")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") { dismiss() }
        }
      }
      .task {
        initDefaultSelection()
        if let str = song.coverURL {
          coverUIImage = await ArtworkImageCache.shared.loadImage(from: str, targetPixelSize: 400)
        }
      }
      .alert("提示", isPresented: Binding(get: { saveMessage != nil }, set: { if !$0 { saveMessage = nil } })) {
        Button("确定", role: .cancel) {}
      } message: {
        Text(saveMessage ?? "")
      }
    }
  }

  private var chosenLines: [String] {
    let sorted = selectedIndices.sorted().compactMap { idx -> String? in
      guard lyrics.indices.contains(idx) else { return nil }
      return lyrics[idx].text
    }
    if !sorted.isEmpty { return sorted }
    return ["「\(song.name)」", "正在 iMusic 聆听好音乐"]
  }

  private var posterPreviewCard: some View {
    PosterCardRenderView(song: song, lines: chosenLines, coverImage: coverUIImage)
  }

  private func initDefaultSelection() {
    guard !lyrics.isEmpty else { return }
    let start = max(0, min(initialIndex, lyrics.count - 1))
    let end = min(lyrics.count - 1, start + 1)
    selectedIndices = Set(start...end)
  }

  private func toggleLine(_ idx: Int) {
    if selectedIndices.contains(idx) {
      if selectedIndices.count > 1 {
        selectedIndices.remove(idx)
      }
    } else if selectedIndices.count < 4 {
      selectedIndices.insert(idx)
    }
  }

  @MainActor
  private func savePosterToPhotos() {
    let renderView = PosterCardRenderView(song: song, lines: chosenLines, coverImage: coverUIImage)
      .frame(width: 360)
    let renderer = ImageRenderer(content: renderView)
    renderer.scale = 3.0
    guard let uiImage = renderer.uiImage else {
      saveMessage = "海报渲染失败，请重试"
      return
    }

    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      Task { @MainActor in
        guard status == .authorized || status == .limited else {
          saveMessage = "请在系统设置中允许 iMusic 添加照片到相册"
          return
        }
        PHPhotoLibrary.shared().performChanges({
          PHAssetChangeRequest.creationRequestForAsset(from: uiImage)
        }) { success, error in
          Task { @MainActor in
            if success {
              saveMessage = "歌词海报已高清保存到系统相册！"
            } else {
              saveMessage = "保存失败：\(error?.localizedDescription ?? "未知错误")"
            }
          }
        }
      }
    }
  }
}

private struct PosterCardRenderView: View {
  let song: Song
  let lines: [String]
  let coverImage: UIImage?

  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack(spacing: 12) {
        Group {
          if let img = coverImage {
            Image(uiImage: img).resizable().scaledToFill()
          } else {
            ZStack {
              IMusicPalette.gradient(for: song.name)
              Text(String(song.name.prefix(1)))
                .font(.title2.bold())
                .foregroundStyle(.white)
            }
          }
        }
        .frame(width: 54, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

        VStack(alignment: .leading, spacing: 3) {
          Text(song.name)
            .font(.headline.bold())
            .foregroundStyle(.white)
            .lineLimit(1)
          Text(song.albumName.isEmpty ? song.artist : "\(song.artist) · \(song.albumName)")
            .font(.caption)
            .foregroundStyle(.white.opacity(0.75))
            .lineLimit(1)
        }
        Spacer()
      }

      VStack(alignment: .leading, spacing: 10) {
        Text("“")
          .font(.system(size: 38, weight: .black, design: .serif))
          .foregroundStyle(.white.opacity(0.35))
          .padding(.bottom, -14)

        ForEach(lines, id: \.self) { line in
          Text(line)
            .font(.system(size: 22, weight: .bold))
            .foregroundStyle(.white)
            .lineSpacing(5)
        }
      }
      .padding(.vertical, 6)

      Divider()
        .background(Color.white.opacity(0.22))

      HStack {
        Label("iMusic · 落雪晶韵", systemImage: "snowflake")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.white.opacity(0.8))
        Spacer()
        Text(song.platform.displayName)
          .font(.caption2.weight(.bold))
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(Color.white.opacity(0.16))
          .foregroundStyle(.white.opacity(0.9))
          .clipShape(Capsule())
      }
    }
    .padding(24)
    .background(IMusicPalette.ambientBackground(for: song.name))
    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    .shadow(color: .black.opacity(0.3), radius: 18, y: 10)
  }
}
