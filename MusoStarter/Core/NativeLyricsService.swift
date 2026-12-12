import Foundation

@MainActor
final class LyricsDiskCache {
    struct Entry: Codable { let key: LyricsQuery; let result: LyricsDocument; let savedAt: Date }
    private let url: URL?
    private var entries: [Entry]
    private var entriesByKey: [LyricsQuery: Entry]
    private static let ioQueue = DispatchQueue(label: "muso.lyrics.cache.io", qos: .utility)

    init(url: URL? = LyricsDiskCache.defaultURL) {
        self.url = url
        let rawData: Data? = url.flatMap { target in
            Self.ioQueue.sync { try? Data(contentsOf: target) }
        }
        let loaded = rawData.flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
        self.entries = loaded
        var map: [LyricsQuery: Entry] = Dictionary(minimumCapacity: loaded.count)
        for item in loaded where map[item.key] == nil {
            map[item.key] = item
        }
        self.entriesByKey = map
    }

    nonisolated static var defaultURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Muso/Lyrics-v1.json")
    }

    func entry(for query: LyricsQuery) -> Entry? { entriesByKey[query] }

    func save(_ result: LyricsDocument, for query: LyricsQuery) {
        guard !result.staticText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let newEntry = Entry(key: query, result: result, savedAt: Date())
        entries.removeAll { $0.key == query }
        entries.insert(newEntry, at: 0)
        if entries.count > 200 {
            let dropped = entries.dropFirst(200)
            for item in dropped { entriesByKey.removeValue(forKey: item.key) }
            entries = Array(entries.prefix(200))
        }
        entriesByKey[query] = newEntry
        guard let url, let encoded = try? JSONEncoder().encode(entries) else { return }
        Self.ioQueue.async {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try encoded.write(to: url, options: .atomic)
            } catch { /* Keep the in-memory result if the device cannot persist it. */ }
        }
    }

    func clear() {
        entries.removeAll()
        entriesByKey.removeAll()
        guard let url else { return }
        Self.ioQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

@MainActor
final class NativeLyricsService {
    static let shared = NativeLyricsService()
    private let injectedProviders: [any LyricsProvider]?
    private let defaultProvidersByID: [LyricsProviderID: any LyricsProvider]
    private let cache: LyricsDiskCache
    private let preferences: LyricsPreferencesStore
    private struct Flight {
        let generation: UUID
        let task: Task<Void, Never>
        var listeners: [UUID: AsyncThrowingStream<LyricsDocument, Error>.Continuation]
        var latest: LyricsDocument?
    }
    private var flights: [LyricsQuery: Flight] = [:]

    init(
        providers: [any LyricsProvider]? = nil,
        cache: LyricsDiskCache? = nil,
        session: URLSession = .shared,
        preferences: LyricsPreferencesStore? = nil
    ) {
        let http = LyricsHTTP(session: session)
        self.injectedProviders = providers
        self.defaultProvidersByID = [
            .lrcmux: LrcmuxProvider(http: http),
            .lrclib: LRCLIBProvider(http: http),
            .youtubeCaptions: YouTubeCaptionsProvider(session: session),
            .kugou: KuGouProvider(http: http),
            .genius: GeniusProvider(http: http)
        ]
        self.cache = cache ?? LyricsDiskCache()
        self.preferences = preferences ?? .shared
    }

    func clearCache() {
        cache.clear()
    }

    private func activeProviders() -> [any LyricsProvider] {
        if let injectedProviders { return injectedProviders }
        let ordered = preferences.enabledOrderedProviders.compactMap { defaultProvidersByID[$0] }
        return ordered.isEmpty ? Array(defaultProvidersByID.values) : ordered
    }

    func updates(for query: LyricsQuery, refresh: Bool = false, allowCustom: Bool = true) -> AsyncThrowingStream<LyricsDocument, Error> {
        let listener = UUID()
        return AsyncThrowingStream { continuation in
            if allowCustom, let customText = preferences.customLyrics(for: query.videoID) {
                let parsedLines = LRCParser.parse(customText, duration: query.duration)
                let plain = parsedLines.isEmpty ? customText : parsedLines.map(\.text).joined(separator: "\n")
                let doc = LyricsDocument(
                    source: "Custom (Saved)",
                    artist: query.artist,
                    title: query.song,
                    lyrics: plain,
                    timedLines: parsedLines
                )
                continuation.yield(doc)
                continuation.finish()
                return
            }

            guard !query.artist.isEmpty, !query.song.isEmpty else {
                continuation.finish(throwing: LyricsError.missingTrack); return
            }
            let cached = cache.entry(for: query)
            if let cached {
                continuation.yield(cached.result)
                // Static results are rechecked sooner so newly available timing can replace them.
                let ttl: TimeInterval = cached.result.quality == 0 ? 86400 : 7 * 86400
                if !refresh && Date().timeIntervalSince(cached.savedAt) < ttl {
                    continuation.finish(); return
                }
            }
            if var flight = flights[query] {
                flight.listeners[listener] = continuation
                flights[query] = flight
                if let latest = flight.latest { continuation.yield(latest) }
            } else {
                let generation = UUID()
                let task = Task { await self.run(query, generation: generation, initial: cached?.result) }
                flights[query] = Flight(generation: generation, task: task, listeners: [listener: continuation], latest: cached?.result)
            }
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in self?.unsubscribe(listener, query: query) }
            }
        }
    }

    private func unsubscribe(_ listener: UUID, query: LyricsQuery) {
        guard var flight = flights[query] else { return }
        flight.listeners[listener] = nil
        if flight.listeners.isEmpty {
            flight.task.cancel()
            flights[query] = nil
        } else { flights[query] = flight }
    }

    private func run(_ query: LyricsQuery, generation: UUID, initial: LyricsDocument?) async {
        var best = initial
        var bestPriority = Int.max
        let providers = activeProviders()
        await withTaskGroup(of: (Int, LyricsDocument?).self) { group in
            for (priority, provider) in providers.enumerated() {
                group.addTask {
                    do { return (priority, try await provider.fetch(query)) }
                    catch { return (priority, nil) }
                }
            }
            for await (priority, result) in group {
                guard !Task.isCancelled, flights[query]?.generation == generation else { group.cancelAll(); break }
                guard let result, !result.staticText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let improvesQuality = best == nil || result.quality > best!.quality
                let beatsPriorityAtSameQuality = best != nil && result.quality == best!.quality && priority < bestPriority
                if improvesQuality || beatsPriorityAtSameQuality {
                    best = result
                    bestPriority = priority
                    cache.save(result, for: query)
                    flights[query]?.latest = result
                    for continuation in flights[query]?.listeners.values ?? [:].values { continuation.yield(result) }
                }
                if result.quality == 2 && priority == 0 { group.cancelAll(); break }
            }
        }
        guard flights[query]?.generation == generation else { return }
        let listeners = flights.removeValue(forKey: query)?.listeners ?? [:]
        for continuation in listeners.values {
            if Task.isCancelled { continuation.finish(throwing: CancellationError()) }
            else if best == nil { continuation.finish(throwing: LyricsError.unavailable) }
            else { continuation.finish() }
        }
    }
}
