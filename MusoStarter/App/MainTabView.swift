import Foundation
import SwiftUI
import UIKit
import AppIntents

struct MainTabView: View {
    enum Tab: Int, Hashable { case home, search, library }
    @State private var selection: Tab = .home
    @State private var showsPlayer = false
    @StateObject private var library = LibraryStore()
    @StateObject private var appearance = AppearanceStore()
    private let downloads = DownloadManager.shared
    @StateObject private var auth: GoogleAuthStore
    @StateObject private var history: ListeningHistoryStore
    @StateObject private var player: AVPlayerService
    @StateObject private var home: HomeViewModel
    @StateObject private var search: SearchViewModel
    private let musicProvider: SDKMusicProvider

    init() {
        let auth = GoogleAuthStore()
        let history = ListeningHistoryStore()
        let accessTokenProvider: () async throws -> String? = { try await auth.accessToken() }
        let youtubeService = YouTubeService(accessTokenProvider: accessTokenProvider)
        DownloadManager.shared.configureResolver(youtubeService)
        let provider = SDKMusicProvider(accessToken: accessTokenProvider)
        let discovery = YouTubeDiscoveryService(
            provider: provider,
            soundCloudRelated: { trackID in
                try await SoundCloudService.shared.relatedTracks(for: trackID)
            }
        )
        let player = AVPlayerService(resolver: youtubeService)
        player.onPlayed = { [weak player] video in
            let dur = player?.duration ?? 0
            history.record(video, durationSeconds: dur > 15 ? dur : 180)
        }
        player.localAudioLookup = { id in
            DownloadManager.shared.localAudioURL(for: id) ?? LocalAudioLibraryStore.shared.audioURL(for: id)
        }
        player.localAudioInfoLookup = { id in
            DownloadManager.shared.localAudioInfo(for: id) ?? LocalAudioLibraryStore.shared.audioInfo(for: id)
        }
        player.localArtworkLookup = { id in
            DownloadManager.shared.localArtworkURL(for: id) ?? LocalAudioLibraryStore.shared.artworkURL(for: id)
        }
        player.autoplaySource = { [weak player] seed, excluded in
            if SoundCloudInput.isSoundCloudID(seed.id) {
                let scRelated = try await SoundCloudService.shared.relatedTracks(for: seed.id)
                let filtered = scRelated.filter { !excluded.contains($0.id) }
                return ContentFilterAndRecsStore.shared.rankRadioTracks(filtered)
            }
            let prior = player?.queueStore.radioExclusions ?? []
            let raw = try await discovery.recommendations(seeds: [seed] + prior, excluding: excluded)
            return ContentFilterAndRecsStore.shared.rankRadioTracks(raw)
        }
        self.musicProvider = provider
        _auth = StateObject(wrappedValue: auth)
        _history = StateObject(wrappedValue: history)
        _player = StateObject(wrappedValue: player)
        _home = StateObject(wrappedValue: HomeViewModel(discovery: discovery))
        _search = StateObject(
            wrappedValue: SearchViewModel(
                service: youtubeService,
                searchService: YouTubeSearchService(provider: provider),
                soundCloudSearch: { query in
                    try await SoundCloudService.shared.searchTracks(query: query)
                },
                soundCloudArtistSearch: { query in
                    try await SoundCloudService.shared.searchArtists(query: query)
                }
            )
        )
    }

