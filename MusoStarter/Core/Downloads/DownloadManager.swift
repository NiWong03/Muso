import Foundation
import Combine
import Network

@MainActor
final class DownloadManager: ObservableObject {
    static let backgroundSessionIdentifier = "niwong.MusoStarter.downloads"
    static let shared = DownloadManager()

    @Published private(set) var tracks: [DownloadedTrack] = [] {
        didSet { rebuildIndexes() }
    }
    @Published private(set) var states: [String: DownloadState] = [:]
    @Published private(set) var pendingVideos: [String: MusicVideo] = [:]

    private let store: DownloadMetadataStore
    private var resolver: YouTubeServing
    private let preferences: AudioPreferencesStore
    private let artworkSession: URLSession
    private var downloadSession: URLSession!
    private var delegateBridge: BackgroundDownloadDelegate!
    private var preparationTasks: [String: Task<Void, Never>] = [:]
    private var activeTasks: [String: URLSessionDownloadTask] = [:]
    private var pendingAudioInfo: [String: AudioStreamMetadata] = [:]
    private var backgroundCompletionHandlers: [String: () -> Void] = [:]
    private var tracksByID: [String: DownloadedTrack] = [:]
    private var artworkURLByID: [String: URL] = [:]
    private var cachedTotalStorageBytes: Int64 = 0
    private let pathMonitor = NWPathMonitor()
    private var isOnExpensiveNetwork = false

