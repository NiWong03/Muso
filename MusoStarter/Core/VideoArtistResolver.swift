import Foundation
import Combine

/// Recover the credited upload channel when catalog metadata has no artist.
@MainActor
final class VideoArtistResolver: ObservableObject {
    static let shared = VideoArtistResolver()
    private let session: URLSession
    @Published private var cache: [String: String]
    private let defaults: UserDefaults
    private static let cacheKey = "muso.artistMetadata.v1"
    private var pending: [String: Task<MusicVideo, Error>] = [:]

    init(session: URLSession = .shared, defaults: UserDefaults = .standard) {
        self.session = session
        self.defaults = defaults
        cache = defaults.dictionary(forKey: Self.cacheKey) as? [String: String] ?? [:]
    }

    func artist(for video: MusicVideo) -> String {
        Self.needsArtist(video) ? (cache[video.id] ?? video.channelTitle) : video.channelTitle
    }

    func clearCache() {
        cache.removeAll()
        defaults.removeObject(forKey: Self.cacheKey)
    }

    func resolveForDisplay(_ video: MusicVideo) async {
        guard Self.needsArtist(video) else { return }
        if let task = pending[video.id] { _ = try? await task.value; return }
        let task = Task { try await self.resolve(video) }
        pending[video.id] = task
        _ = try? await task.value
        pending[video.id] = nil
    }

    static func needsArtist(_ video: MusicVideo) -> Bool {
        let artist = video.channelTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return artist.isEmpty || ["youtube", "youtube music", "unknown", "unknown artist"].contains(artist)
    }

    func resolve(_ video: MusicVideo) async throws -> MusicVideo {
        guard Self.needsArtist(video) else { return video }
        let artist: String
        if let cached = cache[video.id] {
            artist = cached
        } else {
            artist = try await fetchAuthorName(videoID: video.id)
            storeInCache(videoID: video.id, artist: artist, persistNow: true)
        }
        return MusicVideo(id: video.id, title: video.title, channelTitle: artist, thumbnailURL: video.thumbnailURL)
    }

    func resolveMissing(_ videos: [MusicVideo]) async throws -> [MusicVideo] {
        var missingIDs: [String] = []
        var seenMissing = Set<String>()
        for video in videos where Self.needsArtist(video) && cache[video.id] == nil {
            if seenMissing.insert(video.id).inserted {
                missingIDs.append(video.id)
            }
        }

        if !missingIDs.isEmpty {
            let urlSession = self.session
            var didUpdateCache = false
            let batchSize = 6
            for start in stride(from: 0, to: missingIDs.count, by: batchSize) {
                try Task.checkCancellation()
                let batch = Array(missingIDs[start..<min(start + batchSize, missingIDs.count)])
                let resolvedBatch: [(String, String)] = await withTaskGroup(of: (String, String)?.self) { group in
                    for id in batch {
                        group.addTask {
                            guard let name = try? await Self.fetchAuthorName(videoID: id, session: urlSession) else {
                                return nil
                            }
                            return (id, name)
                        }
                    }
                    var found: [(String, String)] = []
                    for await entry in group {
                        if let entry { found.append(entry) }
                    }
                    return found
                }
                for (id, artist) in resolvedBatch {
                    storeInCache(videoID: id, artist: artist, persistNow: false)
                    didUpdateCache = true
                }
            }
            if didUpdateCache {
                defaults.set(cache, forKey: Self.cacheKey)
            }
        }

        return videos.map { video in
            guard Self.needsArtist(video), let artist = cache[video.id] else { return video }
            return MusicVideo(id: video.id, title: video.title, channelTitle: artist, thumbnailURL: video.thumbnailURL)
        }
    }

    private func storeInCache(videoID: String, artist: String, persistNow: Bool) {
        if cache.count >= 500, cache[videoID] == nil {
            // Trim oldest slice arbitrarily when cap is reached to keep UserDefaults compact.
            for key in cache.keys.prefix(100) {
                cache.removeValue(forKey: key)
            }
        }
        cache[videoID] = artist
        if persistNow {
            defaults.set(cache, forKey: Self.cacheKey)
        }
    }

    private func fetchAuthorName(videoID: String) async throws -> String {
        try await Self.fetchAuthorName(videoID: videoID, session: session)
    }

    nonisolated private static func fetchAuthorName(videoID: String, session: URLSession) async throws -> String {
        var url = URLComponents(string: "https://www.youtube.com/oembed")!
        url.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoID)"),
                          URLQueryItem(name: "format", value: "json")]
        var request = URLRequest(url: url.url!)
        request.timeoutInterval = 15
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw YouTubeServiceError.metadataUnavailable
        }
        struct Metadata: Decodable { let author_name: String }
        let artist = try JSONDecoder().decode(Metadata.self, from: data).author_name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artist.isEmpty else { throw YouTubeServiceError.metadataUnavailable }
        return artist
    }
}
