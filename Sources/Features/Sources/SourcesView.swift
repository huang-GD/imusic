import SwiftUI
import UniformTypeIdentifiers

/// Redesigned Apple iOS Settings-style Sources, Audio Preferences, Update & Diagnostics hub.
struct SourcesView: View {
  @EnvironmentObject private var sourceManager: LXSourceManager
  @EnvironmentObject private var player: AudioPlayerManager
  @EnvironmentObject private var updateChecker: AppUpdateChecker

  @State private var showURLImport = false
  @State private var showPasteImport = false
  @State private var showFileImporter = false
  @State private var showUpdateSheet = false
  @State private var importURLText = ""
  @State private var pasteScriptText = ""
  @State private var isImporting = false
  @State private var alertMessage: String?

  var body: some View {
    NavigationStack {
      List {
        // Section 1: Clean Active Source Hero Card
        Section {
          activeSourceHeroCard
            .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
        }

        // Section 2: Audio Quality & Experience (Apple Settings colorful icon rows)
        Section("音质与听歌体验") {
          HStack(spacing: 12) {
            settingsIcon("waveform", colors: [IMusicPalette.accent, .pink])
            VStack(alignment: .leading, spacing: 2) {
              Text("默认播放音质")
                .font(.body)
              Text("高音质失败时自动向下兼容")
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $sourceManager.preferredQuality) {
              ForEach(AudioQuality.allCases) { q in
                Text(q.displayName).tag(q)
              }
            }
            .labelsHidden()
            .tint(IMusicPalette.accent)
          }

          HStack(spacing: 12) {
            settingsIcon("car.fill", colors: [.blue, .cyan])
            Toggle(isOn: $player.lockScreenLyricsEnabled) {
              VStack(alignment: .leading, spacing: 2) {
                Text("锁屏 / 车载实时歌词")
                Text("蓝牙车机与手表直接显示滚动歌词")
                  .font(.caption2)
                  .foregroundStyle(.secondary)
              }
            }
            .tint(IMusicPalette.accent)
          }

          HStack(spacing: 12) {
            settingsIcon("wind", colors: [.teal, .mint])
            Toggle(isOn: $player.audioFadeEnabled) {
              VStack(alignment: .leading, spacing: 2) {
                Text("切歌与暂停平滑淡入淡出")
                Text("0.35 秒柔和过渡，消除生硬断音")
                  .font(.caption2)
                  .foregroundStyle(.secondary)
              }
            }
            .tint(IMusicPalette.accent)
          }
        }

        // Section 3: Updates & Sandbox Diagnostics
        Section("更新与诊断") {
          Button {
            Task {
              await updateChecker.checkForUpdates(userInitiated: true)
              showUpdateSheet = true
            }
          } label: {
            HStack(spacing: 12) {
              settingsIcon("arrow.down.app.fill", colors: [.green, Color(red: 0.02, green: 0.65, blue: 0.45)])
              VStack(alignment: .leading, spacing: 2) {
                Text("检查新版本")
                  .foregroundStyle(.primary)
                Text(updateChecker.hasUpdate ? "发现新版本，点击一键更新" : "自动同步 GitHub 订阅源")
                  .font(.caption2)
                  .foregroundStyle(updateChecker.hasUpdate ? IMusicPalette.accent : .secondary)
              }
              Spacer()
              if updateChecker.isChecking {
                ProgressView().scaleEffect(0.8)
              } else {
                HStack(spacing: 6) {
                  if updateChecker.hasUpdate {
                    Circle().fill(IMusicPalette.accent).frame(width: 8, height: 8)
                  }
                  Text("v\(updateChecker.currentVersion)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                  Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                }
              }
            }
          }

          NavigationLink {
            SandboxLogsView()
          } label: {
            HStack(spacing: 12) {
              settingsIcon("terminal.fill", colors: [Color(red: 0.22, green: 0.24, blue: 0.30), Color(red: 0.12, green: 0.13, blue: 0.18)])
              VStack(alignment: .leading, spacing: 2) {
                Text("音源沙箱运行日志")
                Text(latestLogSummary)
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
              Spacer()
              Text("\(sourceManager.logs.count) 条")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }

          NavigationLink {
            AboutIMusicView()
          } label: {
            HStack(spacing: 12) {
              settingsIcon("snowflake", colors: [.cyan, .blue])
              VStack(alignment: .leading, spacing: 2) {
                Text("关于 iMusic")
                Text("本地数据可在系统「文件」App 中备份")
                  .font(.caption2)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }
      }
      .listStyle(.insetGrouped)
      .contentMargins(.bottom, 96, for: .scrollContent)
      .navigationTitle("设置")
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button {
              importURLText = ""
              showURLImport = true
            } label: {
              Label("从 URL 链接导入", systemImage: "link")
            }
            Button {
              showFileImporter = true
            } label: {
              Label("从本地 .js 文件导入", systemImage: "doc.text")
            }
            Button {
              pasteScriptText = UIPasteboard.general.string ?? ""
              showPasteImport = true
            } label: {
              Label("粘贴脚本代码导入", systemImage: "doc.on.clipboard")
            }
          } label: {
            Image(systemName: "plus.circle.fill")
              .font(.title3)
              .foregroundStyle(IMusicPalette.accent)
          }
        }
      }
      .overlay {
        if isImporting {
          ProgressView("正在导入并校验音源...")
            .padding(20)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
      }
      .sheet(isPresented: $showURLImport) { urlImportSheet }
      .sheet(isPresented: $showPasteImport) { pasteImportSheet }
      .sheet(isPresented: $showUpdateSheet) { AppUpdateSheet() }
      .fileImporter(
        isPresented: $showFileImporter,
        allowedContentTypes: [UTType.javaScript, UTType.plainText, UTType.sourceCode],
        allowsMultipleSelection: false
      ) { result in
        switch result {
        case .success(let urls):
          guard let url = urls.first else { return }
          runImport { try await sourceManager.importFromFileURL(url) }
        case .failure(let error):
          alertMessage = "文件选择失败：\(error.localizedDescription)"
        }
      }
      .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
        Button("确定", role: .cancel) {}
      } message: {
        Text(alertMessage ?? "")
      }
    }
  }

  private var activeSourceHeroCard: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let active = sourceManager.activeScript {
        HStack(spacing: 12) {
          ZStack {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
              .fill(LinearGradient(colors: [.cyan, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
              .frame(width: 48, height: 48)
            Image(systemName: "snowflake")
              .font(.system(size: 22, weight: .semibold))
              .foregroundStyle(.white)
          }

          VStack(alignment: .leading, spacing: 3) {
            HStack {
              Text(active.name)
                .font(.headline)
                .lineLimit(1)
              Spacer()
              HStack(spacing: 4) {
                Circle().fill(statusColor).frame(width: 7, height: 7)
                Text(shortStatusLabel)
                  .font(.caption2.weight(.bold))
                  .foregroundStyle(statusColor)
              }
              .padding(.horizontal, 8)
              .padding(.vertical, 3)
              .background(statusColor.opacity(0.12))
              .clipShape(Capsule())
            }

            Text("v\(active.version) · \(active.author)")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }

        Divider()

        HStack(spacing: 6) {
          if sourceManager.status.supportedPlatforms.isEmpty {
            Text(sourceManager.status.summaryText)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          } else {
            ForEach(sourceManager.status.supportedPlatforms, id: \.self) { code in
              platformBadge(code)
            }
          }
          Spacer()
          NavigationLink {
            SourceLibraryManageView(
              onImportURL: { importURLText = ""; showURLImport = true },
              onImportFile: { showFileImporter = true },
              onImportPaste: { pasteScriptText = UIPasteboard.general.string ?? ""; showPasteImport = true }
            )
          } label: {
            Text("管理 (\(sourceManager.scripts.count))")
              .font(.caption.weight(.semibold))
              .foregroundStyle(IMusicPalette.accent)
          }
          .fixedSize()
        }
      } else {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 12) {
            ZStack {
              RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.secondary.opacity(0.16))
                .frame(width: 48, height: 48)
              Image(systemName: "snowflake")
                .font(.title2)
                .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 3) {
              Text("尚未配置落雪音源")
                .font(.headline)
              Text("导入标准 LX Music .js 脚本即可解锁全平台无损播放")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }

          Menu {
            Button("从 URL 链接导入") { importURLText = ""; showURLImport = true }
            Button("从本地 .js 文件导入") { showFileImporter = true }
            Button("粘贴脚本代码") { pasteScriptText = UIPasteboard.general.string ?? ""; showPasteImport = true }
          } label: {
            Label("导入落雪自定义音源", systemImage: "plus.circle.fill")
              .font(.subheadline.weight(.bold))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 10)
              .background(IMusicPalette.accent)
              .foregroundStyle(.white)
              .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
          }
        }
      }
    }
  }

  private var statusColor: Color {
    switch sourceManager.status {
    case .ready: return .green
    case .initializing: return .orange
    case .failed: return .red
    case .idle: return .secondary
    }
  }

  private var shortStatusLabel: String {
    switch sourceManager.status {
    case .ready: return "已就绪"
    case .initializing: return "加载中"
    case .failed: return "异常"
    case .idle: return "未启动"
    }
  }

  private var latestLogSummary: String {
    guard let latest = sourceManager.logs.last else {
      return "最新时间置顶 · 暂无运行记录"
    }
    return "[\(latest.formattedTime)] \(latest.message)"
  }

  private func platformBadge(_ code: String) -> some View {
    let (label, color): (String, Color) = {
      switch code.lowercased() {
      case "wy": return ("网易云", .red)
      case "tx": return ("QQ", .green)
      case "kw": return ("酷我", .blue)
      case "kg": return ("酷狗", .orange)
      default: return (code.uppercased(), .purple)
      }
    }()
    return Text(label)
      .font(.system(size: 10.5, weight: .bold))
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .background(color.opacity(0.13))
      .foregroundStyle(color)
      .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
  }

  private func settingsIcon(_ systemName: String, colors: [Color]) -> some View {
    Image(systemName: systemName)
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: 29, height: 29)
      .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
      .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
  }

  private var urlImportSheet: some View {
    NavigationStack {
      Form {
        Section {
          TextField("https://.../lx-source.js", text: $importURLText)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
        } header: {
          Text("输入落雪音源 .js 下载链接")
        } footer: {
          Text("导入后将在本地 JavaScriptCore 沙箱中自动初始化并校验支持平台。")
        }

        Section {
          Button("下载并启用音源") {
            let urlStr = importURLText
            showURLImport = false
            runImport { try await sourceManager.importFromURL(urlStr) }
          }
          .frame(maxWidth: .infinity, alignment: .center)
          .foregroundStyle(IMusicPalette.accent)
          .disabled(importURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .navigationTitle("链接导入音源")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { showURLImport = false }
        }
      }
    }
    .presentationDetents([.medium])
  }

  private var pasteImportSheet: some View {
    NavigationStack {
      VStack(spacing: 12) {
        Text("粘贴完整的落雪自定义音源 JavaScript 代码：")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)

        TextEditor(text: $pasteScriptText)
          .font(.system(size: 12, design: .monospaced))
          .padding(8)
          .background(Color(.secondarySystemBackground))
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

        Button {
          let code = pasteScriptText
          showPasteImport = false
          runImport { try await sourceManager.importFromRawScript(code) }
        } label: {
          Text("导入并校验音源")
            .font(.headline)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(IMusicPalette.accent)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .disabled(pasteScriptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      .padding(16)
      .navigationTitle("粘贴脚本代码")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { showPasteImport = false }
        }
      }
    }
  }

  private func runImport(_ work: @escaping () async throws -> Void) {
    isImporting = true
    Task {
      defer { isImporting = false }
      do {
        try await work()
      } catch {
        alertMessage = error.localizedDescription
      }
    }
  }
}

/// Secondary screen: Manage multiple imported LX scripts cleanly.
private struct SourceLibraryManageView: View {
  let onImportURL: () -> Void
  let onImportFile: () -> Void
  let onImportPaste: () -> Void

  @EnvironmentObject private var sourceManager: LXSourceManager

  var body: some View {
    List {
      if sourceManager.scripts.isEmpty {
        ContentUnavailableView("暂无已导入音源", systemImage: "snowflake")
      } else {
        Section("点击音源立即切换（左滑删除）") {
          ForEach(sourceManager.scripts) { script in
            let isSelected = sourceManager.activeScriptID == script.id
            HStack(spacing: 12) {
              Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isSelected ? IMusicPalette.accent : .secondary)

              VStack(alignment: .leading, spacing: 3) {
                Text(script.name)
                  .font(.body.weight(.semibold))
                Text("v\(script.version) · \(script.author)\(script.description.isEmpty ? "" : " · \(script.description)")")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .lineLimit(2)
              }

              Spacer()

              if isSelected {
                Button {
                  Task { await sourceManager.activate(script) }
                } label: {
                  Image(systemName: "arrow.clockwise")
                    .font(.subheadline)
                    .foregroundStyle(IMusicPalette.accent)
                }
                .buttonStyle(.plain)
              }
            }
            .contentShape(Rectangle())
            .onTapGesture {
              Task { await sourceManager.activate(script) }
            }
            .swipeActions(edge: .trailing) {
              Button(role: .destructive) {
                sourceManager.deleteScript(script)
              } label: {
                Label("删除", systemImage: "trash")
              }
            }
          }
        }
      }
    }
    .navigationTitle("音源管理")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("URL 链接导入", action: onImportURL)
          Button("本地文件导入", action: onImportFile)
          Button("粘贴脚本代码", action: onImportPaste)
        } label: {
          Image(systemName: "plus")
        }
      }
    }
  }
}

