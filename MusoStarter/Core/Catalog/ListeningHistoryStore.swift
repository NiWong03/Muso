import Foundation
import Combine

struct PlayEvent: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let video: MusicVideo
    let playedAt: Date
    let durationSeconds: Double

    init(id: UUID = UUID(), video: MusicVideo, playedAt: Date = Date(), durationSeconds: Double = 180) {
        self.id = id
        self.video = video
        self.playedAt = playedAt
        self.durationSeconds = max(0, durationSeconds)
    }
}

enum StatsTimeRange: String, CaseIterable, Identifiable, Sendable {
    case sevenDays = "7D"
    case thirtyDays = "30D"
    case thisYear = "Year"
    case allTime = "All"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sevenDays: return "Last 7 Days"
        case .thirtyDays: return "Last 30 Days"
        case .thisYear: return "This Year"
        case .allTime: return "All Time"
        }
    }

    func cutoffDate(relativeTo now: Date = Date()) -> Date? {
        let cal = Calendar.current
        switch self {
        case .sevenDays: return cal.date(byAdding: .day, value: -7, to: now)
        case .thirtyDays: return cal.date(byAdding: .day, value: -30, to: now)
        case .thisYear: return cal.date(from: cal.dateComponents([.year], from: now))
        case .allTime: return nil
        }
    }
}

struct RankedSongStat: Identifiable, Equatable, Sendable {
    let video: MusicVideo
    let playCount: Int
    let totalMinutes: Int
    var id: String { video.id }
}

struct RankedArtistStat: Identifiable, Equatable, Sendable {
    let name: String
    let playCount: Int
    let totalMinutes: Int
    let sampleThumbnailURL: URL?
    var id: String { name.lowercased() }
}

struct ListeningStatsSummary: Equatable, Sendable {
    let totalPlays: Int
    let totalMinutes: Int
    let uniqueSongs: Int
    let uniqueArtists: Int
    let topSongs: [RankedSongStat]
    let topArtists: [RankedArtistStat]
    let hourlyCounts: [Int]
    let peakHour: Int?

    static func compute(from events: [PlayEvent], range: StatsTimeRange, now: Date = Date()) -> ListeningStatsSummary {
        let filtered: [PlayEvent]
        if let cutoff = range.cutoffDate(relativeTo: now) {
            filtered = events.filter { $0.playedAt >= cutoff }
        } else {
            filtered = events
        }

        var songBuckets: [String: (video: MusicVideo, count: Int, seconds: Double)] = [:]
        var artistBuckets: [String: (display: String, count: Int, seconds: Double, thumb: URL?)] = [:]
        var hours = Array(repeating: 0, count: 24)
        var totalSeconds = 0.0
        let calendar = Calendar.current

        for event in filtered {
            let secs = event.durationSeconds > 0 ? event.durationSeconds : 180
            totalSeconds += secs
            let hour = calendar.component(.hour, from: event.playedAt)
            if hours.indices.contains(hour) { hours[hour] += 1 }

            if var bucket = songBuckets[event.video.id] {
                bucket.count += 1
                bucket.seconds += secs
                songBuckets[event.video.id] = bucket
            } else {
                songBuckets[event.video.id] = (event.video, 1, secs)
            }

            let artistDisplay = event.video.channelTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let artistName = artistDisplay.isEmpty ? "Unknown Artist" : artistDisplay
            let key = artistName.lowercased()
            if var aBucket = artistBuckets[key] {
                aBucket.count += 1
                aBucket.seconds += secs
                if aBucket.thumb == nil { aBucket.thumb = event.video.thumbnailURL }
                artistBuckets[key] = aBucket
            } else {
                artistBuckets[key] = (artistName, 1, secs, event.video.thumbnailURL)
            }
        }

        let topSongs = songBuckets.values
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.seconds > rhs.seconds
            }
            .prefix(20)
            .map { RankedSongStat(video: $0.video, playCount: $0.count, totalMinutes: max(1, Int(($0.seconds / 60).rounded()))) }

        let topArtists = artistBuckets.values
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.seconds > rhs.seconds
            }
            .prefix(15)
            .map { RankedArtistStat(name: $0.display, playCount: $0.count, totalMinutes: max(1, Int(($0.seconds / 60).rounded())), sampleThumbnailURL: $0.thumb) }

        let peakHour = hours.enumerated().max(by: { $0.element < $1.element }).flatMap { $0.element > 0 ? $0.offset : nil }

        return ListeningStatsSummary(
            totalPlays: filtered.count,
            totalMinutes: Int((totalSeconds / 60.0).rounded()),
            uniqueSongs: songBuckets.count,
            uniqueArtists: artistBuckets.count,
            topSongs: Array(topSongs),
            topArtists: Array(topArtists),
            hourlyCounts: hours,
            peakHour: peakHour
        )
    }
}

