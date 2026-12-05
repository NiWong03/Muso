import Foundation
import Combine

@MainActor
final class DownloadManager: ObservableObject {
    static let backgroundSessionIdentifier = "niwong.MusoStarter.downloads"
    static let shared = DownloadManager()

    @Published private(set) var tracks: [DownloadedTrack] = []
    @Published private(set) var states: [String: DownloadState] = [:]
    @Published private(set) var pendingVideos: [String: MusicVideo] = [:]

    private let store: DownloadMetadataStore
    private let resolver: YouTubeServing
    private let artworkSession: URLSession
    private var downloadSession: URLSession!
    private var delegateBridge: BackgroundDownloadDelegate!
    private var preparationTasks: [String: Task<Void, Never>] = [:]
    private var activeTasks: [String: URLSessionDownloadTask] = [:]
    private var backgroundCompletionHandlers: [String: () -> Void] = [:]

    init(
        store: DownloadMetadataStore? = nil,
        resolver: YouTubeServing? = nil,
        sessionConfiguration: URLSessionConfiguration? = nil,
        artworkSession: URLSession = .shared
    ) {
        let metadataStore = store ?? DownloadMetadataStore()
        self.store = metadataStore
        self.resolver = resolver ?? YouTubeService()
        self.artworkSession = artworkSession

        let loaded = metadataStore.loadTracks()
        self.tracks = loaded
        self.pendingVideos = metadataStore.loadPendingVideos()
        for track in loaded {
            self.states[track.id] = .downloaded
            self.pendingVideos.removeValue(forKey: track.id)
        }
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
        restoreInFlightTasks()
    }

    var activeDownloads: [MusicVideo] {
        pendingVideos.values
            .filter { states[$0.id]?.isActive == true }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    var totalStorageBytes: Int64 {
        tracks.reduce(0) { $0 + max(0, $1.fileSizeBytes) }
    }

    var formattedStorageSize: String {
        ByteCountFormatter.string(fromByteCount: totalStorageBytes, countStyle: .file)
    }

    func state(for videoID: String) -> DownloadState {
        if states[videoID] == nil, tracks.contains(where: { $0.id == videoID }) {
            return .downloaded
        }
        return states[videoID] ?? .notDownloaded
    }

    func isDownloaded(_ videoID: String) -> Bool {
        localAudioURL(for: videoID) != nil
    }

    func localAudioURL(for videoID: String) -> URL? {
        guard let track = tracks.first(where: { $0.id == videoID }),
              let url = store.audioURL(for: track),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    func localArtworkURL(for videoID: String) -> URL? {
        guard let track = tracks.first(where: { $0.id == videoID }) else { return nil }
        return store.artworkURL(for: track)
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

        preparationTasks[safeID]?.cancel()
        preparationTasks[safeID] = Task { [weak self] in
            guard let self else { return }
            defer { self.preparationTasks[safeID] = nil }
            do {
                let source = try await self.resolver.downloadableAudioSource(for: normalizedVideo)
                try Task.checkCancellation()
                guard DownloadPathSanitizer.validateHTTPS(source.url) else {
                    throw DownloadError.insecureURL
                }
                self.startBackgroundDownload(for: normalizedVideo, source: source)
            } catch is CancellationError {
                self.clearPending(videoID: safeID)
            } catch {
                guard !Task.isCancelled else {
                    self.clearPending(videoID: safeID)
                    return
                }
                self.pendingVideos.removeValue(forKey: safeID)
                self.store.savePendingVideos(self.pendingVideos)
                self.states[safeID] = .failed(error.localizedDescription)
            }
        }
    }

    func cancelDownload(for videoID: String) {
        preparationTasks[videoID]?.cancel()
        preparationTasks[videoID] = nil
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

    private func startBackgroundDownload(for video: MusicVideo, source: DownloadableAudioSource) {
        store.ensureDirectoriesExist()
        var request = URLRequest(url: source.url)
        request.timeoutInterval = 60
        if let userAgent = source.userAgent, !userAgent.isEmpty {
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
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
        states[videoID] = .downloading(progress: min(max(progress, 0), 1))
    }

    private func handleDownloadFinished(
        videoID: String,
        audioFileName: String,
        fileSizeBytes: Int64
    ) {
        activeTasks.removeValue(forKey: videoID)
        let video = pendingVideos.removeValue(forKey: videoID)
            ?? tracks.first(where: { $0.id == videoID })?.video
            ?? MusicVideo(id: videoID, title: "Downloaded Track", channelTitle: "YouTube", thumbnailURL: nil)
        store.savePendingVideos(pendingVideos)

        let entry = DownloadedTrack(
            video: video,
            audioFileName: audioFileName,
            artworkFileName: nil,
            fileSizeBytes: fileSizeBytes,
            downloadedAt: Date()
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
        guard DownloadPathSanitizer.validateHTTPS(url) else { return }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            let (data, response) = try await artworkSession.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  !data.isEmpty, data.count <= 5_000_000 else { return }
            guard let artworkFileName = store.saveArtworkData(data, for: videoID),
                  let index = tracks.firstIndex(where: { $0.id == videoID }) else { return }
            let existing = tracks[index]
            tracks[index] = DownloadedTrack(
                video: existing.video,
                audioFileName: existing.audioFileName,
                artworkFileName: artworkFileName,
                fileSizeBytes: existing.fileSizeBytes,
                downloadedAt: existing.downloadedAt
            )
            store.saveTracks(tracks)
        } catch {
            // Artwork cache is optional; audio download remains valid offline.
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
