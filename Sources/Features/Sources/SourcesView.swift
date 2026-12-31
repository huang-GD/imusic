import SwiftUI
import UniformTypeIdentifiers

struct SourcesView: View {
  @EnvironmentObject private var sourceManager: LXSourceManager
  @EnvironmentObject private var player: AudioPlayerManager

  @State private var showURLImport = false
  @State private var showPasteImport = false
  @State private var showFileImporter = false
  @State private var importURLText = ""
  @State private var pasteScriptText = ""
  @State private var isImporting = false
  @State private var alertMessage: String?
  @State private var copiedLogsToast = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          activeSourceBanner

          // Import 3-Button Row
          HStack(spacing: 10) {
            importButton(icon: "link", title: "链接导入") {
              importURLText = ""
              showURLImport = true
            }
            importButton(icon: "doc.text", title: "本地文件") {
              showFileImporter = true
            }
            importButton(icon: "doc.on.clipboard", title: "粘贴脚本") {
              pasteScriptText = UIPasteboard.general.string ?? ""
              showPasteImport = true
            }
          }

          // Audio Enhancement Toggles
          VStack(alignment: .leading, spacing: 8) {
            Text("听歌增强体验")
              .font(.headline)

            VStack(spacing: 0) {
              Toggle(isOn: $player.lockScreenLyricsEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                  Text("锁屏 / 蓝牙车机实时歌词")
                    .font(.subheadline.weight(.semibold))
                  Text("同步当前歌词至系统媒体栏，车载屏与手表直接可见")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
              }
              .tint(IMusicPalette.accent)
              .padding(.horizontal, 14)
              .padding(.vertical, 10)

              Divider().padding(.leading, 14)

              Toggle(isOn: $player.audioFadeEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                  Text("切歌与暂停平滑淡入淡出")
                    .font(.subheadline.weight(.semibold))
                  Text("0.35 秒柔和音量过渡，彻底消除生硬断音")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
              }
              .tint(IMusicPalette.accent)
              .padding(.horizontal, 14)
              .padding(.vertical, 10)
            }
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
          }

          // Preferred Quality Selector
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("默认播放音质")
                .font(.headline)
              Spacer()
              Text("获取失败时自动降级")
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
              ForEach(AudioQuality.allCases) { q in
                let selected = sourceManager.preferredQuality == q
                Button {
                  sourceManager.preferredQuality = q
                } label: {
                  Text(q.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(selected ? Color(.systemBackground) : Color.clear)
                    .foregroundStyle(selected ? IMusicPalette.accent : .secondary)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
              }
            }
            .padding(4)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          }

