import CryptoKit
import Foundation

struct GitHubDiscoveredSource: Identifiable, Hashable, Sendable {
  var id: String { rawURL }
  let displayName: String
  let pathLabel: String
  let rawURL: String
  let repoSlug: String
  let isReleaseAsset: Bool
}

enum GitHubSourceDiscoveryError: LocalizedError {
  case invalidRepoInput
  case noScriptsFound
  case httpError(Int)
  case emptyContent

  var errorDescription: String? {
    switch self {
    case .invalidRepoInput:
      return "请输入有效的 GitHub 仓库地址（如 owner/repo 或 https://github.com/owner/repo）"
    case .noScriptsFound:
      return "未在该仓库中发现可直接跟踪的落雪 .js 音源文件"
    case .httpError(let code):
      return code == 403 ? "GitHub API 触发频率限制（HTTP 403），请稍后再试或配置镜像加速" : "请求失败（HTTP \(code)）"
    case .emptyContent:
      return "下载到的脚本内容为空或非 UTF-8 文本"
    }
  }
}

/// Discovers and fetches LX Music `.js` custom sources from GitHub repositories
/// (supporting multi-folder `*/latest.js` aggregator repos, root `.js` files,
/// blob-to-raw URL normalization, release `.js` assets, and optional mirror acceleration).
enum GitHubSourceDiscoveryService {
  private static let excludedPathPrefixes = [
    "tests/", "test/", "archive/", "site/", "tools/", "docs/", "node_modules/", ".github/", "dist/", "src/"
  ]
  private static let excludedFilenames: Set<String> = [
    "build.js", "gulpfile.js", "webpack.config.js", "eslint.config.js", "vite.config.js", "jest.config.js"
  ]

