import Foundation

/// Identifies and validates SoundCloud track IDs and HTTPS track URLs.
@MainActor
enum SoundCloudInput {
    nonisolated static let idPrefix = "sc_"
    nonisolated static let artistIDPrefix = "sc_user_"
    nonisolated static let collectionIDPrefix = "sc_pl_"

    nonisolated static func isSoundCloudID(_ id: String) -> Bool {
        guard id.hasPrefix(idPrefix), !id.hasPrefix(artistIDPrefix), !id.hasPrefix(collectionIDPrefix) else { return false }
        let rest = id.dropFirst(idPrefix.count)
        return !rest.isEmpty && rest.count <= 20 && rest.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains)
    }

    nonisolated static func numericTrackID(from id: String) -> String? {
        guard isSoundCloudID(id) else { return nil }
        return String(id.dropFirst(idPrefix.count))
    }

    nonisolated static func makeTrackID(numericID: Int64) -> String {
        "\(idPrefix)\(numericID)"
    }

    nonisolated static func isSoundCloudArtistID(_ id: String) -> Bool {
        guard id.hasPrefix(artistIDPrefix) else { return false }
        let rest = id.dropFirst(artistIDPrefix.count)
        return !rest.isEmpty && rest.count <= 20 && rest.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains)
    }

    nonisolated static func numericArtistID(from id: String) -> String? {
        guard isSoundCloudArtistID(id) else { return nil }
        return String(id.dropFirst(artistIDPrefix.count))
    }

    nonisolated static func makeArtistID(numericID: Int64) -> String {
        "\(artistIDPrefix)\(numericID)"
    }

    nonisolated static func isSoundCloudCollectionID(_ id: String) -> Bool {
        guard id.hasPrefix(collectionIDPrefix) else { return false }
        let rest = id.dropFirst(collectionIDPrefix.count)
        return !rest.isEmpty && rest.count <= 20 && rest.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains)
    }

    nonisolated static func numericCollectionID(from id: String) -> String? {
        guard isSoundCloudCollectionID(id) else { return nil }
        return String(id.dropFirst(collectionIDPrefix.count))
    }

    nonisolated static func makeCollectionID(numericID: Int64) -> String {
        "\(collectionIDPrefix)\(numericID)"
    }

    nonisolated private static let allowedHosts: Set<String> = [
        "soundcloud.com", "www.soundcloud.com", "m.soundcloud.com", "on.soundcloud.com"
    ]

    /// Extracts and validates user-pasted SoundCloud track or short share URLs strictly over HTTPS on official SoundCloud hosts.
    /// Also extracts embedded HTTPS SoundCloud links from multi-line text copied from the SoundCloud app Share sheet.
    nonisolated static func trackURL(from raw: String) -> URL? {
        extractURL(from: raw, allowSingleSegmentProfile: false)
    }

    /// Extracts any official HTTPS SoundCloud URL (track, short link, album/playlist `/sets/...`, or artist profile `soundcloud.com/<user>`).
    nonisolated static func anySoundCloudURL(from raw: String) -> URL? {
        extractURL(from: raw, allowSingleSegmentProfile: true)
    }

    nonisolated private static func extractURL(from raw: String, allowSingleSegmentProfile: Bool) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Split whitespace/newlines so share text like "Listen to X on #SoundCloud\nhttps://on.soundcloud.com/..." works.
        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let candidates: [String] = tokens.count == 1 ? [trimmed] : tokens

        for token in candidates {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "<>()[]\"'.,;"))
            let lower = cleaned.lowercased()
            let candidateString: String
            if lower.hasPrefix("https://") {
                candidateString = cleaned
            } else if lower.hasPrefix("soundcloud.com/")
                        || lower.hasPrefix("www.soundcloud.com/")
                        || lower.hasPrefix("m.soundcloud.com/")
                        || lower.hasPrefix("on.soundcloud.com/") {
                candidateString = "https://" + cleaned
            } else {
                continue
            }

            guard let components = URLComponents(string: candidateString),
                  components.scheme?.lowercased() == "https",
                  components.user == nil, components.password == nil,
                  let host = components.host?.lowercased(),
                  allowedHosts.contains(host) else {
                continue
            }
            let pathParts = components.path.split(separator: "/").filter { !$0.isEmpty }
            if host == "on.soundcloud.com" || allowSingleSegmentProfile {
                guard pathParts.count >= 1 else { continue }
            } else {
                guard pathParts.count >= 2 else { continue }
            }
            if let url = components.url {
                return url
            }
        }
        return nil
    }

    /// Returns a canonical share URL synchronously when available (`https://youtu.be/<id>` for YouTube,
    /// cached `https://soundcloud.com/...` permalink for SoundCloud, or `nil` for local files / uncached SoundCloud tracks).
    nonisolated static func cachedShareURL(forTrackID id: String) -> URL? {
        if id.hasPrefix("local_") { return nil }
        if isSoundCloudID(id) {
            return SoundCloudPermalinkStore.shared.url(forTrackID: id)
        }
        if YouTubeVideoInput.videoID(from: id) == id {
            return URL(string: "https://youtu.be/\(id)")
        }
        return nil
    }

    /// Upgrades SoundCloud's default 100x100 `-large` artwork URL to 500x500 over HTTPS.
    nonisolated static func upgradeArtworkURL(_ raw: String?) -> URL? {
        guard let raw, !raw.isEmpty else { return nil }
        let https = raw.hasPrefix("http://") ? "https://" + raw.dropFirst("http://".count) : raw
        let upgraded = https.replacingOccurrences(of: "-large.", with: "-t500x500.")
        guard let url = URL(string: upgraded), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }
}

/// Thread-safe persistent cache mapping SoundCloud track IDs (`sc_<id>`) to their canonical `https://soundcloud.com/...` permalinks.
final class SoundCloudPermalinkStore: @unchecked Sendable {
    nonisolated static let shared = SoundCloudPermalinkStore()

    nonisolated private let lock = NSLock()
    nonisolated private let storageKey = "muso.soundcloud.permalinks.v1"
    nonisolated(unsafe) private var map: [String: String]

    nonisolated private init() {
        self.map = UserDefaults.standard.dictionary(forKey: "muso.soundcloud.permalinks.v1") as? [String: String] ?? [:]
    }