/// Secondary screen: Fullscreen diagnostic sandbox log viewer (Latest on TOP).
private struct SandboxLogsView: View {
  @EnvironmentObject private var sourceManager: LXSourceManager
  @State private var copied = false

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 6) {
        if sourceManager.logs.isEmpty {
          ContentUnavailableView("暂无沙箱日志", systemImage: "terminal", description: Text("导入音源或播放歌曲后会实时记录在这里"))
            .padding(.top, 48)
        } else {
          ForEach(Array(sourceManager.logs.reversed())) { entry in
            Text("[\(entry.formattedTime)] [\(entry.level.rawValue)] \(entry.message)")
              .font(.system(size: 11.5, design: .monospaced))
              .foregroundStyle(logColor(for: entry.level))
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 12)
              .padding(.vertical, 6)
              .background(Color(red: 0.08, green: 0.09, blue: 0.12))
              .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          }
        }
      }
      .padding(14)
      .padding(.bottom, 86)
    }
    .navigationTitle("沙箱运行日志")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        Button(copied ? "已复制" : "复制") {
          UIPasteboard.general.string = sourceManager.exportLogsText()
          copied = true
          Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
          }
        }
        Button("清空", role: .destructive) {
          sourceManager.clearLogs()
        }
      }
    }
  }

  private func logColor(for level: LXLogEntry.Level) -> Color {
    switch level {
    case .success: return Color(red: 0.20, green: 0.83, blue: 0.60)
    case .info: return Color(red: 0.38, green: 0.65, blue: 0.98)
    case .warn: return Color(red: 0.98, green: 0.75, blue: 0.14)
    case .error: return Color(red: 0.97, green: 0.44, blue: 0.44)
    }
  }
}

