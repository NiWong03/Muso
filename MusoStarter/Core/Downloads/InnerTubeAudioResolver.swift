import Foundation

/// Parses YouTube InnerTube player responses and visitor data for direct, cipher-free audio downloads.
@MainActor
enum InnerTubeAudioParser {
    nonisolated static func extractVisitorData(fromSwJsData data: Data) -> String? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix(")]}'") {
            text = String(text.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let cleanData = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: cleanData) else {
            return nil
        }
        return findVisitorData(in: json)
    }

    nonisolated static func extractResponseVisitorData(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let context = json["responseContext"] as? [String: Any],
              let visitor = context["visitorData"] as? String,
              isValidVisitorData(visitor) else {
            return nil
        }
        return visitor
    }

    nonisolated static func parseDownloadableSource(from data: Data, userAgent: String) -> DownloadableAudioSource? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let playability = json["playabilityStatus"] as? [String: Any],
           let status = playability["status"] as? String,
           status != "OK" {
            return nil
        }
        guard let streaming = json["streamingData"] as? [String: Any] else { return nil }

        let adaptive = streaming["adaptiveFormats"] as? [[String: Any]] ?? []
        let muxed = streaming["formats"] as? [[String: Any]] ?? []
        let allFormats = adaptive + muxed

        struct Candidate {
            let url: URL
            let mime: String
            let bitrate: Int
            let itag: Int
            let hasAudioMetadata: Bool
            let isDefaultTrack: Bool
        }

        let directCandidates: [Candidate] = allFormats.compactMap { row in
            guard row["signatureCipher"] == nil, row["cipher"] == nil,
                  let rawURL = row["url"] as? String,
                  let url = URL(string: rawURL),
                  DownloadPathSanitizer.validateHTTPS(url),
                  let mime = (row["mimeType"] as? String)?.lowercased() else {
                return nil
            }
            let avgBitrate = (row["averageBitrate"] as? NSNumber)?.intValue
            let bitrate = avgBitrate ?? (row["bitrate"] as? NSNumber)?.intValue ?? 0
            let itag = (row["itag"] as? NSNumber)?.intValue ?? 0
            let channels = (row["audioChannels"] as? NSNumber)?.intValue ?? 0
            let hasAudioMetadata = row["audioQuality"] != nil || channels > 0
            let audioTrack = row["audioTrack"] as? [String: Any]
            let isDefaultTrack = (audioTrack?["audioIsDefault"] as? Bool) ?? true
            return Candidate(
                url: url,
                mime: mime,
                bitrate: bitrate,
                itag: itag,
                hasAudioMetadata: hasAudioMetadata,
                isDefaultTrack: isDefaultTrack
            )
        }

        // Prefer natively playable audio-only M4A (AAC in MP4 container) at highest bitrate.
        let m4aAudio = directCandidates.filter { $0.mime.hasPrefix("audio/mp4") }
        let defaultAudio = m4aAudio.filter(\.isDefaultTrack)
        let audioPool = defaultAudio.isEmpty ? m4aAudio : defaultAudio
        if let bestAudio = audioPool.max(by: { $0.bitrate < $1.bitrate }) {
            return DownloadableAudioSource(url: bestAudio.url, fileExtension: "m4a", userAgent: userAgent)
        }

        // Fallback to lowest-bitrate natively playable progressive MP4 containing audio.
        let muxedMP4 = directCandidates.filter { item in
            guard item.mime.hasPrefix("video/mp4") else { return false }
            return item.hasAudioMetadata || item.itag == 18 || item.itag == 22
        }
        if let smallestMuxed = muxedMP4.min(by: { $0.bitrate < $1.bitrate }) {
            return DownloadableAudioSource(url: smallestMuxed.url, fileExtension: "mp4", userAgent: userAgent)
        }

        return nil
    }

    nonisolated private static func findVisitorData(in value: Any) -> String? {
        if let str = value as? String {
            return isValidVisitorData(str) ? str : nil
        }
        if let array = value as? [Any] {
            for item in array {
                if let match = findVisitorData(in: item) { return match }
            }
        } else if let dict = value as? [String: Any] {
            for key in dict.keys.sorted() {
                if let child = dict[key], let match = findVisitorData(in: child) { return match }
            }
        }
        return nil
    }

    nonisolated private static func isValidVisitorData(_ value: String) -> Bool {
        value.count >= 10 && value.range(of: "^Cg[ts]", options: .regularExpression) != nil
    }
}

