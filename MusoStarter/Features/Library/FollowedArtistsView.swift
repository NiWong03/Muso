import Foundation
import SwiftUI

/// Displays all followed YouTube Music and SoundCloud artists & channels with direct navigation to their catalog pages.
struct FollowedArtistsView: View {
    @ObservedObject var followedArtists: FollowedArtistsStore = FollowedArtistsStore.shared
    @ObservedObject var player: AVPlayerService
    @ObservedObject var library: LibraryStore
    @ObservedObject var downloads: DownloadManager
    let loadProfile: (ArtistSummary) async throws -> ArtistProfile
    let loadCollectionTracks: (MusicCollection) async throws -> [MusicVideo]

    var body: some View {
        List {
            if followedArtists.artists.isEmpty {
                ContentUnavailableView(
                    "Not Following Anyone Yet",
                    systemImage: "person.2",
                    description: Text("Search for artists or channels on YouTube Music or SoundCloud and tap Follow to see them here.")
                )
            } else {
                ForEach(followedArtists.artists) { artist in
                    NavigationLink {
                        ArtistDetailView(
                            artist: artist.asSummary,
                            player: player,
                            library: library,
                            downloads: downloads,
                            loadProfile: loadProfile,
                            loadCollectionTracks: loadCollectionTracks
                        )
                    } label: {
                        HStack(spacing: 12) {
                            MusicArtwork(url: artist.thumbnailURL, symbol: "person.fill")
                                .frame(width: 52, height: 52)
                                .clipShape(Circle())
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(artist.name)
                                        .font(.headline)
                                        .lineLimit(1)
                                    if artist.isSoundCloud {
                                        Text("SC")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.orange, in: Capsule())
                                    }
                                }
                                Text(artist.subtitle.isEmpty ? (artist.isSoundCloud ? "SoundCloud Channel" : "YouTube Artist") : artist.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Unfollow", role: .destructive) {
                            followedArtists.unfollow(artist.id)
                        }
                    }
                }
            }
        }
        .navigationTitle("Following")
        .navigationBarTitleDisplayMode(.inline)
    }
}
