import Foundation
import SwiftUI

struct ArtistDetailView: View {
    let artist: ArtistSummary
    @ObservedObject var player: AVPlayerService
    @ObservedObject var library: LibraryStore
    @ObservedObject var downloads: DownloadManager
    let loadProfile: (ArtistSummary) async throws -> ArtistProfile
    let loadCollectionTracks: (MusicCollection) async throws -> [MusicVideo]

    @State private var profile: ArtistProfile?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var attempt = 0
    @State private var expandsBio = false
    @ObservedObject private var filterStore = ContentFilterAndRecsStore.shared
    @ObservedObject private var followedArtists = FollowedArtistsStore.shared

    private var isArtistBlocked: Bool {
        filterStore.blockedArtists.contains(ContentFilterAndRecsStore.normalizeArtist(profile?.name ?? artist.name))
    }

    private var isFollowed: Bool {
        followedArtists.isFollowed(artist.id)
    }

    private var currentSummary: ArtistSummary {
        ArtistSummary(
            id: artist.id,
            name: profile?.name ?? artist.name,
            subtitle: (profile?.subscribers.isEmpty == false ? profile?.subscribers : artist.subtitle) ?? "",
            thumbnailURL: profile?.thumbnailURL ?? artist.thumbnailURL
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                headerSection

                if isLoading {
                    ProgressView("Loading artist discography…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                } else if let errorMessage {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(errorMessage).font(.footnote).foregroundStyle(.red)
                        Button("Try again") { attempt += 1 }
                    }
                    .padding(.horizontal, 20)
                } else if let profile {
                    if !profile.description.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(profile.description)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(expandsBio ? nil : 3)
                            Button(expandsBio ? "Show less" : "Read more") {
                                withAnimation { expandsBio.toggle() }
                            }
                            .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 20)
                    }

                    if !profile.topSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Top Songs (\(profile.topSongs.count))").font(.title3.bold())
                                Spacer()
                                Button("Download All") {
                                    downloads.downloadAll(profile.topSongs)
                                }
                                .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 20)

                            LazyVStack(spacing: 4) {
                                ForEach(Array(profile.topSongs.enumerated()), id: \.element.id) { idx, video in
                                    HStack(spacing: 8) {
                                        Button {
                                            player.playVideos(profile.topSongs, startAt: idx)
                                        } label: {
                                            HStack(spacing: 10) {
                                                Text("\(idx + 1)")
                                                    .font(.caption.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 24)
                                                MusicVideoRow(
                                                    video: video,
                                                    compact: true,
                                                    localArtworkURL: downloads.localArtworkURL(for: video.id),
                                                    isDownloaded: downloads.isDownloaded(video.id)
                                                )
                                            }
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        DownloadActionButton(video: video, downloads: downloads)
                                        TrackDetailsMenu(video: video, player: player, library: library, downloads: downloads)
                                    }
                                    .padding(.horizontal, 20)
                                }
                            }
                        }
                    }

                    if !profile.albums.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Albums & Releases")
                                .font(.title3.bold())
                                .padding(.horizontal, 20)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: 14) {
                                    ForEach(profile.albums) { collection in
                                        NavigationLink {
                                            MusicCollectionView(
                                                collection: collection,
                                                player: player,
                                                library: library,
                                                downloads: downloads,
                                                loadTracks: loadCollectionTracks
                                            )
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                MusicArtwork(url: collection.thumbnailURL)
                                                    .frame(width: 152, height: 152)
                                                Text(collection.title)
                                                    .font(.subheadline.weight(.medium))
                                                    .lineLimit(2)
                                                Text(collection.subtitle.isEmpty ? collection.kind.rawValue : collection.subtitle)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 152, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }

                    if !profile.relatedArtists.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Fans Also Like")
                                .font(.title3.bold())
                                .padding(.horizontal, 20)
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(alignment: .top, spacing: 16) {
                                    ForEach(profile.relatedArtists) { related in
                                        NavigationLink {
                                            ArtistDetailView(
                                                artist: related,
                                                player: player,
                                                library: library,
                                                downloads: downloads,
                                                loadProfile: loadProfile,
                                                loadCollectionTracks: loadCollectionTracks
                                            )
                                        } label: {
                                            VStack(spacing: 8) {
                                                MusicArtwork(url: related.thumbnailURL, symbol: "person.fill")
                                                    .frame(width: 112, height: 112)
                                                    .clipShape(Circle())
                                                Text(related.name)
                                                    .font(.caption.weight(.semibold))
                                                    .multilineTextAlignment(.center)
                                                    .lineLimit(2)
                                            }
                                            .frame(width: 112)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 16)
        }
        .navigationTitle(profile?.name ?? artist.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) {
            isLoading = true
            errorMessage = nil
            do {
                let loaded = try await loadProfile(artist)
                try Task.checkCancellation()
                profile = loaded
                isLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private var headerSection: some View {
        VStack(spacing: 14) {
            MusicArtwork(url: profile?.thumbnailURL ?? artist.thumbnailURL, symbol: "person.fill", maxPixelSize: 720)
                .frame(width: 144, height: 144)
                .clipShape(Circle())
                .shadow(color: .black.opacity(0.2), radius: 12, y: 6)

            VStack(spacing: 4) {
                Text(profile?.name ?? artist.name)
                    .font(.title.bold())
                    .multilineTextAlignment(.center)
                let sub = (profile?.subscribers.isEmpty == false ? profile?.subscribers : artist.subtitle) ?? ""
                if !sub.isEmpty {
                    Text(sub)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 10) {
                Button {
                    MusoHaptics.trigger()
                    followedArtists.toggleFollow(currentSummary)
                } label: {
                    Label(isFollowed ? "Following" : "Follow", systemImage: isFollowed ? "checkmark.circle.fill" : "plus.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(isFollowed ? Color.secondary : HomePalette.coral)

                if let songs = profile?.topSongs, !songs.isEmpty {
                    Button {
                        player.playVideos(songs)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        player.playVideosShuffled(songs)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        if let seed = songs.first {
                            player.playStation(seed: seed)
                        }
                    } label: {
                        Label("Radio", systemImage: "dot.radiowaves.left.and.right")
                    }
                    .buttonStyle(.bordered)
                }

                Button(role: isArtistBlocked ? nil : .destructive) {
                    let target = profile?.name ?? artist.name
                    if isArtistBlocked {
                        filterStore.unblockArtist(target)
                    } else {
                        filterStore.blockArtist(target)
                    }
                } label: {
                    Image(systemName: isArtistBlocked ? "hand.raised.slash" : "hand.raised")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(isArtistBlocked ? "Unblock artist" : "Block artist")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
    }
}
