import Foundation
import Combine

/// Central playback & catalog coordinator shared by Siri (AppIntents + INPlayMediaIntent),
/// Apple Watch (WatchConnectivity), CarPlay (CPTemplateApplicationSceneDelegate), and deep links.
@MainActor
final class MusoPlaybackHub {
    static let shared = MusoPlaybackHub()

    weak var player: AVPlayerService?
    weak var library: LibraryStore?
    weak var history: ListeningHistoryStore?
    weak var downloads: DownloadManager?
    weak var auth: GoogleAuthStore?

    /// Unified search resolver returning tracks from YouTube and/or SoundCloud.
    var searchTracks: ((String, String?) async -> [MusicVideo])?
    var loadArtistProfile: ((ArtistSummary) async throws -> ArtistProfile)?
    var onOpenPlayerRequested: (() -> Void)?
    private var pendingLaunchAction: (@MainActor () -> Void)?

    private init() {}

    func configure(
        player: AVPlayerService,
        library: LibraryStore,
        history: ListeningHistoryStore,
        downloads: DownloadManager,
        auth: GoogleAuthStore,
        searchTracks: @escaping (String, String?) async -> [MusicVideo],
        loadArtistProfile: ((ArtistSummary) async throws -> ArtistProfile)? = nil
    ) {
        self.player = player
        self.library = library
        self.history = history
        self.downloads = downloads
        self.auth = auth
        self.searchTracks = searchTracks
        self.loadArtistProfile = loadArtistProfile
        WatchConnectivityManager.shared.activate()
        WatchConnectivityManager.shared.publishSnapshot()
        CarPlaySceneDelegate.refreshIfConnected()
        if let pending = pendingLaunchAction {
            pendingLaunchAction = nil
            pending()
        }
    }

    /// Runs an intent/deep-link playback action immediately if the player is configured,
    /// or queues it to execute as soon as cold-launch setup finishes.
    func enqueueOrRun(_ action: @escaping @MainActor () -> Void) {
        if player != nil {
            action()
        } else {
            pendingLaunchAction = action
        }
    }

    @discardableResult
    func playPlaylist(identifier: String, fallbackName: String? = nil) -> Bool {
        if identifier == YouTubeSyncService.likedPlaylistIdentifier {
            return playLikedSongs()
        }
        if let uuid = UUID(uuidString: identifier), playPlaylist(id: uuid) {
            return true
        }
        if let fallbackName, !fallbackName.isEmpty, let playlists = library?.playlists {
            let cleaned = Self.cleanedPlaylistQuery(fallbackName)
            if let matched = playlists.first(where: {
                $0.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame
            }) ?? playlists.first(where: {
                !cleaned.isEmpty && $0.name.localizedCaseInsensitiveContains(cleaned)
            }) {
                return playPlaylist(id: matched.id)
            }
        }
        return false
    }

    func notifyStateChanged() {
        WatchConnectivityManager.shared.publishSnapshot()
        CarPlaySceneDelegate.refreshIfConnected()
    }

