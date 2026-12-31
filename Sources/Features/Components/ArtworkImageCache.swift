import SwiftUI
import UIKit

/// High-performance artwork cache with NSCache + off-main-thread thumbnail decoding
/// to guarantee smooth 120Hz scrolling without main-thread image decode stalls.
final class ArtworkImageCache: @unchecked Sendable {
  static let shared = ArtworkImageCache()

  private let cache = NSCache<NSString, UIImage>()
  private let session: URLSession

  private init() {
    cache.countLimit = 220
    cache.totalCostLimit = 64 * 1024 * 1024 // 64 MB

    let config = URLSessionConfiguration.default
    config.urlCache = URLCache(
      memoryCapacity: 32 * 1024 * 1024,
      diskCapacity: 150 * 1024 * 1024
    )
    config.requestCachePolicy = .returnCacheDataElseLoad
    config.timeoutIntervalForRequest = 12
    self.session = URLSession(configuration: config)
  }

  func cachedImage(for urlString: String, targetPixelSize: Int) -> UIImage? {
    cache.object(forKey: cacheKey(urlString, targetPixelSize))
  }

  func loadImage(from urlString: String, targetPixelSize: Int) async -> UIImage? {
    let key = cacheKey(urlString, targetPixelSize)
    if let hit = cache.object(forKey: key) {
      return hit
    }
    guard let url = URL(string: urlString) else { return nil }
    do {
      let (data, _) = try await session.data(from: url)
      guard let raw = UIImage(data: data) else { return nil }
      let side = CGFloat(max(targetPixelSize, 96))
      let decoded = await raw.byPreparingThumbnail(ofSize: CGSize(width: side, height: side)) ?? raw
      let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * 4)
      cache.setObject(decoded, forKey: key, cost: cost)
      return decoded
    } catch {
      return nil
    }
  }

  private func cacheKey(_ url: String, _ size: Int) -> NSString {
    "\(url)#\(size)" as NSString
  }
}

struct CachedArtworkView: View {
  let urlString: String?
  let title: String
  let size: CGFloat
  var cornerRadius: CGFloat = 10

  @State private var loadedImage: UIImage?

  private var pixelBucket: Int {
    size <= 80 ? 144 : (size <= 180 ? 360 : 640)
  }

  var body: some View {
    Group {
      if let img = loadedImage {
        Image(uiImage: img)
          .resizable()
          .scaledToFill()
      } else {
        placeholder
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    .onAppear {
      if let str = urlString, let hit = ArtworkImageCache.shared.cachedImage(for: str, targetPixelSize: pixelBucket) {
        loadedImage = hit
      }
    }
    .task(id: urlString) {
      guard let str = urlString, !str.isEmpty else {
        loadedImage = nil
        return
      }
      if let hit = ArtworkImageCache.shared.cachedImage(for: str, targetPixelSize: pixelBucket) {
        loadedImage = hit
        return
      }
      let img = await ArtworkImageCache.shared.loadImage(from: str, targetPixelSize: pixelBucket)
      if !Task.isCancelled {
        loadedImage = img
      }
    }
  }

  private var placeholder: some View {
    ZStack {
      IMusicPalette.gradient(for: title)
      Text(String(title.prefix(1)))
        .font(.system(size: max(14, size * 0.36), weight: .bold, design: .rounded))
        .foregroundStyle(.white.opacity(0.92))
    }
  }
}
