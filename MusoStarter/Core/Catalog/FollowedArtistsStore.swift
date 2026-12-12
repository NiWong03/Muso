import Foundation
import Combine

struct FollowedArtist: Identifiable, Codable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let subtitle: String
    let thumbnailURL: URL?
    let followedAt: Date

    nonisolated init(
        id: String,
        name: String,
        subtitle: String = "",
        thumbnailURL: URL? = nil,
        followedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.followedAt = followedAt
    }

    nonisolated var isSoundCloud: Bool {
        SoundCloudInput.isSoundCloudArtistID(id)
    }

    nonisolated var asSummary: ArtistSummary {
        ArtistSummary(id: id, name: name, subtitle: subtitle, thumbnailURL: thumbnailURL)
    }
}

/// Persists artists and channels followed by the user across YouTube Music and SoundCloud.
@MainActor
final class FollowedArtistsStore: ObservableObject {
    static let shared = FollowedArtistsStore()

    @Published private(set) var artists: [FollowedArtist] = [] {
        didSet { followedIDs = Set(artists.map(\.id)) }
    }

    private let defaults: UserDefaults
    private var accountID: String?
    private var followedIDs: Set<String> = []
    private var storageKey: String { "muso.followedArtists.\(accountID ?? "guest")" }
    nonisolated private static let activeAccountKey = "muso.followedArtists.activeAccount"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restore()
    }

    func switchAccount(_ userID: String?) {
        accountID = userID
        defaults.set(userID, forKey: Self.activeAccountKey)
        restore()
    }

    func isFollowed(_ artistID: String) -> Bool {
        followedIDs.contains(artistID)
    }

    func toggleFollow(_ summary: ArtistSummary) {
        if isFollowed(summary.id) {
            unfollow(summary.id)
        } else {
            follow(summary)
        }
    }

    func follow(_ summary: ArtistSummary) {
        let trimmed = summary.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.id.isEmpty, !trimmed.isEmpty else { return }
        if let existingIdx = artists.firstIndex(where: { $0.id == summary.id }) {
            let existing = artists[existingIdx]
            artists[existingIdx] = FollowedArtist(
                id: summary.id,
                name: trimmed,
                subtitle: summary.subtitle.isEmpty ? existing.subtitle : summary.subtitle,
                thumbnailURL: summary.thumbnailURL ?? existing.thumbnailURL,
                followedAt: existing.followedAt
            )
        } else {
            artists.insert(
                FollowedArtist(
                    id: summary.id,
                    name: trimmed,
                    subtitle: summary.subtitle,
                    thumbnailURL: summary.thumbnailURL
                ),
                at: 0
            )
        }
        persist()
    }

    func unfollow(_ artistID: String) {
        artists.removeAll { $0.id == artistID }
        persist()
    }

    @discardableResult
    func mergeImportedArtists(_ imported: [FollowedArtist]) -> Int {
        guard !imported.isEmpty else { return 0 }
        var existingIDs = Set(artists.map(\.id))
        var added = 0
        for item in imported where !item.id.isEmpty && !item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if existingIDs.insert(item.id).inserted {
                artists.append(item)
                added += 1
            }
        }
        if added > 0 {
            persist()
        }
        return added
    }

    nonisolated static func followedForCurrentAccount(defaults: UserDefaults = .standard) -> [FollowedArtist] {
        let userID = defaults.string(forKey: activeAccountKey)
        let key = "muso.followedArtists.\(userID ?? "guest")"
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([FollowedArtist].self, from: data)) ?? []
    }

    private func restore() {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([FollowedArtist].self, from: data) else {
            artists = []
            return
        }
        artists = decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(artists) {
            defaults.set(data, forKey: storageKey)
        }
        MusoPlaybackHub.shared.notifyStateChanged()
    }
}
