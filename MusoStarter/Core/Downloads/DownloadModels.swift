import Foundation

struct DownloadableAudioSource: Equatable, Sendable {
    let url: URL
    let fileExtension: String
    let userAgent: String?
    let audioInfo: AudioStreamMetadata?
    let isHLS: Bool

    nonisolated init(
        url: URL,
        fileExtension: String,
        userAgent: String? = nil,
        audioInfo: AudioStreamMetadata? = nil,
        isHLS: Bool = false
    ) {
        self.url = url
        self.fileExtension = fileExtension
        self.userAgent = userAgent
        self.audioInfo = audioInfo
        self.isHLS = isHLS
    }
}

/// Pure-Foundation M3U8 playlist parser for assembling standalone audio files from HLS-only streams (e.g. SoundCloud).
@MainActor
enum HLSPlaylistParser {
    nonisolated static func parseVariantURL(fromMasterPlaylist text: String, baseURL: URL) -> URL? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var bestBandwidth = -1
        var bestURL: URL?
        var pendingBandwidth: Int?

        for line in lines {
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pendingBandwidth = extractBandwidth(from: line) ?? 0
            } else if !line.hasPrefix("#"), let bw = pendingBandwidth {
                pendingBandwidth = nil
                if let resolved = URL(string: line, relativeTo: baseURL)?.absoluteURL,
                   DownloadPathSanitizer.validateHTTPS(resolved),
                   bw >= bestBandwidth {
                    bestBandwidth = bw
                    bestURL = resolved
                }
            }
        }
        return bestURL
    }

    nonisolated static func parseMediaSegments(fromPlaylist text: String, baseURL: URL) -> (initMapURL: URL?, segmentURLs: [URL]) {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var initMapURL: URL?
        var segments: [URL] = []

        for line in lines {
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-MAP:") {
                if let uri = extractQuotedAttribute("URI", from: line),
                   let resolved = URL(string: uri, relativeTo: baseURL)?.absoluteURL,
                   DownloadPathSanitizer.validateHTTPS(resolved) {
                    initMapURL = resolved
                }
                continue
            }
            if line.hasPrefix("#") { continue }
            if let resolved = URL(string: line, relativeTo: baseURL)?.absoluteURL,
               DownloadPathSanitizer.validateHTTPS(resolved) {
                segments.append(resolved)
            }
        }
        return (initMapURL, segments)
    }

    nonisolated private static func extractBandwidth(from tag: String) -> Int? {
        guard let range = tag.range(of: "BANDWIDTH=") else { return nil }
        let suffix = tag[range.upperBound...]
        let digits = suffix.prefix(while: { $0.isNumber })
        return Int(digits)
    }

    nonisolated private static func extractQuotedAttribute(_ name: String, from tag: String) -> String? {
        let needle = "\(name)=\""
        guard let start = tag.range(of: needle)?.upperBound else { return nil }
        guard let end = tag[start...].firstIndex(of: "\"") else { return nil }
        return String(tag[start..<end])
    }
}

struct DownloadedTrack: Identifiable, Codable, Equatable {
    var id: String { video.id }
    let video: MusicVideo
    /// Relative filename inside `Downloads/Audio` (never an absolute sandbox path).
    let audioFileName: String
    /// Relative filename inside `Downloads/Artwork`, if cached.
    let artworkFileName: String?
    let fileSizeBytes: Int64
    let downloadedAt: Date
    let audioInfo: AudioStreamMetadata?

    init(
        video: MusicVideo,
        audioFileName: String,
        artworkFileName: String?,
        fileSizeBytes: Int64,
        downloadedAt: Date,
        audioInfo: AudioStreamMetadata? = nil
    ) {
        self.video = video
        self.audioFileName = audioFileName
        self.artworkFileName = artworkFileName
        self.fileSizeBytes = fileSizeBytes
        self.downloadedAt = downloadedAt
        self.audioInfo = audioInfo
    }
}

