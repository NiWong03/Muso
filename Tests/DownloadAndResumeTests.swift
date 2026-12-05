import Foundation

@MainActor func testDownloadsAndResume() async {
    // 1. Download path sanitization & HTTPS validation
    precondition(DownloadPathSanitizer.sanitizedTrackID("9bZkp7q19f0") == "9bZkp7q19f0")
    precondition(DownloadPathSanitizer.sanitizedTrackID("sample-1") == "sample-1")
    for bad in ["", ".", "..", "../secret", "a/b", "a\\b", "id with spaces", "id.mp3", "abc\0def", String(repeating: "a", count: 65)] {
        precondition(DownloadPathSanitizer.sanitizedTrackID(bad) == nil, "Expected invalid ID: \(bad)")
    }
    precondition(DownloadPathSanitizer.sanitizedExtension("m4a") == "m4a")
    precondition(DownloadPathSanitizer.sanitizedExtension("exe") == "m4a")
    precondition(DownloadPathSanitizer.sanitizedExtension("bin", mimeType: "audio/mpeg") == "mp3")
    precondition(DownloadPathSanitizer.sanitizedExtension(nil, mimeType: "audio/mp4; codecs=\"mp4a.40.2\"") == "m4a")

    let tempRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("muso-download-tests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    precondition(DownloadPathSanitizer.safeFileURL(in: tempRoot, fileName: "9bZkp7q19f0.m4a") != nil)
    precondition(DownloadPathSanitizer.safeFileURL(in: tempRoot, fileName: "../escape.m4a") == nil)
    precondition(DownloadPathSanitizer.safeFileURL(in: tempRoot, fileName: "sub/file.m4a") == nil)
    precondition(DownloadPathSanitizer.safeFileURL(in: tempRoot, fileName: "..") == nil)

    precondition(DownloadPathSanitizer.validateHTTPS(URL(string: "https://example.com/audio.m4a")!))
    precondition(!DownloadPathSanitizer.validateHTTPS(URL(string: "http://example.com/audio.m4a")!))
    precondition(!DownloadPathSanitizer.validateHTTPS(URL(string: "file:///tmp/audio.m4a")!))

    // 2. DownloadMetadataStore persistence, iCloud backup exclusion, and missing-file pruning
    let store = DownloadMetadataStore(rootDirectory: tempRoot)
    let rootValues = try? store.rootDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
    precondition(rootValues?.isExcludedFromBackup == true)

    let video = MusicVideo(id: "9bZkp7q19f0", title: "Offline Song", channelTitle: "Artist", thumbnailURL: nil)
    let audioFileName = store.audioFileName(for: video.id, fileExtension: "m4a")!
    let audioURL = DownloadPathSanitizer.safeFileURL(in: store.audioDirectory, fileName: audioFileName)!
    try! Data("fake-audio-bytes".utf8).write(to: audioURL, options: .atomic)
    store.excludeFromBackup(audioURL)

    let artFileName = store.saveArtworkData(Data([0x89, 0x50, 0x4E, 0x47]), for: video.id)
    precondition(artFileName == "9bZkp7q19f0.img")

    let entry = DownloadedTrack(
        video: video,
        audioFileName: audioFileName,
        artworkFileName: artFileName,
        fileSizeBytes: 16,
        downloadedAt: Date()
    )
    store.saveTracks([entry])

    let reloadedStore = DownloadMetadataStore(rootDirectory: tempRoot)
    let loaded = reloadedStore.loadTracks()
    precondition(loaded.count == 1 && loaded[0].id == video.id)
    precondition(reloadedStore.audioURL(for: loaded[0]) == audioURL)
    precondition(reloadedStore.artworkURL(for: loaded[0]) != nil)

    reloadedStore.removeFiles(for: loaded[0])
    precondition(reloadedStore.loadTracks().isEmpty)

    // 3. PlaybackResumePolicy edge-case guards
    precondition(
        PlaybackResumePolicy.positionToPersistOnStop(
            loadedTrackID: nil,
            queueTrackID: "trackA",
            playerPosition: 0,
            savedPosition: 142.5
        ) == 142.5
    )
    precondition(
        PlaybackResumePolicy.positionToPersistOnStop(
            loadedTrackID: "trackB",
            queueTrackID: "trackA",
            playerPosition: 5.0,
            savedPosition: 142.5
        ) == 142.5
    )
    precondition(
        PlaybackResumePolicy.positionToPersistOnStop(
            loadedTrackID: "trackA",
            queueTrackID: "trackA",
            playerPosition: 88.25,
            savedPosition: 10.0
        ) == 88.25
    )
    precondition(PlaybackResumePolicy.effectiveResumePosition(savedPosition: 120, duration: 240) == 120)
    precondition(PlaybackResumePolicy.effectiveResumePosition(savedPosition: 239, duration: 240) == 0)
    precondition(PlaybackResumePolicy.effectiveResumePosition(savedPosition: -5, duration: 240) == 0)
    precondition(PlaybackResumePolicy.effectiveResumePosition(savedPosition: 75, duration: 0) == 75)

    // 4. PlaybackQueueStore exact timestamp persistence & track-switch clearing
    let suite = "MusoResumeTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let track1 = MusicVideo(id: "aaaaaaaaaaa", title: "Track One", channelTitle: "Artist", thumbnailURL: nil)
    let track2 = MusicVideo(id: "bbbbbbbbbbb", title: "Track Two", channelTitle: "Artist", thumbnailURL: nil)
    let queue = PlaybackQueueStore(defaults: defaults)
    queue.replace([QueueEntry(video: track1), QueueEntry(video: track2)], startAt: 0)
    queue.updatePlaybackPosition(93.4, duration: 215.0, forTrackID: track1.id)
    // Mismatched track ID must be ignored.
    queue.updatePlaybackPosition(12.0, duration: 180.0, forTrackID: track2.id)

    let restoredQueue = PlaybackQueueStore(defaults: defaults)
    let restoredSession = restoredQueue.restoredPlaybackPosition()
    precondition(restoredQueue.current?.video.id == track1.id)
    precondition(abs(restoredSession.elapsed - 93.4) < 0.001)
    precondition(abs(restoredSession.duration - 215.0) < 0.001)

    // Advancing to next track must reset saved position so track 2 never inherits track 1's timestamp.
    precondition(restoredQueue.advance())
    let afterAdvance = PlaybackQueueStore(defaults: defaults).restoredPlaybackPosition()
    precondition(afterAdvance.elapsed == 0 && afterAdvance.duration == 0)

    // 5. TrackResumeStore per-track resume points for long tracks/mixes (>= 10 min)
    let resumeStore = TrackResumeStore(defaults: defaults)
    resumeStore.record(trackID: "shortTrack1", position: 120, duration: 240)
    precondition(resumeStore.resumePoint(for: "shortTrack1") == nil)

    resumeStore.record(trackID: "longMix0001", position: 10, duration: 3600)
    precondition(resumeStore.resumePoint(for: "longMix0001") == nil)

    resumeStore.record(trackID: "longMix0001", position: 1845.5, duration: 3600)
    let reloadedResume = TrackResumeStore(defaults: defaults)
    precondition(abs((reloadedResume.resumePoint(for: "longMix0001")?.position ?? 0) - 1845.5) < 0.001)

    // Finishing the mix clears its saved resume point.
    reloadedResume.record(trackID: "longMix0001", position: 3592, duration: 3600)
    precondition(reloadedResume.resumePoint(for: "longMix0001") == nil)

    // Account isolation for per-track resume points.
    reloadedResume.switchAccount("userA")
    reloadedResume.record(trackID: "longMix0002", position: 900, duration: 1800)
    reloadedResume.switchAccount("userB")
    precondition(reloadedResume.resumePoint(for: "longMix0002") == nil)
    reloadedResume.switchAccount("userA")
    precondition(reloadedResume.resumePoint(for: "longMix0002")?.position == 900)

    // 6. InnerTubeAudioParser visitorData & direct VISIONOS audio parsing
    let swSample = Data(")]}'\n[[\"a\",\"b\",[\"noise\",\"Cgt1234567890abcd\"]]]".utf8)
    precondition(InnerTubeAudioParser.extractVisitorData(fromSwJsData: swSample) == "Cgt1234567890abcd")

    let playerJSON = """
    {
      "playabilityStatus": { "status": "OK" },
      "responseContext": { "visitorData": "Cgs9876543210wxyz" },
      "streamingData": {
        "adaptiveFormats": [
          { "itag": 251, "url": "https://cdn.example/opus.webm", "mimeType": "audio/webm; codecs=opus", "bitrate": 160000 },
          { "itag": 140, "url": "https://cdn.example/aac128.m4a", "mimeType": "audio/mp4; codecs=mp4a.40.2", "averageBitrate": 128000 },
          { "itag": 141, "url": "https://cdn.example/aac256.m4a", "mimeType": "audio/mp4; codecs=mp4a.40.2", "averageBitrate": 256000 },
          { "itag": 141, "url": "http://insecure.example/aac512.m4a", "mimeType": "audio/mp4", "averageBitrate": 512000 },
          { "itag": 141, "signatureCipher": "s=abc", "url": "https://cdn.example/cipher.m4a", "mimeType": "audio/mp4", "averageBitrate": 512000 }
        ]
      }
    }
    """
    let playerData = Data(playerJSON.utf8)
    precondition(InnerTubeAudioParser.extractResponseVisitorData(from: playerData) == "Cgs9876543210wxyz")
    let parsedAudio = InnerTubeAudioParser.parseDownloadableSource(from: playerData, userAgent: "TestUA")
    precondition(parsedAudio?.url.absoluteString == "https://cdn.example/aac256.m4a")
    precondition(parsedAudio?.fileExtension == "m4a")
    precondition(parsedAudio?.userAgent == "TestUA")

    let unplayableData = Data(#"{"playabilityStatus":{"status":"LOGIN_REQUIRED"},"streamingData":{"adaptiveFormats":[{"itag":140,"url":"https://cdn.example/a.m4a","mimeType":"audio/mp4","bitrate":128000}]}}"#.utf8)
    precondition(InnerTubeAudioParser.parseDownloadableSource(from: unplayableData, userAgent: "TestUA") == nil)

    print("Passed: download sanitization, offline metadata/backup exclusion, InnerTube audio parsing, session timestamp resume, and long-track resume.")
}