/// In-app Update Sheet with one-tap SideStore / Direct IPA / Copy Feed URL actions.
private struct AppUpdateSheet: View {
  @EnvironmentObject private var updateChecker: AppUpdateChecker
  @Environment(\.dismiss) private var dismiss
  @State private var copiedFeed = false

  var body: some View {
    NavigationStack {
      VStack(alignment: .leading, spacing: 16) {
        HStack(spacing: 12) {
          ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
              .fill(LinearGradient(colors: [.cyan, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
              .frame(width: 56, height: 56)
            Image(systemName: "snowflake")
              .font(.title)
              .foregroundStyle(.white)
          }
          VStack(alignment: .leading, spacing: 3) {
            Text(updateChecker.hasUpdate ? "发现新版本" : "版本检查")
              .font(.caption.weight(.bold))
              .foregroundStyle(updateChecker.hasUpdate ? IMusicPalette.accent : .green)
            Text(updateChecker.hasUpdate ? "iMusic v\(updateChecker.latestRelease?.version ?? "")" : "当前已是最新 v\(updateChecker.currentVersion)")
              .font(.title3.bold())
          }
          Spacer()
        }

        if let info = updateChecker.latestRelease {
          VStack(alignment: .leading, spacing: 6) {
            Text("版本说明（v\(info.version)）")
              .font(.caption.weight(.bold))
              .foregroundStyle(.secondary)
            Text(info.description)
              .font(.subheadline)
              .lineSpacing(4)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(14)
          .background(Color(.secondarySystemBackground))
          .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if let msg = updateChecker.statusMessage {
          Text(msg)
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }

        VStack(spacing: 10) {
          Button {
            updateChecker.openInSideStore()
          } label: {
            Label("在 SideStore 中一键更新", systemImage: "arrow.triangle.2.circlepath.circle.fill")
              .font(.headline)
              .frame(maxWidth: .infinity)
              .padding(.vertical, 12)
              .background(IMusicPalette.accent)
              .foregroundStyle(.white)
              .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
          }

          Button {
            updateChecker.openDownloadURL()
          } label: {
            Label("浏览器下载新版 .ipa（轻松签/全能签）", systemImage: "safari.fill")
              .font(.subheadline.weight(.semibold))
              .frame(maxWidth: .infinity)
              .padding(.vertical, 11)
              .background(Color(.secondarySystemBackground))
              .foregroundStyle(.primary)
              .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
          }

          Button {
            updateChecker.copySourceFeedURL()
            copiedFeed = true
          } label: {
            Label(copiedFeed ? "已复制软件源订阅地址" : "复制软件源地址 (apps.json)", systemImage: copiedFeed ? "checkmark" : "doc.on.doc")
              .font(.subheadline.weight(.medium))
              .foregroundStyle(.secondary)
              .padding(.top, 4)
          }
        }

        Spacer()
      }
      .padding(20)
      .navigationTitle("软件更新")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("关闭") { dismiss() }
        }
      }
    }
    .presentationDetents([.medium])
  }
}

private struct AboutIMusicView: View {
  @EnvironmentObject private var updateChecker: AppUpdateChecker
  @State private var copiedRepo = false

  var body: some View {
    List {
      Section {
        VStack(spacing: 10) {
          ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
              .fill(LinearGradient(colors: [Color(red: 0.30, green: 0.72, blue: 0.98), Color(red: 0.48, green: 0.85, blue: 0.96)], startPoint: .topLeading, endPoint: .bottomTrailing))
              .frame(width: 72, height: 72)
            Image(systemName: "snowflake")
              .font(.system(size: 34, weight: .medium))
              .foregroundStyle(.white)
          }
          Text("iMusic")
            .font(.title2.bold())
          Text("v\(updateChecker.currentVersion) · 落雪晶韵原生播放器")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
      }

      Section("数据备份提示") {
        Text("你的落雪音源、收藏歌单、30 天听歌画像和离线音频均保存在系统「文件」App → 我的 iPhone → iMusic 目录中，换签重装前可随时完整备份。")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }

      Section("软件源与仓库") {
        Button {
          updateChecker.copySourceFeedURL()
          copiedRepo = true
        } label: {
          HStack {
            Text(copiedRepo ? "已复制软件源地址" : "复制 SideStore / 轻松签软件源")
            Spacer()
            Image(systemName: copiedRepo ? "checkmark" : "doc.on.doc")
              .foregroundStyle(IMusicPalette.accent)
          }
        }
      }
    }
    .navigationTitle("关于 iMusic")
    .navigationBarTitleDisplayMode(.inline)
  }
}
