import Foundation

/// Accepts only a single YouTube video, never arbitrary hosts or playlist IDs.
enum YouTubeVideoInput {
    nonisolated static func videoID(from input: String) -> String? {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if validID(input) { return input }
        let candidate = input.contains("://") ? input : "https://" + input
        guard let url = URLComponents(string: candidate),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        let id: String?
        switch host {
        case "youtu.be", "www.youtu.be":
            id = parts.count == 1 ? parts.first : nil
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com", "www.youtube-nocookie.com":
            if url.path == "/watch" {
                id = url.queryItems?.first(where: { $0.name == "v" })?.value
            } else if parts.count == 2, ["shorts", "embed", "live"].contains(parts[0]) {
                id = parts[1]
            } else { id = nil }
        default: return nil
        }
        guard let id, validID(id) else { return nil }
        return id
    }

    nonisolated private static func validID(_ value: String) -> Bool {
        value.utf8.count == 11 && value.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil
    }
}

/// Upgrades low-resolution YouTube Music, YouTube, and SoundCloud cover artwork URLs to crisp high-resolution variants.
enum ArtworkURLUpgrader {
    /// Returns a high-resolution HTTPS artwork URL for Google/YouTube Music (`lh3.googleusercontent.com` / `yt3.ggpht.com`)
    /// and SoundCloud (`sndcdn.com`) URLs. Leaves other URLs intact.
    nonisolated static func highResolutionURL(for url: URL?) -> URL? {
        guard let url else { return nil }
        guard let host = url.host?.lowercased() else { return url }

        // Upgrade Google / YouTube Music dynamic cover art (e.g. =w60-h60-l90-rj -> =w1080-h1080-l90-rj).
        if host.hasSuffix("googleusercontent.com") || host.hasSuffix("ggpht.com") {
            var raw = url.absoluteString
            if raw.hasPrefix("http://") {
                raw = "https://" + raw.dropFirst("http://".count)
            }
            let pattern = #"=(?:w\d+-h\d+|s\d+)[^/\s]*$"#
            if raw.range(of: pattern, options: .regularExpression) != nil {
                let upgraded = raw.replacingOccurrences(
                    of: pattern,
                    with: "=w1080-h1080-l90-rj",
                    options: .regularExpression
                )
                return URL(string: upgraded) ?? url
            }
            return URL(string: raw) ?? url
        }

        // Upgrade SoundCloud small thumbnails to 500x500 (reliably served across all SoundCloud tracks).
        if host.hasSuffix("sndcdn.com") {
            var raw = url.absoluteString
            if raw.hasPrefix("http://") {
                raw = "https://" + raw.dropFirst("http://".count)
            }
            for token in ["-large.", "-t200x200.", "-t300x300.", "-small.", "-badge."] {
                if raw.contains(token) {
                    raw = raw.replacingOccurrences(of: token, with: "-t500x500.")
                    break
                }
            }
            return URL(string: raw) ?? url
        }

        return url
    }

    /// Returns ordered candidate URLs for YouTube `i.ytimg.com` thumbnails (maxres -> sd -> original)
    /// so image loaders can fetch 1280x720 HD artwork with automatic fallback if maxresdefault returns 404.
    nonisolated static func ytimgFallbackCandidates(for url: URL) -> [URL] {
        guard let host = url.host?.lowercased(), host.hasSuffix("ytimg.com") else {
            return [url]
        }
        let raw = url.absoluteString
        let lowNames = ["default.jpg", "mqdefault.jpg", "hqdefault.jpg", "sddefault.jpg"]
        guard let matched = lowNames.first(where: { raw.hasSuffix("/" + $0) }) else {
            return [url]
        }
        let prefix = String(raw.dropLast(matched.count))
        var candidates: [URL] = []
        for variant in ["maxresdefault.jpg", "sddefault.jpg", "hqdefault.jpg"] {
            if let candidate = URL(string: prefix + variant), !candidates.contains(candidate) {
                candidates.append(candidate)
            }
        }
        if !candidates.contains(url) {
            candidates.append(url)
        }
        return candidates
    }
}