/// Resolves direct progressive audio URLs using YouTube's VISIONOS InnerTube client chain,
/// avoiding JavaScript signature-cipher failures and the ~1 MB 403 cutoff on iOS/Android clients.
actor InnerTubeAudioResolver {
    static let shared = InnerTubeAudioResolver()

    private struct ClientProfile: Sendable {
        let clientVersion: String
        let osVersion: String
        let userAgent: String
        let origin: String
    }

    private static let profiles: [ClientProfile] = [
        ClientProfile(
            clientVersion: "1.02",
            osVersion: "2.3.21O5565d",
            userAgent: "com.google.ios.youtube/1.02 (RealityDevice17,1; U; visionOS 2_3)",
            origin: "https://music.youtube.com"
        ),
        ClientProfile(
            clientVersion: "1.04",
            osVersion: "26.6.0.23O770",
            userAgent: "com.google.visionos.youtube/1.04(RealityDevice17,1; U; CPU visionOS 26_6_0 like Mac OS X; US)",
            origin: "https://music.youtube.com"
        ),
        ClientProfile(
            clientVersion: "1.02",
            osVersion: "26.5.23O471",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            origin: "https://www.youtube.com"
        ),
        ClientProfile(
            clientVersion: "1.02",
            osVersion: "2.3.21O5565d",
            userAgent: "com.google.ios.youtube/1.02 (RealityDevice17,1; U; visionOS 2_3)",
            origin: "https://www.youtube.com"
        )
    ]

    private let session: URLSession
    private var cachedVisitorData: String?

    init(session: URLSession = .shared) {
        self.session = session
    }

    func downloadableAudioSource(forVideoID videoID: String) async throws -> DownloadableAudioSource? {
        guard let safeID = DownloadPathSanitizer.sanitizedTrackID(videoID) else {
            throw DownloadError.invalidTrackID
        }
        let visitor = await fetchVisitorDataIfNeeded()
        let region = Locale.current.region?.identifier ?? "US"

        for profile in Self.profiles {
            try Task.checkCancellation()
            if let source = try await requestStream(
                videoID: safeID,
                profile: profile,
                visitorData: visitor,
                region: region
            ) {
                return source
            }
        }
        return nil
    }

    private func fetchVisitorDataIfNeeded() async -> String? {
        if let cachedVisitorData { return cachedVisitorData }
        guard let url = URL(string: "https://music.youtube.com/sw.js_data") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let visitor = InnerTubeAudioParser.extractVisitorData(fromSwJsData: data) else {
                return nil
            }
            cachedVisitorData = visitor
            return visitor
        } catch {
            return nil
        }
    }

    private func requestStream(
        videoID: String,
        profile: ClientProfile,
        visitorData: String?,
        region: String
    ) async throws -> DownloadableAudioSource? {
        guard let url = URL(string: "\(profile.origin)/youtubei/v1/player?prettyPrint=false"),
              DownloadPathSanitizer.validateHTTPS(url) else {
            return nil
        }

        var clientPayload: [String: Any] = [
            "clientName": "VISIONOS",
            "clientVersion": profile.clientVersion,
            "osName": "visionOS",
            "osVersion": profile.osVersion,
            "deviceMake": "Apple",
            "deviceModel": "RealityDevice17,1",
            "hl": "en",
            "gl": region
        ]
        if let visitorData {
            clientPayload["visitorData"] = visitorData
        }

        let body: [String: Any] = [
            "context": ["client": clientPayload],
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]

        guard let encodedBody = try? JSONSerialization.data(withJSONObject: body) else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = encodedBody
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("101", forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(profile.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("1", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue(profile.origin, forHTTPHeaderField: "Origin")
        request.setValue(profile.origin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(profile.origin)/", forHTTPHeaderField: "Referer")
        if let visitorData {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }

        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                return nil
            }
            if cachedVisitorData == nil,
               let freshVisitor = InnerTubeAudioParser.extractResponseVisitorData(from: data) {
                cachedVisitorData = freshVisitor
            }
            return InnerTubeAudioParser.parseDownloadableSource(from: data, userAgent: profile.userAgent)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }
}
