import Foundation

@MainActor
final class LibraryStore: ObservableObject {
  @Published private(set) var favorites: [Song] = []
  @Published private(set) var playlists: [UserPlaylist] = []
  @Published private(set) var recentHistory: [Song] = []
  @Published private(set) var searchHistory: [String] = []

  private struct Snapshot: Codable {
    var favorites: [Song]
    var playlists: [UserPlaylist]
    var recentHistory: [Song]
    var searchHistory: [String]
  }

  private let storeURL: URL

  init(directory: URL? = nil) {
    let baseDir = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    self.storeURL = baseDir.appendingPathComponent("library_store.json")
    load()
  }

  var favoriteIDs: Set<String> {
    Set(favorites.map(\.id))
  }

  func isFavorite(_ song: Song) -> Bool {
    favorites.contains(where: { $0.id == song.id })
  }

  @discardableResult
  func toggleFavorite(_ song: Song) -> Bool {
    if let idx = favorites.firstIndex(where: { $0.id == song.id }) {
      favorites.remove(at: idx)
      save()
      return false
    } else {
      favorites.insert(song, at: 0)
      save()
      return true
    }
  }

  func createPlaylist(name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    playlists.insert(UserPlaylist(name: trimmed), at: 0)
    save()
  }

  func importPlaylist(name: String, songs: [Song]) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let finalName = trimmed.isEmpty ? "导入歌单" : trimmed
    playlists.insert(UserPlaylist(name: finalName, songs: songs), at: 0)
    save()
  }

  func renamePlaylist(_ playlist: UserPlaylist, to newName: String) {
    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, let idx = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
    playlists[idx].name = trimmed
    save()
  }

  func deletePlaylist(_ playlist: UserPlaylist) {
    playlists.removeAll(where: { $0.id == playlist.id })
    save()
  }

  func addSong(_ song: Song, to playlist: UserPlaylist) {
    guard let idx = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
    if !playlists[idx].songs.contains(where: { $0.id == song.id }) {
      playlists[idx].songs.insert(song, at: 0)
      save()
    }
  }

  func removeSong(_ song: Song, from playlist: UserPlaylist) {
    guard let idx = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
    playlists[idx].songs.removeAll(where: { $0.id == song.id })
    save()
  }

  func recordPlayed(_ song: Song) {
    recentHistory.removeAll(where: { $0.id == song.id })
    recentHistory.insert(song, at: 0)
    if recentHistory.count > 100 {
      recentHistory.removeLast(recentHistory.count - 100)
    }
    save()
  }

  func addSearchQuery(_ query: String) {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    searchHistory.removeAll(where: { $0 == trimmed })
    searchHistory.insert(trimmed, at: 0)
    if searchHistory.count > 12 {
      searchHistory.removeLast(searchHistory.count - 12)
    }
    save()
  }

  func clearSearchHistory() {
    searchHistory.removeAll()
    save()
  }

  private func load() {
    guard let data = try? Data(contentsOf: storeURL),
          let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else {
      return
    }
    self.favorites = snap.favorites
    self.playlists = snap.playlists
    self.recentHistory = snap.recentHistory
    self.searchHistory = snap.searchHistory
  }

  private func save() {
    let snap = Snapshot(
      favorites: favorites,
      playlists: playlists,
      recentHistory: recentHistory,
      searchHistory: searchHistory
    )
    guard let data = try? JSONEncoder().encode(snap) else { return }
    try? data.write(to: storeURL, options: .atomic)
  }
}
