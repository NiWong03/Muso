import Foundation
import SwiftUI

/// Spotify-style "Liked Songs" playlist view displaying every track liked in Muso across YouTube, SoundCloud, and Local Files.
struct LikedSongsView: View {
    @ObservedObject var syncService: YouTubeSyncService = YouTubeSyncService.shared
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: AVPlayerService
    @ObservedObject var downloads: DownloadManager
    @ObservedObject var auth: GoogleAuthStore
    @ObservedObject private var audioPreferences = AudioPreferencesStore.shared
    @State private var filterText = ""
    @State private var statusBanner: String?

    private var filteredTracks: [MusicVideo] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return syncService.likedTracks }
        return syncService.likedTracks.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.channelTitle.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    ZStack {
                        LinearGradient(
                            colors: [Color.purple, HomePalette.coral],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "heart.fill")
                            .font(.system(size: 38, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 88, height: 88)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .shadow(color: HomePalette.coral.opacity(0.35), radius: 10, y: 4)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Liked Songs")
                            .font(.title2.bold())
                        Text("\(syncService.likedTracks.count) song\(syncService.likedTracks.count == 1 ? "" : "s")")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Tap the heart on any song to save it here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)

                if let statusBanner {
                    Text(statusBanner)
                        .font(.footnote)
                        .foregroundStyle(HomePalette.coral)
                }

                if !syncService.likedTracks.isEmpty {
                    HStack(spacing: 10) {
                        Button {
                            player.playVideos(filteredTracks)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)

                        Button {
                            player.playVideosShuffled(filteredTracks)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.vertical, 2)

                    Button {
                        let downloadable = filteredTracks.filter { !LocalAudioLibraryStore.shared.isLocalTrackID($0.id) }
                        downloads.downloadAll(downloadable)
                        statusBanner = "Queued \(downloadable.count) liked song\(downloadable.count == 1 ? "" : "s") for offline download."
                    } label: {
                        Label("Download All Liked Songs", systemImage: "arrow.down.circle")
                    }
                }

                Toggle(isOn: Binding(
                    get: { audioPreferences.autoDownloadLikedSongs },
                    set: { enabled in
                        audioPreferences.autoDownloadLikedSongs = enabled
                        if enabled {
                            let downloadable = syncService.likedTracks.filter { !LocalAudioLibraryStore.shared.isLocalTrackID($0.id) }
                            if !downloadable.isEmpty {
                                downloads.downloadAll(downloadable)
                            }
                            statusBanner = "Auto-download enabled — liked songs will download automatically."
                        } else {
                            statusBanner = "Auto-download turned off for Liked Songs."
                        }
                    }
                )) {
                    Label("Auto-Download Liked Songs", systemImage: "arrow.down.circle.fill")
                }
            }

            if syncService.likedTracks.isEmpty {
                ContentUnavailableView(
                    "No Liked Songs Yet",
                    systemImage: "heart",
                    description: Text("Tap the heart icon in Now Playing or in any song's menu to build your Liked Songs playlist.")
                )
            } else if filteredTracks.isEmpty {
                ContentUnavailableView.search(text: filterText)
            } else {
                Section("Songs") {
                    ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { index, video in
                        HStack {
                            Button {
                                player.playVideos(filteredTracks, startAt: index)
                            } label: {
                                MusicVideoRow(
                                    video: video,
                                    localArtworkURL: downloads.localArtworkURL(for: video.id)
                                        ?? LocalAudioLibraryStore.shared.artworkURL(for: video.id),
                                    isDownloaded: downloads.isDownloaded(video.id)
                                        || LocalAudioLibraryStore.shared.isLocalTrackID(video.id)
                                )
                            }
                            .buttonStyle(.plain)

                            if !LocalAudioLibraryStore.shared.isLocalTrackID(video.id) {
                                DownloadActionButton(video: video, downloads: downloads)
                            }
                            TrackDetailsMenu(video: video, player: player, library: library, downloads: downloads)
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Unlike", role: .destructive) {
                                ContentFilterAndRecsStore.shared.recordLike(video, liked: false)
                                Task { await syncService.removeFromLiked(videoID: video.id, auth: auth) }
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $filterText, prompt: "Filter liked songs")
        .navigationTitle("Liked Songs")
        .navigationBarTitleDisplayMode(.inline)
    }
}
