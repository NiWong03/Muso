import Foundation
import Combine

@MainActor
final class HomeViewModel: ObservableObject {
    @Published private(set) var trending: [MusicVideo] = []
    @Published private(set) var recommendations: [MusicVideo] = []
    @Published private(set) var liked: [MusicVideo] = []
    @Published private(set) var isStatsPersonalized = false
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var personalError: String?
    private let discovery: YouTubeDiscovering
    private var generation = UUID()
    private(set) var lastStatsSeedSignature: [String] = []

    init(discovery: YouTubeDiscovering) { self.discovery = discovery }

    func resetPersonalization() {
        generation = UUID()
        liked = []
        recommendations = []
        isStatsPersonalized = false
        personalError = nil
        lastStatsSeedSignature = []
    }

    func load(
        signedIn: Bool,
        recent: [MusicVideo],
        statsSeeds: [MusicVideo] = [],
        likedSeeds: [MusicVideo] = [],
        topArtists: [String] = []
    ) async {
        let request = UUID(); generation = request
        isLoading = true; errorMessage = nil; personalError = nil
        if !signedIn { liked = [] }
        defer { if generation == request { isLoading = false } }

        do {
            let results = try await discovery.trending()
            guard generation == request, !Task.isCancelled else { return }
            trending = results
        } catch {
            if generation == request && !Task.isCancelled { errorMessage = error.localizedDescription }
        }

        guard generation == request, !Task.isCancelled else { return }

        var remoteLikes: [MusicVideo] = []
        if signedIn {
            do {
                let likes = try await discovery.likedMusic()
                guard generation == request, !Task.isCancelled else { return }
                liked = likes
                remoteLikes = likes
            } catch {
                if generation == request && !Task.isCancelled { personalError = error.localizedDescription }
            }
            guard generation == request, !Task.isCancelled else { return }
        }

        // Build deduplicated listening seeds prioritizing Stats & Recap top songs, then recent plays, then likes.
        var seenSeedIDs = Set<String>()
        var combinedSeeds: [MusicVideo] = []
        for track in statsSeeds + recent + likedSeeds + remoteLikes {
            if !track.id.hasPrefix("local_"), seenSeedIDs.insert(track.id).inserted {
                combinedSeeds.append(track)
            }
        }
        lastStatsSeedSignature = Array(combinedSeeds.prefix(4).map(\.id))

        let hasStatsOrLocalSeeds = !statsSeeds.isEmpty || !likedSeeds.isEmpty || (!signedIn && !recent.isEmpty)

        if hasStatsOrLocalSeeds {
            do {
                var merged = try await discovery.statsBasedRecommendations(
                    seeds: combinedSeeds,
                    excluding: seenSeedIDs
                )
                guard generation == request, !Task.isCancelled else { return }

                if signedIn, let accountHome = try? await discovery.homeRecommendations(
                    seeds: combinedSeeds,
                    excluding: seenSeedIDs
                ) {
                    guard generation == request, !Task.isCancelled else { return }
                    var existing = Set(merged.map(\.id))
                    for item in accountHome where existing.insert(item.id).inserted {
                        merged.append(item)
                    }
                }

                recommendations = Self.rankByTopArtists(merged, topArtists: topArtists)
                isStatsPersonalized = !recommendations.isEmpty
            } catch {
                if generation == request && !Task.isCancelled {
                    if signedIn { personalError = error.localizedDescription }
                    recommendations = []
                    isStatsPersonalized = false
                }
            }
            return
        }

        guard signedIn else {
            recommendations = []
            isStatsPersonalized = false
            return
        }

        do {
            let results = try await discovery.homeRecommendations(seeds: combinedSeeds, excluding: seenSeedIDs)
            guard generation == request, !Task.isCancelled else { return }
            recommendations = Self.rankByTopArtists(results, topArtists: topArtists)
            isStatsPersonalized = false
        } catch {
            if generation == request && !Task.isCancelled { personalError = error.localizedDescription }
        }
    }

    /// Gently boosts tracks by the user's top Recap artists while keeping variety across recommendations.
    private static func rankByTopArtists(_ tracks: [MusicVideo], topArtists: [String]) -> [MusicVideo] {
        guard !topArtists.isEmpty, tracks.count > 1 else { return tracks }
        var artistRank: [String: Int] = [:]
        for (idx, name) in topArtists.enumerated() {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty && artistRank[key] == nil {
                artistRank[key] = topArtists.count - idx
            }
        }
        return tracks.enumerated().sorted { lhs, rhs in
            let lArtist = lhs.element.channelTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let rArtist = rhs.element.channelTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let lBoost = Double(artistRank[lArtist] ?? 0) * 0.65
            let rBoost = Double(artistRank[rArtist] ?? 0) * 0.65
            // Decay gently by original radio relevance order so top radio picks stay high too.
            let lScore = lBoost - Double(lhs.offset) * 0.12
            let rScore = rBoost - Double(rhs.offset) * 0.12
            if abs(lScore - rScore) > 0.05 { return lScore > rScore }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}
