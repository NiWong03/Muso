import Foundation
import UIKit
#if canImport(CarPlay)
import CarPlay
#endif

/// Native Apple CarPlay audio interface letting drivers browse and play Playlists (with per-song tracklists),
/// Liked Songs & Recent Songs, Followed Artists, Offline Downloads, and Now Playing directly on the CarPlay screen.
#if canImport(CarPlay)
@objc(CarPlaySceneDelegate)
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private static weak var activeDelegate: CarPlaySceneDelegate?
    private var interfaceController: CPInterfaceController?
    private var playlistsTab: CPListTemplate?
    private var songsTab: CPListTemplate?
    private var followingTab: CPListTemplate?
    private var downloadsTab: CPListTemplate?

    static func refreshIfConnected() {
        activeDelegate?.reloadAllTabs()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        Self.activeDelegate = self
        configureNowPlayingTemplate()

        let playlists = makePlaylistsTab()
        let songs = makeSongsTab()
        let following = makeFollowingTab()
        let downloads = makeDownloadsTab()
        self.playlistsTab = playlists
        self.songsTab = songs
        self.followingTab = following
        self.downloadsTab = downloads

        let tabBar = CPTabBarTemplate(templates: [playlists, songs, following, downloads])
        interfaceController.setRootTemplate(tabBar, animated: true, completion: nil)
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        if Self.activeDelegate === self {
            Self.activeDelegate = nil
        }
        self.interfaceController = nil
        self.playlistsTab = nil
        self.songsTab = nil
        self.followingTab = nil
        self.downloadsTab = nil
    }

    // MARK: - Now Playing

    private func configureNowPlayingTemplate() {
        let nowPlaying = CPNowPlayingTemplate.shared
        nowPlaying.isUpNextButtonEnabled = true
        nowPlaying.isAlbumArtistButtonEnabled = false

        let currentID = MusoPlaybackHub.shared.player?.queueStore.current?.video.id
        let isLiked = currentID.map { YouTubeSyncService.shared.isLiked($0) } ?? false

        let shuffleButton = CPNowPlayingShuffleButton { _ in
            Task { @MainActor in
                MusoPlaybackHub.shared.toggleShuffle()
            }
        }
        let repeatButton = CPNowPlayingRepeatButton { _ in
            Task { @MainActor in
                MusoPlaybackHub.shared.cycleRepeat()
            }
        }
        let heartImage = UIImage(systemName: isLiked ? "heart.fill" : "heart") ?? UIImage()
        let likeButton = CPNowPlayingImageButton(image: heartImage) { [weak self] _ in
            Task { @MainActor in
                MusoPlaybackHub.shared.toggleLikeCurrent()
                self?.configureNowPlayingTemplate()
            }
        }
        nowPlaying.updateNowPlayingButtons([shuffleButton, repeatButton, likeButton])
    }

    private func reloadAllTabs() {
        configureNowPlayingTemplate()
        playlistsTab?.updateSections(makePlaylistSections())
        songsTab?.updateSections(makeSongsSections())
        followingTab?.updateSections(makeFollowingSections())
        downloadsTab?.updateSections(makeDownloadSections())
    }

    // MARK: - Root Tabs

    private func makePlaylistsTab() -> CPListTemplate {
        let template = CPListTemplate(title: "Playlists", sections: makePlaylistSections())
        template.tabTitle = "Playlists"
        template.tabImage = UIImage(systemName: "music.note.list")
        template.emptyViewTitleVariants = ["No Playlists Yet"]
        template.emptyViewSubtitleVariants = ["Like songs or create playlists in Muso on iPhone."]
        return template
    }

    private func makeSongsTab() -> CPListTemplate {
        let template = CPListTemplate(title: "Songs", sections: makeSongsSections())
        template.tabTitle = "Songs"
        template.tabImage = UIImage(systemName: "music.note")
        template.emptyViewTitleVariants = ["No Songs Yet"]
        template.emptyViewSubtitleVariants = ["Play or like music on your iPhone to see songs here."]
        return template
    }

    private func makeFollowingTab() -> CPListTemplate {
        let template = CPListTemplate(title: "Following", sections: makeFollowingSections())
        template.tabTitle = "Following"
        template.tabImage = UIImage(systemName: "person.2.fill")
        template.emptyViewTitleVariants = ["Not Following Any Artists"]
        template.emptyViewSubtitleVariants = ["Follow artists or channels in Muso Search."]
        return template
    }

    private func makeDownloadsTab() -> CPListTemplate {
        let template = CPListTemplate(title: "Offline", sections: makeDownloadSections())
        template.tabTitle = "Offline"
        template.tabImage = UIImage(systemName: "arrow.down.circle.fill")
        template.emptyViewTitleVariants = ["No Offline Songs"]
        template.emptyViewSubtitleVariants = ["Download songs or import local audio files in Muso."]
        return template
    }

    // MARK: - Playlists Tab (with drill-down into individual songs!)

    private func makePlaylistSections() -> [CPListSection] {
        var items: [CPListItem] = []

        let likedTracks = YouTubeSyncService.shared.likedTracks
        if !likedTracks.isEmpty {
            let likedItem = CPListItem(
                text: "Liked Songs",
                detailText: "\(likedTracks.count) song\(likedTracks.count == 1 ? "" : "s")",
                image: UIImage(systemName: "heart.fill")
            )
            likedItem.accessoryType = .disclosureIndicator
            likedItem.handler = { [weak self] _, completion in
                Task { @MainActor in
                    self?.pushTrackList(title: "Liked Songs", tracks: likedTracks)
                }
                completion()
            }
            items.append(likedItem)
        }

        let playlists = MusoPlaybackHub.shared.library?.playlists ?? []
        for playlist in playlists {
            let item = CPListItem(
                text: playlist.name,
                detailText: "\(playlist.tracks.count) song\(playlist.tracks.count == 1 ? "" : "s")",
                image: UIImage(systemName: "music.note.list")
            )
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    self?.pushTrackList(title: playlist.name, tracks: playlist.tracks)
                }
                completion()
            }
            items.append(item)
        }

        guard !items.isEmpty else { return [] }
        return [CPListSection(items: items)]
    }

    private func pushTrackList(title: String, tracks: [MusicVideo]) {
        guard let controller = interfaceController else { return }
        var sections: [CPListSection] = []

        if !tracks.isEmpty {
            let playAll = CPListItem(
                text: "Play All",
                detailText: "\(tracks.count) song\(tracks.count == 1 ? "" : "s")",
                image: UIImage(systemName: "play.fill")
            )
            playAll.handler = { [weak self] _, completion in
                Task { @MainActor in
                    MusoPlaybackHub.shared.player?.playVideos(tracks, startAt: 0)
                    self?.pushNowPlaying()
                }
                completion()
            }

            let shuffleAll = CPListItem(
                text: "Shuffle",
                detailText: "Randomize \(title)",
                image: UIImage(systemName: "shuffle")
            )
            shuffleAll.handler = { [weak self] _, completion in
                Task { @MainActor in
                    MusoPlaybackHub.shared.player?.playVideosShuffled(tracks)
                    self?.pushNowPlaying()
                }
                completion()
            }

            sections.append(CPListSection(items: [playAll, shuffleAll]))

            let currentID = MusoPlaybackHub.shared.player?.queueStore.current?.video.id
            let songItems = tracks.prefix(60).enumerated().map { index, video -> CPListItem in
                let item = CPListItem(
                    text: video.title,
                    detailText: VideoArtistResolver.shared.artist(for: video)
                )
                item.isPlaying = (video.id == currentID) && (MusoPlaybackHub.shared.player?.isPlaying ?? false)
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        MusoPlaybackHub.shared.player?.playVideos(tracks, startAt: index)
                        self?.pushNowPlaying()
                    }
                    completion()
                }
                return item
            }
            sections.append(CPListSection(items: songItems, header: "Songs", sectionIndexTitle: nil))
        }

        let detail = CPListTemplate(title: title, sections: sections)
        detail.emptyViewTitleVariants = ["No Songs in \(title)"]
        detail.emptyViewSubtitleVariants = ["Add songs to this playlist on your iPhone."]
        controller.pushTemplate(detail, animated: true, completion: nil)
    }

    // MARK: - Songs Tab (Now Playing + Liked Songs + Recently Played)

    private func makeSongsSections() -> [CPListSection] {
        let hub = MusoPlaybackHub.shared
        var sections: [CPListSection] = []

        if let current = hub.player?.queueStore.current?.video {
            let nowItem = CPListItem(
                text: current.title,
                detailText: "Now Playing · \(VideoArtistResolver.shared.artist(for: current))"
            )
            nowItem.isPlaying = hub.player?.isPlaying ?? false
            nowItem.handler = { [weak self] _, completion in
                Task { @MainActor in
                    self?.pushNowPlaying()
                }
                completion()
            }
            sections.append(CPListSection(items: [nowItem], header: "Now Playing", sectionIndexTitle: nil))
        }

        let likedTracks = Array(YouTubeSyncService.shared.likedTracks.prefix(20))
        if !likedTracks.isEmpty {
            let items = likedTracks.enumerated().map { index, video -> CPListItem in
                let item = CPListItem(text: video.title, detailText: VideoArtistResolver.shared.artist(for: video))
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        MusoPlaybackHub.shared.player?.playVideos(YouTubeSyncService.shared.likedTracks, startAt: index)
                        self?.pushNowPlaying()
                    }
                    completion()
                }
                return item
            }
            sections.append(CPListSection(items: items, header: "Liked Songs", sectionIndexTitle: nil))
        }

        let recentTracks = Array((hub.history?.recent ?? []).prefix(25))
        if !recentTracks.isEmpty {
            let items = recentTracks.enumerated().map { index, video -> CPListItem in
                let item = CPListItem(text: video.title, detailText: VideoArtistResolver.shared.artist(for: video))
                item.handler = { [weak self] _, completion in
                    Task { @MainActor in
                        MusoPlaybackHub.shared.player?.playVideos(recentTracks, startAt: index)
                        self?.pushNowPlaying()
                    }
                    completion()
                }
                return item
            }
            sections.append(CPListSection(items: items, header: "Recently Played", sectionIndexTitle: nil))
        }
        return sections
    }

    // MARK: - Following Tab (Followed Artists & Channels)

    private func makeFollowingSections() -> [CPListSection] {
        let followed = FollowedArtistsStore.shared.artists
        guard !followed.isEmpty else { return [] }

        let items = followed.prefix(30).map { artist -> CPListItem in
            let item = CPListItem(
                text: artist.name,
                detailText: artist.subtitle.isEmpty ? (artist.isSoundCloud ? "SoundCloud Channel" : "Artist") : artist.subtitle,
                image: UIImage(systemName: "person.crop.circle.fill")
            )
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    await self?.openFollowedArtist(artist)
                    completion()
                }
            }
            return item
        }
        return [CPListSection(items: items, header: "Followed Artists & Channels", sectionIndexTitle: nil)]
    }

    private func openFollowedArtist(_ artist: FollowedArtist) async {
        if let loader = MusoPlaybackHub.shared.loadArtistProfile,
           let profile = try? await loader(artist.asSummary),
           !profile.topSongs.isEmpty {
            pushTrackList(title: profile.name, tracks: profile.topSongs)
            return
        }
        // Fallback: search for artist tracks directly.
        if let results = await MusoPlaybackHub.shared.searchTracks?(artist.name, artist.isSoundCloud ? "soundCloud" : "youtube"),
           !results.isEmpty {
            pushTrackList(title: artist.name, tracks: results)
        }
    }

    // MARK: - Offline Tab

    private func makeDownloadSections() -> [CPListSection] {
        let downloaded = MusoPlaybackHub.shared.downloads?.tracks.map(\.video) ?? []
        let local = LocalAudioLibraryStore.shared.tracks.map(\.asMusicVideo)
        let allOffline = downloaded + local
        guard !allOffline.isEmpty else { return [] }

        var sections: [CPListSection] = []
        let shuffleAll = CPListItem(
            text: "Shuffle All Offline (\(allOffline.count))",
            detailText: "Downloads & Local Files",
            image: UIImage(systemName: "shuffle")
        )
        shuffleAll.handler = { [weak self] _, completion in
            Task { @MainActor in
                _ = MusoPlaybackHub.shared.playDownloads(shuffled: true)
                self?.pushNowPlaying()
            }
            completion()
        }
        sections.append(CPListSection(items: [shuffleAll]))

        let trackItems = allOffline.prefix(50).enumerated().map { index, video -> CPListItem in
            let item = CPListItem(text: video.title, detailText: VideoArtistResolver.shared.artist(for: video))
            item.handler = { [weak self] _, completion in
                Task { @MainActor in
                    MusoPlaybackHub.shared.player?.playVideos(allOffline, startAt: index)
                    self?.pushNowPlaying()
                }
                completion()
            }
            return item
        }
        sections.append(CPListSection(items: trackItems, header: "Offline Library", sectionIndexTitle: nil))
        return sections
    }

    private func pushNowPlaying() {
        guard let controller = interfaceController else { return }
        configureNowPlayingTemplate()
        if controller.topTemplate !== CPNowPlayingTemplate.shared {
            controller.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
        }
    }
}
#else
@MainActor
enum CarPlaySceneDelegate {
    static func refreshIfConnected() {}
}
#endif
