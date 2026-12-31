import Foundation
import UIKit

struct RemoteReleaseInfo: Sendable {
  let version: String
  let description: String
  let downloadURL: String
  let sizeBytes: Int64
}

@MainActor
final class AppUpdateChecker: ObservableObject {
  static let sourceFeedURL = "https://raw.githubusercontent.com/huang-GD/imusic/main/apps.json"
  static let releasesPageURL = "https://github.com/huang-GD/imusic/releases"

  @Published private(set) var isChecking = false
  @Published private(set) var latestRelease: RemoteReleaseInfo?
  @Published private(set) var hasUpdate = false
  @Published private(set) var statusMessage: String?

  var currentVersion: String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.2.0"
  }

  func checkSilently() async {
    await checkForUpdates(userInitiated: false)
  }

  func checkForUpdates(userInitiated: Bool) async {
    guard !isChecking else { return }
    isChecking = true
    if userInitiated { statusMessage = nil }
    defer { isChecking = false }

    guard let url = URL(string: Self.sourceFeedURL) else { return }
    var req = URLRequest(url: url)
    req.cachePolicy = .reloadIgnoringLocalCacheData
    req.timeoutInterval = 12

    do {
      let (data, response) = try await URLSession.shared.data(for: req)
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        if userInitiated { statusMessage = "检查更新失败（HTTP \(http.statusCode)）" }
        return
      }
      guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let apps = root["apps"] as? [[String: Any]],
            let app = apps.first else {
        if userInitiated { statusMessage = "更新源格式异常" }
        return
      }

      let remoteVer = (app["version"] as? String) ?? ""
      let desc = (app["versionDescription"] as? String) ?? "包含体验优化与功能更新"
      let dlURL = (app["downloadURL"] as? String) ?? Self.releasesPageURL
      let size = (app["size"] as? Int64) ?? Int64((app["size"] as? Int) ?? 0)

      let info = RemoteReleaseInfo(
        version: remoteVer,
        description: desc,
        downloadURL: dlURL,
        sizeBytes: size
      )
      self.latestRelease = info

      if Self.isNewer(remote: remoteVer, than: currentVersion) {
        self.hasUpdate = true
        if userInitiated { statusMessage = "发现新版本 v\(remoteVer)" }
      } else {
        self.hasUpdate = false
        if userInitiated { statusMessage = "当前已是最新版本 v\(currentVersion)" }
      }
    } catch {
      if userInitiated {
        statusMessage = "网络连接失败：\(error.localizedDescription)"
      }
    }
  }

  func openInSideStore() {
    let encoded = Self.sourceFeedURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? Self.sourceFeedURL
    if let sideStoreURL = URL(string: "sidestore://source?url=\(encoded)"),
       UIApplication.shared.canOpenURL(sideStoreURL) {
      UIApplication.shared.open(sideStoreURL)
    } else if let direct = URL(string: "sidestore://") {
      UIApplication.shared.open(direct)
    }
  }

  func openDownloadURL() {
    let target = latestRelease?.downloadURL ?? Self.releasesPageURL
    if let url = URL(string: target) {
      UIApplication.shared.open(url)
    }
  }

  func copySourceFeedURL() {
    UIPasteboard.general.string = Self.sourceFeedURL
  }

  static func isNewer(remote: String, than current: String) -> Bool {
    let rParts = remote.split(separator: ".").compactMap { Int($0) }
    let cParts = current.split(separator: ".").compactMap { Int($0) }
    let count = max(rParts.count, cParts.count)
    for i in 0..<count {
      let r = i < rParts.count ? rParts[i] : 0
      let c = i < cParts.count ? cParts[i] : 0
      if r != c { return r > c }
    }
    return false
  }
}
