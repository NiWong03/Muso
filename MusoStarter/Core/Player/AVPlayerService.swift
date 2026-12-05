import Foundation
import AVFoundation
import Combine
import MediaPlayer
import UIKit

final class PlaybackTimeline: ObservableObject {
    @Published private(set) var elapsedTime: Double = 0
    @Published private(set) var duration: Double = 0

    func update(elapsedTime: Double, duration: Double) {
        if self.elapsedTime != elapsedTime { self.elapsedTime = elapsedTime }
        if self.duration != duration { self.duration = duration }
    }
}

final class AVPlayerService: PlayerService, ObservableObject {
    @Published private(set) var currentTrack: PlayableTrack?
    @Published private(set) var isPlaying = false
    @Published private(set) var errorMessage: String?

    let timeline = PlaybackTimeline()
    var elapsedTime: Double { timeline.elapsedTime }
    var duration: Double { timeline.duration }
    private let player = AVPlayer()
    private var timeObserver: Any?
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var sessionObservers: [NSObjectProtocol] = []
    private var artworkTask: Task<Void, Never>?
    private var artwork: MPMediaItemArtwork?
    private var loadID = UUID()
    private var resumeAfterInterruption = false
    let queueStore: PlaybackQueueStore
    let trackResumeStore: TrackResumeStore
    private let resolver: YouTubeServing
    var autoplaySource: ((MusicVideo, Set<String>) async throws -> [MusicVideo])?
    var onPlayed: ((MusicVideo) -> Void)?
    var localAudioLookup: ((String) -> URL?)?
    var localArtworkLookup: ((String) -> URL?)?
    @Published private(set) var isPreparing = false
    @Published private(set) var isPlayingOffline = false
    private var preparation: Task<Void, Never>?
    private var preparationID = UUID()
    private var radioTask: Task<Void, Never>?
    private var radioRequestID = UUID()
    private var radioSeedID: UUID?
    private var recordedEntryID: UUID?
    private var pendingResumeTime: Double?
    private var pendingResumeTrackID: String?
    private var awaitingInitialSeek = false
    private var lastPersistedAt: TimeInterval = 0
    private let periodicSaveInterval: TimeInterval = 5.0
    private var queueSubscription: AnyCancellable?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var itemObservation: NSKeyValueObservation?
    private var playbackObservation: NSKeyValueObservation?