    nonisolated func url(forTrackID id: String) -> URL? {
        lock.lock()
        let raw = map[id]
        lock.unlock()
        guard let raw, let url = URL(string: raw), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    nonisolated func store(_ url: URL, forTrackID id: String) {
        guard url.scheme?.lowercased() == "https" else { return }
        lock.lock()
        let existing = map[id]
        if existing == url.absoluteString {
            lock.unlock()
            return
        }
        if map.count >= 1_000, map[id] == nil {
            for key in map.keys.prefix(200) {
                map.removeValue(forKey: key)
            }
        }
        map[id] = url.absoluteString
        let snapshot = map
        lock.unlock()
        UserDefaults.standard.set(snapshot, forKey: storageKey)
    }
}

enum SoundCloudResolvedResource: Sendable {
    case track(MusicVideo)
    case collection(MusicCollection)
    case artist(ArtistSummary)
}

struct SoundCloudTranscoding: Equatable, Sendable {
    let url: URL
    let protocolName: String // "progressive" or "hls"
    let mimeType: String
    let quality: String // "hq" or "sq"
    let isSnipped: Bool

    nonisolated var isProgressive: Bool {
        protocolName.lowercased() == "progressive"
    }

    nonisolated var isHLS: Bool {
        protocolName.lowercased() == "hls"
    }

    nonisolated var isEncrypted: Bool {
        let p = protocolName.lowercased()
        return p.contains("encrypted") || p.contains("ctr") || p.contains("cbc")
    }

    nonisolated var isIOSCompatibleCodec: Bool {
        guard !isEncrypted else { return false }
        let mime = mimeType.lowercased()
        guard !mime.contains("ogg"), !mime.contains("opus") else { return false }
        return mime.contains("mpeg") || mime.contains("mp4") || mime.contains("aac")
    }

    nonisolated var fileExtension: String {
        let mime = mimeType.lowercased()
        if mime.contains("mp4") || mime.contains("aac") { return "m4a" }
        if mime.contains("ogg") || mime.contains("opus") { return "ogg" }
        return "mp3"
    }

    nonisolated var codecName: String {
        let mime = mimeType.lowercased()
        if mime.contains("aac") || mime.contains("mp4") { return "AAC" }
        if mime.contains("opus") { return "Opus" }
        return "MP3"
    }

    nonisolated var estimatedBitrateKbps: Int {
        if quality.lowercased() == "hq" { return 256 }
        if codecName == "AAC" { return 160 }
        return 128
    }
}

enum SoundCloudError: LocalizedError, Equatable {
    case clientIDUnavailable
    case trackNotFound
    case noStreamAvailable
    case previewOnlyTrack
    case hlsOnlyDownloadUnavailable
    case requestFailed(Int)

    var errorDescription: String? {
        switch self {
        case .clientIDUnavailable:
            return "Could not connect to SoundCloud right now. Please try again."
        case .trackNotFound:
            return "That SoundCloud track could not be found or is private."
        case .noStreamAvailable:
            return "No playable SoundCloud audio stream is available for this track."
        case .previewOnlyTrack:
            return "This track is a SoundCloud Go+ preview-only release and cannot be played in full."
        case .hlsOnlyDownloadUnavailable:
            return "This SoundCloud track only offers segmented HLS streaming and cannot be downloaded as a standalone file."
        case .requestFailed(let code):
            return "SoundCloud returned HTTP \(code). Please try again."
        }
    }
}

/// Pure-Foundation JSON parsing & stream selection helpers for SoundCloud API v2 responses.
@MainActor
enum SoundCloudParser {
    nonisolated static func selectTranscoding(
        from transcodings: [SoundCloudTranscoding],
        quality: AudioQualityPreference,
        requireProgressive: Bool
    ) -> SoundCloudTranscoding? {
        let ranked = rankedTranscodings(from: transcodings, quality: quality, forDownload: false)
        if requireProgressive {
            return ranked.first(where: \.isProgressive)
        }
        return ranked.first
    }

    /// Selects the best downloadable transcoding for SoundCloud: prefers progressive MP3/M4A,
    /// then falls back to unencrypted HLS MP3 (`audio/mpeg`) or HLS AAC (`audio/mp4`) which DownloadManager assembles natively.
    nonisolated static func selectDownloadTranscoding(
        from transcodings: [SoundCloudTranscoding],
        quality: AudioQualityPreference
    ) -> SoundCloudTranscoding? {
        rankedTranscodings(from: transcodings, quality: quality, forDownload: true).first
    }

    /// Returns all unencrypted, iOS AVPlayer-compatible (MP3/AAC/MP4) transcodings ordered from best to fallback.
    /// Excludes OGG/Opus and DRM-encrypted HLS streams that trigger AVPlayer `-1002` errors on iOS.
    nonisolated static func rankedTranscodings(
        from transcodings: [SoundCloudTranscoding],
        quality: AudioQualityPreference,
        forDownload: Bool
    ) -> [SoundCloudTranscoding] {
        let httpsOnly = transcodings.filter { $0.url.scheme?.lowercased() == "https" && !$0.isEncrypted }
        let fullStreams = httpsOnly.filter { !$0.isSnipped }
        let pool = fullStreams.isEmpty ? httpsOnly : fullStreams

        // Strictly require iOS-native codecs (MP3 / AAC / MP4) so AVPlayer never receives OGG/Opus.
        let compatible = pool.filter(\.isIOSCompatibleCodec)
        guard !compatible.isEmpty else { return [] }

        let progressive = orderByQuality(compatible.filter(\.isProgressive), quality: quality)
        let hlsAll = compatible.filter(\.isHLS)

        if forDownload {
            // For offline file assembly, prefer progressive -> HLS MP3 (direct frame concat) -> HLS AAC (fMP4 EXT-X-MAP).
            let hlsMP3 = orderByQuality(hlsAll.filter { $0.mimeType.lowercased().contains("mpeg") }, quality: quality)
            let hlsAAC = orderByQuality(hlsAll.filter { !$0.mimeType.lowercased().contains("mpeg") }, quality: quality)
            return progressive + hlsMP3 + hlsAAC
        } else {
            let hlsOrdered = orderByQuality(hlsAll, quality: quality)
            return progressive + hlsOrdered
        }
    }