@MainActor
final class ListeningHistoryStore: ObservableObject {
    @Published private(set) var recent: [MusicVideo] = []
    @Published private(set) var playEvents: [PlayEvent] = []
    private let defaults: UserDefaults
    private var accountID: String?
    private var storageKey: String?
    private static let maxPlayEvents = 2_000

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        loadPlayEvents()
    }

    func switchAccount(_ userID: String?) {
        accountID = userID
        storageKey = userID.map { "muso.history." + $0 }
        recent = storageKey.flatMap { defaults.data(forKey: $0) }.flatMap { try? JSONDecoder().decode([MusicVideo].self, from: $0) } ?? []
        loadPlayEvents()
    }

    func record(_ video: MusicVideo, durationSeconds: Double = 180) {
        if let storageKey {
            recent.removeAll { $0.id == video.id }
            recent.insert(video, at: 0)
            recent = Array(recent.prefix(50))
            if let data = try? JSONEncoder().encode(recent) { defaults.set(data, forKey: storageKey) }
        }
        let resolvedDuration = durationSeconds.isFinite && durationSeconds > 15 ? durationSeconds : 180
        let event = PlayEvent(video: video, playedAt: Date(), durationSeconds: resolvedDuration)
        playEvents.insert(event, at: 0)
        if playEvents.count > Self.maxPlayEvents {
            playEvents = Array(playEvents.prefix(Self.maxPlayEvents))
        }
        savePlayEvents()
    }

    func mergeImportedEvents(_ imported: [PlayEvent]) {
        let existingIDs = Set(playEvents.map(\.id))
        let fresh = imported.filter { !existingIDs.contains($0.id) }
        guard !fresh.isEmpty else { return }
        playEvents = (playEvents + fresh)
            .sorted { $0.playedAt > $1.playedAt }
            .prefix(Self.maxPlayEvents)
            .map { $0 }
        savePlayEvents()
    }

    func mergeImportedRecent(_ imported: [MusicVideo]) {
        guard !imported.isEmpty else { return }
        var seen = Set(recent.map(\.id))
        var changed = false
        for video in imported where seen.insert(video.id).inserted {
            recent.append(video)
            changed = true
        }
        if changed {
            recent = Array(recent.prefix(50))
            if let storageKey, let data = try? JSONEncoder().encode(recent) {
                defaults.set(data, forKey: storageKey)
            }
        }
    }

    func summary(for range: StatsTimeRange) -> ListeningStatsSummary {
        ListeningStatsSummary.compute(from: playEvents, range: range)
    }

    /// Unique recently played tracks derived from the persistent play log (available even when not signed in).
    var recentTracksFromPlayLog: [MusicVideo] {
        var seen = Set<String>()
        var result: [MusicVideo] = []
        result.reserveCapacity(min(playEvents.count, 50))
        for event in playEvents {
            if seen.insert(event.video.id).inserted {
                result.append(event.video)
                if result.count >= 50 { break }
            }
        }
        return result
    }

    /// Returns top-played Recap songs (30D prioritized, falling back to All-Time), unique recent songs,
    /// and top played artist names for seeding personalized Home recommendations.
    func recommendationSeeds(maxSongs: Int = 8) -> (topSongs: [MusicVideo], recentSongs: [MusicVideo], topArtists: [String]) {
        let thirtyDay = summary(for: .thirtyDays)
        let allTime = thirtyDay.topSongs.count >= maxSongs ? thirtyDay : summary(for: .allTime)

        var seenIDs = Set<String>()
        var topSongs: [MusicVideo] = []
        for stat in thirtyDay.topSongs + allTime.topSongs {
            guard !stat.video.id.hasPrefix("local_"), seenIDs.insert(stat.video.id).inserted else { continue }
            topSongs.append(stat.video)
            if topSongs.count >= maxSongs { break }
        }

        let recentPool = recent.isEmpty ? recentTracksFromPlayLog : recent
        let recentSongs = recentPool.filter { !$0.id.hasPrefix("local_") }

        var seenArtists = Set<String>()
        var topArtists: [String] = []
        for artist in thirtyDay.topArtists + allTime.topArtists {
            let trimmed = artist.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.caseInsensitiveCompare("Unknown Artist") != .orderedSame,
                  seenArtists.insert(trimmed.lowercased()).inserted else { continue }
            topArtists.append(trimmed)
            if topArtists.count >= 10 { break }
        }

        return (topSongs, Array(recentSongs.prefix(20)), topArtists)
    }

    func clear() {
        if let storageKey { defaults.removeObject(forKey: storageKey) }
        recent = []
        playEvents = []
        try? FileManager.default.removeItem(at: playLogURL())
    }

    private func playLogURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Muso", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rawAccount = accountID ?? "guest"
        let safeAccount = rawAccount.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" }.map(String.init).joined()
        return dir.appendingPathComponent("PlayLog-\(safeAccount.isEmpty ? "guest" : safeAccount).json")
    }

    private func loadPlayEvents() {
        let url = playLogURL()
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([PlayEvent].self, from: data) else {
            playEvents = []
            return
        }
        playEvents = decoded
    }

    private static let ioQueue = DispatchQueue(label: "muso.history.playlog.io", qos: .utility)

    private func savePlayEvents() {
        let url = playLogURL()
        let snapshot = playEvents
        Self.ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var mutableURL = url
                try? mutableURL.setResourceValues(values)
            }
        }
    }
}
