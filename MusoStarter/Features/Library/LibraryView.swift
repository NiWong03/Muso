import Foundation
import SwiftUI
import PhotosUI

struct LibraryView: View {
    let tracks: [MusicTrack]
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: AVPlayerService
    @ObservedObject var downloads: DownloadManager
    @ObservedObject var history: ListeningHistoryStore
    @ObservedObject var auth: GoogleAuthStore
    @ObservedObject var localAudio: LocalAudioLibraryStore = LocalAudioLibraryStore.shared
    @ObservedObject private var syncService: YouTubeSyncService = YouTubeSyncService.shared
    @ObservedObject private var followedArtists: FollowedArtistsStore = FollowedArtistsStore.shared
    var searchResolver: (String) async -> MusicVideo? = { _ in nil }
    var loadArtistProfile: (ArtistSummary) async throws -> ArtistProfile = { _ in throw MusicDiscoveryError.invalidResponse }
    var loadCollectionTracks: (MusicCollection) async throws -> [MusicVideo] = { _ in throw MusicDiscoveryError.invalidResponse }
    @State private var showsCreatePlaylist = false
    @State private var renamingPlaylist: UserPlaylist?
    @State private var renameDraft = ""
    @State private var renameError: String?

    private var savedTracks: [MusicTrack] { tracks.filter { library.savedTrackIDs.contains($0.id) } }

