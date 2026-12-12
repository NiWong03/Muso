import Foundation
import AVFoundation
import CoreMedia
import CoreAudioTypes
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
    @Published private(set) var isPreparing = false
    @Published private(set) var isPlayingOffline = false
    @Published private(set) var isRecoveringStream = false
    @Published private(set) var activeAudioInfo: AudioStreamMetadata?

    let timeline = PlaybackTimeline()
    var elapsedTime: Double { timeline.elapsedTime }
    var duration: Double { timeline.duration }

    let queueStore: PlaybackQueueStore
    let trackResumeStore: TrackResumeStore
    let sleepTimer: SleepTimerController
    let preferences: AudioPreferencesStore
    let effectsStore: AudioEffectsStore

    private let player = AVPlayer()
    private let resolver: YouTubeServing
    var autoplaySource: ((MusicVideo, Set<String>) async throws -> [MusicVideo])?
    var onPlayed: ((MusicVideo) -> Void)?
    var localAudioLookup: ((String) -> URL?)?
    var localAudioInfoLookup: ((String) -> AudioStreamMetadata?)?
    var localArtworkLookup: ((String) -> URL?)?

    private struct PreloadedTrackEntry {
        let track: PlayableTrack
        let quality: AudioQualityPreference
        let preferHLS: Bool
        let resolvedAt: Date
        var warmItem: AVPlayerItem?
    }

    private var timeObserver: Any?
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var sessionObservers: [NSObjectProtocol] = []
    private var artworkTask: Task<Void, Never>?
    private var audioInfoTask: Task<Void, Never>?
    private var readinessWatchdogTask: Task<Void, Never>?
    private var preloadTask: Task<Void, Never>?
    private var preloadedTracks: [String: PreloadedTrackEntry] = [:]
    private let preloadLookaheadCount = 5
    private let preloadWarmItemCount = 2
    private let preloadTTL: TimeInterval = 20 * 60
    private var artwork: MPMediaItemArtwork?
    private var loadID = UUID()
    private var resumeAfterInterruption = false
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
    private var streamRecoveryAttempts = 0
    private let maxStreamRecoveryAttempts = 2
    private var sleepVolumeScale: Float = 1.0
    private var crossfadeVolumeScale: Float = 1.0
    private var pendingCrossfadeIn = false
    private var isCrossfadingIn = false
    private var didTriggerCrossfadeAdvance = false
    private var lastPublishedSnapshotKey = ""
    private var cancellables: Set<AnyCancellable> = []
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var itemObservation: NSKeyValueObservation?
    private var playbackObservation: NSKeyValueObservation?

    init(
        queueStore: PlaybackQueueStore? = nil,
        trackResumeStore: TrackResumeStore? = nil,
        sleepTimer: SleepTimerController? = nil,
        preferences: AudioPreferencesStore? = nil,
        effectsStore: AudioEffectsStore? = nil,
        resolver: YouTubeServing? = nil
    ) {
        self.queueStore = queueStore ?? PlaybackQueueStore()
        self.trackResumeStore = trackResumeStore ?? TrackResumeStore()
        self.sleepTimer = sleepTimer ?? SleepTimerController()
        self.preferences = preferences ?? AudioPreferencesStore.shared
        self.effectsStore = effectsStore ?? AudioEffectsStore.shared
        self.resolver = resolver ?? YouTubeService()

        AudioEffectsEngine.shared.updateParameters(self.effectsStore.makeParameters(trackLoudnessDB: nil))
        AudioEffectsEngine.shared.setHeadTrackingActive(self.effectsStore.spatialAudioEnabled && self.effectsStore.headTrackingEnabled)
        self.effectsStore.onParametersChanged = { [weak self] params in
            AudioEffectsEngine.shared.updateParameters(params)
            if let self {
                AudioEffectsEngine.shared.setHeadTrackingActive(self.effectsStore.spatialAudioEnabled && self.effectsStore.headTrackingEnabled)
                self.syncAudioMixForCurrentItemIfNeeded()
                self.invalidatePreloadsAndReschedule()
            }
        }

        self.queueStore.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            Task { @MainActor [weak self] in
                self?.updateNowPlaying()
                self?.fillRadioQueue()
                self?.scheduleQueuePreload()
            }
        }.store(in: &cancellables)

        self.sleepTimer.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }.store(in: &cancellables)

        self.sleepTimer.onVolumeScaleChange = { [weak self] scale in
            self?.sleepVolumeScale = scale
            self?.applyEffectiveVolume()
        }
        self.sleepTimer.onTimerFired = { [weak self] in
            guard let self else { return }
            self.pause()
            self.sleepVolumeScale = 1.0
            self.applyEffectiveVolume()
        }

        self.preferences.$streamingQualityMode
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let currentItem = self.player.currentItem, !self.isPlayingOffline {
                        currentItem.preferredPeakBitRate = self.preferences.recommendedPeakBitRate
                    }
                    self.invalidatePreloadsAndReschedule()
                }
            }
            .store(in: &cancellables)

        NetworkQualityMonitor.shared.$effectiveStreamingQuality
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.preferences.streamingQualityMode == .auto else { return }
                    if let currentItem = self.player.currentItem, !self.isPlayingOffline {
                        currentItem.preferredPeakBitRate = self.preferences.recommendedPeakBitRate
                    }
                    self.invalidatePreloadsAndReschedule()
                }
            }
            .store(in: &cancellables)

        self.preferences.$playbackRate
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.applyPlaybackRateAndPitch() }
            }
            .store(in: &cancellables)

        self.preferences.$varispeedEnabled
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.applyPlaybackRateAndPitch() }
            }
            .store(in: &cancellables)

        self.preferences.$mixWithOtherAudio
            .dropFirst()
            .sink { [weak self] mix in
                Task { @MainActor [weak self] in
                    guard self != nil else { return }
                    AudioSessionManager.configureForPlayback(mixWithOthers: mix)
                }
            }
            .store(in: &cancellables)

        configureRemoteCommands()
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handlePeriodicTick() }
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
        playbackObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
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
            self.handlePlaybackFailure(error ?? item.error)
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
            self.handleTrackEnded()
        }
        restoreSessionPreview()
    }

    deinit {
        preparation?.cancel()
        radioTask?.cancel()
        artworkTask?.cancel()
        audioInfoTask?.cancel()
        readinessWatchdogTask?.cancel()
        preloadTask?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for (command, target) in commandTargets { command.removeTarget(target) }
        for observer in sessionObservers { NotificationCenter.default.removeObserver(observer) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    // MARK: - Queue & Playback Actions

    func setQueue(_ tracks: [PlayableTrack], startAt index: Int) {
        guard !tracks.isEmpty else { return }
        persistPlaybackSession(force: true)
        resetCrossfadeState()
        queueStore.replace(tracks.map { QueueEntry(video: MusicVideo(id: $0.id, title: $0.title, channelTitle: $0.artist, thumbnailURL: $0.artworkURL), localURL: $0.streamURL) }, startAt: index)
        loadCurrentAndPlay(resumeFromSession: false)
    }

    func playVideo(_ video: MusicVideo) {
        playVideos([video])
    }

    func playVideos(_ videos: [MusicVideo], startAt index: Int = 0) {
        guard !videos.isEmpty else { return }
        persistPlaybackSession(force: true)
        resetCrossfadeState()
        queueStore.replace(videos.map { QueueEntry(video: $0) }, startAt: index)
        loadCurrentAndPlay(resumeFromSession: false)
    }

    /// Starts playing the list with shuffle turned on (and persisted) from a random starting track.
    func playVideosShuffled(_ videos: [MusicVideo]) {
        guard !videos.isEmpty else { return }
        persistPlaybackSession(force: true)
        resetCrossfadeState()
        queueStore.replace(
            videos.map { QueueEntry(video: $0) },
            startAt: 0,
            forceShuffle: true,
            pickRandomStartWhenShuffling: true
        )
        loadCurrentAndPlay(resumeFromSession: false)
    }

    func playStation(seed: MusicVideo) {
        queueStore.autoplay = true
        playVideos([seed])
    }

    func playCollection(_ videos: [MusicVideo], startingAt index: Int, albumID: String? = nil) {
        guard videos.indices.contains(index) else { return }
        persistPlaybackSession(force: true)
        resetCrossfadeState()
        queueStore.replaceCollection(videos, startingAt: index, albumID: albumID)
        loadCurrentAndPlay(resumeFromSession: false)
    }

    func playCollectionShuffled(_ videos: [MusicVideo], albumID: String? = nil) {
        guard !videos.isEmpty else { return }
        persistPlaybackSession(force: true)
        resetCrossfadeState()
        queueStore.replaceCollection(
            videos,
            startingAt: 0,
            albumID: albumID,
            forceShuffle: true,
            pickRandomStartWhenShuffling: true
        )
        loadCurrentAndPlay(resumeFromSession: false)
    }

    func enqueueCollection(_ videos: [MusicVideo], next: Bool = false, albumID: String? = nil) {
        queueStore.enqueueCollection(videos, next: next, albumID: albumID)
    }

    @discardableResult func enqueue(_ video: MusicVideo, next: Bool = false) -> Bool {
        queueStore.enqueue(video, next: next)
    }

    func playEntry(_ id: UUID) {
        persistPlaybackSession(force: true)
        resetCrossfadeState()
        queueStore.select(id)
        loadCurrentAndPlay(resumeFromSession: false)
    }

    func toggleShuffle() {
        queueStore.toggleShuffle()
    }

    func cycleRepeatMode() {
        queueStore.cycleRepeatMode()
    }

    func switchQueue(to id: UUID) {
        persistPlaybackSession(force: true)
        guard queueStore.switchQueue(to: id) else { return }
        stopActivePlaybackForContextSwitch()
        restoreSessionPreview()
        updateNowPlaying()
    }

    @discardableResult
    func createQueue(named name: String) -> SavedQueue {
        persistPlaybackSession(force: true)
        let created = queueStore.createQueue(named: name)
        stopActivePlaybackForContextSwitch()
        restoreSessionPreview()
        updateNowPlaying()
        return created
    }

    func deleteQueue(_ id: UUID) {
        let wasActive = queueStore.activeQueueID == id
        if wasActive { persistPlaybackSession(force: true) }
        queueStore.deleteQueue(id)
        if wasActive {
            stopActivePlaybackForContextSwitch()
            restoreSessionPreview()
            updateNowPlaying()
        }
    }

    func switchAccount(_ userID: String?) {
        persistPlaybackSession(force: true)
        stopActivePlaybackForContextSwitch()
        queueStore.switchAccount(userID)
        trackResumeStore.switchAccount(userID)
        restoreSessionPreview()
        updateNowPlaying()
    }

    private func stopActivePlaybackForContextSwitch() {
        radioTask?.cancel(); radioTask = nil; radioRequestID = UUID(); radioSeedID = nil
        preparation?.cancel(); preparationID = UUID(); isPreparing = false; isPlayingOffline = false
        isRecoveringStream = false; streamRecoveryAttempts = 0
        awaitingInitialSeek = false; pendingResumeTime = nil; pendingResumeTrackID = nil
        resetCrossfadeState()
        player.pause(); isPlaying = false
        player.replaceCurrentItem(with: nil); currentTrack = nil; activeAudioInfo = nil
        artworkTask?.cancel(); artwork = nil; audioInfoTask?.cancel(); readinessWatchdogTask?.cancel(); loadID = UUID()
        timeline.update(elapsedTime: 0, duration: 0); errorMessage = nil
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
        applyPlaybackRateAndPitch()
        player.play()
        if preferences.playbackRate != 1.0 {
            player.rate = preferences.playbackRate
        }
        updateNowPlaying()
    }

    func pause() {
        readinessWatchdogTask?.cancel()
        player.pause()
        isPlaying = false
        resetCrossfadeState()
        persistPlaybackSession(force: true)
        updateNowPlaying()
    }

    func next() {
        next(automatic: false)
    }

    private func next(automatic: Bool) {
        if let finishedEntry = queueStore.current {
            if automatic {
                ContentFilterAndRecsStore.shared.recordCompletion(finishedEntry.video)
            } else if elapsedTime > 2 && elapsedTime < 30 && duration > 45 {
                ContentFilterAndRecsStore.shared.recordSkip(finishedEntry.video)
                if queueStore.autoplay {
                    queueStore.rerankUpcoming(
                        scorer: { ContentFilterAndRecsStore.shared.affinityScore(for: $0) },
                        isBlocked: { ContentFilterAndRecsStore.shared.isBlocked($0) }
                    )
                }
            }
        }
        if !automatic {
            resetCrossfadeState()
        }
        persistPlaybackSession(force: true)
        if queueStore.advance(respectingRepeat: true) {
            loadCurrentAndPlay(resumeFromSession: false)
            return
        }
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
            if self.queueStore.advance(respectingRepeat: true) {
                self.loadCurrentAndPlay(resumeFromSession: false)
                if !shouldPlay { self.pause() }
            } else {
                self.pause()
                self.errorMessage = "No more music is available right now. Search for a song to keep listening."
            }
        }
    }

    func previous() {
        resetCrossfadeState()
        if elapsedTime > 3 { seek(to: 0); return }
        persistPlaybackSession(force: true)
        if queueStore.previous() { loadCurrentAndPlay(resumeFromSession: false) } else { seek(to: 0) }
    }

    private func handleTrackEnded() {
        if let finishedID = currentTrack?.id {
            trackResumeStore.clear(trackID: finishedID)
        }
        queueStore.clearPlaybackPosition()

        if sleepTimer.shouldStopOnTrackEnd(hasMoreTracksInQueue: queueStore.hasNext) {
            if let entry = queueStore.current {
                ContentFilterAndRecsStore.shared.recordCompletion(entry.video)
            }
            pause()
            return
        }

        if queueStore.repeatMode == .one {
            if let entry = queueStore.current {
                ContentFilterAndRecsStore.shared.recordCompletion(entry.video)
            }
            resetCrossfadeState()
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.play()
                }
            }
            return
        }

        next(automatic: true)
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

    /// Restores the last track's UI position on launch/account switch without starting playback.
    private func restoreSessionPreview() {
        guard let entry = queueStore.current else {
            timeline.update(elapsedTime: 0, duration: 0)
            pendingResumeTime = nil
            pendingResumeTrackID = nil
            isPlayingOffline = false
            activeAudioInfo = nil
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
        let localURL = entry.localURL ?? localAudioLookup?(entry.video.id)
        isPlayingOffline = localURL?.isFileURL ?? false
        activeAudioInfo = localAudioInfoLookup?(entry.video.id)
    }

    private func loadCurrentAndPlay(
        resumeFromSession: Bool,
        explicitResumeTime: Double? = nil,
        isRecovery: Bool = false,
        forceHLS: Bool = false
    ) {
        guard let entry = queueStore.current else { return }
        if !isRecovery {
            streamRecoveryAttempts = 0
            isRecoveringStream = false
        }
        didTriggerCrossfadeAdvance = false
        let targetResumeTime: Double?
        let preservedDuration: Double
        if let explicitResumeTime {
            targetResumeTime = explicitResumeTime > 0 ? explicitResumeTime : nil
            preservedDuration = max(duration, queueStore.savedDuration)
        } else if resumeFromSession {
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
        readinessWatchdogTask?.cancel()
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
            let offlineInfo = localAudioInfoLookup?(entry.video.id)
                ?? AudioStreamMetadata(
                    codec: "AAC",
                    container: localURL.pathExtension.isEmpty ? "M4A" : localURL.pathExtension.uppercased(),
                    isOffline: localURL.isFileURL
                )
            let track = PlayableTrack(
                id: entry.video.id,
                title: entry.video.title,
                artist: entry.video.channelTitle,
                artworkURL: entry.video.thumbnailURL,
                streamURL: localURL,
                audioInfo: offlineInfo
            )
            isPreparing = false
            isRecoveringStream = false
            isPlayingOffline = localURL.isFileURL
            install(track, resumeAt: targetResumeTime, preservedDuration: preservedDuration)
            scheduleQueuePreload()
            return
        }

        let requestedQuality = preferences.effectiveStreamingQuality
        let preferHLS = forceHLS || !effectsStore.makeParameters(trackLoudnessDB: nil).isProcessingActive

        if !isRecovery,
           let preloaded = consumeValidPreload(for: entry.video.id, quality: requestedQuality, preferHLS: preferHLS) {
            isPreparing = false
            isRecoveringStream = false
            isPlayingOffline = preloaded.track.streamURL.isFileURL
            install(
                preloaded.track,
                prewarmedItem: preloaded.warmItem,
                resumeAt: targetResumeTime,
                preservedDuration: preservedDuration
            )
            scheduleQueuePreload()
            return
        }

        preparation = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.preparationID == request {
                    self.isPreparing = false
                    self.isRecoveringStream = false
                }
            }
            do {
                let track = try await self.resolver.playableTrack(
                    for: entry.video,
                    quality: requestedQuality,
                    preferHLS: preferHLS
                )
                guard !Task.isCancelled, self.preparationID == request, self.queueStore.current?.id == entry.id else { return }
                self.isPlayingOffline = track.streamURL.isFileURL
                self.install(track, resumeAt: targetResumeTime, preservedDuration: preservedDuration)
                self.scheduleQueuePreload()
            } catch {
                if !Task.isCancelled && self.preparationID == request {
                    self.errorMessage = error.localizedDescription
                    self.pause()
                }
            }
        }
    }

    // MARK: - 5-Song Queue Lookahead Preloader

    private func makePlayerItem(for track: PlayableTrack, forwardBufferSeconds: Double? = nil) -> (AVURLAsset, AVPlayerItem) {
        let asset: AVURLAsset
        if !track.streamURL.isFileURL,
           track.audioInfo?.container != "HLS",
           let userAgent = track.userAgent, !userAgent.isEmpty {
            asset = AVURLAsset(url: track.streamURL, options: ["AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": userAgent]])
        } else {
            asset = AVURLAsset(url: track.streamURL)
        }

        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = preferences.varispeedEnabled ? .varispeed : .timeDomain
        if !track.streamURL.isFileURL {
            item.preferredPeakBitRate = preferences.recommendedPeakBitRate
            if let forwardBufferSeconds {
                item.preferredForwardBufferDuration = forwardBufferSeconds
            }
        }
        return (asset, item)
    }

    private func upcomingOnlineEntries(limit: Int) -> [QueueEntry] {
        let entries = queueStore.entries
        guard !entries.isEmpty, queueStore.index >= 0, queueStore.index < entries.count else { return [] }

        var candidates: [QueueEntry] = []
        var seenVideoIDs: Set<String> = []
        if let currentID = queueStore.current?.video.id {
            seenVideoIDs.insert(currentID)
        }

        let afterCurrent = entries.dropFirst(queueStore.index + 1)
        let sequence: [QueueEntry]
        if queueStore.repeatMode == .all {
            sequence = Array(afterCurrent) + Array(entries.prefix(queueStore.index))
        } else {
            sequence = Array(afterCurrent)
        }

        for entry in sequence {
            if candidates.count >= limit { break }
            guard seenVideoIDs.insert(entry.video.id).inserted else { continue }
            guard entry.localURL == nil, localAudioLookup?(entry.video.id) == nil else { continue }
            candidates.append(entry)
        }
        return candidates
    }

    private func effectivePreloadTTL(for trackID: String) -> TimeInterval {
        SoundCloudInput.isSoundCloudID(trackID) ? min(preloadTTL, 4 * 60) : preloadTTL
    }

    private func consumeValidPreload(
        for trackID: String,
        quality: AudioQualityPreference,
        preferHLS: Bool
    ) -> PreloadedTrackEntry? {
        guard let cached = preloadedTracks.removeValue(forKey: trackID) else { return nil }
        guard cached.quality == quality,
              cached.preferHLS == preferHLS,
              Date().timeIntervalSince(cached.resolvedAt) < effectivePreloadTTL(for: trackID) else {
            return nil
        }
        if let item = cached.warmItem, item.status == .failed {
            var copy = cached
            copy.warmItem = nil
            return copy
        }
        return cached
    }

    private func invalidatePreloadsAndReschedule() {
        preloadTask?.cancel()
        preloadedTracks.removeAll()
        scheduleQueuePreload()
    }

    private func scheduleQueuePreload() {
        let upcoming = upcomingOnlineEntries(limit: preloadLookaheadCount)
        let allowedIDs = Set(upcoming.map(\.video.id))
        let now = Date()
        let requestedQuality = preferences.effectiveStreamingQuality
        let preferHLS = !effectsStore.makeParameters(trackLoudnessDB: nil).isProcessingActive

        // Evict stale or out-of-window preloads to keep memory bounded.
        preloadedTracks = preloadedTracks.filter { id, entry in
            allowedIDs.contains(id)
                && entry.quality == requestedQuality
                && entry.preferHLS == preferHLS
                && now.timeIntervalSince(entry.resolvedAt) < effectivePreloadTTL(for: id)
        }

        // Ensure the top `preloadWarmItemCount` tracks already in cache have warm AVPlayerItems ready.
        for (idx, entry) in upcoming.prefix(preloadWarmItemCount).enumerated() {
            if var existing = preloadedTracks[entry.video.id], existing.warmItem == nil {
                let (_, item) = makePlayerItem(for: existing.track, forwardBufferSeconds: idx == 0 ? 12 : 6)
                existing.warmItem = item
                preloadedTracks[entry.video.id] = existing
            }
        }

        let missing = upcoming.enumerated().filter { preloadedTracks[$0.element.video.id] == nil }
        guard !missing.isEmpty else { return }

        preloadTask?.cancel()
        preloadTask = Task { [weak self] in
            // Let the currently starting song grab network bandwidth first before warming upcoming queue items.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }

            for (offset, entry) in missing {
                guard !Task.isCancelled else { return }
                let video = entry.video
                do {
                    let track = try await self.resolver.playableTrack(
                        for: video,
                        quality: requestedQuality,
                        preferHLS: preferHLS
                    )
                    guard !Task.isCancelled else { return }
                    let warmItem: AVPlayerItem?
                    if offset < self.preloadWarmItemCount {
                        let (_, item) = self.makePlayerItem(for: track, forwardBufferSeconds: offset == 0 ? 12 : 6)
                        warmItem = item
                    } else {
                        warmItem = nil
                    }
                    self.preloadedTracks[video.id] = PreloadedTrackEntry(
                        track: track,
                        quality: requestedQuality,
                        preferHLS: preferHLS,
                        resolvedAt: Date(),
                        warmItem: warmItem
                    )
                } catch {
                    // Preload failures are non-fatal; track will resolve normally when played.
                }
            }
        }
    }

    private func install(
        _ track: PlayableTrack,
        prewarmedItem: AVPlayerItem? = nil,
        resumeAt targetTime: Double? = nil,
        preservedDuration: Double = 0
    ) {
        errorMessage = nil
        player.pause()
        readinessWatchdogTask?.cancel()
        let shouldSeekOnReady = (targetTime ?? 0) > 0
        awaitingInitialSeek = shouldSeekOnReady
        pendingResumeTime = shouldSeekOnReady ? targetTime : nil
        pendingResumeTrackID = track.id
        timeline.update(elapsedTime: shouldSeekOnReady ? (targetTime ?? 0) : 0, duration: preservedDuration)
        artwork = nil
        loadID = UUID()
        artworkTask?.cancel()
        audioInfoTask?.cancel()
        currentTrack = track
        activeAudioInfo = track.audioInfo

        let asset: AVURLAsset
        let item: AVPlayerItem
        if let prewarmedItem, let prewarmedAsset = prewarmedItem.asset as? AVURLAsset, prewarmedItem.status != .failed {
            asset = prewarmedAsset
            item = prewarmedItem
            item.audioTimePitchAlgorithm = preferences.varispeedEnabled ? .varispeed : .timeDomain
            item.preferredForwardBufferDuration = 0
        } else {
            (asset, item) = makePlayerItem(for: track)
        }
        player.defaultRate = preferences.playbackRate

        if pendingCrossfadeIn && preferences.crossfadeDuration.seconds > 0 {
            pendingCrossfadeIn = false
            isCrossfadingIn = true
            crossfadeVolumeScale = 0.05
        } else {
            isCrossfadingIn = false
            crossfadeVolumeScale = 1.0
        }
        applyEffectiveVolume()

        player.replaceCurrentItem(with: item)
        let currentGeneration = loadID
        itemObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error
            let itemDuration = item.duration.seconds
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay:
                    self.readinessWatchdogTask?.cancel()
                    self.applyPendingSeekIfNeeded(for: track.id, itemDuration: itemDuration)
                    self.updateNowPlaying()
                case .failed:
                    self.readinessWatchdogTask?.cancel()
                    self.awaitingInitialSeek = false
                    self.handlePlaybackFailure(error)
                default:
                    break
                }
            }
        }
        if !track.streamURL.isFileURL {
            // If a remote stream hangs without becoming ready (e.g. throttled fMP4), recover quickly via HLS.
            readinessWatchdogTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard !Task.isCancelled, let self,
                      self.loadID == currentGeneration,
                      self.player.currentItem === item,
                      item.status == .unknown,
                      self.isPlaying else { return }
                self.handlePlaybackFailure(nil)
            }
        }
        loadArtwork(for: track, generation: loadID)
        AudioEffectsEngine.shared.updateTrackLoudness(track.audioInfo?.loudnessDb)
        inspectAudioMetadata(for: asset, item: item, existing: track.audioInfo, isOffline: track.streamURL.isFileURL, generation: loadID)
        if !shouldSeekOnReady && isPlaying {
            AudioSessionManager.configureForPlayback()
            player.play()
            if preferences.playbackRate != 1.0 {
                player.rate = preferences.playbackRate
            }
        }
        updateNowPlaying()
    }

    private func handlePlaybackFailure(_ error: Error?) {
        readinessWatchdogTask?.cancel()
        if let currentID = queueStore.current?.video.id {
            preloadedTracks.removeValue(forKey: currentID)
        }
        // Automatic recovery for expiring / 403 / -12190 remote streams, immediately switching to HLS on retry.
        if let entry = queueStore.current,
           !isPlayingOffline,
           entry.localURL == nil,
           streamRecoveryAttempts < maxStreamRecoveryAttempts {
            let resumeAt = max(elapsedTime, queueStore.savedPosition)
            streamRecoveryAttempts += 1
            isRecoveringStream = true
            errorMessage = nil
            loadCurrentAndPlay(
                resumeFromSession: false,
                explicitResumeTime: resumeAt,
                isRecovery: true,
                forceHLS: true
            )
            return
        }
        isRecoveringStream = false
        errorMessage = PlaybackFailure.message(for: error)
        pause()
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
                    self.applyPlaybackRateAndPitch()
                    self.player.play()
                    if self.preferences.playbackRate != 1.0 {
                        self.player.rate = self.preferences.playbackRate
                    }
                }
                self.persistPlaybackSession(force: true)
                self.updateNowPlaying()
            }
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite, duration > 0 else { return }
        resetCrossfadeState()
        let clamped = min(max(0, seconds), duration)
        timeline.update(elapsedTime: clamped, duration: duration)
        if player.currentItem == nil {
            guard let entry = queueStore.current else { return }
            pendingResumeTime = clamped > 0 ? clamped : nil
            pendingResumeTrackID = entry.video.id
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

    // MARK: - Speed, Pitch, Crossfade & Volume

    private func applyPlaybackRateAndPitch() {
        let rate = preferences.playbackRate
        player.defaultRate = rate
        player.currentItem?.audioTimePitchAlgorithm = preferences.varispeedEnabled ? .varispeed : .timeDomain
        if isPlaying && !awaitingInitialSeek && player.currentItem != nil {
            player.rate = rate
        }
        updateNowPlaying()
    }

    private func applyEffectiveVolume() {
        let combined = max(0, min(1, sleepVolumeScale * crossfadeVolumeScale))
        if abs(player.volume - combined) > 0.005 {
            player.volume = combined
        }
    }

    private func resetCrossfadeState() {
        pendingCrossfadeIn = false
        isCrossfadingIn = false
        didTriggerCrossfadeAdvance = false
        crossfadeVolumeScale = 1.0
        applyEffectiveVolume()
    }

    private func handlePeriodicTick() {
        guard currentTrack != nil else { return }
        let previousDuration = duration
        if !awaitingInitialSeek {
            let time = player.currentTime().seconds
            let length = player.currentItem?.duration.seconds ?? 0
            let nextDuration = length.isFinite && length > 0 ? length : duration
            timeline.update(
                elapsedTime: time.isFinite ? max(0, time) : 0,
                duration: nextDuration
            )
            if previousDuration <= 0 && nextDuration > 0 {
                updateNowPlaying()
            }
        }
        if isPlaying, !awaitingInitialSeek {
            persistPlaybackSession(force: false)
            if elapsedTime > 1, let entry = queueStore.current, entry.localURL == nil, recordedEntryID != entry.id {
                recordedEntryID = entry.id
                onPlayed?(entry.video)
            }
            if elapsedTime > 3.0 {
                streamRecoveryAttempts = 0
                if !isPlayingOffline,
                   let observed = player.currentItem?.accessLog()?.events.last?.observedBitrate,
                   observed > 1_000 {
                    NetworkQualityMonitor.shared.reportObservedBitrate(observed)
                }
            }
        }
        updateCrossfadeIfNeeded()
    }

    private func updateCrossfadeIfNeeded() {
        let fadeSeconds = preferences.crossfadeDuration.seconds
        guard isPlaying, !awaitingInitialSeek, fadeSeconds > 0, duration > fadeSeconds + 2 else {
            if crossfadeVolumeScale != 1.0 {
                crossfadeVolumeScale = 1.0
                isCrossfadingIn = false
                applyEffectiveVolume()
            }
            return
        }

        let halfWindow = max(1.0, fadeSeconds * 0.5)

        // Smooth fade-in after crossfade transition.
        if isCrossfadingIn {
            if elapsedTime < halfWindow {
                let ratio = max(0.05, min(1.0, elapsedTime / halfWindow))
                crossfadeVolumeScale = Float(ratio)
                applyEffectiveVolume()
                return
            } else {
                isCrossfadingIn = false
                crossfadeVolumeScale = 1.0
                applyEffectiveVolume()
            }
        }

        // Skip fade-out for Repeat One, same-album consecutive tracks, or when no next track exists.
        let canFadeToNext = queueStore.repeatMode != .one
            && !queueStore.nextEntryIsSameAlbum
            && (queueStore.hasNextEffective || (queueStore.autoplay && autoplaySource != nil))
        guard canFadeToNext else { return }

        let remaining = duration - elapsedTime
        if remaining <= halfWindow && remaining > 0 {
            let ratio = max(0.05, min(1.0, remaining / halfWindow))
            crossfadeVolumeScale = Float(ratio)
            applyEffectiveVolume()
            if remaining <= 0.25 && !didTriggerCrossfadeAdvance {
                didTriggerCrossfadeAdvance = true
                if sleepTimer.shouldStopOnTrackEnd(hasMoreTracksInQueue: queueStore.hasNext) {
                    pause()
                    return
                }
                pendingCrossfadeIn = true
                next(automatic: true)
            }
        }
    }

    // MARK: - Audio Metadata Inspection & Conditional DSP Tap

    private func syncAudioMixForCurrentItemIfNeeded() {
        guard let item = player.currentItem,
              let asset = item.asset as? AVURLAsset else { return }
        let isHLS = activeAudioInfo?.container == "HLS" && !isPlayingOffline
        let dspActive = effectsStore.makeParameters(trackLoudnessDB: activeAudioInfo?.loudnessDb).isProcessingActive

        if !dspActive {
            if item.audioMix != nil {
                item.audioMix = nil
            }
            return
        }
        guard !isHLS, item.audioMix == nil else { return }
        let generation = loadID
        Task { [weak self] in
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
                  let audioTrack = tracks.first,
                  let mix = AudioEffectsEngine.shared.makeAudioMix(for: audioTrack) else { return }
            await MainActor.run { [weak self] in
                guard let self, self.loadID == generation, self.player.currentItem === item else { return }
                if self.effectsStore.makeParameters(trackLoudnessDB: self.activeAudioInfo?.loudnessDb).isProcessingActive {
                    item.audioMix = mix
                }
            }
        }
    }

    private func inspectAudioMetadata(
        for asset: AVURLAsset,
        item: AVPlayerItem,
        existing: AudioStreamMetadata?,
        isOffline: Bool,
        generation: UUID
    ) {
        let isHLS = existing?.container == "HLS" && !isOffline
        let dspActive = effectsStore.makeParameters(trackLoudnessDB: existing?.loudnessDb).isProcessingActive
        let shouldAttachDSP = !isHLS && dspActive
        let needsMetadataEnrichment = !isHLS && (existing == nil || existing?.sampleRateHz == nil || existing?.bitrateKbps == nil)
        guard shouldAttachDSP || needsMetadataEnrichment else { return }

        audioInfoTask = Task { [weak self] in
            guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
                  let audioTrack = tracks.first else { return }
            guard !Task.isCancelled else { return }

            let audioMix = shouldAttachDSP ? AudioEffectsEngine.shared.makeAudioMix(for: audioTrack) : nil

            var enriched: AudioStreamMetadata? = existing
            if needsMetadataEnrichment {
                let descriptions = (try? await audioTrack.load(.formatDescriptions)) ?? []
                let estimatedRate = (try? await audioTrack.load(.estimatedDataRate)) ?? 0
                guard !Task.isCancelled else { return }

                var detectedSampleRate = existing?.sampleRateHz
                var detectedChannels = existing?.channels
                var detectedCodec = existing?.codec ?? ""

                if let desc = descriptions.first,
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                    if detectedSampleRate == nil && asbd.mSampleRate > 0 {
                        detectedSampleRate = Int(asbd.mSampleRate.rounded())
                    }
                    if detectedChannels == nil && asbd.mChannelsPerFrame > 0 {
                        detectedChannels = Int(asbd.mChannelsPerFrame)
                    }
                    if detectedCodec.isEmpty || detectedCodec == "HLS" {
                        switch asbd.mFormatID {
                        case kAudioFormatMPEG4AAC: detectedCodec = "AAC"
                        case kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: detectedCodec = "HE-AAC"
                        case kAudioFormatAppleLossless: detectedCodec = "ALAC"
                        case kAudioFormatMPEGLayer3: detectedCodec = "MP3"
                        case kAudioFormatFLAC: detectedCodec = "FLAC"
                        case kAudioFormatOpus: detectedCodec = "Opus"
                        default: break
                        }
                    }
                }

                let detectedBitrate: Int?
                if let existingBitrate = existing?.bitrateKbps {
                    detectedBitrate = existingBitrate
                } else if estimatedRate > 0 {
                    detectedBitrate = max(1, Int((estimatedRate / 1000.0).rounded()))
                } else {
                    detectedBitrate = nil
                }

                enriched = AudioStreamMetadata(
                    codec: detectedCodec.isEmpty ? "AAC" : detectedCodec,
                    container: existing?.container ?? (isOffline ? "M4A" : "HLS"),
                    bitrateKbps: detectedBitrate,
                    sampleRateHz: detectedSampleRate,
                    channels: detectedChannels,
                    isOffline: isOffline,
                    loudnessDb: existing?.loudnessDb
                )
            }

            await MainActor.run { [weak self] in
                guard let self, self.loadID == generation else { return }
                if let audioMix, self.player.currentItem === item {
                    item.audioMix = audioMix
                }
                if let enriched {
                    self.activeAudioInfo = enriched
                }
            }
        }
    }

    // MARK: - Persistence & Now Playing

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
        center.nextTrackCommand.isEnabled = available && (queueStore.hasNextEffective || (!isPreparing && queueStore.autoplay))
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
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(preferences.playbackRate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        let snapshotKey = "\(track.id)|\(isPlaying)|\(isPlayingOffline)"
        if snapshotKey != lastPublishedSnapshotKey {
            lastPublishedSnapshotKey = snapshotKey
            let artistName = VideoArtistResolver.shared.artist(for: MusicVideo(id: track.id, title: track.title, channelTitle: track.artist, thumbnailURL: track.artworkURL))
            WidgetSnapshotStore.write(
                NowPlayingWidgetSnapshot(
                    trackID: track.id,
                    title: track.title,
                    artist: artistName,
                    artworkURL: track.artworkURL,
                    isPlaying: isPlaying,
                    isOffline: isPlayingOffline,
                    updatedAt: Date()
                )
            )
            MusoPlaybackHub.shared.notifyStateChanged()
        }
    }

    private func loadArtwork(for track: PlayableTrack, generation: UUID) {
        let localURL = localArtworkLookup?(track.id)
        let remoteURL = (track.artworkURL?.scheme?.lowercased() == "https") ? track.artworkURL : nil
        guard localURL != nil || remoteURL != nil else { return }
        if let key = ArtworkImageCache.cacheKey(localURL: localURL, remoteURL: remoteURL, maxPixelSize: 1080),
           let cached = ArtworkImageCache.shared.cachedImage(forKey: key) {
            artwork = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
            updateNowPlaying()
            return
        }
        artworkTask = Task { [weak self] in
            let image = await ArtworkImageCache.shared.image(
                localURL: localURL,
                remoteURL: remoteURL,
                maxPixelSize: 1080
            )
            guard !Task.isCancelled, let self, self.loadID == generation, let image else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.updateNowPlaying()
        }
    }
}
