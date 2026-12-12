import Foundation
import Combine
import AppIntents
import SwiftUI

struct UserPlaylist: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var tracks: [MusicVideo]
    var createdAt: Date
    var customCoverFileName: String?
    var autoDownload: Bool

    init(
        id: UUID = UUID(),
        name: String,
        tracks: [MusicVideo] = [],
        createdAt: Date = Date(),
        customCoverFileName: String? = nil,
        autoDownload: Bool = false
    ) {
        self.id = id
        self.name = name
        self.tracks = tracks
        self.createdAt = createdAt
        self.customCoverFileName = customCoverFileName
        self.autoDownload = autoDownload
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, tracks, createdAt, customCoverFileName, autoDownload
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.tracks = try c.decodeIfPresent([MusicVideo].self, forKey: .tracks) ?? []
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.customCoverFileName = try c.decodeIfPresent(String.self, forKey: .customCoverFileName)
        self.autoDownload = try c.decodeIfPresent(Bool.self, forKey: .autoDownload) ?? false
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var savedTrackIDs: Set<String> = []
    @Published private(set) var playlists: [UserPlaylist] = []
    private let defaults: UserDefaults
    private var accountID: String?
    private var savedKey: String { "muso.savedTrackIDs.\(accountID ?? "guest")" }
    private var playlistsKey: String { "muso.playlists.\(accountID ?? "guest")" }
    nonisolated private static let activeAccountKey = "muso.library.activeAccount"
    private let coversDirectory: URL
    private var coverURLByPlaylistID: [UUID: URL] = [:]

    init(defaults: UserDefaults = .standard, userID: String? = nil) {
        self.defaults = defaults
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Muso/PlaylistCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.coversDirectory = dir
        accountID = userID
        restore()
    }

    func switchAccount(_ userID: String?) {
        accountID = userID
        defaults.set(userID, forKey: Self.activeAccountKey)
        restore()
    }

    func toggleSaved(_ track: MusicTrack) {
        if savedTrackIDs.contains(track.id) { savedTrackIDs.remove(track.id) }
        else { savedTrackIDs.insert(track.id) }
        defaults.set(Array(savedTrackIDs), forKey: savedKey)
    }

    func mergeImportedSavedTrackIDs(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let before = savedTrackIDs.count
        for id in ids where !id.isEmpty {
            savedTrackIDs.insert(id)
        }
        if savedTrackIDs.count != before {
            defaults.set(Array(savedTrackIDs), forKey: savedKey)
        }
    }

    func isSaved(_ track: MusicTrack) -> Bool { savedTrackIDs.contains(track.id) }

    func createPlaylist(_ name: String) -> UserPlaylist? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !playlists.contains(where: { $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) else { return nil }
        let playlist = UserPlaylist(name: trimmed)
        playlists.insert(playlist, at: 0)
        savePlaylists()
        return playlist
    }

    @discardableResult
    func renamePlaylist(_ playlistID: UUID, to newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == playlistID }) else {
            return false
        }
        let conflict = playlists.contains {
            $0.id != playlistID && $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !conflict else { return false }
        playlists[index].name = trimmed
        savePlaylists()
        return true
    }

    func setAutoDownload(_ enabled: Bool, for playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].autoDownload = enabled
        savePlaylists()
        if enabled {
            let downloadable = playlists[index].tracks.filter { !LocalAudioLibraryStore.shared.isLocalTrackID($0.id) }
            if !downloadable.isEmpty {
                DownloadManager.shared.downloadAll(downloadable)
            }
        }
    }

    @discardableResult
    func createOrImportPlaylist(name: String, tracks: [MusicVideo]) -> UserPlaylist {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBase = base.isEmpty ? "Imported Playlist" : base
        var candidate = safeBase
        var suffix = 2
        while playlists.contains(where: { $0.name.localizedCaseInsensitiveCompare(candidate) == .orderedSame }) && suffix < 100 {
            candidate = "\(safeBase) (\(suffix))"
            suffix += 1
        }
        let playlist = UserPlaylist(name: candidate, tracks: tracks)
        playlists.insert(playlist, at: 0)
        savePlaylists()
        return playlist
    }

    func mergeBackupPlaylists(_ imported: [UserPlaylist]) -> Int {
        var added = 0
        for item in imported {
            if let existingIndex = playlists.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(item.name) == .orderedSame }) {
                var addedTracks: [MusicVideo] = []
                for track in item.tracks where !playlists[existingIndex].tracks.contains(where: { QueueDeduplicator.isDuplicate($0, track) }) {
                    playlists[existingIndex].tracks.append(track)
                    addedTracks.append(track)
                }
                if item.autoDownload {
                    playlists[existingIndex].autoDownload = true
                }
                if playlists[existingIndex].autoDownload {
                    let downloadable = (item.autoDownload ? playlists[existingIndex].tracks : addedTracks)
                        .filter { !LocalAudioLibraryStore.shared.isLocalTrackID($0.id) }
                    if !downloadable.isEmpty {
                        DownloadManager.shared.downloadAll(downloadable)
                    }
                }
            } else {
                var clean = item
                clean.customCoverFileName = nil
                playlists.append(clean)
                added += 1
                if clean.autoDownload {
                    let downloadable = clean.tracks.filter { !LocalAudioLibraryStore.shared.isLocalTrackID($0.id) }
                    if !downloadable.isEmpty {
                        DownloadManager.shared.downloadAll(downloadable)
                    }
                }
            }
        }
        savePlaylists()
        return added
    }

    func add(_ track: MusicVideo, to playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }),
              !playlists[index].tracks.contains(where: { QueueDeduplicator.isDuplicate($0, track) }) else { return }
        playlists[index].tracks.append(track)
        let shouldAutoDownload = playlists[index].autoDownload
        savePlaylists()
        if shouldAutoDownload && !LocalAudioLibraryStore.shared.isLocalTrackID(track.id) {
            DownloadManager.shared.download(track)
        }
    }

    func setTracks(_ tracks: [MusicVideo], for playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].tracks = tracks
        let shouldAutoDownload = playlists[index].autoDownload
        savePlaylists()
        if shouldAutoDownload {
            let downloadable = tracks.filter { !LocalAudioLibraryStore.shared.isLocalTrackID($0.id) }
            if !downloadable.isEmpty {
                DownloadManager.shared.downloadAll(downloadable)
            }
        }
    }

    func removeTrack(_ trackID: String, from playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].tracks.removeAll { $0.id == trackID }
        savePlaylists()
    }

    func movePlaylists(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        playlists.move(fromOffsets: offsets, toOffset: destination)
        savePlaylists()
    }

    func duplicateCount(in playlistID: UUID) -> Int {
        guard let playlist = playlists.first(where: { $0.id == playlistID }) else { return 0 }
        var seen: [MusicVideo] = []
        var duplicates = 0
        for track in playlist.tracks {
            if seen.contains(where: { QueueDeduplicator.isDuplicate($0, track) }) {
                duplicates += 1
            } else {
                seen.append(track)
            }
        }
        return duplicates
    }

    @discardableResult
    func removeDuplicates(in playlistID: UUID) -> Int {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return 0 }
        var unique: [MusicVideo] = []
        var removed = 0
        for track in playlists[index].tracks {
            if unique.contains(where: { QueueDeduplicator.isDuplicate($0, track) }) {
                removed += 1
            } else {
                unique.append(track)
            }
        }
        guard removed > 0 else { return 0 }
        playlists[index].tracks = unique
        savePlaylists()
        return removed
    }

    func customCoverURL(for playlist: UserPlaylist) -> URL? {
        coverURLByPlaylistID[playlist.id]
    }

    func setCustomCover(_ imageData: Data, for playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }),
              !imageData.isEmpty, imageData.count <= 15_000_000 else { return }
        let fileName = "cover-\(playlistID.uuidString).jpg"
        let destination = coversDirectory.appendingPathComponent(fileName)
        do {
            try imageData.write(to: destination, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableURL = destination
            try? mutableURL.setResourceValues(values)
            playlists[index].customCoverFileName = fileName
            coverURLByPlaylistID[playlistID] = destination
            savePlaylists()
        } catch {
            /* Keep existing artwork if disk write fails. */
        }
    }

    func clearCustomCover(for playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if let existing = playlists[index].customCoverFileName {
            let url = coversDirectory.appendingPathComponent(existing)
            try? FileManager.default.removeItem(at: url)
        }
        playlists[index].customCoverFileName = nil
        coverURLByPlaylistID.removeValue(forKey: playlistID)
        savePlaylists()
    }

    func deletePlaylist(_ playlistID: UUID) {
        if let playlist = playlists.first(where: { $0.id == playlistID }),
           let cover = playlist.customCoverFileName {
            try? FileManager.default.removeItem(at: coversDirectory.appendingPathComponent(cover))
        }
        playlists.removeAll { $0.id == playlistID }
        coverURLByPlaylistID.removeValue(forKey: playlistID)
        savePlaylists()
    }

    nonisolated static func playlistsForCurrentAccount(defaults: UserDefaults = .standard) -> [UserPlaylist] {
        let userID = defaults.string(forKey: activeAccountKey)
        let key = "muso.playlists.\(userID ?? "guest")"
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([UserPlaylist].self, from: data)) ?? []
    }

    private func rebuildCoverIndex() {
        var map: [UUID: URL] = [:]
        for playlist in playlists {
            guard let fileName = playlist.customCoverFileName,
                  !fileName.contains("/"), !fileName.contains("..") else { continue }
            let url = coversDirectory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: url.path) {
                map[playlist.id] = url
            }
        }
        coverURLByPlaylistID = map
    }

    private func restore() {
        savedTrackIDs = Set(defaults.stringArray(forKey: savedKey) ?? [])
        if let data = defaults.data(forKey: playlistsKey), let stored = try? JSONDecoder().decode([UserPlaylist].self, from: data) {
            playlists = stored
        } else { playlists = [] }
        rebuildCoverIndex()
    }

    private func savePlaylists() {
        if let data = try? JSONEncoder().encode(playlists) {
            defaults.set(data, forKey: playlistsKey)
            MusoAppShortcuts.updateAppShortcutParameters()
            MusoPlaybackHub.shared.notifyStateChanged()
        }
    }
}
