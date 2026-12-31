import Foundation

enum LRCParser {
  /// Parse standard LRC text and optionally merge translated lyrics (`tlyric`).
  static func parse(lrc: String, translationLrc: String? = nil) -> [LyricLine] {
    var primary = parseRaw(lrc)
    guard !primary.isEmpty else { return [] }

    if let trans = translationLrc, !trans.isEmpty {
      let translated = parseRaw(trans)
      for idx in primary.indices {
        let t = primary[idx].time
        if let match = translated.first(where: { abs($0.time - t) <= 0.55 }) {
          primary[idx].translation = match.text
        }
      }
    }
    return primary
  }

  private static func parseRaw(_ raw: String) -> [LyricLine] {
    let pattern = #"\[(\d{1,2}):(\d{1,2})(?:[\.:](\d{1,3}))?\]"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

    var result: [LyricLine] = []
    let rawLines = raw.components(separatedBy: .newlines)

    for rawLine in rawLines {
      let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }

      let nsLine = trimmed as NSString
      let fullRange = NSRange(location: 0, length: nsLine.length)
      let matches = regex.matches(in: trimmed, range: fullRange)
      guard !matches.isEmpty else { continue }

      let text = regex.stringByReplacingMatches(in: trimmed, range: fullRange, withTemplate: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { continue }

      for match in matches {
        let minStr = nsLine.substring(with: match.range(at: 1))
        let secStr = nsLine.substring(with: match.range(at: 2))
        var frac: Double = 0
        if match.range(at: 3).location != NSNotFound {
          let fracStr = nsLine.substring(with: match.range(at: 3))
          if let val = Double(fracStr) {
            frac = fracStr.count == 3 ? val / 1000.0 : val / pow(10.0, Double(fracStr.count))
          }
        }
        let mins = Double(minStr) ?? 0
        let secs = Double(secStr) ?? 0
        let time = mins * 60.0 + secs + frac
        result.append(LyricLine(time: time, text: text))
      }
    }

    return result.sorted { $0.time < $1.time }
  }
}