    init(
        store: DownloadMetadataStore? = nil,
        resolver: YouTubeServing? = nil,
        preferences: AudioPreferencesStore? = nil,
        sessionConfiguration: URLSessionConfiguration? = nil,
        artworkSession: URLSession = .shared
    ) {
        let metadataStore = store ?? DownloadMetadataStore()
        self.store = metadataStore
        self.resolver = resolver ?? YouTubeService()
        self.preferences = preferences ?? AudioPreferencesStore.shared
        self.artworkSession = artworkSession

        let loaded = metadataStore.loadTracks()
        self.tracks = loaded
        self.pendingVideos = metadataStore.loadPendingVideos()
        for track in loaded {
            self.states[track.id] = .downloaded
            self.pendingVideos.removeValue(forKey: track.id)
        }
        rebuildIndexes()
        metadataStore.savePendingVideos(self.pendingVideos)

        let audioDir = metadataStore.audioDirectory
        let bridge = BackgroundDownloadDelegate(
            audioDirectory: audioDir,
            onProgress: { [weak self] videoID, progress in
                Task { @MainActor [weak self] in
                    self?.handleProgress(videoID: videoID, progress: progress)
                }
            },
            onFinished: { [weak self] videoID, fileName, fileSize in
                Task { @MainActor [weak self] in
                    self?.handleDownloadFinished(
                        videoID: videoID,
                        audioFileName: fileName,
                        fileSizeBytes: fileSize
                    )
                }
            },
            onFailed: { [weak self] videoID, message, isCancelled in
                Task { @MainActor [weak self] in
                    self?.handleDownloadFailed(
                        videoID: videoID,
                        message: message,
                        isCancelled: isCancelled
                    )
                }
            },
            onBackgroundEventsFinished: { [weak self] identifier in
                Task { @MainActor [weak self] in
                    self?.finishBackgroundEvents(for: identifier)
                }
            }
        )
        self.delegateBridge = bridge

        let config: URLSessionConfiguration
        if let sessionConfiguration {
            config = sessionConfiguration
        } else {
            let background = URLSessionConfiguration.background(withIdentifier: Self.backgroundSessionIdentifier)
            background.isDiscretionary = false
            background.sessionSendsLaunchEvents = true
            background.waitsForConnectivity = true
            config = background
        }
        self.downloadSession = URLSession(configuration: config, delegate: bridge, delegateQueue: nil)
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let expensive = path.isExpensive || path.isConstrained
            Task { @MainActor [weak self] in
                self?.isOnExpensiveNetwork = expensive
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "muso.downloads.network"))
        restoreInFlightTasks()
    }

    private func rebuildIndexes() {
        var byID: [String: DownloadedTrack] = Dictionary(minimumCapacity: tracks.count)
        var artByID: [String: URL] = Dictionary(minimumCapacity: tracks.count)
        var totalBytes: Int64 = 0
        for track in tracks {
            byID[track.id] = track
            totalBytes += max(0, track.fileSizeBytes)
            if let artURL = store.artworkURL(for: track) {
                artByID[track.id] = artURL
            }
        }
        tracksByID = byID
        artworkURLByID = artByID
        cachedTotalStorageBytes = totalBytes
    }

    func configureResolver(_ resolver: YouTubeServing) {
        self.resolver = resolver
    }

    var activeDownloads: [MusicVideo] {
        pendingVideos.values
            .filter { states[$0.id]?.isActive == true }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var totalStorageBytes: Int64 {
        cachedTotalStorageBytes
    }

    var formattedStorageSize: String {
        ByteCountFormatter.string(fromByteCount: totalStorageBytes, countStyle: .file)
    }

    func state(for videoID: String) -> DownloadState {
        if let state = states[videoID] {
            return state
        }
        return tracksByID[videoID] != nil ? .downloaded : .notDownloaded
    }

    func isDownloaded(_ videoID: String) -> Bool {
        tracksByID[videoID] != nil
    }

    func localAudioURL(for videoID: String) -> URL? {
        guard let track = tracksByID[videoID],
              let url = store.audioURL(for: track),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    func localAudioInfo(for videoID: String) -> AudioStreamMetadata? {
        guard let track = tracksByID[videoID] else { return nil }
        if let info = track.audioInfo {
            return info.withOffline(true)
        }
        let ext = URL(fileURLWithPath: track.audioFileName).pathExtension.uppercased()
        return AudioStreamMetadata(codec: "AAC", container: ext.isEmpty ? "M4A" : ext, isOffline: true)
    }

    func localArtworkURL(for videoID: String) -> URL? {
        artworkURLByID[videoID]
    }

    func download(_ video: MusicVideo) {
        guard let safeID = DownloadPathSanitizer.sanitizedTrackID(video.id) else {
            states[video.id] = .failed(DownloadError.invalidTrackID.localizedDescription)
            return
        }
        if isDownloaded(safeID) {
            states[safeID] = .downloaded
            return
        }
        if let current = states[safeID], current.isActive {
            return
        }
        if preferences.wifiOnlyDownloads && isOnExpensiveNetwork {
            states[safeID] = .failed(DownloadError.wifiRequired.localizedDescription)
            return
        }

        let resolvedArtist = VideoArtistResolver.shared.artist(for: video)
        let normalizedVideo = MusicVideo(
            id: safeID,
            title: video.title,
            channelTitle: resolvedArtist,
            thumbnailURL: video.thumbnailURL
        )
        pendingVideos[safeID] = normalizedVideo
        store.savePendingVideos(pendingVideos)
        states[safeID] = .preparing
        let targetQuality = preferences.downloadQuality

        preparationTasks[safeID]?.cancel()
        preparationTasks[safeID] = Task { [weak self] in
            guard let self else { return }
            defer { self.preparationTasks[safeID] = nil }
            do {
                let source = try await self.resolver.downloadableAudioSource(for: normalizedVideo, quality: targetQuality)
                try Task.checkCancellation()
                guard DownloadPathSanitizer.validateHTTPS(source.url) else {
                    throw DownloadError.insecureURL
                }
                if let info = source.audioInfo {
                    self.pendingAudioInfo[safeID] = info.withOffline(true)
                }
                if source.isHLS {
                    try await self.downloadHLSSegments(for: normalizedVideo, source: source)
                } else {
                    self.startBackgroundDownload(for: normalizedVideo, source: source)
                }
            } catch is CancellationError {
                self.clearPending(videoID: safeID)
            } catch {
                guard !Task.isCancelled else {
                    self.clearPending(videoID: safeID)
                    return
                }
                self.pendingVideos.removeValue(forKey: safeID)
                self.pendingAudioInfo.removeValue(forKey: safeID)
                self.store.savePendingVideos(self.pendingVideos)
                self.states[safeID] = .failed(error.localizedDescription)
            }
        }
    }

    func downloadAll(_ videos: [MusicVideo]) {
        for video in videos {
            if !isDownloaded(video.id) && state(for: video.id).isActive == false {
                download(video)
            }
        }
    }

    func cancelDownload(for videoID: String) {
        preparationTasks[videoID]?.cancel()
        preparationTasks[videoID] = nil
        pendingAudioInfo.removeValue(forKey: videoID)
        if let task = activeTasks.removeValue(forKey: videoID) {
            task.cancel()
        }
        clearPending(videoID: videoID)
    }

    func deleteDownload(for videoID: String) {
        cancelDownload(for: videoID)
        if let index = tracks.firstIndex(where: { $0.id == videoID }) {
            let removed = tracks.remove(at: index)
            store.removeFiles(for: removed)
            store.saveTracks(tracks)
        }
        states[videoID] = .notDownloaded
    }

    func deleteAllDownloads() {
        for task in preparationTasks.values { task.cancel() }
        preparationTasks.removeAll()
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
        pendingVideos.removeAll()
        pendingAudioInfo.removeAll()
        tracks.removeAll()
        states.removeAll()
        store.removeAllFiles()
    }

    func handleBackgroundSessionEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == Self.backgroundSessionIdentifier else {
            completionHandler()
            return
        }
        backgroundCompletionHandlers[identifier] = completionHandler
    }

    /// Downloads and concatenates HLS audio segments (MP3 or fMP4/AAC with EXT-X-MAP) natively into a standalone offline file.
    private func downloadHLSSegments(for video: MusicVideo, source: DownloadableAudioSource) async throws {
        store.ensureDirectoriesExist()
        states[video.id] = .downloading(progress: 0)
        let wifiOnly = preferences.wifiOnlyDownloads
        let session = artworkSession
        let ua = source.userAgent

        func fetchBytes(from url: URL) async throws -> Data {
            guard DownloadPathSanitizer.validateHTTPS(url) else { throw DownloadError.insecureURL }
            var req = URLRequest(url: url)
            req.timeoutInterval = 30
            req.allowsExpensiveNetworkAccess = !wifiOnly
            req.allowsConstrainedNetworkAccess = !wifiOnly
            if let ua, !ua.isEmpty {
                req.setValue(ua, forHTTPHeaderField: "User-Agent")
            }
            if let host = url.host?.lowercased(), host.hasSuffix("sndcdn.com") || host.hasSuffix("soundcloud.com") {
                req.setValue("https://soundcloud.com", forHTTPHeaderField: "Origin")
                req.setValue("https://soundcloud.com/", forHTTPHeaderField: "Referer")
            }
            let (data, resp) = try await session.data(for: req)
            try Task.checkCancellation()
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
                throw DownloadError.noDownloadableStream
            }
            return data
        }

        var playlistURL = source.url
        let initialData = try await fetchBytes(from: playlistURL)
        guard var playlistText = String(data: initialData, encoding: .utf8) else {
            throw DownloadError.noDownloadableStream
        }

        // Follow master playlist variant if needed.
        if let variantURL = HLSPlaylistParser.parseVariantURL(fromMasterPlaylist: playlistText, baseURL: playlistURL) {
            playlistURL = variantURL
            let variantData = try await fetchBytes(from: variantURL)
            guard let text = String(data: variantData, encoding: .utf8) else {
                throw DownloadError.noDownloadableStream
            }
            playlistText = text
        }

        let upperManifest = playlistText.uppercased()
        if upperManifest.contains("SKD://")
            || upperManifest.contains("SAMPLE-AES")
            || upperManifest.contains("METHOD=AES-128")
            || upperManifest.contains("METHOD=CTR") {
            throw DownloadError.noDownloadableStream
        }

        let parsed = HLSPlaylistParser.parseMediaSegments(fromPlaylist: playlistText, baseURL: playlistURL)
        guard !parsed.segmentURLs.isEmpty else {
            throw DownloadError.noDownloadableStream
        }

        var orderedURLs: [URL] = []
        if let initMap = parsed.initMapURL {
            orderedURLs.append(initMap)
        }
        orderedURLs.append(contentsOf: parsed.segmentURLs)

        var ext = DownloadPathSanitizer.sanitizedExtension(source.fileExtension)
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("muso-hls-\(UUID().uuidString).tmp")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let handle = try FileHandle(forWritingTo: tempURL)
        var totalBytes: Int64 = 0
        let maxBytes: Int64 = 250 * 1024 * 1024
        do {
            for (index, segURL) in orderedURLs.enumerated() {
                try Task.checkCancellation()
                let chunk = try await fetchBytes(from: segURL)
                // If an HLS AAC stream delivers raw ADTS frames without an fMP4 EXT-X-MAP init segment,
                // save as .aac so AVPlayer recognizes the container cleanly offline.
                if index == 0, parsed.initMapURL == nil, ext == "m4a", chunk.count >= 3 {
                    let b0 = chunk[chunk.startIndex]
                    let b1 = chunk[chunk.startIndex + 1]
                    let b2 = chunk[chunk.startIndex + 2]
                    let isADTS = (b0 == 0xFF && (b1 & 0xF0) == 0xF0)
                    let isID3 = (b0 == 0x49 && b1 == 0x44 && b2 == 0x33)
                    if isADTS || isID3 {
                        ext = "aac"
                    }
                }
                totalBytes += Int64(chunk.count)
                guard totalBytes <= maxBytes else {
                    throw DownloadError.fileWriteFailed
                }
                try handle.write(contentsOf: chunk)
                let progress = Double(index + 1) / Double(orderedURLs.count)
                handleProgress(videoID: video.id, progress: progress)
            }
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        guard totalBytes > 0 else { throw DownloadError.fileWriteFailed }
        let fileName = "\(video.id).\(ext)"
        let destination = store.audioDirectory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: tempURL, to: destination)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDest = destination
        try? mutableDest.setResourceValues(values)

        handleDownloadFinished(
            videoID: video.id,
            audioFileName: fileName,
            fileSizeBytes: totalBytes
        )
    }

    private func startBackgroundDownload(for video: MusicVideo, source: DownloadableAudioSource) {
        store.ensureDirectoriesExist()
        var request = URLRequest(url: source.url)
        request.timeoutInterval = 60
        let wifiOnly = preferences.wifiOnlyDownloads
        request.allowsExpensiveNetworkAccess = !wifiOnly
        request.allowsConstrainedNetworkAccess = !wifiOnly
        if let userAgent = source.userAgent, !userAgent.isEmpty {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        }
        if let host = source.url.host?.lowercased(), host.hasSuffix("sndcdn.com") || host.hasSuffix("soundcloud.com") {
            request.setValue("https://soundcloud.com", forHTTPHeaderField: "Origin")
            request.setValue("https://soundcloud.com/", forHTTPHeaderField: "Referer")
        }
        let ext = DownloadPathSanitizer.sanitizedExtension(source.fileExtension)
        let task = downloadSession.downloadTask(with: request)
        task.taskDescription = "\(video.id)|\(ext)"
        activeTasks[video.id] = task
        states[video.id] = .downloading(progress: 0)
        task.resume()
    }

    private func restoreInFlightTasks() {
        downloadSession.getAllTasks { [weak self] tasks in
            let downloads = tasks.compactMap { $0 as? URLSessionDownloadTask }
            Task { @MainActor [weak self] in
                guard let self else { return }
                var activeIDs = Set<String>()
                for task in downloads {
                    guard let parsed = Self.parseTaskDescription(task.taskDescription),
                          !self.isDownloaded(parsed.videoID) else { continue }
                    activeIDs.insert(parsed.videoID)
                    self.activeTasks[parsed.videoID] = task
                    let expected = task.countOfBytesExpectedToReceive
                    let progress = expected > 0
                        ? min(max(Double(task.countOfBytesReceived) / Double(expected), 0), 1)
                        : 0
                    self.states[parsed.videoID] = .downloading(progress: progress)
                }
                // Drop stale pending metadata with no running download task.
                for id in Array(self.pendingVideos.keys) where !activeIDs.contains(id) {
                    self.pendingVideos.removeValue(forKey: id)
                }
                self.store.savePendingVideos(self.pendingVideos)
            }
        }
    }

    private func handleProgress(videoID: String, progress: Double) {
        guard activeTasks[videoID] != nil || pendingVideos[videoID] != nil else { return }
        let clamped = min(max(progress, 0), 1)
        if case .downloading(let previous) = states[videoID],
           clamped > 0 && clamped < 1 && abs(clamped - previous) < 0.02 {
            return
        }
        states[videoID] = .downloading(progress: clamped)
    }

    private func handleDownloadFinished(
        videoID: String,
        audioFileName: String,
        fileSizeBytes: Int64
    ) {
        activeTasks.removeValue(forKey: videoID)
        let audioInfo = pendingAudioInfo.removeValue(forKey: videoID)
        let video = pendingVideos.removeValue(forKey: videoID)
            ?? tracksByID[videoID]?.video
            ?? MusicVideo(id: videoID, title: "Downloaded Track", channelTitle: "YouTube", thumbnailURL: nil)
        store.savePendingVideos(pendingVideos)

        let entry = DownloadedTrack(
            video: video,
            audioFileName: audioFileName,
            artworkFileName: nil,
            fileSizeBytes: fileSizeBytes,
            downloadedAt: Date(),
            audioInfo: audioInfo
        )
        upsertTrack(entry)
        states[videoID] = .downloaded

        if let artworkURL = video.thumbnailURL {
            Task { [weak self] in
                await self?.cacheArtwork(from: artworkURL, for: videoID)
            }
        }
    }

    private func handleDownloadFailed(
        videoID: String,
        message: String,
        isCancelled: Bool
    ) {
        activeTasks.removeValue(forKey: videoID)
        pendingVideos.removeValue(forKey: videoID)
        store.savePendingVideos(pendingVideos)
        if isCancelled {
            if !isDownloaded(videoID) { states[videoID] = .notDownloaded }
        } else {
            states[videoID] = .failed(message)
        }
    }

    private func finishBackgroundEvents(for identifier: String) {
        if let handler = backgroundCompletionHandlers.removeValue(forKey: identifier) {
            handler()
        }
    }

    private func clearPending(videoID: String) {
        pendingVideos.removeValue(forKey: videoID)
        store.savePendingVideos(pendingVideos)
        if isDownloaded(videoID) {
            states[videoID] = .downloaded
        } else {
            states[videoID] = .notDownloaded
        }
    }

    private func upsertTrack(_ track: DownloadedTrack) {
        if let existingIndex = tracks.firstIndex(where: { $0.id == track.id }) {
            let old = tracks[existingIndex]
            if old.audioFileName != track.audioFileName,
               let oldURL = store.audioURL(for: old) {
                try? FileManager.default.removeItem(at: oldURL)
            }
            tracks.remove(at: existingIndex)
        }
        tracks.insert(track, at: 0)
        store.saveTracks(tracks)
    }

    private func cacheArtwork(from url: URL, for videoID: String) async {
        let upgraded = ArtworkURLUpgrader.highResolutionURL(for: url) ?? url
        let candidates = ArtworkURLUpgrader.ytimgFallbackCandidates(for: upgraded)
        for candidate in candidates {
            guard DownloadPathSanitizer.validateHTTPS(candidate) else { continue }
            do {
                var request = URLRequest(url: candidate)
                request.timeoutInterval = 15
                let (data, response) = try await artworkSession.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      !data.isEmpty, data.count <= 8_000_000 else { continue }
                guard let artworkFileName = store.saveArtworkData(data, for: videoID),
                      let index = tracks.firstIndex(where: { $0.id == videoID }) else { return }
                let existing = tracks[index]
                tracks[index] = DownloadedTrack(
                    video: existing.video,
                    audioFileName: existing.audioFileName,
                    artworkFileName: artworkFileName,
                    fileSizeBytes: existing.fileSizeBytes,
                    downloadedAt: existing.downloadedAt,
                    audioInfo: existing.audioInfo
                )
                store.saveTracks(tracks)
                return
            } catch {
                // Try next lower-resolution candidate if HD variant fails.
            }
        }
    }

    nonisolated static func parseTaskDescription(_ description: String?) -> (videoID: String, preferredExtension: String)? {
        guard let description, !description.isEmpty else { return nil }
        let parts = description.split(separator: "|", maxSplits: 1).map(String.init)
        guard let rawID = parts.first,
              let safeID = DownloadPathSanitizer.sanitizedTrackID(rawID) else { return nil }
        let ext = parts.count > 1 ? DownloadPathSanitizer.sanitizedExtension(parts[1]) : "m4a"
        return (safeID, ext)
    }
}

