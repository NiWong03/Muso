import Foundation
import Combine
import AppIntents

/// Two-way YouTube Music library synchronization via the official YouTube Data API v3 over HTTPS.
@MainActor
final class YouTubeSyncService: ObservableObject {
    static let shared = YouTubeSyncService()

    @Published private(set) var likedVideoIDs: Set<String> = []
    @Published private(set) var likedTracks: [MusicVideo] = []
    @Published private(set) var isSyncing = false
    @Published var lastStatusMessage: String?

    private let defaults: UserDefaults
    private var accountID: String?
    private var likedKey: String { "muso.likedVideoIDs.\(accountID ?? "guest")" }
    private var likedTracksKey: String { "muso.likedTracks.\(accountID ?? "guest")" }
    nonisolated private static let activeAccountKey = "muso.liked.activeAccount"
    nonisolated static let likedPlaylistIdentifier = "liked-songs"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restore()
    }

    func switchAccount(_ userID: String?) {
        accountID = userID
        defaults.set(userID, forKey: Self.activeAccountKey)
        restore()
    }

    func seedLikedVideos(_ videos: [MusicVideo]) {
        guard !videos.isEmpty else { return }
        var changed = false
        var existingIDs = Set(likedTracks.map(\.id))
        for video in videos {
            if likedVideoIDs.insert(video.id).inserted {
                changed = true
            }
            if existingIDs.insert(video.id).inserted {
                likedTracks.append(video)
                changed = true
            }
        }
        if changed {
            persist()
            MusoPlaybackHub.shared.notifyStateChanged()
        }
    }

    func isLiked(_ videoID: String) -> Bool {
        likedVideoIDs.contains(videoID)
    }

    /// Toggles Like status in the Liked Songs playlist locally and syncs to YouTube via `videos/rate` when signed in with write scope.
    func toggleLike(video: MusicVideo, auth: GoogleAuthStore?) async {
        let shouldLike = !likedVideoIDs.contains(video.id)
        if shouldLike {
            likedVideoIDs.insert(video.id)
            likedTracks.removeAll { $0.id == video.id }
            likedTracks.insert(video, at: 0)
            if AudioPreferencesStore.shared.autoDownloadLikedSongs,
               !LocalAudioLibraryStore.shared.isLocalTrackID(video.id) {
                DownloadManager.shared.download(video)
            }
        } else {
            likedVideoIDs.remove(video.id)
            likedTracks.removeAll { $0.id == video.id }
        }
        persist()
        MusoPlaybackHub.shared.notifyStateChanged()

        guard let auth,
              auth.isSignedIn,
              !video.id.hasPrefix("local_"),
              !SoundCloudInput.isSoundCloudID(video.id) else { return }
        if !auth.hasWriteScope {
            lastStatusMessage = shouldLike
                ? "Added to Liked Songs. Enable YouTube Write Sync in Account to sync to YouTube."
                : "Removed from Liked Songs."
            return
        }
        do {
            guard let token = try await auth.accessToken() else { return }
            try await Self.rateVideo(videoID: video.id, rating: shouldLike ? "like" : "none", accessToken: token)
            lastStatusMessage = shouldLike ? "Liked on Muso & YouTube Music" : "Removed like from Muso & YouTube Music"
        } catch {
            lastStatusMessage = "Saved to Liked Songs locally; YouTube sync failed: \(error.localizedDescription)"
        }
    }

    func removeFromLiked(videoID: String, auth: GoogleAuthStore? = nil) async {
        guard let existing = likedTracks.first(where: { $0.id == videoID }) else {
            likedVideoIDs.remove(videoID)
            persist()
            MusoPlaybackHub.shared.notifyStateChanged()
            return
        }
        await toggleLike(video: existing, auth: auth)
    }

    nonisolated static func likedTracksForCurrentAccount(defaults: UserDefaults = .standard) -> [MusicVideo] {
        let userID = defaults.string(forKey: activeAccountKey)
        let key = "muso.likedTracks.\(userID ?? "guest")"
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([MusicVideo].self, from: data)) ?? []
    }

    /// Exports a local Muso playlist to the signed-in user's YouTube Music account as a private playlist.
    func exportPlaylistToYouTube(_ playlist: UserPlaylist, auth: GoogleAuthStore) async -> String {
        guard auth.isSignedIn else { return "Sign in with Google first to sync playlists to YouTube." }
        if !auth.hasWriteScope {
            let granted = await auth.requestWriteAccess()
            guard granted else { return "YouTube write permission is required to create playlists." }
        }
        isSyncing = true
        defer { isSyncing = false }

        do {
            guard let token = try await auth.accessToken() else { return "Google session expired." }
            let ytTracks = playlist.tracks.filter { !$0.id.hasPrefix("local_") && !SoundCloudInput.isSoundCloudID($0.id) }
            guard !ytTracks.isEmpty else { return "Playlist contains only local files; nothing to upload." }
            let playlistID = try await Self.createPlaylist(title: playlist.name, accessToken: token)
            var added = 0
            for track in ytTracks {
                if (try? await Self.insertPlaylistItem(playlistID: playlistID, videoID: track.id, accessToken: token)) != nil {
                    added += 1
                }
            }
            let msg = "Synced \"\(playlist.name)\" (\(added)/\(ytTracks.count) tracks) to YouTube."
            lastStatusMessage = msg
            return msg
        } catch {
            let msg = "YouTube playlist sync failed: \(error.localizedDescription)"
            lastStatusMessage = msg
            return msg
        }
    }

    /// Imports the signed-in user's YouTube playlists into the local LibraryStore.
    func importPlaylistsFromYouTube(into library: LibraryStore, auth: GoogleAuthStore) async -> String {
        guard auth.isSignedIn else { return "Sign in with Google first to import YouTube playlists." }
        isSyncing = true
        defer { isSyncing = false }

        do {
            guard let token = try await auth.accessToken() else { return "Google session expired." }
            let remote = try await Self.fetchUserPlaylists(accessToken: token)
            var importedCount = 0
            for item in remote {
                let tracks = (try? await Self.fetchPlaylistTracks(playlistID: item.id, accessToken: token)) ?? []
                guard !tracks.isEmpty else { continue }
                library.createOrImportPlaylist(name: item.title, tracks: tracks)
                importedCount += 1
            }
            let msg = importedCount > 0 ? "Imported \(importedCount) playlists from YouTube." : "No non-empty YouTube playlists found."
            lastStatusMessage = msg
            return msg
        } catch {
            let msg = "YouTube import failed: \(error.localizedDescription)"
            lastStatusMessage = msg
            return msg
        }
    }

    @discardableResult
    func mergeImportedLikes(_ tracks: [MusicVideo]) -> Int {
        guard !tracks.isEmpty else { return 0 }
        var existingIDs = Set(likedTracks.map(\.id))
        var added = 0
        for track in tracks where !track.id.isEmpty {
            likedVideoIDs.insert(track.id)
            if existingIDs.insert(track.id).inserted {
                likedTracks.append(track)
                added += 1
            }
        }
        if added > 0 {
            persist()
            MusoPlaybackHub.shared.notifyStateChanged()
        }
        return added
    }

    private func restore() {
        let storedIDs = Set(defaults.stringArray(forKey: likedKey) ?? [])
        if let data = defaults.data(forKey: likedTracksKey),
           let storedTracks = try? JSONDecoder().decode([MusicVideo].self, from: data) {
            likedTracks = storedTracks
            likedVideoIDs = storedIDs.union(storedTracks.map(\.id))
        } else {
            likedTracks = []
            likedVideoIDs = storedIDs
        }
    }

    private func persist() {
        defaults.set(Array(likedVideoIDs), forKey: likedKey)
        if let data = try? JSONEncoder().encode(likedTracks) {
            defaults.set(data, forKey: likedTracksKey)
        }
        MusoAppShortcuts.updateAppShortcutParameters()
    }

    // MARK: - YouTube Data API v3 HTTPS Requests

    private struct RemotePlaylist: Sendable {
        let id: String
        let title: String
    }

    private static func rateVideo(videoID: String, rating: String, accessToken: String) async throws {
        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/videos/rate")!
        components.queryItems = [
            URLQueryItem(name: "id", value: videoID),
            URLQueryItem(name: "rating", value: rating)
        ]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw SyncError.requestFailed
        }
    }

    private static func createPlaylist(title: String, accessToken: String) async throws -> String {
        let url = URL(string: "https://www.googleapis.com/youtube/v3/playlists?part=snippet,status")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "snippet": ["title": title, "description": "Synced from Muso"],
            "status": ["privacyStatus": "private"]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw SyncError.requestFailed
        }
        return id
    }

    private static func insertPlaylistItem(playlistID: String, videoID: String, accessToken: String) async throws {
        let url = URL(string: "https://www.googleapis.com/youtube/v3/playlistItems?part=snippet")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "snippet": [
                "playlistId": playlistID,
                "resourceId": [
                    "kind": "youtube#video",
                    "videoId": videoID
                ]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw SyncError.requestFailed
        }
    }

    private static func fetchUserPlaylists(accessToken: String) async throws -> [RemotePlaylist] {
        let url = URL(string: "https://www.googleapis.com/youtube/v3/playlists?part=snippet&mine=true&maxResults=25")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            throw SyncError.requestFailed
        }
        return items.compactMap { item in
            guard let id = item["id"] as? String,
                  let snippet = item["snippet"] as? [String: Any],
                  let title = snippet["title"] as? String else { return nil }
            return RemotePlaylist(id: id, title: title)
        }
    }

    private static func fetchPlaylistTracks(playlistID: String, accessToken: String) async throws -> [MusicVideo] {
        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/playlistItems")!
        components.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "playlistId", value: playlistID),
            URLQueryItem(name: "maxResults", value: "50")
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else {
            throw SyncError.requestFailed
        }
        return items.compactMap { item in
            guard let snippet = item["snippet"] as? [String: Any],
                  let resource = snippet["resourceId"] as? [String: Any],
                  let videoID = resource["videoId"] as? String,
                  let title = snippet["title"] as? String,
                  title != "Deleted video", title != "Private video" else { return nil }
            let channel = (snippet["videoOwnerChannelTitle"] as? String)
                ?? (snippet["channelTitle"] as? String) ?? ""
            let thumbs = snippet["thumbnails"] as? [String: Any]
            let urlStr = ((thumbs?["high"] as? [String: Any])?["url"] as? String)
                ?? ((thumbs?["medium"] as? [String: Any])?["url"] as? String)
            return MusicVideo(id: videoID, title: title, channelTitle: channel, thumbnailURL: urlStr.flatMap(URL.init(string:)))
        }
    }

    enum SyncError: LocalizedError {
        case requestFailed
        var errorDescription: String? { "YouTube API request failed. Please try again." }
    }
}
