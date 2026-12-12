import Foundation
import Combine
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

/// Synchronizes Now Playing metadata, playlists, and remote playback commands with an Apple Watch companion app.
@MainActor
final class WatchConnectivityManager: NSObject, ObservableObject {
    static let shared = WatchConnectivityManager()

    @Published private(set) var isReachable = false
    @Published private(set) var isPaired = false
    @Published private(set) var isWatchAppInstalled = false

    var isSupported: Bool {
        #if canImport(WatchConnectivity)
        return WCSession.isSupported()
        #else
        return false
        #endif
    }

    #if canImport(WatchConnectivity)
    nonisolated(unsafe) private var session: WCSession?
    #endif

    private override init() {
        super.init()
    }

    func activate() {
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported() else { return }
        let wc = WCSession.default
        if wc.delegate == nil {
            wc.delegate = self
        }
        session = wc
        if wc.activationState != .activated {
            wc.activate()
        } else {
            refreshSessionFlags(wc)
        }
        #endif
    }

    func publishSnapshot() {
        #if canImport(WatchConnectivity)
        guard let session,
              session.activationState == .activated,
              session.isPaired,
              session.isWatchAppInstalled else { return }
        let payload = buildPayload()
        try? session.updateApplicationContext(payload)
        if session.isReachable {
            session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
        #endif
    }

    private func buildPayload() -> [String: Any] {
        let hub = MusoPlaybackHub.shared
        let player = hub.player
        let current = player?.queueStore.current?.video
        let artist = current.map { VideoArtistResolver.shared.artist(for: $0) } ?? ""
        let playlistsPayload: [[String: Any]] = (hub.library?.playlists.prefix(20) ?? []).map { playlist in
            [
                "id": playlist.id.uuidString,
                "name": playlist.name,
                "count": playlist.tracks.count
            ]
        }
        let upcomingPayload: [[String: Any]] = {
            guard let queue = player?.queueStore else { return [] }
            let start = min(queue.index + 1, queue.entries.count)
            return queue.entries.dropFirst(start).prefix(10).map { entry in
                [
                    "id": entry.id.uuidString,
                    "title": entry.video.title,
                    "artist": VideoArtistResolver.shared.artist(for: entry.video)
                ]
            }
        }()

        return [
            "trackID": current?.id ?? "",
            "title": current?.title ?? "Not Playing",
            "artist": artist,
            "artworkURL": current?.thumbnailURL?.absoluteString ?? "",
            "isPlaying": player?.isPlaying ?? false,
            "isOffline": player?.isPlayingOffline ?? false,
            "isShuffled": player?.queueStore.isShuffled ?? false,
            "repeatMode": player?.queueStore.repeatMode.rawValue ?? RepeatMode.off.rawValue,
            "isLiked": current.map { YouTubeSyncService.shared.isLiked($0.id) } ?? false,
            "elapsedTime": player?.elapsedTime ?? 0,
            "duration": player?.duration ?? 0,
            "downloadCount": (hub.downloads?.tracks.count ?? 0) + LocalAudioLibraryStore.shared.tracks.count,
            "playlists": playlistsPayload,
            "upcoming": upcomingPayload,
            "updatedAt": Date().timeIntervalSince1970
        ]
    }

    private func handleCommand(_ message: [String: Any]) {
        guard let command = message["command"] as? String else { return }
        let hub = MusoPlaybackHub.shared
        switch command {
        case "play":
            hub.play()
        case "pause":
            hub.pause()
        case "toggle":
            hub.togglePlayPause()
        case "next":
            hub.next()
        case "previous":
            hub.previous()
        case "shuffle":
            hub.toggleShuffle()
        case "repeat":
            hub.cycleRepeat()
        case "like":
            hub.toggleLikeCurrent()
        case "playDownloads":
            _ = hub.playDownloads(shuffled: (message["shuffled"] as? Bool) ?? false)
        case "playPlaylist":
            if let idStr = message["playlistID"] as? String, let id = UUID(uuidString: idStr) {
                _ = hub.playPlaylist(id: id)
            }
        case "playQueueEntry":
            if let idStr = message["entryID"] as? String, let id = UUID(uuidString: idStr) {
                hub.player?.playEntry(id)
                hub.notifyStateChanged()
            }
        case "seek":
            if let seconds = message["seconds"] as? Double {
                hub.seek(to: seconds)
            }
        case "playQuery":
            if let query = message["query"] as? String {
                Task { _ = await hub.playQuery(query) }
            }
        case "requestSync":
            publishSnapshot()
        default:
            break
        }
    }

    #if canImport(WatchConnectivity)
    private func refreshSessionFlags(_ session: WCSession) {
        guard session.activationState == .activated else { return }
        isPaired = session.isPaired
        isWatchAppInstalled = session.isWatchAppInstalled
        isReachable = session.isReachable
    }
    #endif
}

#if canImport(WatchConnectivity)
extension WatchConnectivityManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let isActivated = activationState == .activated
        let paired = isActivated ? session.isPaired : false
        let installed = isActivated ? session.isWatchAppInstalled : false
        let reachable = isActivated ? session.isReachable : false
        Task { @MainActor in
            self.isPaired = paired
            self.isWatchAppInstalled = installed
            self.isReachable = reachable
            if isActivated && paired && installed {
                self.publishSnapshot()
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isReachable = reachable
            if reachable { self.publishSnapshot() }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        // Extract Sendable primitives before hopping to MainActor.
        let command = message["command"] as? String
        let playlistID = message["playlistID"] as? String
        let entryID = message["entryID"] as? String
        let query = message["query"] as? String
        let shuffled = message["shuffled"] as? Bool
        let seconds = message["seconds"] as? Double

        Task { @MainActor in
            var safe: [String: Any] = [:]
            if let command { safe["command"] = command }
            if let playlistID { safe["playlistID"] = playlistID }
            if let entryID { safe["entryID"] = entryID }
            if let query { safe["query"] = query }
            if let shuffled { safe["shuffled"] = shuffled }
            if let seconds { safe["seconds"] = seconds }
            self.handleCommand(safe)
        }
    }
}
#endif
