import Foundation
import ImageIO
import SwiftUI
import UIKit

/// Native memory + disk artwork cache with off-main-thread ImageIO downsampling and in-flight request deduplication.
final class ArtworkImageCache: @unchecked Sendable {
    nonisolated static let shared = ArtworkImageCache()

    nonisolated(unsafe) private let memoryCache: NSCache<NSString, UIImage>
    nonisolated private let session: URLSession
    nonisolated private let coalescer = InFlightCoalescer()

    nonisolated private init() {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 260
        cache.totalCostLimit = 48 * 1024 * 1024 // 48 MB decoded pixel budget
        self.memoryCache = cache

        let urlCache = URLCache(
            memoryCapacity: 16 * 1024 * 1024,
            diskCapacity: 64 * 1024 * 1024,
            diskPath: "MusoArtworkURLCache"
        )
        let config = URLSessionConfiguration.default
        config.urlCache = urlCache
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: config)

        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearMemoryCache()
        }
    }

    nonisolated func clearMemoryCache() {
        memoryCache.removeAllObjects()
    }

    nonisolated func clearAllCaches() {
        memoryCache.removeAllObjects()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    nonisolated var currentDiskUsageBytes: Int64 {
        Int64(session.configuration.urlCache?.currentDiskUsage ?? 0)
    }

    nonisolated private func store(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        memoryCache.setObject(image, forKey: key as NSString, cost: max(1, cost))
    }

    nonisolated static func cacheKey(localURL: URL?, remoteURL: URL?, maxPixelSize: Int) -> String? {
        if let local = localURL ?? (remoteURL?.isFileURL == true ? remoteURL : nil) {
            return "file:\(local.path)#\(maxPixelSize)"
        }
        if let remote = ArtworkURLUpgrader.highResolutionURL(for: remoteURL), !remote.isFileURL {
            return "url:\(remote.absoluteString)#\(maxPixelSize)"
        }
        return nil
    }

    nonisolated func cachedImage(forKey key: String) -> UIImage? {
        memoryCache.object(forKey: key as NSString)
    }

    nonisolated func image(localURL: URL?, remoteURL: URL?, maxPixelSize: Int) async -> UIImage? {
        guard let key = Self.cacheKey(localURL: localURL, remoteURL: remoteURL, maxPixelSize: maxPixelSize) else {
            return nil
        }
        if let hit = memoryCache.object(forKey: key as NSString) {
            return hit
        }

        let effectiveLocal = localURL ?? (remoteURL?.isFileURL == true ? remoteURL : nil)
        let upgradedRemote = (effectiveLocal == nil && remoteURL?.isFileURL == false)
            ? ArtworkURLUpgrader.highResolutionURL(for: remoteURL)
            : nil
        let urlSession = self.session

        return await coalescer.run(key: key) {
            let decoded: UIImage?
            if let local = effectiveLocal {
                decoded = await Task.detached(priority: .userInitiated) {
                    Self.downsample(fileURL: local, maxPixelSize: maxPixelSize)
                }.value
            } else if let remote = upgradedRemote,
                      let scheme = remote.scheme?.lowercased(),
                      scheme == "https" || scheme == "http" {
                let candidates = maxPixelSize >= 320
                    ? ArtworkURLUpgrader.ytimgFallbackCandidates(for: remote)
                    : [remote]
                var resolvedImage: UIImage?
                for candidate in candidates {
                    var request = URLRequest(url: candidate)
                    request.cachePolicy = .returnCacheDataElseLoad
                    request.timeoutInterval = 15
                    if let (data, response) = try? await urlSession.data(for: request),
                       let http = response as? HTTPURLResponse,
                       (200..<300).contains(http.statusCode),
                       !data.isEmpty,
                       data.count <= 10_000_000 {
                        if let img = await Task.detached(priority: .userInitiated, operation: {
                            Self.downsample(data: data, maxPixelSize: maxPixelSize)
                        }).value {
                            resolvedImage = img
                            break
                        }
                    }
                }
                decoded = resolvedImage
            } else {
                decoded = nil
            }

            if let decoded {
                self.store(decoded, forKey: key)
            }
            return decoded
        }
    }

    /// Fetches cached or remote image bytes using the shared URLCache so color extraction avoids duplicate downloads.
    nonisolated func fetchData(localURL: URL?, remoteURL: URL?) async -> Data? {
        if let local = localURL ?? (remoteURL?.isFileURL == true ? remoteURL : nil) {
            return await Task.detached(priority: .utility) {
                try? Data(contentsOf: local)
            }.value
        }
        guard let remote = remoteURL,
              remote.scheme?.lowercased() == "https" else {
            return nil
        }
        var request = URLRequest(url: remote)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 10
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty,
              data.count <= 5_000_000 else {
            return nil
        }
        return data
    }

    nonisolated private static func downsample(fileURL: URL, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, sourceOptions as CFDictionary) else {
            return UIImage(contentsOfFile: fileURL.path)
        }
        return downsample(source: source, maxPixelSize: maxPixelSize) ?? UIImage(contentsOfFile: fileURL.path)
    }

    nonisolated private static func downsample(data: Data, maxPixelSize: Int) -> UIImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        return downsample(source: source, maxPixelSize: maxPixelSize) ?? UIImage(data: data)
    }

    nonisolated private static func downsample(source: CGImageSource, maxPixelSize: Int) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

private actor InFlightCoalescer {
    private var tasks: [String: Task<UIImage?, Never>] = [:]

    func run(key: String, operation: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
        if let existing = tasks[key] {
            return await existing.value
        }
        let task = Task {
            await operation()
        }
        tasks[key] = task
        let result = await task.value
        tasks.removeValue(forKey: key)
        return result
    }
}

/// The card determines layout; cached & downsampled images draw directly inside its bounds with zero scroll flicker.
struct MusicArtwork: View {
    let url: URL?
    var localURL: URL? = nil
    var symbol = "music.note"
    var maxPixelSize: Int = 512

    @State private var loadedImage: UIImage?
    @State private var loadedKey: String?

    private var cacheKey: String? {
        ArtworkImageCache.cacheKey(localURL: localURL, remoteURL: url, maxPixelSize: maxPixelSize)
    }

    private var displayImage: UIImage? {
        if let key = cacheKey {
            if loadedKey == key, let loadedImage {
                return loadedImage
            }
            if let cached = ArtworkImageCache.shared.cachedImage(forKey: key) {
                return cached
            }
        }
        return nil
    }

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let uiImage = displayImage {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)
            .task(id: cacheKey) {
                guard let key = cacheKey else {
                    loadedImage = nil
                    loadedKey = nil
                    return
                }
                if let cached = ArtworkImageCache.shared.cachedImage(forKey: key) {
                    loadedImage = cached
                    loadedKey = key
                    return
                }
                let fetched = await ArtworkImageCache.shared.image(
                    localURL: localURL,
                    remoteURL: url,
                    maxPixelSize: maxPixelSize
                )
                guard !Task.isCancelled else { return }
                loadedImage = fetched
                loadedKey = key
            }
    }

    private var placeholder: some View {
        LinearGradient(colors: [HomePalette.coral, HomePalette.artworkBase], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                Image(systemName: symbol)
                    .font(.title2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
    }
}
