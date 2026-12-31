import Foundation

struct LyricLine: Identifiable, Hashable, Sendable {
  let id: UUID
  let time: TimeInterval
  let text: String
  var translation: String?

  init(id: UUID = UUID(), time: TimeInterval, text: String, translation: String? = nil) {
    self.id = id
    self.time = time
    self.text = text
    self.translation = translation
  }
}