private final class BackgroundDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let audioDirectory: URL
    private let onProgress: @Sendable (String, Double) -> Void
    private let onFinished: @Sendable (String, String, Int64) -> Void
    private let onFailed: @Sendable (String, String, Bool) -> Void
    private let onBackgroundEventsFinished: @Sendable (String) -> Void

    init(
        audioDirectory: URL,
        onProgress: @escaping @Sendable (String, Double) -> Void,
        onFinished: @escaping @Sendable (String, String, Int64) -> Void,
        onFailed: @escaping @Sendable (String, String, Bool) -> Void,
        onBackgroundEventsFinished: @escaping @Sendable (String) -> Void
    ) {
        self.audioDirectory = audioDirectory.standardizedFileURL
        self.onProgress = onProgress
        self.onFinished = onFinished
        self.onFailed = onFailed
        self.onBackgroundEventsFinished = onBackgroundEventsFinished
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let parsed = DownloadManager.parseTaskDescription(downloadTask.taskDescription),
              totalBytesExpectedToWrite > 0 else { return }
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        onProgress(parsed.videoID, progress)
    }

    nonisolated func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let parsed = DownloadManager.parseTaskDescription(downloadTask.taskDescription) else { return }
        if let http = downloadTask.response as? HTTPURLResponse,
           !(200...299).contains(http.statusCode) {
            onFailed(
                parsed.videoID,
                "Download failed (HTTP \(http.statusCode)). Please try again.",
                false
            )
            return
        }

        let ext = DownloadPathSanitizer.sanitizedExtension(
            parsed.preferredExtension,
            mimeType: downloadTask.response?.mimeType
        )
        let fileName = "\(parsed.videoID).\(ext)"
        guard let destination = DownloadPathSanitizer.safeFileURL(in: audioDirectory, fileName: fileName) else {
            onFailed(
                parsed.videoID,
                "This track identifier is invalid and cannot be saved.",
                false
            )
            return
        }

        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: audioDirectory.path) {
                try fm.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
            }
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)

            var mutableDestination = destination
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableDestination.setResourceValues(values)

            let attributes = try fm.attributesOfItem(atPath: destination.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else {
                try? fm.removeItem(at: destination)
                onFailed(
                    parsed.videoID,
                    "Could not save the downloaded audio file on this device.",
                    false
                )
                return
            }
            onFinished(parsed.videoID, fileName, size)
        } catch {
            try? fm.removeItem(at: destination)
            onFailed(
                parsed.videoID,
                "Could not save the downloaded audio file on this device.",
                false
            )
        }
    }

    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error,
              let parsed = DownloadManager.parseTaskDescription(task.taskDescription) else { return }
        let nsError = error as NSError
        let isCancelled = nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
        let message = isCancelled
            ? "Download cancelled."
            : "Download failed. Check your connection and try again."
        onFailed(parsed.videoID, message, isCancelled)
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        if let id = session.configuration.identifier {
            onBackgroundEventsFinished(id)
        }
    }
}
