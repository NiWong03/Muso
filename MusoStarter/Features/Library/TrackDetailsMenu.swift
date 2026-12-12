import SwiftUI
import UIKit

/// Presents the native iOS share sheet for any YouTube or SoundCloud track link.
@MainActor
enum TrackSharePresenter {
    static func share(_ video: MusicVideo) {
        guard !video.id.hasPrefix("local_") else { return }
        if let url = SoundCloudInput.cachedShareURL(forTrackID: video.id) {
            present(items: [url])
            return
        }
        Task { @MainActor in
            if let resolved = await SoundCloudService.shared.resolveShareURL(for: video) {
                present(items: [resolved])
            }
        }
    }

    private static func present(items: [Any]) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              var top = scene.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene.windows.first?.rootViewController else {
            return
        }
        while let presented = top.presentedViewController {
            top = presented
        }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }
}

struct DetailsMenuLabel: View {
    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 14, weight: .regular))
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 28)
            .background(Color(.tertiarySystemFill), in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

struct TrackDetailsMenu: View {
    let video: MusicVideo
    @ObservedObject var player: AVPlayerService
    @ObservedObject var library: LibraryStore
    @ObservedObject var downloads: DownloadManager
    var onDelete: (() -> Void)? = nil
    @State private var showsPlaylists = false
    @ObservedObject private var syncService: YouTubeSyncService = YouTubeSyncService.shared

    var body: some View {
        let liked = syncService.isLiked(video.id)
        Menu {
            Button(liked ? "Remove from Liked Songs" : "Add to Liked Songs", systemImage: liked ? "heart.slash.fill" : "heart") {
                ContentFilterAndRecsStore.shared.recordLike(video, liked: !liked)
                Task { await syncService.toggleLike(video: video, auth: MusoPlaybackHub.shared.auth) }
            }
            if !video.id.hasPrefix("local_") {
                if let directURL = SoundCloudInput.cachedShareURL(forTrackID: video.id) {
                    ShareLink(item: directURL) {
                        Label("Share link", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Button("Share link", systemImage: "square.and.arrow.up") {
                        TrackSharePresenter.share(video)
                    }
                }
            }
            Divider()
            Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.enqueue(video, next: true) }
            Button("Play last", systemImage: "text.append") { player.enqueue(video) }
            Button("Add to playlist", systemImage: "text.badge.plus") { showsPlaylists = true }
            Divider()
            DownloadMenuItems(video: video, downloads: downloads)
            Divider()
            Button("Don't play this song", systemImage: "hand.raised", role: .destructive) {
                ContentFilterAndRecsStore.shared.blockTrack(video)
            }
            if !video.channelTitle.isEmpty {
                Button("Block artist", systemImage: "person.slash", role: .destructive) {
                    ContentFilterAndRecsStore.shared.blockArtist(video.channelTitle)
                }
            }
            if let onDelete {
                Divider()
                Button("Delete from playlist", systemImage: "trash", role: .destructive, action: onDelete)
            }
        } label: { DetailsMenuLabel() }
        .buttonStyle(.plain)
        .accessibilityLabel("Details for \(video.title)")
        .sheet(isPresented: $showsPlaylists) { TrackPlaylistPicker(library: library, track: video) }
    }
}

struct CollectionDetailsMenu: View {
    let collection: MusicCollection
    @ObservedObject var player: AVPlayerService
    @ObservedObject var library: LibraryStore
    let loadTracks: (MusicCollection) async throws -> [MusicVideo]
    @State private var operation: Task<Void, Never>?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectedTracks: [MusicVideo] = []
    @State private var showsPlaylists = false

    private enum Action { case next, last, save }

    var body: some View {
        Menu {
            Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { perform(.next) }
            Button("Play last", systemImage: "text.append") { perform(.last) }
            Button("Add to playlist", systemImage: "text.badge.plus") { perform(.save) }
        } label: {
            if isLoading { ProgressView().frame(width: 44, height: 44) }
            else { DetailsMenuLabel() }
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityLabel(isLoading ? "Loading \(collection.title)" : "Details for \(collection.title)")
        .sheet(isPresented: $showsPlaylists) { TrackPlaylistPicker(library: library, tracks: selectedTracks) }
        .alert("Couldn’t load playlist", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .onDisappear { operation?.cancel(); isLoading = false }
    }

    private func perform(_ action: Action) {
        guard !isLoading else { return }
        isLoading = true
        operation = Task { @MainActor in
            defer { isLoading = false }
            do {
                let tracks = try await loadTracks(collection)
                try Task.checkCancellation()
                guard !tracks.isEmpty else {
                    errorMessage = "This playlist has no playable tracks."
                    return
                }
                switch action {
                case .next: player.enqueueCollection(tracks, next: true)
                case .last: player.enqueueCollection(tracks)
                case .save: selectedTracks = tracks; showsPlaylists = true
                }
            } catch is CancellationError {
            } catch { if !Task.isCancelled { errorMessage = error.localizedDescription } }
        }
    }
}