enum DownloadState: Equatable {
    case notDownloaded
    case preparing
    case downloading(progress: Double)
    case downloaded
    case failed(String)

    var isActive: Bool {
        switch self {
        case .preparing, .downloading: return true
        default: return false
        }
    }
}

enum DownloadError: LocalizedError, Equatable {
    case invalidTrackID
    case insecureURL
    case noDownloadableStream
    case fileWriteFailed
    case wifiRequired
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidTrackID:
            return "This track identifier is invalid and cannot be saved."
        case .insecureURL:
            return "Download refused because the audio source did not use HTTPS."
        case .noDownloadableStream:
            return "No downloadable audio stream is available for this track."
        case .fileWriteFailed:
            return "Could not save the downloaded audio file on this device."
        case .wifiRequired:
            return "Wi-Fi is required for downloads. Connect to Wi-Fi or turn off Wi-Fi-only downloads in Settings."
        case .cancelled:
            return "Download cancelled."
        }
    }
}

/// Validates and sanitizes track IDs, extensions, and local file URLs to prevent path traversal.
@MainActor
enum DownloadPathSanitizer {
    nonisolated private static let allowedExtensions: Set<String> = ["m4a", "mp4", "mp3", "aac", "wav", "caf", "flac"]

    nonisolated static func sanitizedTrackID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 64,
              trimmed != ".", trimmed != "..",
              !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains("\0") else {
            return nil
        }
        guard trimmed.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil else {
            return nil
        }
        return trimmed
    }

    nonisolated static func sanitizedExtension(_ raw: String?, mimeType: String? = nil) -> String {
        if let mime = mimeType?.lowercased().split(separator: ";").first.map(String.init) {
            switch mime.trimmingCharacters(in: .whitespaces) {
            case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
            case "video/mp4": return "mp4"
            case "audio/mpeg", "audio/mp3": return "mp3"
            case "audio/aac", "audio/aacp": return "aac"
            case "audio/wav", "audio/x-wav": return "wav"
            case "audio/flac": return "flac"
            default: break
            }
        }
        if let candidate = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           allowedExtensions.contains(candidate) {
            return candidate
        }
        return "m4a"
    }

    nonisolated static func safeFileURL(in directory: URL, fileName: String) -> URL? {
        guard !fileName.isEmpty,
              fileName != ".", fileName != "..",
              !fileName.contains("/"), !fileName.contains("\\"), !fileName.contains("\0") else {
            return nil
        }
        let base = directory.standardizedFileURL
        let candidate = base.appendingPathComponent(fileName, isDirectory: false).standardizedFileURL
        guard candidate.deletingLastPathComponent().standardizedFileURL == base else {
            return nil
        }
        return candidate
    }

    nonisolated static func validateHTTPS(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty else {
            return false
        }
        return true
    }
}

/// Manages persistent download metadata and sandboxed on-device files under Application Support.
@MainActor
final class DownloadMetadataStore {
    let rootDirectory: URL
    let audioDirectory: URL
    let artworkDirectory: URL
    let stagingDirectory: URL
    private let indexURL: URL
    private let pendingURL: URL
    private let fileManager: FileManager

    init(rootDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let base = rootDirectory ?? Self.defaultRootDirectory(fileManager: fileManager)
        self.rootDirectory = base.standardizedFileURL
        self.audioDirectory = self.rootDirectory.appendingPathComponent("Audio", isDirectory: true).standardizedFileURL
        self.artworkDirectory = self.rootDirectory.appendingPathComponent("Artwork", isDirectory: true).standardizedFileURL
        self.stagingDirectory = self.rootDirectory.appendingPathComponent("Staging", isDirectory: true).standardizedFileURL
        self.indexURL = self.rootDirectory.appendingPathComponent("downloads-v1.json", isDirectory: false)
        self.pendingURL = self.rootDirectory.appendingPathComponent("pending-v1.json", isDirectory: false)
        ensureDirectoriesExist()
    }