    private func handleIncomingURL(_ url: URL) {
        guard url.scheme == "muso" else { return }
        if url.host == "liked" {
            if MusoPlaybackHub.shared.playLikedSongs() {
                selection = .library
                showsPlayer = true
            }
            return
        }
        if url.host == "downloads" {
            if MusoPlaybackHub.shared.playDownloads(shuffled: true) {
                showsPlayer = true
            }
            return
        }
        if url.host == "play",
           let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let query = components.queryItems?.first(where: { $0.name == "q" })?.value,
           !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let source = components.queryItems?.first(where: { $0.name == "source" })?.value
            Task { @MainActor in
                if await MusoPlaybackHub.shared.playQuery(query, source: source) {
                    showsPlayer = true
                }
            }
            return
        }
        guard url.host == "playlist",
              let idString = url.pathComponents.dropFirst().first else { return }
        if idString == YouTubeSyncService.likedPlaylistIdentifier {
            if MusoPlaybackHub.shared.playLikedSongs() {
                selection = .library
                showsPlayer = true
            }
            return
        }
        guard let id = UUID(uuidString: idString),
              let playlist = library.playlists.first(where: { $0.id == id }),
              !playlist.tracks.isEmpty else { return }
        selection = .library
        player.playVideos(playlist.tracks)
        showsPlayer = true
    }

    private func switchTab(_ offset: Int) {
        guard !showsPlayer, let next = Tab(rawValue: selection.rawValue + offset) else { return }
        withAnimation(.snappy(duration: 0.25)) { selection = next }
    }

    var body: some View {
        TabView(selection: $selection) {
            HomeView(auth: auth, history: history, player: player, viewModel: home, library: library, appearance: appearance, downloads: downloads)
                .modifier(TabSwipeModifier(onSwipe: switchTab))
                .tabItem { Label("Home", systemImage: "house.fill") }.tag(Tab.home)
            SearchView(
                viewModel: search,
                player: player,
                auth: auth,
                history: history,
                library: library,
                appearance: appearance,
                downloads: downloads
            )
                .modifier(TabSwipeModifier(onSwipe: switchTab))
                .tabItem { Label("Search", systemImage: "magnifyingglass") }.tag(Tab.search)
            LibraryView(
                tracks: SampleMusicCatalog.tracks,
                library: library,
                player: player,
                downloads: downloads,
                history: history,
                auth: auth,
                searchResolver: { query in
                    if let yt = (try? await musicProvider.search(query))?.first { return yt }
                    return (try? await SoundCloudService.shared.searchTracks(query: query, limit: 5))?.first
                },
                loadArtistProfile: { artist in
                    if SoundCloudInput.isSoundCloudArtistID(artist.id) {
                        return try await SoundCloudService.shared.artistProfile(for: artist)
                    }
                    return try await musicProvider.artistProfile(for: artist)
                },
                loadCollectionTracks: { collection in
                    if SoundCloudInput.isSoundCloudCollectionID(collection.id) {
                        return try await SoundCloudService.shared.collectionTracks(for: collection)
                    }
                    return try await musicProvider.tracks(in: collection)
                }
            )
                .modifier(TabSwipeModifier(onSwipe: switchTab))
                .tabItem { Label("Library", systemImage: "books.vertical.fill") }.tag(Tab.library)
        }
        .tabViewBottomAccessory(isEnabled: player.queueStore.current != nil) {
            MiniPlayerView(player: player, downloads: downloads) { showsPlayer = true }
        }
        .sheet(isPresented: $showsPlayer) {
            NowPlayingView(player: player, library: library, downloads: downloads, appearance: appearance, auth: auth)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
        }
        .tint(HomePalette.coral)
        .onAppear {
            appearance.applyToWindows()
            MusoPlaybackHub.shared.configure(
                player: player,
                library: library,
                history: history,
                downloads: downloads,
                auth: auth,
                searchTracks: { [musicProvider] query, preferredSource in
                    if preferredSource == "soundCloud" {
                        return (try? await SoundCloudService.shared.searchTracks(query: query, limit: 15)) ?? []
                    }
                    if preferredSource == "youtube" {
                        return (try? await musicProvider.search(query)) ?? []
                    }
                    let yt = (try? await musicProvider.search(query)) ?? []
                    if !yt.isEmpty { return yt }
                    return (try? await SoundCloudService.shared.searchTracks(query: query, limit: 15)) ?? []
                },
                loadArtistProfile: { [musicProvider] artist in
                    if SoundCloudInput.isSoundCloudArtistID(artist.id) {
                        return try await SoundCloudService.shared.artistProfile(for: artist)
                    }
                    return try await musicProvider.artistProfile(for: artist)
                }
            )
            MusoPlaybackHub.shared.onOpenPlayerRequested = { showsPlayer = true }
        }
        .onOpenURL(perform: handleIncomingURL)
        .task { await auth.restore() }
        .task(id: auth.userID) {
            let userID = auth.userID
            history.switchAccount(userID)
            library.switchAccount(userID)
            player.switchAccount(userID)
            YouTubeSyncService.shared.switchAccount(userID)
            FollowedArtistsStore.shared.switchAccount(userID)
            ContentFilterAndRecsStore.shared.switchAccount(userID)
            MusoAppShortcuts.updateAppShortcutParameters()
            home.resetPersonalization()
            search.reset()
            let recapSeeds = history.recommendationSeeds()
            await home.load(
                signedIn: userID != nil,
                recent: recapSeeds.recentSongs,
                statsSeeds: recapSeeds.topSongs,
                likedSeeds: YouTubeSyncService.shared.likedTracks,
                topArtists: recapSeeds.topArtists
            )
            MusoPlaybackHub.shared.notifyStateChanged()
            if !home.liked.isEmpty {
                YouTubeSyncService.shared.seedLikedVideos(home.liked)
                if AudioPreferencesStore.shared.autoDownloadLikedSongs {
                    downloads.downloadAll(home.liked)
                }
            }
        }
    }
}

private struct TabSwipeModifier: ViewModifier {
    let onSwipe: (Int) -> Void

    func body(content: Content) -> some View {
        content
            .gesture(TabSwipeGesture(direction: .left) { onSwipe(1) })
            .gesture(TabSwipeGesture(direction: .right) { onSwipe(-1) })
    }
}

private struct TabSwipeGesture: UIGestureRecognizerRepresentable {
    let direction: UISwipeGestureRecognizer.Direction
    let action: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
        let recognizer = UISwipeGestureRecognizer()
        recognizer.direction = direction
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UISwipeGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView || current is UISlider { return false }
                if let scroll = current as? UIScrollView,
                   scroll.alwaysBounceHorizontal || scroll.contentSize.width > scroll.bounds.width + 1 {
                    return false
                }
                view = current.superview
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
