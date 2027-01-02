import SwiftUI

@main
struct iMusicApp: App {
  private let searchService: MusicSearchService
  @StateObject private var sourceManager: LXSourceManager
  @StateObject private var libraryStore: LibraryStore
  @StateObject private var downloadManager: DownloadManager
  @StateObject private var tasteProfile: TasteProfileStore
  @StateObject private var playerManager: AudioPlayerManager
  @StateObject private var updateChecker: AppUpdateChecker

  init() {
    let search = MusicSearchService()
    let sources = LXSourceManager()
    let library = LibraryStore()
    let downloads = DownloadManager()
    let taste = TasteProfileStore()
    let player = AudioPlayerManager(
      sourceManager: sources,
      searchService: search,
      libraryStore: library,
      downloadManager: downloads,
      tasteProfile: taste
    )
    let updater = AppUpdateChecker()

    self.searchService = search
    _sourceManager = StateObject(wrappedValue: sources)
    _libraryStore = StateObject(wrappedValue: library)
    _downloadManager = StateObject(wrappedValue: downloads)
    _tasteProfile = StateObject(wrappedValue: taste)
    _playerManager = StateObject(wrappedValue: player)
    _updateChecker = StateObject(wrappedValue: updater)
  }

  var body: some Scene {
    WindowGroup {
      RootTabView(searchService: searchService)
        .environmentObject(sourceManager)
        .environmentObject(libraryStore)
        .environmentObject(downloadManager)
        .environmentObject(tasteProfile)
        .environmentObject(playerManager)
        .environmentObject(updateChecker)
        .task {
          async let appUpdate: Void = updateChecker.checkSilently()
          async let sourceUpdates: Int = sourceManager.checkAllSourceUpdates(force: false)
          _ = await (appUpdate, sourceUpdates)
        }
    }
  }
}
