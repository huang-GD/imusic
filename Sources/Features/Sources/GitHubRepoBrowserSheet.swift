import SwiftUI

/// Sheet to scan any user-supplied GitHub repository (`owner/repo` or URL),
/// discover trackable LX Music `.js` sources (`*/latest.js`, root `.js`, Release `.js`),
/// and batch-import selected sources with automatic silent hot-updates enabled.
struct GitHubRepoBrowserSheet: View {
  @EnvironmentObject private var sourceManager: LXSourceManager
  @Environment(\.dismiss) private var dismiss

  @State private var repoInput = ""
  @State private var isScanning = false
  @State private var isImportingBatch = false
  @State private var scannedRepoSlug = ""
  @State private var discovered: [GitHubDiscoveredSource] = []
  @State private var selectedURLs: Set<String> = []
  @State private var errorMessage: String?

  private var importedURLSet: Set<String> {
    Set(sourceManager.scripts.compactMap(\.sourceURL))
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        List {
          Section {
            HStack(spacing: 8) {
              TextField("输入 owner/repo 或 GitHub 仓库链接", text: $repoInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.search)
                .onSubmit { scanCurrentRepo() }

              if !repoInput.isEmpty {
                Button {
                  repoInput = ""
                } label: {
                  Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
              }
            }

            Button {
              scanCurrentRepo()
            } label: {
              HStack {
                Spacer()
                if isScanning {
                  ProgressView()
                    .padding(.trailing, 6)
                  Text("正在扫描仓库...")
                } else {
                  Label("扫描仓库中的落雪音源", systemImage: "magnifyingglass")
                }
                Spacer()
              }
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(IMusicPalette.accent)
            }
            .disabled(isScanning || repoInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          } header: {
            Text("GitHub 音源仓库")
          } footer: {
            Text("自动识别子目录 latest.js、根目录 .js 及 Release 附件。导入后开启静默跟踪，并在更新前自动执行沙箱校验。")
          }

          if !sourceManager.subscribedRepos.isEmpty {
            Section("已订阅仓库（轻点快速扫描）") {
              ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                  ForEach(sourceManager.subscribedRepos, id: \.self) { slug in
                    Button {
                      repoInput = slug
                      scanCurrentRepo()
                    } label: {
                      HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch")
                          .font(.caption2)
                        Text(slug)
                          .font(.caption.weight(.medium))
                      }
                      .padding(.horizontal, 10)
                      .padding(.vertical, 6)
                      .background(IMusicPalette.accent.opacity(0.12))
                      .foregroundStyle(IMusicPalette.accent)
                      .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                      Button(role: .destructive) {
                        sourceManager.removeSubscribedRepo(slug)
                      } label: {
                        Label("移除该订阅记录", systemImage: "trash")
                      }
                    }
                  }
                }
                .padding(.vertical, 2)
              }
              .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
          }

          if let err = errorMessage {
            Section {
              HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                  .foregroundStyle(.orange)
                Text(err)
                  .font(.footnote)
                  .foregroundStyle(.secondary)
              }
            }
          }

          if !discovered.isEmpty {
            Section {
              ForEach(discovered) { item in
                let isSelected = selectedURLs.contains(item.rawURL)
                let alreadyImported = importedURLSet.contains(item.rawURL)
                Button {
                  if isSelected {
                    selectedURLs.remove(item.rawURL)
                  } else {
                    selectedURLs.insert(item.rawURL)
                  }
                } label: {
                  HStack(spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                      .font(.title3)
                      .foregroundStyle(isSelected ? IMusicPalette.accent : .secondary)

                    VStack(alignment: .leading, spacing: 3) {
                      HStack(spacing: 6) {
                        Text(item.displayName)
                          .font(.subheadline.weight(.semibold))
                          .foregroundStyle(.primary)
                          .lineLimit(1)

                        if item.isReleaseAsset {
                          Text("Release")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.purple.opacity(0.14))
                            .foregroundStyle(.purple)
                            .clipShape(Capsule())
                        }

                        if alreadyImported {
                          Text("已导入")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14))
                            .foregroundStyle(.green)
                            .clipShape(Capsule())
                        }
                      }

                      Text(item.pathLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    Spacer()
                  }
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
              }
            } header: {
              HStack {
                Text("发现 \(discovered.count) 个音源 · \(scannedRepoSlug)")
                Spacer()
                Button(selectedURLs.count == discovered.count ? "取消全选" : "全选") {
                  if selectedURLs.count == discovered.count {
                    selectedURLs.removeAll()
                  } else {
                    selectedURLs = Set(discovered.map(\.rawURL))
                  }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(IMusicPalette.accent)
              }
            }
          }
        }
        .listStyle(.insetGrouped)

        if !discovered.isEmpty {
          VStack(spacing: 0) {
            Divider()
            Button {
              importSelectedSources()
            } label: {
              HStack(spacing: 8) {
                if isImportingBatch {
                  ProgressView()
                    .tint(.white)
                }
                Text(isImportingBatch ? "正在导入并校验音源..." : "导入所选 (\(selectedURLs.count)) 并开启自动跟踪")
                  .font(.headline)
              }
              .frame(maxWidth: .infinity)
              .padding(.vertical, 13)
              .background(selectedURLs.isEmpty || isImportingBatch ? Color.secondary.opacity(0.35) : IMusicPalette.accent)
              .foregroundStyle(.white)
              .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .disabled(selectedURLs.isEmpty || isImportingBatch)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
          }
        }
      }
      .navigationTitle("订阅 GitHub 仓库")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") { dismiss() }
        }
      }
    }
  }

  private func scanCurrentRepo() {
    let query = repoInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }

    errorMessage = nil
    isScanning = true
    Task {
      defer { isScanning = false }
      do {
        let items = try await GitHubSourceDiscoveryService.discoverSources(
          inRepo: query,
          mirrorPrefix: sourceManager.githubMirrorPrefix
        )
        discovered = items
        scannedRepoSlug = items.first?.repoSlug ?? query
        let existing = importedURLSet
        let fresh = items.filter { !existing.contains($0.rawURL) }
        if !fresh.isEmpty {
          selectedURLs = Set(fresh.prefix(3).map(\.rawURL))
        } else {
          selectedURLs = Set(items.prefix(1).map(\.rawURL))
        }
      } catch {
        discovered = []
        selectedURLs = []
        errorMessage = error.localizedDescription
      }
    }
  }

  private func importSelectedSources() {
    let targets = discovered.filter { selectedURLs.contains($0.rawURL) }
    guard !targets.isEmpty else { return }

    errorMessage = nil
    isImportingBatch = true
    Task {
      defer { isImportingBatch = false }
      var successCount = 0
      var lastError: String?
      let hadActiveBefore = sourceManager.activeScriptID != nil

      for (idx, item) in targets.enumerated() {
        do {
          let shouldActivate = !hadActiveBefore && idx == 0
          try await sourceManager.importFromURL(
            item.rawURL,
            trackedRepo: item.repoSlug,
            activateImmediately: shouldActivate
          )
          successCount += 1
        } catch {
          lastError = "「\(item.displayName)」导入失败：\(error.localizedDescription)"
        }
      }

      if successCount > 0 {
        if !scannedRepoSlug.isEmpty {
          sourceManager.rememberSubscribedRepo(scannedRepoSlug)
        }
        sourceManager.showNotice("已导入并跟踪 \(successCount) 个 GitHub 音源")
        dismiss()
      } else if let err = lastError {
        errorMessage = err
      }
    }
  }
}