          // Imported Sources List
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Text("已导入音源")
                .font(.headline)
              Spacer()
              Text("\(sourceManager.scripts.count) 个")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }

            if sourceManager.scripts.isEmpty {
              VStack(spacing: 8) {
                Image(systemName: "curlybraces.square")
                  .font(.system(size: 30))
                  .foregroundStyle(.secondary)
                Text("尚未导入落雪自定义音源")
                  .font(.subheadline.weight(.medium))
                Text("支持标准 LX Music v1 / v2 的 .js 脚本文件或订阅链接")
                  .font(.caption)
                  .foregroundStyle(.secondary)
                  .multilineTextAlignment(.center)
              }
              .frame(maxWidth: .infinity)
              .padding(.vertical, 24)
              .background(Color(.secondarySystemBackground))
              .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
            } else {
              ForEach(sourceManager.scripts) { script in
                let isSelected = sourceManager.activeScriptID == script.id
                VStack(alignment: .leading, spacing: 6) {
                  HStack {
                    Text(script.name)
                      .font(.subheadline.weight(.semibold))
                    Spacer()
                    if isSelected {
                      Text("使用中")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(IMusicPalette.accent)
                    } else {
                      Text("点击切换")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Button(role: .destructive) {
                      sourceManager.deleteScript(script)
                    } label: {
                      Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 6)
                    }
                    .buttonStyle(.plain)
                  }

                  Text("v\(script.version) · \(script.author)\(script.description.isEmpty ? "" : " · \(script.description)")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }
                .padding(13)
                .background(Color(.secondarySystemBackground))
                .overlay(
                  RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? IMusicPalette.accent : Color.clear, lineWidth: 1.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .onTapGesture {
                  Task { await sourceManager.activate(script) }
                }
              }
            }
          }

          // Sandbox Debug Console — Latest on TOP!
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("音源沙箱运行日志（最新在上）")
                .font(.headline)
              Spacer()
              Button(copiedLogsToast ? "已复制" : "复制") {
                UIPasteboard.general.string = sourceManager.exportLogsText()
                copiedLogsToast = true
                Task {
                  try? await Task.sleep(nanoseconds: 1_500_000_000)
                  copiedLogsToast = false
                }
              }
              .font(.caption.weight(.semibold))
              .foregroundStyle(IMusicPalette.accent)

              Button("清空") {
                sourceManager.clearLogs()
              }
              .font(.caption)
              .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 5) {
              if sourceManager.logs.isEmpty {
                Text("暂无日志，导入或播放歌曲后将在此实时输出沙箱状态。")
                  .font(.system(size: 11, design: .monospaced))
                  .foregroundStyle(.gray)
              } else {
                ForEach(Array(sourceManager.logs.suffix(30).reversed())) { entry in
                  Text("[\(entry.formattedTime)] [\(entry.level.rawValue)] \(entry.message)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(logColor(for: entry.level))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
              }
            }
            .padding(12)
            .background(Color(red: 0.07, green: 0.08, blue: 0.10))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
          }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 108)
      }
      .navigationTitle("音源")
      .overlay {
        if isImporting {
          ProgressView("正在导入并初始化音源...")
            .padding(20)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
      }
      .sheet(isPresented: $showURLImport) {
        urlImportSheet
      }
      .sheet(isPresented: $showPasteImport) {
        pasteImportSheet
      }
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

  private var activeSourceBanner: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("当前激活 · LX v2 沙箱")
          .font(.caption.weight(.bold))
          .foregroundStyle(IMusicPalette.accent)
        Spacer()
        HStack(spacing: 5) {
          Circle()
            .fill(statusColor)
            .frame(width: 8, height: 8)
          Text(sourceManager.status.summaryText)
            .font(.caption.weight(.semibold))
            .foregroundStyle(statusColor)
            .lineLimit(1)
        }
      }

      if let active = sourceManager.activeScript {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(active.name)
            .font(.title3.bold())
          Text("v\(active.version)")
            .font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button {
            Task { await sourceManager.activate(active) }
          } label: {
            Image(systemName: "arrow.clockwise")
              .font(.caption.weight(.semibold))
              .foregroundStyle(IMusicPalette.accent)
          }
        }

        if !sourceManager.status.supportedPlatforms.isEmpty {
          HStack(spacing: 6) {
            ForEach(sourceManager.status.supportedPlatforms, id: \.self) { p in
              Text(p.uppercased())
                .font(.system(size: 10, weight: .bold))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(IMusicPalette.accent.opacity(0.14))
                .foregroundStyle(IMusicPalette.accent)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
          }
        }
      } else {
        Text("尚未启用音源")
          .font(.title3.bold())
        Text("点击下方任一方式导入你的落雪 .js 音源脚本")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(15)
    .background(
      LinearGradient(
        colors: [IMusicPalette.accent.opacity(0.12), Color.orange.opacity(0.08)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )
    )
    .overlay(
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .strokeBorder(IMusicPalette.accent.opacity(0.24), lineWidth: 1)
    )
    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private var statusColor: Color {
    switch sourceManager.status {
    case .ready: return .green
    case .initializing: return .orange
    case .failed: return .red
    case .idle: return .secondary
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

  private func importButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(spacing: 6) {
        Image(systemName: icon)
          .font(.system(size: 19, weight: .semibold))
          .foregroundStyle(IMusicPalette.accent)
        Text(title)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.primary)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 12)
      .background(Color(.secondarySystemBackground))
      .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    .buttonStyle(.plain)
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
