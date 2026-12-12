import Foundation

protocol YouTubeDiscovering {
    func trending() async throws -> [MusicVideo]
    func likedMusic() async throws -> [MusicVideo]
    func recommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo]
    func homeRecommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo]
    func statsBasedRecommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo]
}

extension YouTubeDiscovering {
    func homeRecommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo] {
        try await recommendations(seeds: seeds, excluding: excluding)
    }

    func statsBasedRecommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo] {
        try await recommendations(seeds: seeds, excluding: excluding)
    }
}

final class YouTubeDiscoveryService: YouTubeDiscovering {
    private let provider: YouTubeMusicProviding
    private let soundCloudRelated: ((String) async throws -> [MusicVideo])?

    init(
        provider: YouTubeMusicProviding,
        soundCloudRelated: ((String) async throws -> [MusicVideo])? = nil
    ) {
        self.provider = provider
        self.soundCloudRelated = soundCloudRelated
    }

    func trending() async throws -> [MusicVideo] { try await provider.trending() }
    func likedMusic() async throws -> [MusicVideo] { try await provider.likedMusic() }

    func recommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo] {
        guard let seed = seeds.first else {
            return QueueDeduplicator.filter(try await trending(), excluding: [], ids: excluding)
        }
        let radio = try await provider.radio(videoID: seed.id)
        return QueueDeduplicator.filter(radio, excluding: seeds, ids: excluding)
    }

    func homeRecommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo] {
        let home = QueueDeduplicator.filter(try await provider.home(), excluding: seeds, ids: excluding)
        if !home.isEmpty { return home }
        return try await recommendations(seeds: seeds, excluding: excluding)
    }

    /// Generates diverse Home recommendations seeded from up to 4 top-listened songs in the user's Stats & Recap,
    /// supporting both YouTube Music radio and SoundCloud related tracks, interleaved across seeds for variety.
    func statsBasedRecommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo] {
        let eligible = seeds.filter { !$0.id.hasPrefix("local_") }
        guard !eligible.isEmpty else {
            return QueueDeduplicator.filter(try await trending(), excluding: [], ids: excluding)
        }

        // Pick up to 4 seeds preferring distinct artists first so Home reflects the user's broader taste.
        var chosen: [MusicVideo] = []
        var seenArtists = Set<String>()
        for track in eligible {
            let artistKey = track.channelTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if artistKey.isEmpty || seenArtists.insert(artistKey).inserted {
                chosen.append(track)
                if chosen.count >= 4 { break }
            }
        }
        if chosen.count < 4 {
            let chosenIDs = Set(chosen.map(\.id))
            for track in eligible where !chosenIDs.contains(track.id) {
                chosen.append(track)
                if chosen.count >= 4 { break }
            }
        }

        var buckets: [[MusicVideo]] = []
        for seed in chosen {
            try Task.checkCancellation()
            let fetched: [MusicVideo]
            if SoundCloudInput.isSoundCloudID(seed.id) {
                fetched = (try? await soundCloudRelated?(seed.id)) ?? []
            } else {
                fetched = (try? await provider.radio(videoID: seed.id)) ?? []
            }
            if !fetched.isEmpty {
                buckets.append(fetched)
            }
        }

        guard !buckets.isEmpty else {
            return QueueDeduplicator.filter(try await trending(), excluding: eligible, ids: excluding)
        }

        // Round-robin interleave across seed buckets so no single seed dominates Top Picks.
        var interleaved: [MusicVideo] = []
        let maxDepth = buckets.map(\.count).max() ?? 0
        for depth in 0..<maxDepth {
            for bucket in buckets where depth < bucket.count {
                interleaved.append(bucket[depth])
            }
        }

        return Array(QueueDeduplicator.filter(interleaved, excluding: eligible, ids: excluding).prefix(36))
    }
}