    nonisolated static func defaultRootDirectory(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return appSupport.appendingPathComponent("Muso/Downloads", isDirectory: true)
    }

    func ensureDirectoriesExist() {
        for dir in [rootDirectory, audioDirectory, artworkDirectory, stagingDirectory] {
            if !fileManager.fileExists(atPath: dir.path) {
                try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            excludeFromBackup(dir)
        }
    }

    nonisolated func excludeFromBackup(_ url: URL) {
        var target = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)
    }

    func loadTracks() -> [DownloadedTrack] {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([DownloadedTrack].self, from: data) else {
            return []
        }
        // Keep only entries whose audio file still exists safely within audioDirectory.
        let valid = decoded.filter { track in
            guard let url = audioURL(for: track) else { return false }
            return fileManager.fileExists(atPath: url.path)
        }
        if valid.count != decoded.count {
            saveTracks(valid)
        }
        return valid
    }

    func saveTracks(_ tracks: [DownloadedTrack]) {
        ensureDirectoriesExist()
        do {
            let data = try JSONEncoder().encode(tracks)
            try data.write(to: indexURL, options: .atomic)
            excludeFromBackup(indexURL)
        } catch {
            // Preserve in-memory state if writing metadata fails.
        }
    }

    func loadPendingVideos() -> [String: MusicVideo] {
        guard let data = try? Data(contentsOf: pendingURL),
              let decoded = try? JSONDecoder().decode([String: MusicVideo].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func savePendingVideos(_ pending: [String: MusicVideo]) {
        ensureDirectoriesExist()
        do {
            let data = try JSONEncoder().encode(pending)
            try data.write(to: pendingURL, options: .atomic)
            excludeFromBackup(pendingURL)
        } catch {
            // Non-fatal metadata persistence failure.
        }
    }

    func audioURL(for track: DownloadedTrack) -> URL? {
        DownloadPathSanitizer.safeFileURL(in: audioDirectory, fileName: track.audioFileName)
    }

    func artworkURL(for track: DownloadedTrack) -> URL? {
        guard let name = track.artworkFileName else { return nil }
        guard let url = DownloadPathSanitizer.safeFileURL(in: artworkDirectory, fileName: name),
              fileManager.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func audioFileName(for trackID: String, fileExtension: String) -> String? {
        guard let safeID = DownloadPathSanitizer.sanitizedTrackID(trackID) else { return nil }
        let ext = DownloadPathSanitizer.sanitizedExtension(fileExtension)
        return "\(safeID).\(ext)"
    }

    func artworkFileName(for trackID: String) -> String? {
        guard let safeID = DownloadPathSanitizer.sanitizedTrackID(trackID) else { return nil }
        return "\(safeID).img"
    }

    func saveArtworkData(_ data: Data, for trackID: String) -> String? {
        ensureDirectoriesExist()
        guard let name = artworkFileName(for: trackID),
              let destination = DownloadPathSanitizer.safeFileURL(in: artworkDirectory, fileName: name) else {
            return nil
        }
        do {
            try data.write(to: destination, options: .atomic)
            excludeFromBackup(destination)
            return name
        } catch {
            return nil
        }
    }

    func removeFiles(for track: DownloadedTrack) {
        if let audio = DownloadPathSanitizer.safeFileURL(in: audioDirectory, fileName: track.audioFileName) {
            try? fileManager.removeItem(at: audio)
        }
        if let artName = track.artworkFileName,
           let art = DownloadPathSanitizer.safeFileURL(in: artworkDirectory, fileName: artName) {
            try? fileManager.removeItem(at: art)
        }
    }

    func removeAllFiles() {
        for dir in [audioDirectory, artworkDirectory, stagingDirectory] {
            if let items = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for item in items { try? fileManager.removeItem(at: item) }
            }
        }
        try? fileManager.removeItem(at: indexURL)
        try? fileManager.removeItem(at: pendingURL)
        ensureDirectoriesExist()
    }
}