    /// Searches local playlists (including Liked Songs), offline downloads, local files, and online catalogs (YouTube / SoundCloud) and starts playback.
    @discardableResult
    func playQuery(_ rawQuery: String, source: String? = nil) async -> Bool {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let player else { return false }

        let normalizedPlaylistQuery = Self.cleanedPlaylistQuery(query)

        // 1. Check Liked Songs playlist match.
        if source == nil || source == "all" {
            let lowered = normalizedPlaylistQuery.lowercased()
            if ["liked", "liked songs", "my liked songs", "favorites", "favourites"].contains(lowered) {
                if playLikedSongs() { return true }
            }
        }

        // 2. Check exact or close playlist name match in user's library first.
        if source == nil || source == "all", let playlists = library?.playlists {
            let matched = playlists.first(where: {
                $0.name.localizedCaseInsensitiveCompare(normalizedPlaylistQuery) == .orderedSame
            }) ?? playlists.first(where: {
                !normalizedPlaylistQuery.isEmpty && $0.name.localizedCaseInsensitiveContains(normalizedPlaylistQuery)
            })
            if let playlist = matched, !playlist.tracks.isEmpty {
                player.playVideos(playlist.tracks)
                onOpenPlayerRequested?()
                notifyStateChanged()
                return true
            }
        }

        // 3. Check direct SoundCloud URL.
        if let scURL = SoundCloudInput.trackURL(from: query),
           let scTrack = try? await SoundCloudService.shared.resolveTrack(from: scURL) {
            player.playVideo(scTrack)
            onOpenPlayerRequested?()
            notifyStateChanged()
            return true
        }

        // 4. Search online providers (YouTube / SoundCloud).
        if let results = await searchTracks?(query, source), !results.isEmpty {
            player.playVideos(results)
            onOpenPlayerRequested?()
            notifyStateChanged()
            return true
        }

        // 5. Offline fallback: match downloaded songs or imported local files.
        let offlinePool = (downloads?.tracks.map(\.video) ?? []) + LocalAudioLibraryStore.shared.tracks.map(\.asMusicVideo)
        let localMatches = offlinePool.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.channelTitle.localizedCaseInsensitiveContains(query)
        }
        if !localMatches.isEmpty {
            player.playVideos(localMatches)
            onOpenPlayerRequested?()
            notifyStateChanged()
            return true
        }
        return false
    }

    @discardableResult
    func playLikedSongs(shuffled: Bool = false, startAt index: Int = 0) -> Bool {
        guard let player else { return false }
        let tracks = YouTubeSyncService.shared.likedTracks
        guard !tracks.isEmpty else { return false }
        if shuffled {
            player.playVideosShuffled(tracks)
        } else {
            let safeIndex = min(max(0, index), tracks.count - 1)
            player.playVideos(tracks, startAt: safeIndex)
        }
        onOpenPlayerRequested?()
        notifyStateChanged()
        return true
    }

    @discardableResult
    func playPlaylist(id: UUID, shuffled: Bool = false, startAt index: Int = 0) -> Bool {
        guard let player,
              let playlist = library?.playlists.first(where: { $0.id == id }),
              !playlist.tracks.isEmpty else { return false }
        let tracks = playlist.tracks
        if shuffled {
            player.playVideosShuffled(tracks)
        } else {
            let safeIndex = min(max(0, index), tracks.count - 1)
            player.playVideos(tracks, startAt: safeIndex)
        }
        onOpenPlayerRequested?()
        notifyStateChanged()
        return true
    }

    @discardableResult
    func playDownloads(shuffled: Bool = false) -> Bool {
        guard let player else { return false }
        let tracks = (downloads?.tracks.map(\.video) ?? []) + LocalAudioLibraryStore.shared.tracks.map(\.asMusicVideo)
        guard !tracks.isEmpty else { return false }
        if shuffled {
            player.playVideosShuffled(tracks)
        } else {
            player.playVideos(tracks)
        }
        onOpenPlayerRequested?()
        notifyStateChanged()
        return true
    }

    func togglePlayPause() {
        guard let player else { return }
        if player.isPlaying { player.pause() } else { player.play() }
        notifyStateChanged()
    }

    func play() {
        player?.play()
        notifyStateChanged()
    }

    func pause() {
        player?.pause()
        notifyStateChanged()
    }

    func next() {
        player?.next()
        notifyStateChanged()
    }

    func previous() {
        player?.previous()
        notifyStateChanged()
    }

    func toggleShuffle() {
        player?.toggleShuffle()
        notifyStateChanged()
    }

    func cycleRepeat() {
        player?.cycleRepeatMode()
        notifyStateChanged()
    }

    func toggleLikeCurrent() {
        guard let entry = player?.queueStore.current else { return }
        let wasLiked = YouTubeSyncService.shared.isLiked(entry.video.id)
        ContentFilterAndRecsStore.shared.recordLike(entry.video, liked: !wasLiked)
        Task {
            await YouTubeSyncService.shared.toggleLike(video: entry.video, auth: auth)
            notifyStateChanged()
        }
    }

    func seek(to seconds: Double) {
        player?.seek(to: seconds)
        notifyStateChanged()
    }

    nonisolated static func cleanedPlaylistQuery(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["my playlist ", "playlist ", "the playlist "] {
            if text.lowercased().hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count))
                break
            }
        }
        for suffix in [" playlist", " mix"] {
            if text.lowercased().hasSuffix(suffix) {
                text = String(text.dropLast(suffix.count))
                break
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
