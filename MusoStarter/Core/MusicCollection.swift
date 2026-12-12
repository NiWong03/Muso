import Foundation

struct MusicCollection: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: String, Sendable { case album = "Album", playlist = "Playlist" }
    let id: String
    let title: String
    let subtitle: String
    let thumbnailURL: URL?
    let kind: Kind

    nonisolated init(id: String, title: String, subtitle: String, thumbnailURL: URL?, kind: Kind) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.kind = kind
    }
}

struct ArtistSummary: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let thumbnailURL: URL?

    nonisolated init(id: String, name: String, subtitle: String, thumbnailURL: URL?) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
    }
}

struct ArtistProfile: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let description: String
    let subscribers: String
    let thumbnailURL: URL?
    let topSongs: [MusicVideo]
    let albums: [MusicCollection]
    let relatedArtists: [ArtistSummary]

    nonisolated init(
        id: String,
        name: String,
        description: String,
        subscribers: String,
        thumbnailURL: URL?,
        topSongs: [MusicVideo],
        albums: [MusicCollection],
        relatedArtists: [ArtistSummary]
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.subscribers = subscribers
        self.thumbnailURL = thumbnailURL
        self.topSongs = topSongs
        self.albums = albums
        self.relatedArtists = relatedArtists
    }
}

/// Reads collection navigation, artist pages, and ordered track shelves from SDK transport responses.
enum MusicCollectionParser {
    private static func text(_ value: Any?) -> String {
        guard let object = value as? [String: Any] else { return "" }
        return (object["simpleText"] as? String ?? (object["runs"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined() ?? "").decodingHTMLEntities
    }

    private static func find(_ key: String, in value: Any) -> Any? {
        if let object = value as? [String: Any] {
            if let match = object[key] { return match }
            for name in object.keys.sorted() { if let match = find(key, in: object[name]!) { return match } }
        } else if let array = value as? [Any] {
            for child in array { if let match = find(key, in: child) { return match } }
        }
        return nil
    }

    static func collections(from data: Data) throws -> [MusicCollection] {
        let json = try JSONSerialization.jsonObject(with: data)
        if (json as? [String: Any])?["error"] != nil { throw MusicDiscoveryError.invalidResponse }
        var results: [MusicCollection] = []
        var seen = Set<String>()
        func walk(_ value: Any) {
            if let array = value as? [Any] { array.forEach(walk); return }
            guard let object = value as? [String: Any] else { return }
            if let card = object["musicCardShelfRenderer"] as? [String: Any] {
                let titleObject = card["title"]
                let endpoint = (card["onTap"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                    ?? (card["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                    ?? find("browseEndpoint", in: titleObject ?? [:]) as? [String: Any]
                if let endpoint, let id = endpoint["browseId"] as? String {
                    let pageType = find("pageType", in: endpoint) as? String ?? ""
                    let kind: MusicCollection.Kind?
                    if pageType == "MUSIC_PAGE_TYPE_ALBUM" || id.hasPrefix("MPRE") { kind = .album }
                    else if pageType == "MUSIC_PAGE_TYPE_PLAYLIST" || id.hasPrefix("VL") { kind = .playlist }
                    else { kind = nil }
                    let title = text(titleObject)
                    if let kind, !title.isEmpty, seen.insert(id).inserted {
                        let thumbs = find("thumbnails", in: card["thumbnail"] ?? [:]) as? [[String: Any]] ?? []
                        results.append(MusicCollection(
                            id: id,
                            title: title,
                            subtitle: text(card["subtitle"]),
                            thumbnailURL: (thumbs.last?["url"] as? String).flatMap(URL.init(string:)),
                            kind: kind
                        ))
                    }
                }
                if let contents = card["contents"] { walk(contents) }
                return
            }
            for name in ["musicResponsiveListItemRenderer", "musicTwoRowItemRenderer"] {
                if let row = object[name] as? [String: Any] {
                    let columns = (row["flexColumns"] as? [[String: Any]] ?? []).compactMap { $0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] }
                    let titleObject = row["title"] ?? columns.first?["text"]
                    // Only the row/title destination identifies a collection, not artist/album bylines on songs.
                    let endpoint = (row["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                        ?? find("browseEndpoint", in: titleObject ?? [:]) as? [String: Any]
                    guard let endpoint, let id = endpoint["browseId"] as? String else { return }
                    let pageType = find("pageType", in: endpoint) as? String ?? ""
                    let kind: MusicCollection.Kind
                    if pageType == "MUSIC_PAGE_TYPE_ALBUM" || id.hasPrefix("MPRE") { kind = .album }
                    else if pageType == "MUSIC_PAGE_TYPE_PLAYLIST" || id.hasPrefix("VL") { kind = .playlist }
                    else { return }
                    let title = text(titleObject)
                    guard !title.isEmpty, seen.insert(id).inserted else { return }
                    let thumbs = find("thumbnails", in: row["thumbnail"] ?? [:]) as? [[String: Any]] ?? []
                    results.append(MusicCollection(id: id, title: title,
                        subtitle: text(row["subtitle"] ?? (columns.count > 1 ? columns[1]["text"] : nil)),
                        thumbnailURL: (thumbs.last?["url"] as? String).flatMap(URL.init(string:)), kind: kind))
                    return
                }
            }
            for key in object.keys.sorted() { walk(object[key]!) }
        }
        walk(json)
        return results
    }

    static func artists(from data: Data) throws -> [ArtistSummary] {
        let json = try JSONSerialization.jsonObject(with: data)
        if (json as? [String: Any])?["error"] != nil { throw MusicDiscoveryError.invalidResponse }
        var results: [ArtistSummary] = []
        var seen = Set<String>()
        func isArtistOrChannel(pageType: String, id: String) -> Bool {
            pageType == "MUSIC_PAGE_TYPE_ARTIST"
                || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL"
                || (pageType.isEmpty && id.hasPrefix("UC"))
        }
        func walk(_ value: Any) {
            if let array = value as? [Any] { array.forEach(walk); return }
            guard let object = value as? [String: Any] else { return }
            if let card = object["musicCardShelfRenderer"] as? [String: Any] {
                let titleObject = card["title"]
                let endpoint = (card["onTap"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                    ?? (card["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                    ?? find("browseEndpoint", in: titleObject ?? [:]) as? [String: Any]
                if let endpoint, let id = endpoint["browseId"] as? String {
                    let pageType = find("pageType", in: endpoint) as? String ?? ""
                    let title = text(titleObject)
                    if isArtistOrChannel(pageType: pageType, id: id), !title.isEmpty, seen.insert(id).inserted {
                        let thumbs = find("thumbnails", in: card["thumbnail"] ?? [:]) as? [[String: Any]] ?? []
                        results.append(ArtistSummary(
                            id: id,
                            name: title,
                            subtitle: text(card["subtitle"]),
                            thumbnailURL: (thumbs.last?["url"] as? String).flatMap(URL.init(string:))
                        ))
                    }
                }
                if let contents = card["contents"] { walk(contents) }
                return
            }
            for name in ["musicResponsiveListItemRenderer", "musicTwoRowItemRenderer"] {
                if let row = object[name] as? [String: Any] {
                    let columns = (row["flexColumns"] as? [[String: Any]] ?? []).compactMap { $0["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] }
                    let titleObject = row["title"] ?? columns.first?["text"]
                    let endpoint = (row["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                        ?? find("browseEndpoint", in: titleObject ?? [:]) as? [String: Any]
                    guard let endpoint, let id = endpoint["browseId"] as? String else { return }
                    let pageType = find("pageType", in: endpoint) as? String ?? ""
                    guard isArtistOrChannel(pageType: pageType, id: id) else { return }
                    let title = text(titleObject)
                    guard !title.isEmpty, seen.insert(id).inserted else { return }
                    let thumbs = find("thumbnails", in: row["thumbnail"] ?? [:]) as? [[String: Any]] ?? []
                    results.append(ArtistSummary(
                        id: id,
                        name: title,
                        subtitle: text(row["subtitle"] ?? (columns.count > 1 ? columns[1]["text"] : nil)),
                        thumbnailURL: (thumbs.last?["url"] as? String).flatMap(URL.init(string:))
                    ))
                    return
                }
            }
            for key in object.keys.sorted() { walk(object[key]!) }
        }
        walk(json)
        return results
    }

    static func artistProfile(id: String, fallbackName: String, from data: Data) throws -> ArtistProfile {
        let json = try JSONSerialization.jsonObject(with: data)
        if (json as? [String: Any])?["error"] != nil { throw MusicDiscoveryError.invalidResponse }

        let header = (find("musicImmersiveHeaderRenderer", in: json) as? [String: Any])
            ?? (find("musicVisualHeaderRenderer", in: json) as? [String: Any])
            ?? (find("musicHeaderRenderer", in: json) as? [String: Any])
            ?? [:]
        let parsedName = text(header["title"])
        let description = text(header["description"])
        let subButton = find("subscribeButtonRenderer", in: header) as? [String: Any]
        let subscribers = text(subButton?["subscriberCountText"] ?? subButton?["shortSubscriberCountText"])
        let headerThumbs = find("thumbnails", in: header["thumbnail"] ?? [:]) as? [[String: Any]] ?? []
        let thumbURL = (headerThumbs.last?["url"] as? String).flatMap(URL.init(string:))

        let topSongs = (try? MusicResponseParser.videos(from: data)) ?? []
        let albums = (try? collections(from: data)) ?? []
        let related = ((try? artists(from: data)) ?? []).filter { $0.id != id }

        return ArtistProfile(
            id: id,
            name: parsedName.isEmpty ? fallbackName : parsedName,
            description: description,
            subscribers: subscribers,
            thumbnailURL: thumbURL ?? topSongs.first?.thumbnailURL,
            topSongs: Array(topSongs.prefix(25)),
            albums: albums,
            relatedArtists: Array(related.prefix(12))
        )
    }

    static func tracks(from data: Data) throws -> (videos: [MusicVideo], continuation: String?) {
        let json = try JSONSerialization.jsonObject(with: data)
        if (json as? [String: Any])?["error"] != nil { throw MusicDiscoveryError.invalidResponse }
        // Scope to the track shelf so album suggestions never become album tracks.
        let shelf = find("musicPlaylistShelfRenderer", in: json)
            ?? find("musicPlaylistShelfContinuation", in: json)
            ?? find("musicShelfContinuation", in: json)
            ?? find("musicShelfRenderer", in: json)
            ?? find("appendContinuationItemsAction", in: json)
        guard let shelf else { return ([], nil) }
        let scoped = try JSONSerialization.data(withJSONObject: shelf)
        let token = find("continuation", in: shelf) as? String
            ?? (find("continuationCommand", in: shelf) as? [String: Any])?["token"] as? String
        return (try MusicResponseParser.videos(from: scoped, deduplicate: false), token)
    }
}
