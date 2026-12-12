import Foundation
import YouTubeKit

final class YouTubeService: YouTubeServing {
    private let accessTokenProvider: (() async throws -> String?)?

    init(accessTokenProvider: (() async throws -> String?)? = nil) {
        self.accessTokenProvider = accessTokenProvider
    }

    func video(for input: String) async throws -> MusicVideo {
        if let scURL = SoundCloudInput.trackURL(from: input) {
            return try await SoundCloudService.shared.resolveTrack(from: scURL)
        }
        guard let id = YouTubeVideoInput.videoID(from: input) else {
            throw YouTubeServiceError.invalidVideoLink
        }
        let youtube = YouTube(videoID: id, methods: [.local])
        guard let metadata = try await youtube.metadata else {
            throw YouTubeServiceError.metadataUnavailable
        }
        try Task.checkCancellation()
        let video = MusicVideo(id: id, title: metadata.title, channelTitle: "YouTube",
                               thumbnailURL: metadata.thumbnail?.url)
        do { return try await VideoArtistResolver.shared.resolve(video) }
        catch {
            try Task.checkCancellation()
            return video
        }
    }

    func playableTrack(for video: MusicVideo) async throws -> PlayableTrack {
        let quality = await MainActor.run { AudioPreferencesStore.shared.effectiveStreamingQuality }
        return try await playableTrack(for: video, quality: quality)
    }

    func playableTrack(for video: MusicVideo, quality: AudioQualityPreference) async throws -> PlayableTrack {
        let needsDirectDSP = await MainActor.run {
            AudioEffectsStore.shared.makeParameters(trackLoudnessDB: nil).isProcessingActive
        }
        return try await playableTrack(for: video, quality: quality, preferHLS: !needsDirectDSP)
    }

    func playableTrack(for video: MusicVideo, quality: AudioQualityPreference, preferHLS: Bool) async throws -> PlayableTrack {
        if SoundCloudInput.isSoundCloudID(video.id) {
            return try await SoundCloudService.shared.playableTrack(for: video, quality: quality)
        }
        let token = await fallbackAccessTokenIfAllowed()

        if preferHLS {
            // Native Apple HLS streams play instantaneously on iOS AVPlayer without googlevideo fMP4 throttling (-12190).
            if let hls = try await resolveYouTubeHLS(video: video, accessToken: token) {
                return hls
            }
            try Task.checkCancellation()
            if let direct = try? await InnerTubeAudioResolver.shared.downloadableAudioSource(
                forVideoID: video.id,
                quality: quality,
                accessToken: token
            ) {
                try Task.checkCancellation()
                return playableTrack(video: video, url: direct.url, audioInfo: direct.audioInfo, userAgent: direct.userAgent)
            }
        } else {
            // When real-time EQ/DSP is active, try direct progressive M4A first so MTAudioProcessingTap can attach,
            // falling back immediately to HLS if direct resolution fails.
            if let direct = try? await InnerTubeAudioResolver.shared.downloadableAudioSource(
                forVideoID: video.id,
                quality: quality,
                accessToken: token
            ) {
                try Task.checkCancellation()
                return playableTrack(video: video, url: direct.url, audioInfo: direct.audioInfo, userAgent: direct.userAgent)
            }
            try Task.checkCancellation()
            if let hls = try await resolveYouTubeHLS(video: video, accessToken: token) {
                return hls
            }
        }

        try Task.checkCancellation()
        let youtube = YouTube(videoID: video.id, methods: [.local])
        let streams = try await youtube.streams.filter { $0.isNativelyPlayable }
        try Task.checkCancellation()
        guard let stream = streams.filterAudioOnly().highestAudioBitrateStream()
                ?? streams.filterVideoAndAudio().lowestResolutionStream() else {
            throw YouTubeServiceError.noPlayableAudio
        }
        let info = AudioStreamMetadata(codec: "AAC", container: "M4A", isOffline: false)
        return playableTrack(video: video, url: stream.url, audioInfo: info, userAgent: nil)
    }

    private func resolveYouTubeHLS(video: MusicVideo, accessToken: String?) async throws -> PlayableTrack? {
        let youtube = YouTube(videoID: video.id, methods: [.local])
        do {
            if let hls = try await youtube.livestreams.first(where: { $0.streamType == .hls }) {
                try Task.checkCancellation()
                let info = AudioStreamMetadata(codec: "AAC", container: "HLS", isOffline: false)
                return playableTrack(video: video, url: hls.url, audioInfo: info, userAgent: nil)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
        }

        if let innerHLS = try? await InnerTubeAudioResolver.shared.hlsAudioSource(
            forVideoID: video.id,
            accessToken: accessToken
        ) {
            try Task.checkCancellation()
            return playableTrack(video: video, url: innerHLS.url, audioInfo: innerHLS.audioInfo, userAgent: innerHLS.userAgent)
        }
        return nil
    }

    func downloadableAudioSource(for video: MusicVideo) async throws -> DownloadableAudioSource {
        let quality = await MainActor.run { AudioPreferencesStore.shared.downloadQuality }
        return try await downloadableAudioSource(for: video, quality: quality)
    }

    func downloadableAudioSource(for video: MusicVideo, quality: AudioQualityPreference) async throws -> DownloadableAudioSource {
        if SoundCloudInput.isSoundCloudID(video.id) {
            return try await SoundCloudService.shared.downloadableAudioSource(for: video.id, quality: quality)
        }
        let token = await fallbackAccessTokenIfAllowed()
        if let direct = try await InnerTubeAudioResolver.shared.downloadableAudioSource(
            forVideoID: video.id,
            quality: quality,
            accessToken: token
        ) {
            return direct
        }
        try Task.checkCancellation()
        do {
            let youtube = YouTube(videoID: video.id, methods: [.local])
            let streams = try await youtube.streams.filter { $0.isNativelyPlayable }
            try Task.checkCancellation()
            if let audioStream = streams.filterAudioOnly().highestAudioBitrateStream() {
                guard DownloadPathSanitizer.validateHTTPS(audioStream.url) else { throw DownloadError.insecureURL }
                let info = AudioStreamMetadata(codec: "AAC", container: "M4A", isOffline: false)
                return DownloadableAudioSource(url: audioStream.url, fileExtension: "m4a", audioInfo: info)
            }
            if let muxedStream = streams.filterVideoAndAudio().lowestResolutionStream() {
                guard DownloadPathSanitizer.validateHTTPS(muxedStream.url) else { throw DownloadError.insecureURL }
                let info = AudioStreamMetadata(codec: "AAC", container: "MP4", isOffline: false)
                return DownloadableAudioSource(url: muxedStream.url, fileExtension: "mp4", audioInfo: info)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as DownloadError {
            throw error
        } catch {
            // YouTubeKit's web client can fail signature decoding on iOS; surface a clear download error.
        }
        throw DownloadError.noDownloadableStream
    }

    private func fallbackAccessTokenIfAllowed() async -> String? {
        let allowed = await MainActor.run { AudioPreferencesStore.shared.authenticatedPlaybackFallback }
        guard allowed, let provider = accessTokenProvider else { return nil }
        return try? await provider()
    }

    private func playableTrack(
        video: MusicVideo,
        url: URL,
        audioInfo: AudioStreamMetadata?,
        userAgent: String?
    ) -> PlayableTrack {
        PlayableTrack(
            id: video.id,
            title: video.title,
            artist: video.channelTitle,
            artworkURL: video.thumbnailURL,
            streamURL: url,
            audioInfo: audioInfo,
            userAgent: userAgent
        )
    }
}