  static func sha256Hex(_ text: String) -> String {
    let digest = SHA256.hash(data: Data(text.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  /// Automatically converts GitHub `blob` webpage links into `raw.githubusercontent.com` direct links.
  static func normalizeScriptURL(_ rawInput: String) -> String {
    let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed),
          let host = url.host?.lowercased(),
          host == "github.com" || host == "www.github.com" else {
      return trimmed
    }

    let comps = url.pathComponents.filter { $0 != "/" }
    // Pattern: /{owner}/{repo}/blob/{branch}/{path...}
    if comps.count >= 5 && comps[2] == "blob" {
      let owner = comps[0]
      let repo = comps[1]
      let branch = comps[3]
      let filePath = comps[4...].joined(separator: "/")
      return "https://raw.githubusercontent.com/\(owner)/\(repo)/\(branch)/\(filePath)"
    }
    return trimmed
  }

  /// Extracts `(owner, repo)` from `owner/repo` or `https://github.com/owner/repo/...`.
  static func parseRepoSlug(_ rawInput: String) -> (owner: String, repo: String)? {
    var s = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasSuffix(".git") { s = String(s.dropLast(4)) }
    if s.hasSuffix("/") { s = String(s.dropLast()) }

    if let url = URL(string: s), let host = url.host?.lowercased(), host.contains("github.com") {
      let comps = url.pathComponents.filter { $0 != "/" }
      guard comps.count >= 2 else { return nil }
      return (comps[0], comps[1])
    }

    let parts = s.split(separator: "/").map(String.init)
    if parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty && !parts[0].contains(":") {
      return (parts[0], parts[1])
    }
    return nil
  }

  /// Builds ordered candidate URLs: mirror-accelerated first (if configured & GitHub URL), then direct URL fallback.
  static func candidateURLs(for urlString: String, mirrorPrefix: String) -> [URL] {
    let normalized = normalizeScriptURL(urlString)
    guard let directURL = URL(string: normalized) else { return [] }

    let cleanPrefix = mirrorPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanPrefix.isEmpty,
          let host = directURL.host?.lowercased(),
          host.contains("github.com") || host.contains("githubusercontent.com") else {
      return [directURL]
    }

    let prefixWithSlash = cleanPrefix.hasSuffix("/") ? cleanPrefix : (cleanPrefix + "/")
    if let mirrored = URL(string: prefixWithSlash + normalized) {
      return [mirrored, directURL]
    }
    return [directURL]
  }

  /// Fetches UTF-8 script text with mirror-first + automatic direct fallback.
  static func fetchScriptText(from urlString: String, mirrorPrefix: String) async throws -> String {
    let candidates = candidateURLs(for: urlString, mirrorPrefix: mirrorPrefix)
    guard !candidates.isEmpty else {
      throw GitHubSourceDiscoveryError.invalidRepoInput
    }

    var lastError: Error = GitHubSourceDiscoveryError.emptyContent
    for url in candidates {
      var req = URLRequest(url: url)
      req.cachePolicy = .reloadIgnoringLocalCacheData
      req.timeoutInterval = 18
      req.setValue("iMusic-LXSourceUpdater/1.6", forHTTPHeaderField: "User-Agent")

      do {
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
          lastError = GitHubSourceDiscoveryError.httpError(http.statusCode)
          continue
        }
        guard let text = String(data: data, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          lastError = GitHubSourceDiscoveryError.emptyContent
          continue
        }
        return text
      } catch {
        lastError = error
      }
    }
    throw lastError
  }

  /// Scans a GitHub repository in 1~2 lightweight API calls to find all trackable `.js` LX sources:
  /// - Subfolder `*/latest.js` (e.g., `pdone/lx-music-source`)
  /// - Root-level `*.js` scripts (excluding build/config/test files)
  /// - Latest Release `.js` attachments
  static func discoverSources(inRepo input: String, mirrorPrefix: String) async throws -> [GitHubDiscoveredSource] {
    guard let slug = parseRepoSlug(input) else {
      throw GitHubSourceDiscoveryError.invalidRepoInput
    }
    let repoSlug = "\(slug.owner)/\(slug.repo)"
    var discovered: [GitHubDiscoveredSource] = []
    var seenURLs = Set<String>()

    var lastAPIError: Error?

    // 1. Query repo metadata to get exact default branch (1 API call)
    let defaultBranch: String
    do {
      defaultBranch = try await fetchDefaultBranch(owner: slug.owner, repo: slug.repo)
    } catch {
      lastAPIError = error
      defaultBranch = "main"
    }

    // 2. Fetch recursive git tree in a single API call (extremely quota-friendly!)
    do {
      let treePaths = try await fetchRepoTreeJSPaths(owner: slug.owner, repo: slug.repo, branch: defaultBranch)
      let latestFiles = treePaths.filter { path in
        let lower = path.lowercased()
        return lower.hasSuffix("/latest.js") && !isExcludedPath(lower)
      }

      for path in latestFiles.sorted() {
        let folder = path.split(separator: "/").dropLast().last.map(String.init) ?? path
        let rawURL = "https://raw.githubusercontent.com/\(repoSlug)/\(defaultBranch)/\(path)"
        if seenURLs.insert(rawURL).inserted {
          discovered.append(
            GitHubDiscoveredSource(
              displayName: "\(folder) (latest.js)",
              pathLabel: path,
              rawURL: rawURL,
              repoSlug: repoSlug,
              isReleaseAsset: false
            )
          )
        }
      }

      // Also include root-level `.js` files (and shallow subfolder `.js` if repo doesn't use `latest.js` convention)
      let fallbackFiles = treePaths.filter { path in
        let lower = path.lowercased()
        guard lower.hasSuffix(".js"), !isExcludedPath(lower) else { return false }
        let fileName = lower.split(separator: "/").last.map(String.init) ?? lower
        if excludedFilenames.contains(fileName) { return false }
        let depth = path.split(separator: "/").count
        return latestFiles.isEmpty ? depth <= 2 : depth == 1
      }

      for path in fallbackFiles.sorted() {
        let rawURL = "https://raw.githubusercontent.com/\(repoSlug)/\(defaultBranch)/\(path)"
        if seenURLs.insert(rawURL).inserted {
          let label = path.split(separator: "/").last.map(String.init) ?? path
          discovered.append(
            GitHubDiscoveredSource(
              displayName: label,
              pathLabel: path,
              rawURL: rawURL,
              repoSlug: repoSlug,
              isReleaseAsset: false
            )
          )
        }
      }
    } catch {
      lastAPIError = error
    }

    // 3. Also check Latest Release for direct `.js` assets
    if let releaseAssets = try? await fetchLatestReleaseJSAssets(owner: slug.owner, repo: slug.repo) {
      for asset in releaseAssets {
        if seenURLs.insert(asset.url).inserted {
          discovered.insert(
            GitHubDiscoveredSource(
              displayName: "\(asset.name) (Release \(asset.tag))",
              pathLabel: "Release · \(asset.tag)",
              rawURL: asset.url,
              repoSlug: repoSlug,
              isReleaseAsset: true
            ),
            at: 0
          )
        }
      }
    }

    guard !discovered.isEmpty else {
      if let apiErr = lastAPIError {
        throw apiErr
      }
      throw GitHubSourceDiscoveryError.noScriptsFound
    }
    return discovered
  }

  private static func isExcludedPath(_ lowerPath: String) -> Bool {
    for prefix in excludedPathPrefixes {
      if lowerPath.hasPrefix(prefix) || lowerPath.contains("/\(prefix)") {
        return true
      }
    }
    return false
  }

  private static func fetchDefaultBranch(owner: String, repo: String) async throws -> String {
    guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)") else { return "main" }
    var req = URLRequest(url: url)
    req.timeoutInterval = 12
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    req.setValue("iMusic-LXSourceUpdater/1.6", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await URLSession.shared.data(for: req)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw GitHubSourceDiscoveryError.httpError(http.statusCode)
    }
    if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
       let branch = root["default_branch"] as? String, !branch.isEmpty {
      return branch
    }
    return "main"
  }

  private static func fetchRepoTreeJSPaths(owner: String, repo: String, branch: String) async throws -> [String] {
    guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/git/trees/\(branch)?recursive=1") else {
      return []
    }
    var req = URLRequest(url: url)
    req.timeoutInterval = 15
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    req.setValue("iMusic-LXSourceUpdater/1.6", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await URLSession.shared.data(for: req)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw GitHubSourceDiscoveryError.httpError(http.statusCode)
    }
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let tree = root["tree"] as? [[String: Any]] else {
      return []
    }
    return tree.compactMap { item -> String? in
      guard (item["type"] as? String) == "blob",
            let path = item["path"] as? String,
            path.lowercased().hasSuffix(".js") else {
        return nil
      }
      return path
    }
  }

  private static func fetchLatestReleaseJSAssets(owner: String, repo: String) async throws -> [(name: String, tag: String, url: String)] {
    guard let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else {
      return []
    }
    var req = URLRequest(url: url)
    req.timeoutInterval = 12
    req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
    req.setValue("iMusic-LXSourceUpdater/1.6", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await URLSession.shared.data(for: req)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
          let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let assets = root["assets"] as? [[String: Any]] else {
      return []
    }
    let tag = (root["tag_name"] as? String) ?? "latest"
    return assets.compactMap { asset in
      guard let name = asset["name"] as? String,
            name.lowercased().hasSuffix(".js"),
            let dl = asset["browser_download_url"] as? String else {
        return nil
      }
      return (name, tag, dl)
    }
  }
}