    init(
        queueStore: PlaybackQueueStore? = nil,
        trackResumeStore: TrackResumeStore? = nil,
        resolver: YouTubeServing? = nil
    ) {
        self.queueStore = queueStore ?? PlaybackQueueStore()
        self.trackResumeStore = trackResumeStore ?? TrackResumeStore()
        self.resolver = resolver ?? YouTubeService()
        queueSubscription = self.queueStore.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            Task { @MainActor [weak self] in
                self?.updateNowPlaying()
                self?.fillRadioQueue()
            }
        }
        configureRemoteCommands()
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateNowPlaying() }
        }
        sessionObservers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] notification in
            guard let self, let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if type == .began {
                self.resumeAfterInterruption = self.player.rate > 0 || self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                self.pause()
            } else {
                let options = AVAudioSession.InterruptionOptions(rawValue: notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
                if self.resumeAfterInterruption && options.contains(.shouldResume) { self.play() }
                self.resumeAfterInterruption = false
            }
        })
        sessionObservers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] notification in
            if notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                self?.pause()
            }
        })
        for lifecycleEvent in [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification
        ] {
            sessionObservers.append(NotificationCenter.default.addObserver(forName: lifecycleEvent, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.persistPlaybackSession(force: true)
                }
            })
        }
        playbackObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            Task { @MainActor [weak self] in
                self?.updateNowPlaying()
            }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self, let item = notification.object as? AVPlayerItem,
                  self.player.currentItem === item else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            self.errorMessage = PlaybackFailure.message(for: error ?? item.error)
            self.pause()
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            guard let currentItem = self.player.currentItem,
                  let endedItem = notification.object as? AVPlayerItem,
                  currentItem === endedItem else { return }
            if let finishedID = self.currentTrack?.id {
                self.trackResumeStore.clear(trackID: finishedID)
            }
            self.queueStore.clearPlaybackPosition()
            self.next()
        }
        restoreSessionPreview()
    }

    deinit {
        preparation?.cancel()
        radioTask?.cancel()
        artworkTask?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for (command, target) in commandTargets { command.removeTarget(target) }
        for observer in sessionObservers { NotificationCenter.default.removeObserver(observer) }
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    func setQueue(_ tracks: [PlayableTrack], startAt index: Int) {
        guard !tracks.isEmpty else { return }
        persistPlaybackSession(force: true)
        queueStore.replace(tracks.map { QueueEntry(video: MusicVideo(id: $0.id, title: $0.title, channelTitle: $0.artist, thumbnailURL: $0.artworkURL), localURL: $0.streamURL) }, startAt: index)
        loadCurrentAndPlay(resumeFromSession: false)
    }

    func playVideos(_ videos: [MusicVideo], startAt index: Int = 0) {
        guard !videos.isEmpty else { return }
        persistPlaybackSession(force: true)
        queueStore.replace(videos.map { QueueEntry(video: $0) }, startAt: index)
        loadCurrentAndPlay(resumeFromSession: false)
    }

    func playStation(seed: MusicVideo) {
        queueStore.autoplay = true
        playVideos([seed])
    }

    func playCollection(_ videos: [MusicVideo], startingAt index: Int) {
        guard videos.indices.contains(index) else { return }
        persistPlaybackSession(force: true)
        queueStore.replaceCollection(videos, startingAt: index)
        loadCurrentAndPlay(resumeFromSession: false)
    }

    func enqueueCollection(_ videos: [MusicVideo], next: Bool = false) {
        queueStore.enqueueCollection(videos, next: next)
    }

    @discardableResult func enqueue(_ video: MusicVideo, next: Bool = false) -> Bool {
        queueStore.enqueue(video, next: next)
    }
    func playEntry(_ id: UUID) {
        persistPlaybackSession(force: true)
        queueStore.select(id)
        loadCurrentAndPlay(resumeFromSession: false)
    }

    func switchAccount(_ userID: String?) {
        persistPlaybackSession(force: true)
        radioTask?.cancel(); radioTask = nil; radioRequestID = UUID(); radioSeedID = nil
        preparation?.cancel(); preparationID = UUID(); isPreparing = false; isPlayingOffline = false
        awaitingInitialSeek = false; pendingResumeTime = nil; pendingResumeTrackID = nil
        player.pause(); isPlaying = false
        player.replaceCurrentItem(with: nil); currentTrack = nil
        artworkTask?.cancel(); artwork = nil; loadID = UUID()
        timeline.update(elapsedTime: 0, duration: 0); errorMessage = nil
        queueStore.switchAccount(userID)
        trackResumeStore.switchAccount(userID)
        restoreSessionPreview()
        updateNowPlaying()
    }

    func play() {
        guard queueStore.current != nil else { return }
        isPlaying = true
        if isPreparing { updateNowPlaying(); return }
        if player.currentItem == nil {
            loadCurrentAndPlay(resumeFromSession: true)
            return
        }
        if awaitingInitialSeek {
            updateNowPlaying()
            return
        }
        if duration > 0 && elapsedTime >= duration - 0.5 { seek(to: 0) }
        AudioSessionManager.configureForPlayback()
        player.play()
        updateNowPlaying()
    }

    func pause() {
        player.pause()
        isPlaying = false
        persistPlaybackSession(force: true)
        updateNowPlaying()
    }

    func next() {
        persistPlaybackSession(force: true)
        if queueStore.advance() { loadCurrentAndPlay(resumeFromSession: false); return }
        guard !isPreparing else { return }
        guard queueStore.autoplay, autoplaySource != nil else { pause(); return }
        fillRadioQueue()
        pause()
        isPreparing = true
        isPlaying = true
        let request = UUID(); preparationID = request
        preparation?.cancel()
        preparation = Task { [weak self] in
            guard let self else { return }
            await self.radioTask?.value
            guard !Task.isCancelled, self.preparationID == request else { return }
            self.isPreparing = false
            let shouldPlay = self.isPlaying
            if self.queueStore.advance() {
                self.loadCurrentAndPlay(resumeFromSession: false)
                if !shouldPlay { self.pause() }
            } else {
                self.pause()
                self.errorMessage = "No more music is available right now. Search for a song to keep listening."
            }
        }
    }

    /// Start radio alongside stream resolution so the initial track already has Up Next items.
    private func fillRadioQueue() {
        guard queueStore.autoplay, !queueStore.hasNext,
              let entry = queueStore.current, entry.localURL == nil,
              let source = autoplaySource else { return }
        if radioSeedID == entry.id, radioTask != nil { return }
        radioTask?.cancel()
        let request = UUID()
        radioRequestID = request
        radioSeedID = entry.id
        radioTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.radioRequestID == request { self.radioTask = nil }
            }
            do {
                let videos = try await source(entry.video, Set(self.queueStore.radioExclusions.map(\.id)))
                guard !Task.isCancelled, self.radioRequestID == request,
                      self.queueStore.current?.id == entry.id, self.queueStore.autoplay else { return }
                self.queueStore.append(videos)
            } catch {
                // Discovery failure must not interrupt the track already playing.
            }
        }
    }

    func previous() {
        if elapsedTime > 3 { seek(to: 0); return }
        persistPlaybackSession(force: true)
        if queueStore.previous() { loadCurrentAndPlay(resumeFromSession: false) } else { seek(to: 0) }
    }

    /// Restores the last track's UI position on launch/account switch without starting playback.
    private func restoreSessionPreview() {
        guard let entry = queueStore.current else {
            timeline.update(elapsedTime: 0, duration: 0)
            pendingResumeTime = nil
            pendingResumeTrackID = nil
            isPlayingOffline = false
            return
        }
        let restored = queueStore.restoredPlaybackPosition()
        var initialElapsed = restored.elapsed
        var initialDuration = restored.duration
        if initialElapsed <= 0, let longTrack = trackResumeStore.resumePoint(for: entry.video.id) {
            initialElapsed = PlaybackResumePolicy.effectiveResumePosition(
                savedPosition: longTrack.position,
                duration: longTrack.duration
            )
            if initialDuration <= 0 { initialDuration = longTrack.duration }
        }
        timeline.update(elapsedTime: initialElapsed, duration: initialDuration)
        pendingResumeTime = initialElapsed > 0 ? initialElapsed : nil
        pendingResumeTrackID = entry.video.id
        isPlayingOffline = (entry.localURL ?? localAudioLookup?(entry.video.id))?.isFileURL ?? false
    }

    private func loadCurrentAndPlay(resumeFromSession: Bool) {
        guard let entry = queueStore.current else { return }
        let targetResumeTime: Double?
        let preservedDuration: Double
        if resumeFromSession {
            let restored = queueStore.restoredPlaybackPosition()
            let candidate = (pendingResumeTrackID == entry.video.id ? pendingResumeTime : nil)
                ?? (restored.elapsed > 0 ? restored.elapsed : nil)
                ?? trackResumeStore.resumePoint(for: entry.video.id)?.position
            targetResumeTime = candidate.flatMap { $0 > 0 ? $0 : nil }
            preservedDuration = max(restored.duration, timeline.duration)
        } else if let longTrack = trackResumeStore.resumePoint(for: entry.video.id) {
            let candidate = PlaybackResumePolicy.effectiveResumePosition(
                savedPosition: longTrack.position,
                duration: longTrack.duration
            )
            targetResumeTime = candidate > 0 ? candidate : nil
            preservedDuration = longTrack.duration
        } else {
            targetResumeTime = nil
            preservedDuration = 0
        }

        preparation?.cancel()
        let request = UUID(); preparationID = request
        player.pause(); player.replaceCurrentItem(with: nil); currentTrack = nil
        awaitingInitialSeek = false
        pendingResumeTime = targetResumeTime
        pendingResumeTrackID = entry.video.id
        errorMessage = nil; isPreparing = true; isPlaying = true; isPlayingOffline = false
        fillRadioQueue()
        timeline.update(elapsedTime: targetResumeTime ?? 0, duration: preservedDuration)
        updateNowPlaying()
        if let localURL = entry.localURL ?? localAudioLookup?(entry.video.id) {
            let track = PlayableTrack(
                id: entry.video.id,
                title: entry.video.title,
                artist: entry.video.channelTitle,
                artworkURL: entry.video.thumbnailURL,
                streamURL: localURL
            )
            isPreparing = false
            isPlayingOffline = localURL.isFileURL
            install(track, resumeAt: targetResumeTime, preservedDuration: preservedDuration)
            return
        }
        preparation = Task { [weak self] in
            guard let self else { return }
            defer { if self.preparationID == request { self.isPreparing = false } }
            do {
                let track = try await self.resolver.playableTrack(for: entry.video)
                guard !Task.isCancelled, self.preparationID == request, self.queueStore.current?.id == entry.id else { return }
                self.isPlayingOffline = track.streamURL.isFileURL
                self.install(track, resumeAt: targetResumeTime, preservedDuration: preservedDuration)
            } catch {
                if !Task.isCancelled && self.preparationID == request { self.errorMessage = error.localizedDescription; self.pause() }
            }
        }
    }

    private func install(_ track: PlayableTrack, resumeAt targetTime: Double? = nil, preservedDuration: Double = 0) {
        errorMessage = nil
        player.pause()
        let shouldSeekOnReady = (targetTime ?? 0) > 0
        awaitingInitialSeek = shouldSeekOnReady
        pendingResumeTime = shouldSeekOnReady ? targetTime : nil
        pendingResumeTrackID = track.id
        timeline.update(elapsedTime: shouldSeekOnReady ? (targetTime ?? 0) : 0, duration: preservedDuration)
        artwork = nil
        loadID = UUID()
        artworkTask?.cancel()
        currentTrack = track
        let item = AVPlayerItem(url: track.streamURL)
        player.replaceCurrentItem(with: item)
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error
            let itemDuration = item.duration.seconds
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    self.applyPendingSeekIfNeeded(for: track.id, itemDuration: itemDuration)
                case .failed:
                    self.awaitingInitialSeek = false
                    self.errorMessage = PlaybackFailure.message(for: error)
                    self.pause()
                default:
                    break
                }
            }
        }
        loadArtwork(for: track, generation: loadID)
        if !shouldSeekOnReady && isPlaying {
            AudioSessionManager.configureForPlayback()
            player.play()
        }
        updateNowPlaying()
    }

    private func applyPendingSeekIfNeeded(for trackID: String, itemDuration: Double) {
        guard awaitingInitialSeek, pendingResumeTrackID == trackID,
              let target = pendingResumeTime else { return }
        let validDuration = itemDuration.isFinite && itemDuration > 0 ? itemDuration : 0
        let safeTarget = PlaybackResumePolicy.effectiveResumePosition(
            savedPosition: target,
            duration: validDuration
        )
        pendingResumeTime = nil
        let targetCMTime = CMTime(seconds: safeTarget, preferredTimescale: 600)
        player.seek(to: targetCMTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.currentTrack?.id == trackID else { return }
                self.awaitingInitialSeek = false
                self.timeline.update(elapsedTime: safeTarget, duration: validDuration > 0 ? validDuration : self.duration)
                if self.isPlaying {
                    AudioSessionManager.configureForPlayback()
                    self.player.play()
                }
                self.persistPlaybackSession(force: true)
                self.updateNowPlaying()
            }
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, duration > 0 else { return }
        let clamped = min(max(0, seconds), duration)
        if player.currentItem == nil {
            guard let entry = queueStore.current else { return }
            pendingResumeTime = clamped > 0 ? clamped : nil
            pendingResumeTrackID = entry.video.id
            timeline.update(elapsedTime: clamped, duration: duration)
            queueStore.updatePlaybackPosition(clamped, duration: duration, forTrackID: entry.video.id)
            if clamped < PlaybackResumePolicy.longTrackEdgeMarginSeconds {
                trackResumeStore.clear(trackID: entry.video.id)
            } else {
                trackResumeStore.record(trackID: entry.video.id, position: clamped, duration: duration)
            }
            return
        }
        awaitingInitialSeek = false
        pendingResumeTime = nil
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let trackID = self.currentTrack?.id,
                   clamped < PlaybackResumePolicy.longTrackEdgeMarginSeconds {
                    self.trackResumeStore.clear(trackID: trackID)
                }
                self.persistPlaybackSession(force: true)
                self.updateNowPlaying()
            }
        }
    }

    private func persistPlaybackSession(force: Bool) {
        guard let entry = queueStore.current else { return }
        guard !awaitingInitialSeek else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if !force && now - lastPersistedAt < periodicSaveInterval { return }

        let rawPlayerTime = player.currentTime().seconds
        let playerPosition = rawPlayerTime.isFinite && rawPlayerTime >= 0 ? rawPlayerTime : 0
        let safePosition = PlaybackResumePolicy.positionToPersistOnStop(
            loadedTrackID: currentTrack?.id,
            queueTrackID: entry.video.id,
            playerPosition: playerPosition,
            savedPosition: queueStore.savedPosition
        )
        let rawItemDuration = player.currentItem?.duration.seconds ?? 0
        let effectiveDuration = rawItemDuration.isFinite && rawItemDuration > 0
            ? rawItemDuration
            : max(duration, queueStore.savedDuration)

        lastPersistedAt = now
        queueStore.updatePlaybackPosition(safePosition, duration: effectiveDuration, forTrackID: entry.video.id)
        if currentTrack?.id == entry.video.id, effectiveDuration > 0 {
            trackResumeStore.record(trackID: entry.video.id, position: safePosition, duration: effectiveDuration)
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func register(_ command: MPRemoteCommand, action: @escaping @MainActor (AVPlayerService) -> Void) {
            let token = command.addTarget { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    action(self)
                }
                return .success
            }
            commandTargets.append((command, token))
        }
        register(center.playCommand) { $0.play() }
        register(center.pauseCommand) { $0.pause() }
        register(center.togglePlayPauseCommand) { player in
            if player.isPlaying { player.pause() } else { player.play() }
        }
        register(center.nextTrackCommand) { $0.next() }
        register(center.previousTrackCommand) { $0.previous() }
        let token = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let seconds = event.positionTime
            Task { @MainActor [weak self] in self?.seek(to: seconds) }
            return .success
        }
        commandTargets.append((center.changePlaybackPositionCommand, token))
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        let center = MPRemoteCommandCenter.shared()
        let available = queueStore.current != nil && player.currentItem?.status != .failed
        center.playCommand.isEnabled = available
        center.pauseCommand.isEnabled = available
        center.togglePlayPauseCommand.isEnabled = available
        center.nextTrackCommand.isEnabled = available && (queueStore.hasNext || (!isPreparing && queueStore.autoplay))
        center.previousTrackCommand.isEnabled = available
        guard let track = currentTrack else {
            center.changePlaybackPositionCommand.isEnabled = false
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        if !awaitingInitialSeek {
            let time = player.currentTime().seconds
            let length = player.currentItem?.duration.seconds ?? 0
            timeline.update(elapsedTime: time.isFinite ? max(0, time) : 0,
                            duration: length.isFinite && length > 0 ? length : duration)
        }
        if isPlaying, !awaitingInitialSeek {
            persistPlaybackSession(force: false)
        }
        if isPlaying, elapsedTime > 1, let entry = queueStore.current, entry.localURL == nil, recordedEntryID != entry.id {
            recordedEntryID = entry.id
            onPlayed?(entry.video)
        }
        center.changePlaybackPositionCommand.isEnabled = available && duration > 0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: VideoArtistResolver.shared.artist(for: MusicVideo(id: track.id, title: track.title, channelTitle: track.artist, thumbnailURL: track.artworkURL)),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsedTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? player.rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(for track: PlayableTrack, generation: UUID) {
        if let localURL = localArtworkLookup?(track.id),
           let image = UIImage(contentsOfFile: localURL.path) {
            artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            updateNowPlaying()
            return
        }
        guard let url = track.artworkURL,
              url.scheme?.lowercased() == "https" else { return }
        artworkTask = Task { [weak self] in
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                let (data, response) = try await URLSession.shared.data(for: request)
                guard !Task.isCancelled, let self, self.loadID == generation,
                      let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      data.count <= 5_000_000,
                      let image = UIImage(data: data) else { return }
                self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.updateNowPlaying()
            } catch { /* Artwork is optional; audio continues. */ }
        }
    }

}
