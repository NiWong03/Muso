import Foundation
import SwiftUI

struct HomeView: View {
    @ObservedObject var auth: GoogleAuthStore
    @ObservedObject var history: ListeningHistoryStore
    @ObservedObject var player: AVPlayerService
    @ObservedObject var viewModel: HomeViewModel
    @ObservedObject var library: LibraryStore
    @ObservedObject var appearance: AppearanceStore
    @ObservedObject var downloads: DownloadManager
    @ObservedObject private var recs = ContentFilterAndRecsStore.shared
    @State private var playlistTrack: MusicVideo?
    @State private var showsAccount = false
    @State private var showsCreatePlaylist = false

    private func computeShelves() -> (
        topPicks: [MusicVideo],
        onRepeat: [RankedSongStat],
        discoverNew: [MusicVideo],
        recentTracks: [MusicVideo],
        stationSeeds: [MusicVideo]
    ) {
        let likedIDs = Set(viewModel.liked.map(\.id)).union(YouTubeSyncService.shared.likedVideoIDs)
        let recentTracks = history.recent.isEmpty ? history.recentTracksFromPlayLog : history.recent
        let recentIDs = Set(recentTracks.map(\.id))

        let thirtyDayStats = history.summary(for: .thirtyDays)
        let recapStats = thirtyDayStats.topSongs.isEmpty ? history.summary(for: .allTime) : thirtyDayStats
        let onRepeat = Array(recapStats.topSongs.filter { !recs.isBlocked($0.video) }.prefix(12))
        let recapTracks = onRepeat.map(\.video)
        let recapIDs = Set(recapTracks.map(\.id))

        let rawTop = viewModel.recommendations.isEmpty ? viewModel.trending : viewModel.recommendations
        let topPicks = recs.filterByMood(rawTop, mood: recs.selectedMood, likedIDs: likedIDs, recentIDs: recentIDs.union(recapIDs))
        let pool = viewModel.recommendations + viewModel.trending
        let discoverNew = Array(recs.discoverShelf(from: pool, recentIDs: recentIDs.union(recapIDs), likedIDs: likedIDs).prefix(12))
        var seenArtists = Set<String>()
        let stationPool = recs.filterBlocked(recapTracks + recentTracks + viewModel.liked + topPicks)
        let stationSeeds = Array(stationPool.filter {
            seenArtists.insert($0.channelTitle.lowercased()).inserted
        }.prefix(12))
        return (topPicks, onRepeat, discoverNew, recentTracks, stationSeeds)
    }

