import Foundation

struct UserPlaylist: Identifiable, Codable, Hashable, Sendable {
  let id: UUID
  var name: String
  let createdAt: Date
  var songs: [Song]

  init(id: UUID = UUID(), name: String, createdAt: Date = Date(), songs: [Song] = []) {
    self.id = id
    self.name = name
    self.createdAt = createdAt
    self.songs = songs
  }
}