    var body: some View {
        NavigationStack {
            List {
                Section("Your Library") {
                    NavigationLink {
                        LikedSongsView(library: library, player: player, downloads: downloads, auth: auth)
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                LinearGradient(
                                    colors: [Color.purple, HomePalette.coral],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                Image(systemName: "heart.fill")
                                    .font(.title3.bold())
                                    .foregroundStyle(.white)
                            }
                            .frame(width: 40, height: 40)
                            .clipShape(RoundedRectangle(cornerRadius: 10))

                            VStack(alignment: .leading, spacing: 3) {
                                Text("Liked Songs").font(.headline)
                                Text(syncService.likedTracks.isEmpty
                                     ? "Tap the heart on any song to save it here"
                                     : "\(syncService.likedTracks.count) song\(syncService.likedTracks.count == 1 ? "" : "s")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !syncService.likedTracks.isEmpty {
                                Button {
                                    player.playVideos(syncService.likedTracks)
                                } label: {
                                    Image(systemName: "play.fill")
                                        .foregroundStyle(HomePalette.coral)
                                        .frame(width: 36, height: 36)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Play Liked Songs")
                            }
                        }
                        .padding(.vertical, 2)
                    }

                    NavigationLink {
                        FollowedArtistsView(
                            player: player,
                            library: library,
                            downloads: downloads,
                            loadProfile: loadArtistProfile,
                            loadCollectionTracks: loadCollectionTracks
                        )
                    } label: {
                        libraryHubRow(
                            symbol: "person.2.fill",
                            tint: Color.indigo,
                            title: "Following",
                            subtitle: followedArtists.artists.isEmpty
                                ? "Artists & channels you follow"
                                : "\(followedArtists.artists.count) artist\(followedArtists.artists.count == 1 ? "" : "s") & channel\(followedArtists.artists.count == 1 ? "" : "s")"
                        )
                    }

                    NavigationLink {
                        DownloadsView(downloads: downloads, player: player, library: library)
                    } label: {
                        libraryHubRow(
                            symbol: "arrow.down.circle.fill",
                            tint: HomePalette.coral,
                            title: "Downloads",
                            subtitle: downloadsSubtitle
                        )
                    }

                    NavigationLink {
                        LocalFilesView(localAudio: localAudio, player: player, library: library, downloads: downloads)
                    } label: {
                        libraryHubRow(
                            symbol: "folder.fill",
                            tint: Color.blue,
                            title: "Local Files",
                            subtitle: localAudio.tracks.isEmpty
                                ? "Import MP3, FLAC, M4A, or WAV"
                                : "\(localAudio.tracks.count) tracks · \(localAudio.formattedStorageSize)"
                        )
                    }

                    NavigationLink {
                        StatsAndRecapView(history: history, player: player, library: library, downloads: downloads)
                    } label: {
                        libraryHubRow(
                            symbol: "chart.bar.fill",
                            tint: Color.purple,
                            title: "Stats & Recap",
                            subtitle: history.playEvents.isEmpty
                                ? "Listening hours, top tracks & Recap"
                                : "\(history.playEvents.count) logged plays"
                        )
                    }

                    NavigationLink {
                        LibraryTransferView(
                            library: library,
                            history: history,
                            auth: auth,
                            searchResolver: searchResolver
                        )
                    } label: {
                        libraryHubRow(
                            symbol: "arrow.left.arrow.right.circle.fill",
                            tint: Color.teal,
                            title: "Import, Export & Sync",
                            subtitle: "M3U, CSV, YouTube Sync & Full Backup"
                        )
                    }
                }

                Section("Playlists") {
                    if library.playlists.isEmpty {
                        ContentUnavailableView("No Playlists Yet", systemImage: "music.note.list",
                                               description: Text("Create a playlist, import M3U/CSV, or add songs from Search."))
                            .listRowBackground(Color.clear)
                    }
                    ForEach(library.playlists) { playlist in
                        NavigationLink {
                            UserPlaylistView(playlistID: playlist.id, library: library, player: player, downloads: downloads, auth: auth)
                        } label: {
                            HStack(spacing: 12) {
                                MusicArtwork(
                                    url: playlist.tracks.first?.thumbnailURL,
                                    localURL: library.customCoverURL(for: playlist)
                                        ?? playlist.tracks.first.flatMap { downloads.localArtworkURL(for: $0.id) ?? localAudio.artworkURL(for: $0.id) }
                                )
                                    .frame(width: 58, height: 58)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(playlist.name).font(.headline)
                                    Text("\(playlist.tracks.count) songs").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if !playlist.tracks.isEmpty {
                                    Button { player.playVideos(playlist.tracks) } label: {
                                        Image(systemName: "play.fill").frame(width: 44, height: 44)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Play \(playlist.name)")
                                }
                            }
                        }
                        .contextMenu {
                            Button("Rename playlist", systemImage: "pencil") {
                                renameDraft = playlist.name
                                renameError = nil
                                renamingPlaylist = playlist
                            }
                            Divider()
                            PlaylistQueueActions(player: player, tracks: playlist.tracks)
                            if !playlist.tracks.isEmpty {
                                Divider()
                                Button("Download all songs", systemImage: "arrow.down.circle") {
                                    downloads.downloadAll(playlist.tracks)
                                }
                            }
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { library.deletePlaylist(playlist.id) }
                        }
                    }
                    .onMove { offsets, destination in
                        library.movePlaylists(fromOffsets: offsets, toOffset: destination)
                    }

                    Button { showsCreatePlaylist = true } label: {
                        Label("Create Playlist", systemImage: "plus")
                    }
                }
                Section("Saved Songs") {
                    if savedTracks.isEmpty {
                        Text("Save a track from Home to see it here.").foregroundStyle(.secondary)
                    } else {
                        ForEach(savedTracks) { track in
                            MusicTrackRow(track: track, isSaved: true,
                                          onSave: { library.toggleSaved(track) }, onPlay: { play(track) })
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if library.playlists.count >= 2 {
                        EditButton()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsCreatePlaylist = true } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Create playlist")
                }
            }
            .sheet(isPresented: $showsCreatePlaylist) {
                CreatePlaylistView(library: library)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
            .alert(
                "Rename Playlist",
                isPresented: Binding(
                    get: { renamingPlaylist != nil },
                    set: { if !$0 { renamingPlaylist = nil; renameError = nil } }
                )
            ) {
                TextField("Playlist name", text: $renameDraft)
                    .textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) {
                    renamingPlaylist = nil
                    renameError = nil
                }
                Button("Save") {
                    if let target = renamingPlaylist {
                        if library.renamePlaylist(target.id, to: renameDraft) {
                            renamingPlaylist = nil
                            renameError = nil
                        } else {
                            renameError = "Enter a unique, non-empty playlist name."
                        }
                    }
                }
            } message: {
                if let renameError {
                    Text(renameError)
                }
            }
        }
    }

    private var downloadsSubtitle: String {
        if !downloads.activeDownloads.isEmpty {
            return "\(downloads.tracks.count) downloaded · \(downloads.activeDownloads.count) downloading"
        } else if downloads.tracks.isEmpty {
            return "Play songs without internet"
        } else {
            return "\(downloads.tracks.count) songs · \(downloads.formattedStorageSize)"
        }
    }

    private func libraryHubRow(symbol: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func play(_ track: MusicTrack) {
        player.setQueue(savedTracks.map(\.playableTrack), startAt: savedTracks.firstIndex(of: track) ?? 0)
    }
}

struct CreatePlaylistView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: LibraryStore
    var onCreated: (UserPlaylist) -> Void = { _ in }
    @State private var name = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Playlist name") {
                    TextField("My playlist", text: $name).textInputAutocapitalization(.words)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("New Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        if let playlist = library.createPlaylist(name) { onCreated(playlist); dismiss() }
                        else { error = "Enter a name that is not already in your library." }
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct AddToPlaylistMenu: View {
    @ObservedObject var library: LibraryStore
    let track: MusicVideo
    var minimal = false
    var showsTitle = false
    @State private var showsCreate = false

    var body: some View {
        Menu {
            if library.playlists.isEmpty {
                Button("Create Playlist…", systemImage: "plus") { showsCreate = true }
            } else {
                ForEach(library.playlists) { playlist in
                    Button(playlist.name, systemImage: "text.badge.plus") {
                        library.add(track, to: playlist.id)
                    }
                }
                Divider()
                Button("New Playlist…", systemImage: "plus") { showsCreate = true }
            }
        } label: {
            if showsTitle {
                Label("Add to playlist", systemImage: "text.badge.plus")
                    .font(.subheadline).padding(.horizontal, 12).frame(minHeight: 44)
            } else {
            Image(systemName: minimal ? "plus" : "text.badge.plus")
                .font(.system(size: minimal ? 14 : 17, weight: .regular))
                .foregroundStyle(minimal ? Color.secondary : Color.accentColor)
                .frame(width: minimal ? 28 : 36, height: minimal ? 28 : 36)
                .background(minimal ? Color(.tertiarySystemFill) : .clear, in: Circle())
                .frame(width: minimal ? 44 : 36, height: minimal ? 44 : 36).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add \(track.title) to a playlist")
        .sheet(isPresented: $showsCreate) { CreatePlaylistView(library: library) { playlist in library.add(track, to: playlist.id) }.presentationDetents([.medium]) }
    }
}

struct UserPlaylistView: View {
    let playlistID: UUID
    @ObservedObject var library: LibraryStore
    @ObservedObject var player: AVPlayerService
    @ObservedObject var downloads: DownloadManager
    @ObservedObject var auth: GoogleAuthStore
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var statusBanner: String?
    @State private var showsRenameAlert = false
    @State private var renameDraft = ""

    private var playlist: UserPlaylist? { library.playlists.first { $0.id == playlistID } }
    private var duplicateCount: Int { library.duplicateCount(in: playlistID) }

    var body: some View {
        Group {
            if let playlist {
                List {
                    Section {
                        HStack(spacing: 16) {
                            MusicArtwork(
                                url: playlist.tracks.first?.thumbnailURL,
                                localURL: library.customCoverURL(for: playlist)
                                    ?? playlist.tracks.first.flatMap { downloads.localArtworkURL(for: $0.id) ?? LocalAudioLibraryStore.shared.artworkURL(for: $0.id) },
                                maxPixelSize: 512
                            )
                            .frame(width: 88, height: 88)
                            .clipShape(RoundedRectangle(cornerRadius: 14))

                            VStack(alignment: .leading, spacing: 8) {
                                Text(playlist.name).font(.title3.bold()).lineLimit(2)
                                Text("\(playlist.tracks.count) songs").font(.subheadline).foregroundStyle(.secondary)
                                HStack(spacing: 10) {
                                    Button {
                                        renameDraft = playlist.name
                                        showsRenameAlert = true
                                    } label: {
                                        Label("Rename", systemImage: "pencil")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .buttonStyle(.bordered)

                                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                                        Label("Cover", systemImage: "photo")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .buttonStyle(.bordered)
                                    if playlist.customCoverFileName != nil {
                                        Button("Reset") {
                                            library.clearCustomCover(for: playlistID)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)

                        if let statusBanner {
                            Text(statusBanner)
                                .font(.footnote)
                                .foregroundStyle(HomePalette.coral)
                        }

                        if !playlist.tracks.isEmpty {
                            HStack(spacing: 10) {
                                Button {
                                    player.playVideos(playlist.tracks)
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)

                                Button {
                                    player.playVideosShuffled(playlist.tracks)
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                            }
                            .padding(.vertical, 2)

                            Button {
                                let downloadable = playlist.tracks.filter { !LocalAudioLibraryStore.shared.isLocalTrackID($0.id) }
                                downloads.downloadAll(downloadable)
                                statusBanner = "Queued \(downloadable.count) track\(downloadable.count == 1 ? "" : "s") for offline download."
                            } label: {
                                Label("Download All", systemImage: "arrow.down.circle")
                            }
                        }

                        Toggle(isOn: Binding(
                            get: { playlist.autoDownload },
                            set: { enabled in
                                library.setAutoDownload(enabled, for: playlistID)
                                statusBanner = enabled
                                    ? "Auto-download enabled — all songs in \"\(playlist.name)\" will download automatically."
                                    : "Auto-download turned off for \"\(playlist.name)\"."
                            }
                        )) {
                            Label("Auto-Download Songs", systemImage: "arrow.down.circle.fill")
                        }

                        if duplicateCount > 0 {
                            Button {
                                let removed = library.removeDuplicates(in: playlistID)
                                statusBanner = "Removed \(removed) duplicate track\(removed == 1 ? "" : "s")."
                            } label: {
                                Label("Remove \(duplicateCount) Duplicate\(duplicateCount == 1 ? "" : "s")", systemImage: "wand.and.stars")
                                    .foregroundStyle(HomePalette.coral)
                            }
                        }

                        if auth.isSignedIn && !playlist.tracks.isEmpty {
                            Button {
                                Task {
                                    statusBanner = await YouTubeSyncService.shared.exportPlaylistToYouTube(playlist, auth: auth)
                                }
                            } label: {
                                Label("Upload Playlist to YouTube Music", systemImage: "arrow.up.circle")
                            }
                        }
                    }

                    if playlist.tracks.isEmpty {
                        ContentUnavailableView("Playlist Is Empty", systemImage: "music.note.list",
                                               description: Text("Use Search to add songs to this playlist."))
                    } else {
                        Section {
                            ForEach(Array(playlist.tracks.enumerated()), id: \.offset) { index, video in
                                HStack {
                                    Button { player.playVideos(playlist.tracks, startAt: index) } label: {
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
                                    TrackDetailsMenu(video: video, player: player, library: library, downloads: downloads) {
                                        library.removeTrack(video.id, from: playlistID)
                                    }
                                }
                            }
                            .onMove { offsets, destination in
                                var reordered = playlist.tracks
                                reordered.move(fromOffsets: offsets, toOffset: destination)
                                library.setTracks(reordered, for: playlistID)
                            }
                        } header: {
                            HStack {
                                Text("Tracks")
                                Spacer()
                                Menu { PlaylistQueueActions(player: player, tracks: playlist.tracks) } label: {
                                    Image(systemName: "text.append")
                                }.accessibilityLabel("Queue playlist")
                            }
                        }
                    }
                }
                .toolbar { EditButton() }
                .onChange(of: selectedPhotoItem) { _, newItem in
                    guard let newItem else { return }
                    Task {
                        if let data = try? await newItem.loadTransferable(type: Data.self) {
                            library.setCustomCover(data, for: playlistID)
                            statusBanner = "Updated playlist cover."
                        }
                    }
                }
            } else {
                ContentUnavailableView("Playlist Removed", systemImage: "music.note.list")
            }
        }
        .navigationTitle(playlist?.name ?? "Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Rename Playlist", isPresented: $showsRenameAlert) {
            TextField("Playlist name", text: $renameDraft)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                if library.renamePlaylist(playlistID, to: renameDraft) {
                    statusBanner = "Renamed playlist."
                } else {
                    statusBanner = "Enter a unique, non-empty playlist name."
                }
            }
        }
    }
}

struct PlaylistQueueActions: View {
    @ObservedObject var player: AVPlayerService
    let tracks: [MusicVideo]

    var body: some View {
        Button("Play playlist next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            player.enqueueCollection(tracks, next: true)
        }.disabled(tracks.isEmpty)
        Button("Add playlist to end", systemImage: "text.append") {
            player.enqueueCollection(tracks)
        }.disabled(tracks.isEmpty)
    }
}

struct TrackPlaylistPicker: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: LibraryStore
    let tracks: [MusicVideo]

    init(library: LibraryStore, track: MusicVideo) {
        self.library = library
        self.tracks = [track]
    }

    init(library: LibraryStore, tracks: [MusicVideo]) {
        self.library = library
        self.tracks = tracks
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(library.playlists) { playlist in
                    Button(playlist.name, systemImage: "music.note.list") {
                        tracks.forEach { library.add($0, to: playlist.id) }
                        dismiss()
                    }
                }
                NavigationLink("New playlist…") {
                    CreatePlaylistView(library: library) { playlist in
                        tracks.forEach { library.add($0, to: playlist.id) }
                        dismiss()
                    }
                }
            }
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