    var body: some View {
        let shelves = computeShelves()
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    moodAndFamiliarityBar
                    topPicksShelf(shelves.topPicks)
                    if !shelves.onRepeat.isEmpty {
                        onRepeatShelf(shelves.onRepeat)
                    }
                    if !shelves.discoverNew.isEmpty {
                        discoverSomethingNewShelf(shelves.discoverNew)
                    }
                    recentShelf(shelves.recentTracks)
                    playlistShelf
                    stationShelf(shelves.stationSeeds)
                    if let error = viewModel.errorMessage ?? viewModel.personalError {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(error).font(.footnote).foregroundStyle(.secondary)
                            Button("Try again") { Task { await refresh() } }
                        }.padding(.horizontal, 20)
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(HomePalette.screenBackground(pureBlack: appearance.pureBlackDarkMode))
            .navigationTitle("Home")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsAccount = true } label: {
                        Image(systemName: "person.crop.circle").font(.title2)
                    }.accessibilityLabel("Account and settings")
                }
            }
            .refreshable { await refresh() }
            .task(id: history.playEvents.count) {
                let seeds = history.recommendationSeeds()
                let sig = Array((seeds.topSongs + seeds.recentSongs).prefix(4).map(\.id))
                if !sig.isEmpty && sig != viewModel.lastStatsSeedSignature && !viewModel.isLoading {
                    await refresh()
                }
            }
            .sheet(item: $playlistTrack) { track in
                TrackPlaylistPicker(library: library, track: track)
            }
            .sheet(isPresented: $showsAccount) { SettingsView(auth: auth, history: history, appearance: appearance, downloads: downloads, trackResume: player.trackResumeStore) }
            .sheet(isPresented: $showsCreatePlaylist) {
                CreatePlaylistView(library: library) { _ in }
                    .presentationDetents([.medium])
            }
        }
    }

    private var moodAndFamiliarityBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                MusoGlassGroup(enabled: appearance.liquidGlassEnabled, spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(MoodFilter.allCases) { mood in
                            let selected = recs.selectedMood == mood
                            Button {
                                withAnimation(.snappy(duration: 0.2)) { recs.selectedMood = mood }
                            } label: {
                                Label(mood.rawValue, systemImage: mood.symbolName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(selected ? .white : .primary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .musoGlass(
                                        enabled: appearance.liquidGlassEnabled,
                                        in: Capsule(),
                                        tint: selected ? HomePalette.coral : nil,
                                        interactive: true,
                                        fallback: selected ? HomePalette.coral : Color(.secondarySystemBackground)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }

            if recs.selectedMood == .discover {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Familiarity dial")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(familiarityLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(HomePalette.coral)
                    }
                    Slider(value: $recs.familiarityLevel, in: 0...1, step: 0.1)
                }
                .padding(.horizontal, 20)
                .padding(.top, 2)
            }
        }
    }

    private var familiarityLabel: String {
        if recs.familiarityLevel < 0.35 { return "Deep Discovery" }
        if recs.familiarityLevel > 0.65 { return "Comfort Favorites" }
        return "Balanced Mix"
    }

    private func topPicksShelf(_ topPicks: [MusicVideo]) -> some View {
        let subtitle: String = {
            if viewModel.isStatsPersonalized { return "Based on your stats & listening recap" }
            return viewModel.recommendations.isEmpty ? "Discover your next favorite" : "Chosen for your listening"
        }()
        return VStack(alignment: .leading, spacing: 14) {
            heading("Top picks", subtitle: subtitle)
            if topPicks.isEmpty {
                if viewModel.isLoading {
                    ProgressView("Finding your music…").padding(.horizontal, 20)
                } else {
                    emptyShelf("New music will appear here when it’s available.")
                }
            } else {
                carousel {
                    ForEach(Array(topPicks.prefix(12).enumerated()), id: \.element.id) { index, video in
                        Button { player.playVideos(topPicks, startAt: index) } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                MusicArtwork(url: video.thumbnailURL, localURL: downloads.localArtworkURL(for: video.id), maxPixelSize: 800)
                                    .frame(width: 264, height: 264)
                                    .overlay(alignment: .bottomTrailing) {
                                        Image(systemName: "play.fill")
                                            .font(.body).foregroundStyle(.white)
                                            .frame(width: 40, height: 40)
                                            .musoGlass(
                                                enabled: appearance.liquidGlassEnabled,
                                                in: Circle(),
                                                tint: .black.opacity(0.35),
                                                interactive: true,
                                                clear: true,
                                                fallback: .black.opacity(0.55)
                                            )
                                            .padding(12)
                                    }
                                Text(video.title).font(.headline).lineLimit(2)
                                ArtistName(video: video).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(width: 264, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { queueActions(video) }
                    }
                }
            }
        }
    }

    private func onRepeatShelf(_ topStats: [RankedSongStat]) -> some View {
        let tracks = topStats.map(\.video)
        return VStack(alignment: .leading, spacing: 14) {
            heading("On repeat", subtitle: "Your most-played songs from Stats & Recap")
            carousel {
                ForEach(Array(topStats.enumerated()), id: \.element.id) { index, stat in
                    Button { player.playVideos(tracks, startAt: index) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            MusicArtwork(
                                url: stat.video.thumbnailURL,
                                localURL: downloads.localArtworkURL(for: stat.video.id)
                                    ?? LocalAudioLibraryStore.shared.artworkURL(for: stat.video.id),
                                maxPixelSize: 480
                            )
                            .frame(width: 158, height: 158)
                            Text(stat.video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                            Text("\(stat.playCount) play\(stat.playCount == 1 ? "" : "s")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }.frame(width: 158, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { queueActions(stat.video) }
                }
            }
        }
    }

    private func discoverSomethingNewShelf(_ discoverNewTracks: [MusicVideo]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Discover something new", subtitle: "Fresh tracks inspired by your Stats & Recap")
            carousel {
                ForEach(Array(discoverNewTracks.enumerated()), id: \.element.id) { index, video in
                    Button { player.playVideos(discoverNewTracks, startAt: index) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            MusicArtwork(url: video.thumbnailURL, localURL: downloads.localArtworkURL(for: video.id), maxPixelSize: 480)
                                .frame(width: 158, height: 158)
                            Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                            ArtistName(video: video).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }.frame(width: 158, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { queueActions(video) }
                }
            }
        }
    }

    private func recentShelf(_ recentTracks: [MusicVideo]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Recently played", subtitle: "Pick up where you left off")
            if recentTracks.isEmpty {
                emptyShelf("Play a song to start your listening history.")
            } else {
                carousel {
                    ForEach(Array(recentTracks.prefix(50).enumerated()), id: \.element.id) { index, video in
                        Button { player.playVideos(recentTracks, startAt: index) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                MusicArtwork(
                                    url: video.thumbnailURL,
                                    localURL: downloads.localArtworkURL(for: video.id)
                                        ?? LocalAudioLibraryStore.shared.artworkURL(for: video.id),
                                    maxPixelSize: 480
                                ).frame(width: 158, height: 158)
                                Text(video.title).font(.subheadline.weight(.medium)).lineLimit(2)
                                ArtistName(video: video).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(width: 158, alignment: .leading)
                        }.buttonStyle(.plain).contextMenu { queueActions(video) }
                    }
                }
            }
        }
    }

    private var playlistShelf: some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Playlists", subtitle: "Your music, your way")
            carousel {
                ForEach(library.playlists) { playlist in
                    NavigationLink {
                        UserPlaylistView(playlistID: playlist.id, library: library, player: player, downloads: downloads, auth: auth)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            MusicArtwork(
                                url: playlist.tracks.first?.thumbnailURL,
                                localURL: library.customCoverURL(for: playlist)
                                    ?? playlist.tracks.first.flatMap { downloads.localArtworkURL(for: $0.id) ?? LocalAudioLibraryStore.shared.artworkURL(for: $0.id) },
                                symbol: "music.note.list",
                                maxPixelSize: 480
                            )
                                .frame(width: 158, height: 158)
                            Text(playlist.name).font(.subheadline.weight(.medium)).lineLimit(2)
                            Text("\(playlist.tracks.count) songs").font(.caption).foregroundStyle(.secondary)
                        }.frame(width: 158, alignment: .leading)
                    }.buttonStyle(.plain)
                        .contextMenu { PlaylistQueueActions(player: player, tracks: playlist.tracks) }
                }
                Button { showsCreatePlaylist = true } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color(.secondarySystemBackground))
                            .frame(width: 158, height: 158)
                            .overlay { Image(systemName: "plus").font(.largeTitle.weight(.light)).foregroundStyle(HomePalette.coral) }
                        Text("New playlist").font(.subheadline.weight(.medium))
                        Text("Make it yours").font(.caption).foregroundStyle(.secondary)
                    }.frame(width: 158, alignment: .leading)
                }.buttonStyle(.plain)
            }
        }
    }

    private func stationShelf(_ stationSeeds: [MusicVideo]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            heading("Stations", subtitle: "Start with a favorite. Keep discovering.")
            if stationSeeds.isEmpty {
                emptyShelf("Stations will appear as music becomes available.")
            } else {
                carousel {
                    ForEach(stationSeeds) { seed in
                        Button { player.playStation(seed: seed) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                MusicArtwork(url: seed.thumbnailURL, localURL: downloads.localArtworkURL(for: seed.id), symbol: "dot.radiowaves.left.and.right", maxPixelSize: 420)
                                    .frame(width: 190, height: 190)
                                    .overlay(alignment: .bottomLeading) {
                                        Label("STATION", systemImage: "dot.radiowaves.left.and.right")
                                            .font(.caption2.weight(.bold)).tracking(1)
                                            .foregroundStyle(.white).padding(10)
                                            .background(.black.opacity(0.65), in: Capsule())
                                            .padding(10)
                                    }
                                ArtistName(video: seed)
                                    .font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text("Inspired by \(seed.title)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }.frame(width: 190, alignment: .leading)
                        }.buttonStyle(.plain)
                            .accessibilityLabel("Play station inspired by \(seed.title)")
                    }
                }
            }
        }
    }

    private func heading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.bold())
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }.padding(.horizontal, 20)
    }

    private func carousel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14, content: content)
                .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }

    private func emptyShelf(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 20)
    }

    @ViewBuilder private func queueActions(_ video: MusicVideo) -> some View {
        Button("Add to playlist", systemImage: "text.badge.plus") { playlistTrack = video }
        DownloadMenuItems(video: video, downloads: downloads)
        Divider()
        Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.enqueue(video, next: true) }
        Button("Add to end", systemImage: "text.append") { player.enqueue(video) }
        Divider()
        Button("Don't play this song", systemImage: "hand.raised", role: .destructive) {
            recs.blockTrack(video)
        }
        if !video.channelTitle.isEmpty {
            Button("Block artist", systemImage: "person.slash", role: .destructive) {
                recs.blockArtist(video.channelTitle)
            }
        }
    }

    private func refresh() async {
        let recapSeeds = history.recommendationSeeds()
        await viewModel.load(
            signedIn: auth.isSignedIn,
            recent: recapSeeds.recentSongs,
            statsSeeds: recapSeeds.topSongs,
            likedSeeds: YouTubeSyncService.shared.likedTracks,
            topArtists: recapSeeds.topArtists
        )
    }
}