    nonisolated private static func orderByQuality(
        _ list: [SoundCloudTranscoding],
        quality: AudioQualityPreference
    ) -> [SoundCloudTranscoding] {
        let ascending = list.sorted { lhs, rhs in
            if lhs.estimatedBitrateKbps != rhs.estimatedBitrateKbps {
                return lhs.estimatedBitrateKbps < rhs.estimatedBitrateKbps
            }
            return lhs.codecName != "AAC" && rhs.codecName == "AAC"
        }
        switch quality {
        case .low:
            return ascending
        case .standard:
            // Prefer ~128–160 kbps first, then higher, then lower.
            let mid = ascending.filter { $0.estimatedBitrateKbps >= 128 && $0.estimatedBitrateKbps <= 192 }
            let rest = ascending.filter { !($0.estimatedBitrateKbps >= 128 && $0.estimatedBitrateKbps <= 192) }.reversed()
            return mid + rest
        case .high:
            return Array(ascending.reversed())
        }
    }

    nonisolated static func extractTrackAuthorization(from trackObject: [String: Any]) -> String? {
        guard let token = (trackObject["track_authorization"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { return nil }
        return token
    }

    nonisolated static func extractArtistSummary(from userObject: [String: Any]) -> ArtistSummary? {
        guard let rawID = (userObject["id"] as? NSNumber)?.int64Value, rawID > 0 else { return nil }
        guard let name = (userObject["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        let followers = (userObject["followers_count"] as? NSNumber)?.intValue ?? 0
        let trackCount = (userObject["track_count"] as? NSNumber)?.intValue ?? 0
        var parts: [String] = ["SoundCloud"]
        if followers > 0 {
            parts.append("\(formatCompactCount(followers)) followers")
        } else if trackCount > 0 {
            parts.append("\(trackCount) tracks")
        }
        let avatar = SoundCloudInput.upgradeArtworkURL(userObject["avatar_url"] as? String)
        return ArtistSummary(
            id: SoundCloudInput.makeArtistID(numericID: rawID),
            name: name,
            subtitle: parts.joined(separator: " · "),
            thumbnailURL: avatar
        )
    }

    nonisolated private static func formatCompactCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    /// Validates and extracts SoundCloud API v2 pagination `next_href` strictly on `https://api-v2.soundcloud.com`.
    nonisolated static func extractNextHref(from json: [String: Any]) -> URL? {
        guard let raw = (json["next_href"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "api-v2.soundcloud.com",
              let url = components.url else {
            return nil
        }
        return url
    }

    nonisolated static func extractPermalinkURL(from trackObject: [String: Any]) -> URL? {
        guard let raw = (trackObject["permalink_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let https = raw.hasPrefix("http://") ? "https://" + raw.dropFirst("http://".count) : raw
        guard let url = URL(string: https),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "soundcloud.com" || host == "www.soundcloud.com" || host == "m.soundcloud.com" else {
            return nil
        }
        return url
    }

    nonisolated static func extractCollectionSummary(from playlistObject: [String: Any]) -> MusicCollection? {
        guard let rawID = (playlistObject["id"] as? NSNumber)?.int64Value, rawID > 0 else { return nil }
        guard let title = (playlistObject["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        let isAlbum = (playlistObject["is_album"] as? Bool) == true
            || (playlistObject["set_type"] as? String)?.lowercased() == "album"
        let trackCount = (playlistObject["track_count"] as? NSNumber)?.intValue ?? 0
        let user = playlistObject["user"] as? [String: Any]
        let artist = (user?["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var parts: [String] = []
        if !artist.isEmpty { parts.append(artist) }
        if trackCount > 0 { parts.append("\(trackCount) tracks") }
        let artworkRaw = (playlistObject["artwork_url"] as? String)
            ?? ((playlistObject["tracks"] as? [[String: Any]])?.first?["artwork_url"] as? String)
            ?? (user?["avatar_url"] as? String)
        let artworkURL = SoundCloudInput.upgradeArtworkURL(artworkRaw)
        return MusicCollection(
            id: SoundCloudInput.makeCollectionID(numericID: rawID),
            title: title,
            subtitle: parts.joined(separator: " · "),
            thumbnailURL: artworkURL,
            kind: isAlbum ? .album : .playlist
        )
    }

    nonisolated static func parseTranscodings(from trackObject: [String: Any]) -> [SoundCloudTranscoding] {
        guard let media = trackObject["media"] as? [String: Any],
              let list = media["transcodings"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let urlString = item["url"] as? String,
                  let url = URL(string: urlString),
                  url.scheme?.lowercased() == "https",
                  let format = item["format"] as? [String: Any],
                  let proto = format["protocol"] as? String,
                  let mime = format["mime_type"] as? String else { return nil }
            let quality = (item["quality"] as? String) ?? "sq"
            let snipped = (item["snipped"] as? Bool) ?? false
            return SoundCloudTranscoding(
                url: url,
                protocolName: proto,
                mimeType: mime,
                quality: quality,
                isSnipped: snipped
            )
        }
    }

    nonisolated static func extractTrackSummary(from trackObject: [String: Any]) -> (id: String, title: String, artist: String, artworkURL: URL?, isSnippedOnly: Bool)? {
        guard let rawID = (trackObject["id"] as? NSNumber)?.int64Value, rawID > 0 else { return nil }
        guard let title = trackObject["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let streamable = trackObject["streamable"] as? Bool, !streamable { return nil }

        let user = trackObject["user"] as? [String: Any]
        let artist = (user?["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "SoundCloud"
        let artworkRaw = (trackObject["artwork_url"] as? String) ?? (user?["avatar_url"] as? String)
        let artworkURL = SoundCloudInput.upgradeArtworkURL(artworkRaw)

        let transcodings = parseTranscodings(from: trackObject)
        let policy = (trackObject["policy"] as? String)?.uppercased() ?? ""
        let isSnippedOnly = policy == "SNIP" || (!transcodings.isEmpty && transcodings.allSatisfy(\.isSnipped))

        return (
            id: SoundCloudInput.makeTrackID(numericID: rawID),
            title: title,
            artist: artist.isEmpty ? "SoundCloud" : artist,
            artworkURL: artworkURL,
            isSnippedOnly: isSnippedOnly
        )
    }

    nonisolated static func extractClientID(fromScriptText text: String) -> String? {
        let patterns = [
            #"client_id\s*:\s*["']([A-Za-z0-9_-]{24,40})["']"#,
            #"["']client_id["']\s*:\s*["']([A-Za-z0-9_-]{24,40})["']"#,
            #"client_id=([A-Za-z0-9_-]{24,40})"#
        ]
        let ns = text as NSString
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            for match in matches where match.numberOfRanges > 1 {
                let value = ns.substring(with: match.range(at: 1))
                if isPlausibleClientID(value) { return value }
            }
        }
        return nil
    }

    nonisolated static func isPlausibleClientID(_ candidate: String) -> Bool {
        guard (24...40).contains(candidate.count) else { return false }
        let hasLetter = candidate.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) })
        let hasDigitOrUpper = candidate.unicodeScalars.contains(where: {
            CharacterSet.decimalDigits.contains($0) || CharacterSet.uppercaseLetters.contains($0)
        })
        return hasLetter && hasDigitOrUpper
    }

    nonisolated static func extractScriptURLs(fromHTML html: String) -> [URL] {
        guard let regex = try? NSRegularExpression(pattern: #"https://[a-z0-9-]+\.sndcdn\.com/assets/[A-Za-z0-9._/-]+\.js"#) else {
            return []
        }
        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))
        var seen = Set<String>()
        var urls: [URL] = []
        for match in matches {
            let raw = nsHTML.substring(with: match.range)
            if seen.insert(raw).inserted, let url = URL(string: raw) {
                urls.append(url)
            }
        }
        return urls
    }
}

/// Native HTTPS SoundCloud catalog search, URL resolver, related tracks, and direct ad-free audio stream resolver.
actor SoundCloudService {
    static let shared = SoundCloudService()

    private struct CachedTrackMedia: Sendable {
        let transcodings: [SoundCloudTranscoding]
        let trackAuthorization: String?
        let fetchedAt: Date
    }

    private struct CachedList<T: Sendable>: Sendable {
        let items: T
        let fetchedAt: Date
    }

    private struct TrackTuple: Sendable {
        let id: String
        let title: String
        let artist: String
        let artworkURL: URL?
    }

    private let session: URLSession
    private var cachedClientID: String?
    private var clientIDFetchedAt: Date?
    private var clientIDTask: Task<String, Error>?
    private let clientIDTTL: TimeInterval = 12 * 3600
    private let trackMediaTTL: TimeInterval = 4 * 60
    private let searchCacheTTL: TimeInterval = 90
    private let artistProfileCacheTTL: TimeInterval = 5 * 60
    private var cachedMedia: [String: CachedTrackMedia] = [:]
    private var searchTracksCache: [String: CachedList<[MusicVideo]>] = [:]
    private var searchArtistsCache: [String: CachedList<[ArtistSummary]>] = [:]
    private var artistProfileCache: [String: CachedList<ArtistProfile>] = [:]
    /// Desktop browser UA ensures SoundCloud serves its desktop SPA with a-v2.sndcdn.com/assets/*.js bundles instead of m.soundcloud.com.
    private static let desktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    init(session: URLSession = .shared) {
        self.session = session
    }

    func clearCaches() {
        cachedMedia.removeAll()
        searchTracksCache.removeAll()
        searchArtistsCache.removeAll()
        artistProfileCache.removeAll()
    }

    private func pruneCachesIfNeeded() {
        let now = Date()
        if cachedMedia.count > 400 {
            cachedMedia = cachedMedia.filter { now.timeIntervalSince($0.value.fetchedAt) < trackMediaTTL }
        }
        if searchTracksCache.count > 30 {
            searchTracksCache = searchTracksCache.filter { now.timeIntervalSince($0.value.fetchedAt) < searchCacheTTL }
        }
        if searchArtistsCache.count > 30 {
            searchArtistsCache = searchArtistsCache.filter { now.timeIntervalSince($0.value.fetchedAt) < searchCacheTTL }
        }
        if artistProfileCache.count > 25 {
            artistProfileCache = artistProfileCache.filter { now.timeIntervalSince($0.value.fetchedAt) < artistProfileCacheTTL }
        }
    }

    private func appendPlayableTracks(
        from collection: [[String: Any]],
        into output: inout [TrackTuple],
        seenIDs: inout Set<String>
    ) {
        let now = Date()
        for item in collection {
            guard let parsed = SoundCloudParser.extractTrackSummary(from: item),
                  !parsed.isSnippedOnly else { continue }
            let transcodings = SoundCloudParser.parseTranscodings(from: item)
            let compatible = SoundCloudParser.rankedTranscodings(from: transcodings, quality: .high, forDownload: false)
            guard !compatible.isEmpty else { continue }
            cachedMedia[parsed.id] = CachedTrackMedia(
                transcodings: transcodings,
                trackAuthorization: SoundCloudParser.extractTrackAuthorization(from: item),
                fetchedAt: now
            )
            if let permalink = SoundCloudParser.extractPermalinkURL(from: item) {
                SoundCloudPermalinkStore.shared.store(permalink, forTrackID: parsed.id)
            }
            if seenIDs.insert(parsed.id).inserted {
                output.append(TrackTuple(id: parsed.id, title: parsed.title, artist: parsed.artist, artworkURL: parsed.artworkURL))
            }
        }
    }

    // MARK: - Public API

    func searchTracks(query: String, limit: Int = 40) async throws -> [MusicVideo] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let cacheKey = "\(trimmed.lowercased())|\(limit)"
        if let cached = searchTracksCache[cacheKey],
           Date().timeIntervalSince(cached.fetchedAt) < searchCacheTTL {
            return cached.items
        }

        let targetCount = min(max(1, limit), 50)
        let data = try await apiRequest(
            path: "/search/tracks",
            queryItems: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: String(targetCount))
            ]
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let collection = json["collection"] as? [[String: Any]] else {
            return []
        }

        var fullTracks: [TrackTuple] = []
        var seenIDs = Set<String>()
        appendPlayableTracks(from: collection, into: &fullTracks, seenIDs: &seenIDs)

        // Follow one pagination page if filtering preview-only/DRM tracks left fewer than half the target.
        if fullTracks.count < min(20, targetCount),
           let nextURL = SoundCloudParser.extractNextHref(from: json),
           let pageData = try? await apiRequest(absoluteURL: nextURL),
           let nextJSON = try? JSONSerialization.jsonObject(with: pageData) as? [String: Any],
           let nextCollection = nextJSON["collection"] as? [[String: Any]] {
            appendPlayableTracks(from: nextCollection, into: &fullTracks, seenIDs: &seenIDs)
        }

        let snapshot = Array(fullTracks.prefix(targetCount))
        let videos: [MusicVideo] = await MainActor.run {
            snapshot.map {
                MusicVideo(id: $0.id, title: $0.title, channelTitle: $0.artist, thumbnailURL: $0.artworkURL)
            }
        }
        pruneCachesIfNeeded()
        searchTracksCache[cacheKey] = CachedList(items: videos, fetchedAt: Date())
        return videos
    }

    /// Expands `on.soundcloud.com` short links or mobile links to their canonical `https://soundcloud.com/...` URL.
    private func expandShortURLIfNeeded(_ url: URL) async -> URL {
        guard let host = url.host?.lowercased(), host == "on.soundcloud.com" || host == "m.soundcloud.com" else {
            return url
        }
        func normalizeExpanded(_ candidate: URL?) -> URL? {
            guard let candidate,
                  candidate.scheme?.lowercased() == "https",
                  let finalHost = candidate.host?.lowercased(),
                  finalHost == "soundcloud.com" || finalHost == "www.soundcloud.com" || finalHost == "m.soundcloud.com" else {
                return nil
            }
            if var comps = URLComponents(url: candidate, resolvingAgainstBaseURL: false) {
                comps.query = nil
                comps.fragment = nil
                if comps.host?.lowercased() == "m.soundcloud.com" { comps.host = "soundcloud.com" }
                if let clean = comps.url { return clean }
            }
            return candidate
        }
        var headReq = URLRequest(url: url)
        headReq.httpMethod = "HEAD"
        headReq.timeoutInterval = 12
        headReq.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        if let (_, resp) = try? await session.data(for: headReq),
           let expanded = normalizeExpanded(resp.url) {
            return expanded
        }
        var getReq = URLRequest(url: url)
        getReq.httpMethod = "GET"
        getReq.timeoutInterval = 12
        getReq.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        getReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        if let (_, resp) = try? await session.data(for: getReq),
           let expanded = normalizeExpanded(resp.url) {
            return expanded
        }
        return url
    }

    /// Resolves any SoundCloud URL (track, short share link, playlist/album set, or artist profile).
    func resolveResource(from url: URL) async throws -> SoundCloudResolvedResource {
        let canonicalURL = await expandShortURLIfNeeded(url)
        let data = try await apiRequest(
            path: "/resolve",
            queryItems: [URLQueryItem(name: "url", value: canonicalURL.absoluteString)]
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SoundCloudError.trackNotFound
        }
        let kind = (json["kind"] as? String)?.lowercased() ?? ""
        if kind == "playlist", let collection = SoundCloudParser.extractCollectionSummary(from: json) {
            return .collection(collection)
        }
        if kind == "user", let artist = SoundCloudParser.extractArtistSummary(from: json) {
            return .artist(artist)
        }
        guard let parsed = SoundCloudParser.extractTrackSummary(from: json) else {
            throw SoundCloudError.trackNotFound
        }
        let transcodings = SoundCloudParser.parseTranscodings(from: json)
        if !transcodings.isEmpty {
            cachedMedia[parsed.id] = CachedTrackMedia(
                transcodings: transcodings,
                trackAuthorization: SoundCloudParser.extractTrackAuthorization(from: json),
                fetchedAt: Date()
            )
        }
        if let permalink = SoundCloudParser.extractPermalinkURL(from: json) {
            SoundCloudPermalinkStore.shared.store(permalink, forTrackID: parsed.id)
        }
        let video = await MainActor.run {
            MusicVideo(id: parsed.id, title: parsed.title, channelTitle: parsed.artist, thumbnailURL: parsed.artworkURL)
        }
        return .track(video)
    }

    func resolveTrack(from url: URL) async throws -> MusicVideo {
        let resolved = try await resolveResource(from: url)
        guard case .track(let video) = resolved else {
            throw SoundCloudError.trackNotFound
        }
        return video
    }

    /// Resolves a shareable YouTube or SoundCloud web URL for any track (returns `nil` for local files).
    func resolveShareURL(for video: MusicVideo) async -> URL? {
        let trackID = await MainActor.run { video.id }
        let title = await MainActor.run { video.title }
        let artist = await MainActor.run { video.channelTitle }

        if let cached = SoundCloudInput.cachedShareURL(forTrackID: trackID) {
            return cached
        }
        guard let numericID = SoundCloudInput.numericTrackID(from: trackID) else { return nil }
        if let data = try? await apiRequest(path: "/tracks/\(numericID)", queryItems: []),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let permalink = SoundCloudParser.extractPermalinkURL(from: json) {
            SoundCloudPermalinkStore.shared.store(permalink, forTrackID: trackID)
            return permalink
        }
        var comps = URLComponents(string: "https://soundcloud.com/search/sounds")
        let q = [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
        comps?.queryItems = [URLQueryItem(name: "q", value: q)]
        return comps?.url
    }

    func relatedTracks(for trackID: String, limit: Int = 20) async throws -> [MusicVideo] {
        guard let numericID = SoundCloudInput.numericTrackID(from: trackID) else { return [] }
        let data = try await apiRequest(
            path: "/tracks/\(numericID)/related",
            queryItems: [URLQueryItem(name: "limit", value: String(min(max(1, limit), 30)))]
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let collection = json["collection"] as? [[String: Any]] else {
            return []
        }
        var results: [TrackTuple] = []
        var seenIDs = Set<String>()
        appendPlayableTracks(from: collection, into: &results, seenIDs: &seenIDs)
        let snapshot = results
        return await MainActor.run {
            snapshot.map {
                MusicVideo(id: $0.id, title: $0.title, channelTitle: $0.artist, thumbnailURL: $0.artworkURL)
            }
        }
    }

    func playableTrack(for video: MusicVideo, quality: AudioQualityPreference) async throws -> PlayableTrack {
        let trackID = await MainActor.run { video.id }
        let title = await MainActor.run { video.title }
        let artist = await MainActor.run { video.channelTitle }
        let artwork = await MainActor.run { video.thumbnailURL }

        let resolved = try await resolveAudioSource(forTrackID: trackID, quality: quality, forDownload: false)
        return await MainActor.run {
            PlayableTrack(
                id: trackID,
                title: title,
                artist: artist,
                artworkURL: artwork,
                streamURL: resolved.url,
                audioInfo: resolved.audioInfo,
                userAgent: resolved.userAgent
            )
        }
    }

    func searchArtists(query: String, limit: Int = 12) async throws -> [ArtistSummary] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let cacheKey = "\(trimmed.lowercased())|\(limit)"
        if let cached = searchArtistsCache[cacheKey],
           Date().timeIntervalSince(cached.fetchedAt) < searchCacheTTL {
            return cached.items
        }

        let data = try await apiRequest(
            path: "/search/users",
            queryItems: [
                URLQueryItem(name: "q", value: trimmed),
                URLQueryItem(name: "limit", value: String(min(max(1, limit), 20)))
            ]
        )
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let collection = json["collection"] as? [[String: Any]] else {
            return []
        }
        let artists = collection.compactMap { SoundCloudParser.extractArtistSummary(from: $0) }
        pruneCachesIfNeeded()
        searchArtistsCache[cacheKey] = CachedList(items: artists, fetchedAt: Date())
        return artists
    }

    func artistProfile(for artist: ArtistSummary) async throws -> ArtistProfile {
        guard let numericID = SoundCloudInput.numericArtistID(from: artist.id) else {
            throw SoundCloudError.trackNotFound
        }
        if let cached = artistProfileCache[artist.id],
           Date().timeIntervalSince(cached.fetchedAt) < artistProfileCacheTTL {
            return cached.items
        }

        // Pre-resolve client_id once before launching parallel profile requests.
        _ = try await resolveClientID()

        // Fetch user details, top tracks, recent tracks, albums/playlists, and related artists concurrently.
        async let userDataTask: Data? = try? await apiRequest(path: "/users/\(numericID)", queryItems: [])
        async let topTracksDataTask: Data? = try? await apiRequest(
            path: "/users/\(numericID)/toptracks",
            queryItems: [URLQueryItem(name: "limit", value: "50")]
        )
        async let tracksDataTask: Data? = try? await apiRequest(
            path: "/users/\(numericID)/tracks",
            queryItems: [URLQueryItem(name: "limit", value: "50")]
        )
        async let albumsDataTask: Data? = try? await apiRequest(
            path: "/users/\(numericID)/albums",
            queryItems: [URLQueryItem(name: "limit", value: "20")]
        )
        async let relatedDataTask: Data? = try? await apiRequest(
            path: "/users/\(numericID)/relatedartists",
            queryItems: [URLQueryItem(name: "limit", value: "12")]
        )

        let userData = await userDataTask
        let topTracksData = await topTracksDataTask
        let tracksData = await tracksDataTask
        let albumsData = await albumsDataTask
        let relatedData = await relatedDataTask
        try Task.checkCancellation()

        let userJSON = userData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let displayName = (userJSON?["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = (userJSON?["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsedSummary = userJSON.flatMap { SoundCloudParser.extractArtistSummary(from: $0) }
        let subscribers = parsedSummary?.subtitle ?? artist.subtitle
        let avatarURL = parsedSummary?.thumbnailURL ?? artist.thumbnailURL

        var trackTuples: [TrackTuple] = []
        var seenTrackIDs = Set<String>()
        let targetPlayableCount = 60

        // 1. Place the artist's most popular playable tracks first.
        if let topTracksData,
           let topJSON = try? JSONSerialization.jsonObject(with: topTracksData) as? [String: Any],
           let topCollection = topJSON["collection"] as? [[String: Any]] {
            appendPlayableTracks(from: topCollection, into: &trackTuples, seenIDs: &seenTrackIDs)
        }

        // 2. Append chronological tracks and follow next_href up to 3 extra pages so Go+/preview filtering
        // never strands discovery at <= 9 tracks.
        var nextTracksURL: URL?
        if let tracksData,
           let tracksJSON = try? JSONSerialization.jsonObject(with: tracksData) as? [String: Any],
           let collection = tracksJSON["collection"] as? [[String: Any]] {
            appendPlayableTracks(from: collection, into: &trackTuples, seenIDs: &seenTrackIDs)
            nextTracksURL = SoundCloudParser.extractNextHref(from: tracksJSON)
        }

        var extraPages = 0
        while trackTuples.count < targetPlayableCount,
              extraPages < 3,
              let nextURL = nextTracksURL {
            try Task.checkCancellation()
            extraPages += 1
            guard let pageData = try? await apiRequest(absoluteURL: nextURL),
                  let pageJSON = try? JSONSerialization.jsonObject(with: pageData) as? [String: Any],
                  let pageCollection = pageJSON["collection"] as? [[String: Any]],
                  !pageCollection.isEmpty else {
                break
            }
            appendPlayableTracks(from: pageCollection, into: &trackTuples, seenIDs: &seenTrackIDs)
            nextTracksURL = SoundCloudParser.extractNextHref(from: pageJSON)
        }

        // 3. Parse artist albums/sets and related artists.
        var albums: [MusicCollection] = []
        if let albumsData,
           let albumsJSON = try? JSONSerialization.jsonObject(with: albumsData) as? [String: Any],
           let collection = albumsJSON["collection"] as? [[String: Any]] {
            var seenAlbumIDs = Set<String>()
            for item in collection {
                if let summary = SoundCloudParser.extractCollectionSummary(from: item),
                   seenAlbumIDs.insert(summary.id).inserted {
                    albums.append(summary)
                }
            }
        }

        var relatedArtists: [ArtistSummary] = []
        if let relatedData,
           let relatedJSON = try? JSONSerialization.jsonObject(with: relatedData) as? [String: Any],
           let collection = relatedJSON["collection"] as? [[String: Any]] {
            var seenArtistIDs: Set<String> = [artist.id]
            for item in collection {
                if let summary = SoundCloudParser.extractArtistSummary(from: item),
                   seenArtistIDs.insert(summary.id).inserted {
                    relatedArtists.append(summary)
                }
            }
        }

        let snapshot = Array(trackTuples.prefix(targetPlayableCount))
        let finalAlbums = albums
        let finalRelated = relatedArtists
        let finalName = (displayName?.isEmpty == false ? displayName! : artist.name)
        let profile: ArtistProfile = await MainActor.run {
            let videos = snapshot.map {
                MusicVideo(id: $0.id, title: $0.title, channelTitle: $0.artist, thumbnailURL: $0.artworkURL)
            }
            return ArtistProfile(
                id: artist.id,
                name: finalName,
                description: description,
                subscribers: subscribers,
                thumbnailURL: avatarURL ?? videos.first?.thumbnailURL,
                topSongs: videos,
                albums: finalAlbums,
                relatedArtists: finalRelated
            )
        }
        pruneCachesIfNeeded()
        artistProfileCache[artist.id] = CachedList(items: profile, fetchedAt: Date())
        return profile
    }

    func collectionTracks(for collection: MusicCollection) async throws -> [MusicVideo] {
        guard let numericID = SoundCloudInput.numericCollectionID(from: collection.id) else {
            throw SoundCloudError.trackNotFound
        }
        let data = try await apiRequest(path: "/playlists/\(numericID)", queryItems: [])
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawTracks = json["tracks"] as? [[String: Any]] else {
            return []
        }

        var fullObjectsByID: [Int64: [String: Any]] = [:]
        var orderedIDs: [Int64] = []
        var missingIDs: [Int64] = []

        for item in rawTracks {
            guard let id = (item["id"] as? NSNumber)?.int64Value, id > 0 else { continue }
            orderedIDs.append(id)
            if item["title"] as? String != nil && item["media"] != nil {
                fullObjectsByID[id] = item
            } else {
                missingIDs.append(id)
            }
        }

        // SoundCloud playlist responses only hydrate the first ~5 tracks and return stub IDs for the rest;
        // hydrate remaining tracks in batches of 40 via /tracks?ids=...
        for start in stride(from: 0, to: missingIDs.count, by: 40) {
            try Task.checkCancellation()
            let batch = missingIDs[start..<min(start + 40, missingIDs.count)]
            let idList = batch.map(String.init).joined(separator: ",")
            guard let batchData = try? await apiRequest(
                path: "/tracks",
                queryItems: [URLQueryItem(name: "ids", value: idList)]
            ),
                  let hydrated = try? JSONSerialization.jsonObject(with: batchData) as? [[String: Any]] else {
                continue
            }
            for item in hydrated {
                if let id = (item["id"] as? NSNumber)?.int64Value, id > 0 {
                    fullObjectsByID[id] = item
                }
            }
        }

        let orderedObjects = orderedIDs.compactMap { fullObjectsByID[$0] }
        var trackTuples: [TrackTuple] = []
        var seenIDs = Set<String>()
        appendPlayableTracks(from: orderedObjects, into: &trackTuples, seenIDs: &seenIDs)

        let snapshot = trackTuples
        return await MainActor.run {
            snapshot.map {
                MusicVideo(id: $0.id, title: $0.title, channelTitle: $0.artist, thumbnailURL: $0.artworkURL)
            }
        }
    }

    func downloadableAudioSource(for trackID: String, quality: AudioQualityPreference) async throws -> DownloadableAudioSource {
        try await resolveAudioSource(forTrackID: trackID, quality: quality, forDownload: true)
    }

    // MARK: - Stream Resolution

    private func fetchTrackMedia(numericID: String, trackID: String) async throws -> CachedTrackMedia {
        let data = try await apiRequest(path: "/tracks/\(numericID)", queryItems: [])
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SoundCloudError.trackNotFound
        }
        let fetched = SoundCloudParser.parseTranscodings(from: json)
        guard !fetched.isEmpty else { throw SoundCloudError.noStreamAvailable }
        let media = CachedTrackMedia(
            transcodings: fetched,
            trackAuthorization: SoundCloudParser.extractTrackAuthorization(from: json),
            fetchedAt: Date()
        )
        cachedMedia[trackID] = media
        return media
    }

    private func resolveAudioSource(
        forTrackID trackID: String,
        quality: AudioQualityPreference,
        forDownload: Bool
    ) async throws -> DownloadableAudioSource {
        guard let numericID = SoundCloudInput.numericTrackID(from: trackID) else {
            throw SoundCloudError.trackNotFound
        }

        // Prefer fresh cached media (< 4 minutes old); otherwise fetch fresh track_authorization + transcodings.
        var usedCache = false
        let initialMedia: CachedTrackMedia
        if let cached = cachedMedia[trackID],
           !cached.transcodings.isEmpty,
           Date().timeIntervalSince(cached.fetchedAt) < trackMediaTTL {
            initialMedia = cached
            usedCache = true
        } else {
            initialMedia = try await fetchTrackMedia(numericID: numericID, trackID: trackID)
        }

        if let resolved = try await resolveFromMedia(initialMedia, quality: quality, forDownload: forDownload) {
            return resolved
        }

        // If cached transcodings/track_authorization failed or expired, re-fetch fresh once and retry.
        if usedCache {
            cachedMedia.removeValue(forKey: trackID)
            let freshMedia = try await fetchTrackMedia(numericID: numericID, trackID: trackID)
            if let resolved = try await resolveFromMedia(freshMedia, quality: quality, forDownload: forDownload) {
                return resolved
            }
        }

        if initialMedia.transcodings.allSatisfy(\.isSnipped) {
            throw SoundCloudError.previewOnlyTrack
        }
        throw SoundCloudError.noStreamAvailable
    }

    private func resolveFromMedia(
        _ media: CachedTrackMedia,
        quality: AudioQualityPreference,
        forDownload: Bool
    ) async throws -> DownloadableAudioSource? {
        if media.transcodings.allSatisfy(\.isSnipped) {
            throw SoundCloudError.previewOnlyTrack
        }
        let candidates = SoundCloudParser.rankedTranscodings(
            from: media.transcodings,
            quality: quality,
            forDownload: forDownload
        )
        guard !candidates.isEmpty else { return nil }

        let clientID = try await resolveClientID()
        for selected in candidates {
            try Task.checkCancellation()
            guard var components = URLComponents(url: selected.url, resolvingAgainstBaseURL: false) else {
                continue
            }
            var items = components.queryItems ?? []
            items.removeAll { $0.name == "client_id" || $0.name == "track_authorization" }
            items.append(URLQueryItem(name: "client_id", value: clientID))
            if let auth = media.trackAuthorization, !auth.isEmpty {
                items.append(URLQueryItem(name: "track_authorization", value: auth))
            }
            components.queryItems = items
            guard let mediaEndpoint = components.url else { continue }

            var req = URLRequest(url: mediaEndpoint)
            req.timeoutInterval = 15
            req.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("https://soundcloud.com", forHTTPHeaderField: "Origin")
            req.setValue("https://soundcloud.com/", forHTTPHeaderField: "Referer")
            guard let (data, response) = try? await session.data(for: req) else { continue }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { continue }
            if http.statusCode == 401 || http.statusCode == 403 {
                cachedClientID = nil
                clientIDFetchedAt = nil
                continue
            }
            guard (200..<300).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let finalURLString = json["url"] as? String,
                  let finalURL = URL(string: finalURLString),
                  finalURL.scheme?.lowercased() == "https",
                  let host = finalURL.host, !host.isEmpty else {
                continue
            }

            // Guard against DRM-encrypted HLS playlists (skd:// / SAMPLE-AES / AES-128 / CTR) that trigger AVPlayer -1002.
            if selected.isHLS {
                var probe = URLRequest(url: finalURL)
                probe.timeoutInterval = 10
                probe.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
                if let (m3uData, m3uResp) = try? await session.data(for: probe),
                   let m3uHTTP = m3uResp as? HTTPURLResponse, (200..<300).contains(m3uHTTP.statusCode),
                   let m3uText = String(data: m3uData, encoding: .utf8) {
                    let upper = m3uText.uppercased()
                    if upper.contains("SKD://")
                        || upper.contains("SAMPLE-AES")
                        || upper.contains("METHOD=AES-128")
                        || upper.contains("METHOD=CTR") {
                        continue
                    }
                } else {
                    continue
                }
            }

            let container = selected.isHLS ? (forDownload ? selected.fileExtension.uppercased() : "HLS") : selected.fileExtension.uppercased()
            let info = AudioStreamMetadata(
                codec: selected.codecName,
                container: container,
                bitrateKbps: selected.estimatedBitrateKbps,
                sampleRateHz: 44100,
                channels: 2,
                isOffline: false
            )
            return DownloadableAudioSource(
                url: finalURL,
                fileExtension: selected.fileExtension,
                userAgent: Self.desktopUserAgent,
                audioInfo: info,
                isHLS: selected.isHLS
            )
        }
        return nil
    }

    // MARK: - API v2 Transport & Public Client ID Discovery

    private func apiRequest(path: String, queryItems: [URLQueryItem], retryOnAuthFailure: Bool = true) async throws -> Data {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api-v2.soundcloud.com"
        components.path = path
        components.queryItems = queryItems
        guard let url = components.url else { throw SoundCloudError.trackNotFound }
        return try await apiRequest(absoluteURL: url, retryOnAuthFailure: retryOnAuthFailure)
    }

    private func apiRequest(absoluteURL: URL, retryOnAuthFailure: Bool = true) async throws -> Data {
        guard absoluteURL.scheme?.lowercased() == "https",
              absoluteURL.host?.lowercased() == "api-v2.soundcloud.com",
              var components = URLComponents(url: absoluteURL, resolvingAgainstBaseURL: false) else {
            throw SoundCloudError.trackNotFound
        }
        let clientID = try await resolveClientID()
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "client_id" }
        items.append(URLQueryItem(name: "client_id", value: clientID))
        components.queryItems = items
        guard let url = components.url else { throw SoundCloudError.trackNotFound }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://soundcloud.com", forHTTPHeaderField: "Origin")
        request.setValue("https://soundcloud.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()

        guard let http = response as? HTTPURLResponse else {
            throw SoundCloudError.requestFailed(0)
        }
        if (http.statusCode == 401 || http.statusCode == 403), retryOnAuthFailure {
            cachedClientID = nil
            clientIDFetchedAt = nil
            clientIDTask = nil
            return try await apiRequest(absoluteURL: absoluteURL, retryOnAuthFailure: false)
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 404 { throw SoundCloudError.trackNotFound }
            throw SoundCloudError.requestFailed(http.statusCode)
        }
        return data
    }

    private func resolveClientID() async throws -> String {
        if let cachedClientID,
           let fetchedAt = clientIDFetchedAt,
           Date().timeIntervalSince(fetchedAt) < clientIDTTL {
            return cachedClientID
        }
        // Coalesce concurrent cold-start discovery calls so searchTracks + searchArtists never scrape SoundCloud twice.
        if let existingTask = clientIDTask {
            return try await existingTask.value
        }
        let task = Task { [weak self] () throws -> String in
            guard let self else { throw SoundCloudError.clientIDUnavailable }
            return try await self.discoverClientID()
        }
        clientIDTask = task
        defer { clientIDTask = nil }
        return try await task.value
    }

    private func discoverClientID() async throws -> String {
        let landingPages = [
            "https://soundcloud.com",
            "https://soundcloud.com/discover"
        ]
        var scriptURLs: [URL] = []

        for page in landingPages {
            guard let pageURL = URL(string: page) else { continue }
            var req = URLRequest(url: pageURL)
            req.timeoutInterval = 15
            req.setValue(Self.desktopUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
            req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            guard let (htmlData, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let html = String(data: htmlData, encoding: .utf8) else {
                try Task.checkCancellation()
                continue
            }
            try Task.checkCancellation()

            if let inline = SoundCloudParser.extractClientID(fromScriptText: html) {
                cachedClientID = inline
                clientIDFetchedAt = Date()
                return inline
            }

            let foundScripts = SoundCloudParser.extractScriptURLs(fromHTML: html)
            if !foundScripts.isEmpty {
                scriptURLs = foundScripts
                break
            }
        }

        guard !scriptURLs.isEmpty else {
            throw SoundCloudError.clientIDUnavailable
        }

        // Scan ALL discovered desktop JS asset bundles (reversed first, since SoundCloud typically places app config late)
        // in bounded concurrent batches of 4 so we find the client_id quickly regardless of bundle reordering.
        let ordered = Array(scriptURLs.reversed())
        let batchSize = 4
        let urlSession = self.session
        let ua = Self.desktopUserAgent

        for startIndex in stride(from: 0, to: ordered.count, by: batchSize) {
            try Task.checkCancellation()
            let endIndex = min(startIndex + batchSize, ordered.count)
            let batch = Array(ordered[startIndex..<endIndex])

            let batchMatch: String? = await withTaskGroup(of: String?.self) { group in
                for scriptURL in batch {
                    group.addTask {
                        var scriptReq = URLRequest(url: scriptURL)
                        scriptReq.timeoutInterval = 12
                        scriptReq.setValue(ua, forHTTPHeaderField: "User-Agent")
                        guard let (jsData, jsResp) = try? await urlSession.data(for: scriptReq),
                              let jsHTTP = jsResp as? HTTPURLResponse, (200..<300).contains(jsHTTP.statusCode),
                              jsData.count <= 6_000_000,
                              let jsText = String(data: jsData, encoding: .utf8) else {
                            return nil
                        }
                        return SoundCloudParser.extractClientID(fromScriptText: jsText)
                    }
                }
                for await result in group {
                    if let found = result {
                        group.cancelAll()
                        return found
                    }
                }
                return nil
            }

            if let found = batchMatch {
                cachedClientID = found
                clientIDFetchedAt = Date()
                return found
            }
        }
        throw SoundCloudError.clientIDUnavailable
    }
}
