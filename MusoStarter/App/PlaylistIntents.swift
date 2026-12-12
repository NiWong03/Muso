import AppIntents
import Foundation

@available(iOS 16.0, *)
enum SiriMusicSource: String, AppEnum {
    case all
    case youtube
    case soundCloud

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Music Source" }
    static var caseDisplayRepresentations: [SiriMusicSource: DisplayRepresentation] {
        [
            .all: "YouTube & SoundCloud",
            .youtube: "YouTube Music",
            .soundCloud: "SoundCloud"
        ]
    }
}

@available(iOS 16.0, *)
struct LibraryPlaylistEntity: AppEntity, Identifiable, Hashable, Sendable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Playlist")
    static let defaultQuery = LibraryPlaylistQuery()
    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

@available(iOS 16.0, *)
struct LibraryPlaylistQuery: EntityStringQuery, EnumerableEntityQuery {
    private func loadAllEntities() -> [LibraryPlaylistEntity] {
        var entities: [LibraryPlaylistEntity] = []
        let likedTracks = YouTubeSyncService.likedTracksForCurrentAccount()
        if !likedTracks.isEmpty {
            entities.append(LibraryPlaylistEntity(id: YouTubeSyncService.likedPlaylistIdentifier, name: "Liked Songs"))
        }
        let userPlaylists = LibraryStore.playlistsForCurrentAccount()
            .map { LibraryPlaylistEntity(id: $0.id.uuidString, name: $0.name) }
        entities.append(contentsOf: userPlaylists)
        return entities
    }

    func allEntities() async throws -> [LibraryPlaylistEntity] {
        loadAllEntities()
    }

    func entities(for identifiers: [String]) async throws -> [LibraryPlaylistEntity] {
        let wanted = Set(identifiers)
        return loadAllEntities().filter { wanted.contains($0.id) }
    }

    func suggestedEntities() async throws -> [LibraryPlaylistEntity] {
        loadAllEntities()
    }

    func entities(matching string: String) async throws -> [LibraryPlaylistEntity] {
        let cleaned = MusoPlaybackHub.cleanedPlaylistQuery(string)
        let query = cleaned.isEmpty ? string.trimmingCharacters(in: .whitespacesAndNewlines) : cleaned
        let all = loadAllEntities()
        guard !query.isEmpty else { return all }
        let exact = all.filter { $0.name.localizedCaseInsensitiveCompare(query) == .orderedSame }
        if !exact.isEmpty { return exact }
        return all.filter {
            $0.name.localizedCaseInsensitiveContains(query) || query.localizedCaseInsensitiveContains($0.name)
        }
    }
}

@available(iOS 16.0, *)
struct PlayLibraryPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Playlist"
    static let description = IntentDescription("Start playing a playlist or Liked Songs from your Muso library.")
    static let openAppWhenRun = true

    @Parameter(title: "Playlist", requestValueDialog: IntentDialog("Which playlist should Muso play?"))
    var playlist: LibraryPlaylistEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let targetID = playlist.id
        let targetName = playlist.name
        MusoPlaybackHub.shared.enqueueOrRun {
            _ = MusoPlaybackHub.shared.playPlaylist(identifier: targetID, fallbackName: targetName)
        }
        return .result(dialog: "Playing \(targetName) in Muso.")
    }
}

@available(iOS 16.0, *)
struct PlayLikedSongsIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Liked Songs"
    static let description = IntentDescription("Start playing your Liked Songs playlist in Muso.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        MusoPlaybackHub.shared.enqueueOrRun {
            _ = MusoPlaybackHub.shared.playLikedSongs()
        }
        return .result(dialog: "Playing your Liked Songs in Muso.")
    }
}

@available(iOS 16.0, *)
struct PlaySongInMusoIntent: AppIntent {
    static let title: LocalizedStringResource = "Play a Song in Muso"
    static let description = IntentDescription("Search YouTube Music or SoundCloud and play a song or artist in Muso.")
    static let openAppWhenRun = true

    @Parameter(title: "Song or Artist", requestValueDialog: IntentDialog("What song or artist should Muso play?"))
    var query: String

    @Parameter(title: "Source", default: .all)
    var source: SiriMusicSource

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let searchText = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferredSource = source.rawValue
        MusoPlaybackHub.shared.enqueueOrRun {
            Task { @MainActor in
                _ = await MusoPlaybackHub.shared.playQuery(searchText, source: preferredSource)
            }
        }
        return .result(dialog: "Playing \(searchText) in Muso.")
    }
}

@available(iOS 16.0, *)
struct PlayDownloadsIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Offline Downloads"
    static let description = IntentDescription("Shuffle and play your downloaded songs and local audio files in Muso.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        MusoPlaybackHub.shared.enqueueOrRun {
            _ = MusoPlaybackHub.shared.playDownloads(shuffled: true)
        }
        return .result(dialog: "Shuffling your downloads in Muso.")
    }
}

@available(iOS 16.0, *)
struct TogglePlaybackIntent: AppIntent {
    static let title: LocalizedStringResource = "Play or Pause Muso"
    static let description = IntentDescription("Toggle playback in Muso.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        MusoPlaybackHub.shared.togglePlayPause()
        return .result()
    }
}

@available(iOS 16.0, *)
struct NextTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip to Next Song"
    static let description = IntentDescription("Skip to the next track in Muso.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        MusoPlaybackHub.shared.next()
        return .result()
    }
}

@available(iOS 16.0, *)
struct PreviousTrackIntent: AppIntent {
    static let title: LocalizedStringResource = "Previous Song"
    static let description = IntentDescription("Return to the previous track in Muso.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        MusoPlaybackHub.shared.previous()
        return .result()
    }
}

@available(iOS 16.0, *)
struct ToggleShuffleIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Shuffle in Muso"
    static let description = IntentDescription("Turn shuffle on or off for the current queue in Muso.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        MusoPlaybackHub.shared.toggleShuffle()
        return .result()
    }
}

@available(iOS 16.0, *)
struct MusoAppShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .red

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayLibraryPlaylistIntent(),
            phrases: [
                "Play \(\.$playlist) playlist in \(.applicationName)",
                "Play playlist \(\.$playlist) in \(.applicationName)",
                "Play \(\.$playlist) in \(.applicationName)",
                "Play \(\.$playlist) playlist on \(.applicationName)",
                "Start \(\.$playlist) in \(.applicationName)"
            ],
            shortTitle: "Play Playlist",
            systemImageName: "music.note.list"
        )
        AppShortcut(
            intent: PlayLikedSongsIntent(),
            phrases: [
                "Play my liked songs in \(.applicationName)",
                "Play liked songs in \(.applicationName)"
            ],
            shortTitle: "Play Liked Songs",
            systemImageName: "heart.fill"
        )
        AppShortcut(
            intent: PlaySongInMusoIntent(),
            phrases: [
                "Play a song in \(.applicationName)",
                "Search and play in \(.applicationName)",
                "Play from \(\.$source) in \(.applicationName)"
            ],
            shortTitle: "Play a Song",
            systemImageName: "play.circle.fill"
        )
        AppShortcut(
            intent: PlayDownloadsIntent(),
            phrases: [
                "Play my downloads in \(.applicationName)",
                "Play offline music in \(.applicationName)"
            ],
            shortTitle: "Play Downloads",
            systemImageName: "arrow.down.circle.fill"
        )
        AppShortcut(
            intent: NextTrackIntent(),
            phrases: [
                "Skip song in \(.applicationName)",
                "Next track in \(.applicationName)"
            ],
            shortTitle: "Next Song",
            systemImageName: "forward.end.fill"
        )
    }
}
