import Foundation

private final class StatsDiscoveryStub: YouTubeDiscovering {
    let recs: [MusicVideo]
    init(recs: [MusicVideo]) { self.recs = recs }
    func trending() async throws -> [MusicVideo] { [] }
    func likedMusic() async throws -> [MusicVideo] { [] }
    func recommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo] { recs }
    func statsBasedRecommendations(seeds: [MusicVideo], excluding: Set<String>) async throws -> [MusicVideo] {
        recs.filter { !excluding.contains($0.id) }
    }
}

@MainActor
func testWave2To5Features() async {
    let suiteName = "muso.tests.wave2to5.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    // 1. AudioEffectsStore & AudioDSPParameters (Wave 2)
    let effects = AudioEffectsStore(defaults: defaults)
    precondition(!effects.eqEnabled && effects.bandGainsDB.count == 10)
    if let airpods = EqualizerPreset.allPresets.first(where: { $0.id == "autoeq_airpods_pro_2" }) {
        effects.applyPreset(airpods)
        precondition(effects.eqEnabled && effects.selectedPresetID == airpods.id)
        precondition(effects.bandGainsDB == airpods.gains)
    }
    effects.loudnessNormalizationEnabled = true
    effects.volumeBoostDB = 15 // clamps to 9 dB
    precondition(effects.volumeBoostDB == 9)
    let hotTrackParams = effects.makeParameters(trackLoudnessDB: 6.0)
    // -6 dB loudness trim + 9 dB boost = +3 dB (~1.4125x linear)
    precondition(hotTrackParams.isProcessingActive)
    precondition(abs(hotTrackParams.linearGainMultiplier - pow(10.0, 3.0 / 20.0)) < 0.01)

    let restoredEffects = AudioEffectsStore(defaults: defaults)
    precondition(restoredEffects.eqEnabled && restoredEffects.volumeBoostDB == 9)

    // 2. PlaylistTransferService: M3U, CSV & Full Backup (Wave 3)
    let trackA = MusicVideo(id: "dQw4w9WgXcQ", title: "Never Gonna Give You Up", channelTitle: "Rick Astley", thumbnailURL: nil)
    let trackB = MusicVideo(id: "9bZkp7q19f0", title: "Gangnam Style, Live", channelTitle: "PSY", thumbnailURL: nil)

    let m3u = PlaylistTransferService.exportM3U(playlistName: "Road Trip", tracks: [trackA, trackB])
    let parsedM3U = PlaylistTransferService.parseM3U(m3u)
    precondition(parsedM3U.playlistName == "Road Trip")
    precondition(parsedM3U.seeds.count == 2)
    precondition(parsedM3U.seeds[0].videoID == trackA.id)
    precondition(parsedM3U.seeds[1].videoID == trackB.id)

    let csv = """
    Track Name,Artist Name(s),Album Name
    "Hello, World","Adele","25"
    Blinding Lights,The Weeknd,After Hours
    """
    let parsedCSV = PlaylistTransferService.parseCSV(csv)
    precondition(parsedCSV.count == 2)
    precondition(parsedCSV[0].title == "Hello, World" && parsedCSV[0].artist == "Adele")
    precondition(parsedCSV[1].searchQuery == "Blinding Lights The Weeknd")

    let backup = MusoLibraryBackup(
        playlists: [BackupPlaylist(name: "Favorites", tracks: [trackA])],
        playEvents: [PlayEvent(video: trackA, playedAt: Date(), durationSeconds: 213)],
        blockedTrackIDs: ["blocked1234"],
        blockedArtists: ["Spam Artist"],
        customLyrics: [trackA.id: "[00:01.00] Custom test line"]
    )
    let encodedBackup = try! PlaylistTransferService.encodeBackup(backup)
    let decodedBackup = try! PlaylistTransferService.decodeBackup(from: encodedBackup)
    precondition(decodedBackup.playlists.count == 1 && decodedBackup.playlists[0].name == "Favorites")
    precondition(decodedBackup.customLyrics[trackA.id] == "[00:01.00] Custom test line")

    // 3. ListeningStatsSummary (Wave 3)
    let now = Date()
    let oldDate = Calendar.current.date(byAdding: .day, value: -60, to: now)!
    let events = [
        PlayEvent(video: trackA, playedAt: now, durationSeconds: 240),
        PlayEvent(video: trackA, playedAt: now, durationSeconds: 240),
        PlayEvent(video: trackB, playedAt: oldDate, durationSeconds: 180)
    ]
    let stats30 = ListeningStatsSummary.compute(from: events, range: .thirtyDays, now: now)
    precondition(stats30.totalPlays == 2 && stats30.totalMinutes == 8 && stats30.topSongs.first?.video.id == trackA.id)
    let statsAll = ListeningStatsSummary.compute(from: events, range: .allTime, now: now)
    precondition(statsAll.totalPlays == 3 && statsAll.uniqueArtists == 2)

    // 4. ContentFilterAndRecsStore (Wave 4)
    let recs = ContentFilterAndRecsStore(defaults: defaults)
    recs.blockArtist("PSY - Topic")
    precondition(recs.isBlocked(trackB) && !recs.isBlocked(trackA))
    recs.unblockArtist("PSY")
    precondition(!recs.isBlocked(trackB))

    recs.recordCompletion(trackB)
    recs.recordLike(trackB, liked: true)
    recs.recordSkip(trackA)
    let rankedRadio = recs.rankRadioTracks([trackA, trackB])
    precondition(rankedRadio.first?.id == trackB.id)

    let discover = recs.discoverShelf(from: [trackA, trackB], recentIDs: [trackA.id], likedIDs: [])
    precondition(discover.first?.id == trackB.id)

    // 5. LyricsPreferencesStore & LyricsRomanizer (Wave 4)
    let tempCustomURL = FileManager.default.temporaryDirectory.appendingPathComponent("custom-lyrics-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: tempCustomURL) }
    let lyricsPrefs = LyricsPreferencesStore(defaults: defaults, customLyricsURL: tempCustomURL)
    lyricsPrefs.saveCustomLyrics("[00:05.00] Test custom line", for: trackA.id)
    precondition(lyricsPrefs.customLyrics(for: trackA.id) == "[00:05.00] Test custom line")
    lyricsPrefs.setEnabled(false, for: .genius)
    precondition(!lyricsPrefs.enabledOrderedProviders.contains(.genius))
    lyricsPrefs.moveProviders(fromOffsets: IndexSet(integer: 1), toOffset: 0)
    precondition(lyricsPrefs.providerOrder.first == .lrclib)

    let jpRom = LyricsRomanizer.romanize("こんにちは世界")
    precondition(jpRom != nil && !(jpRom ?? "").isEmpty)
    precondition(LyricsRomanizer.romanize("Plain English line") == nil)

    // 6. PlayerCustomizationStore (Wave 5)
    let custom = PlayerCustomizationStore(defaults: defaults)
    custom.hapticIntensity = .strong
    custom.setVisible(false, for: .airPlay)
    precondition(!custom.visibleOrderedActions.contains(.airPlay))
    custom.moveActions(fromOffsets: IndexSet(integer: 2), toOffset: 0)
    precondition(custom.actionOrder.first == .download)
    custom.resetDefaults()
    precondition(custom.hapticIntensity == .medium && custom.visibleOrderedActions.count == PlayerActionItem.allCases.count)

    // 7. SoundCloudInput, SoundCloudParser & Multi-Source Search (Wave 6)
    precondition(SoundCloudInput.isSoundCloudID("sc_123456789"))
    precondition(!SoundCloudInput.isSoundCloudID("dQw4w9WgXcQ"))
    precondition(SoundCloudInput.numericTrackID(from: "sc_98765") == "98765")
    precondition(DownloadPathSanitizer.sanitizedTrackID("sc_98765") == "sc_98765")

    precondition(SoundCloudInput.trackURL(from: "https://soundcloud.com/artist/track-name") != nil)
    precondition(SoundCloudInput.trackURL(from: "on.soundcloud.com/AbCdE") != nil)
    precondition(SoundCloudInput.trackURL(from: "https://soundcloud.com.evil.com/artist/track") == nil)
    precondition(SoundCloudInput.trackURL(from: "http://soundcloud.com/artist/track") == nil)
    precondition(SoundCloudInput.upgradeArtworkURL("https://i1.sndcdn.com/artworks-123-large.jpg")?.absoluteString == "https://i1.sndcdn.com/artworks-123-t500x500.jpg")

    let scMP3 = SoundCloudTranscoding(url: URL(string: "https://api-v2.soundcloud.com/media/1/stream/progressive")!, protocolName: "progressive", mimeType: "audio/mpeg", quality: "sq", isSnipped: false)
    let scHQ = SoundCloudTranscoding(url: URL(string: "https://api-v2.soundcloud.com/media/2/stream/progressive")!, protocolName: "progressive", mimeType: "audio/mp4; codecs=\"mp4a.40.2\"", quality: "hq", isSnipped: false)
    let scHLS = SoundCloudTranscoding(url: URL(string: "https://api-v2.soundcloud.com/media/3/stream/hls")!, protocolName: "hls", mimeType: "audio/mpeg", quality: "sq", isSnipped: false)
    let scSnip = SoundCloudTranscoding(url: URL(string: "https://api-v2.soundcloud.com/media/4/stream/progressive")!, protocolName: "progressive", mimeType: "audio/mpeg", quality: "hq", isSnipped: true)

    let chosenHigh = SoundCloudParser.selectTranscoding(from: [scMP3, scHQ, scHLS, scSnip], quality: .high, requireProgressive: true)
    precondition(chosenHigh == scHQ)
    let chosenLow = SoundCloudParser.selectTranscoding(from: [scMP3, scHQ, scHLS], quality: .low, requireProgressive: true)
    precondition(chosenLow == scMP3)
    let hlsOnlyDownload = SoundCloudParser.selectTranscoding(from: [scHLS], quality: .high, requireProgressive: true)
    precondition(hlsOnlyDownload == nil)
    let hlsOnlyStream = SoundCloudParser.selectTranscoding(from: [scHLS], quality: .high, requireProgressive: false)
    precondition(hlsOnlyStream == scHLS)
    precondition(SoundCloudParser.extractClientID(fromScriptText: #"var cfg={client_id:"AbCdEfGhIjKlMnOpQrStUvWxYz123456"};"#) == "AbCdEfGhIjKlMnOpQrStUvWxYz123456")
    precondition(SoundCloudParser.extractClientID(fromScriptText: #"{"client_id":"TestClientId1234567890AbCdEfGhIj"}"#) == "TestClientId1234567890AbCdEfGhIj")
    precondition(SoundCloudParser.extractClientID(fromScriptText: #"client_id:"abcdefghijklmnopqrstuvwxyz12""#) == "abcdefghijklmnopqrstuvwxyz12")
    precondition(SoundCloudParser.extractClientID(fromScriptText: #"client_id:"alllowercaseplaceholderwordonly""#) == nil)
    let htmlScripts = SoundCloudParser.extractScriptURLs(fromHTML: #"<script src="https://a-v2.sndcdn.com/assets/0-abc123.js"></script><script src="https://a-v2.sndcdn.com/assets/1-def456.js"></script><script src="https://a-v2.sndcdn.com/assets/0-abc123.js"></script>"#)
    precondition(htmlScripts.count == 2 && htmlScripts.last?.absoluteString == "https://a-v2.sndcdn.com/assets/1-def456.js")

    let scTrack = MusicVideo(id: "sc_424242", title: "Midnight Mix", channelTitle: "DJ Test", thumbnailURL: nil)
    let scArtist = ArtistSummary(id: "sc_user_777", name: "DJ Test", subtitle: "SoundCloud · 12.5K followers", thumbnailURL: nil)
    precondition(SoundCloudInput.isSoundCloudArtistID("sc_user_777"))
    precondition(!SoundCloudInput.isSoundCloudID("sc_user_777"))
    precondition(SoundCloudInput.numericArtistID(from: "sc_user_777") == "777")

    let parsedSCArtist = SoundCloudParser.extractArtistSummary(from: [
        "id": 99001,
        "username": "ChillBeats",
        "followers_count": 45200,
        "avatar_url": "https://i1.sndcdn.com/avatars-123-large.jpg"
    ])
    precondition(parsedSCArtist?.id == "sc_user_99001" && parsedSCArtist?.name == "ChillBeats")
    precondition(parsedSCArtist?.thumbnailURL?.absoluteString == "https://i1.sndcdn.com/avatars-123-t500x500.jpg")

    // SoundCloud HLS download fallback (selectDownloadTranscoding) + HLSPlaylistParser
    let dlFromHLS = SoundCloudParser.selectDownloadTranscoding(from: [scHLS], quality: .high)
    precondition(dlFromHLS == scHLS)
    let masterM3U8 = """
    #EXTM3U
    #EXT-X-STREAM-INF:BANDWIDTH=64000
    low/playlist.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=160000
    high/playlist.m3u8
    """
    let baseURL = URL(string: "https://cf-hls-media.sndcdn.com/master.m3u8")!
    let variant = HLSPlaylistParser.parseVariantURL(fromMasterPlaylist: masterM3U8, baseURL: baseURL)
    precondition(variant?.absoluteString == "https://cf-hls-media.sndcdn.com/high/playlist.m3u8")
    let mediaM3U8 = """
    #EXTM3U
    #EXT-X-MAP:URI="init.mp4"
    #EXTINF:10.0,
    seg0.m4s
    #EXTINF:10.0,
    https://cf-hls-media.sndcdn.com/high/seg1.m4s
    """
    let segments = HLSPlaylistParser.parseMediaSegments(fromPlaylist: mediaM3U8, baseURL: variant!)
    precondition(segments.initMapURL?.absoluteString == "https://cf-hls-media.sndcdn.com/high/init.mp4")
    precondition(segments.segmentURLs.count == 2)

    // Auto Adaptive Streaming Policy
    precondition(AdaptiveStreamingPolicy.recommendedQuality(connection: .wifi, observedBitrateBps: nil) == .high)
    precondition(AdaptiveStreamingPolicy.recommendedQuality(connection: .wifi, observedBitrateBps: 80_000) == .standard)
    precondition(AdaptiveStreamingPolicy.recommendedQuality(connection: .cellular, observedBitrateBps: nil) == .standard)
    precondition(AdaptiveStreamingPolicy.recommendedQuality(connection: .cellular, observedBitrateBps: 90_000) == .low)
    precondition(AdaptiveStreamingPolicy.recommendedQuality(connection: .cellular, observedBitrateBps: 600_000) == .high)
    precondition(AdaptiveStreamingPolicy.recommendedQuality(connection: .constrained, observedBitrateBps: 900_000) == .low)
    precondition(AdaptiveStreamingPolicy.recommendedPeakBitRate(for: .low) == 64_000)
    precondition(AdaptiveStreamingPolicy.recommendedPeakBitRate(for: .standard) == 160_000)
    precondition(AdaptiveStreamingPolicy.recommendedPeakBitRate(for: .high) == 0)

    // SoundCloud DRM/Opus filtering & track_authorization extraction
    let scOpusHLS = SoundCloudTranscoding(url: URL(string: "https://api-v2.soundcloud.com/media/5/stream/hls")!, protocolName: "hls", mimeType: "audio/ogg; codecs=\"opus\"", quality: "sq", isSnipped: false)
    let scEncryptedHLS = SoundCloudTranscoding(url: URL(string: "https://api-v2.soundcloud.com/media/6/stream/ctr-encrypted-hls")!, protocolName: "ctr-encrypted-hls", mimeType: "audio/mp4; codecs=\"mp4a.40.2\"", quality: "hq", isSnipped: false)
    let rankedStream = SoundCloudParser.rankedTranscodings(from: [scOpusHLS, scEncryptedHLS, scHLS, scMP3], quality: .high, forDownload: false)
    precondition(rankedStream == [scMP3, scHLS])
    precondition(!rankedStream.contains(scOpusHLS) && !rankedStream.contains(scEncryptedHLS))
    let rankedDownload = SoundCloudParser.rankedTranscodings(from: [scOpusHLS, scEncryptedHLS, scHLS], quality: .high, forDownload: true)
    precondition(rankedDownload == [scHLS])
    precondition(SoundCloudParser.extractTrackAuthorization(from: ["track_authorization": "eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9.test"]) == "eyJ0eXAiOiJKV1QiLCJhbGciOiJIUzI1NiJ9.test")
    precondition(SoundCloudParser.extractTrackAuthorization(from: ["track_authorization": "   "]) == nil)

    // YouTube Music Top Result artist card (musicCardShelfRenderer) parsing
    let ytArtistSearchJSON = """
    {
      "contents": {
        "tabbedSearchResultsRenderer": {
          "tabs": [{
            "tabRenderer": {
              "content": {
                "sectionListRenderer": {
                  "contents": [
                    {
                      "musicCardShelfRenderer": {
                        "title": {
                          "runs": [{
                            "text": "ILLENIUM",
                            "navigationEndpoint": {
                              "browseEndpoint": {
                                "browseId": "UCv0tIDoaBZCTXQ5LVjnJAaA",
                                "browseEndpointContextSupportedConfigs": {
                                  "browseEndpointContextMusicConfig": {
                                    "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                  }
                                }
                              }
                            }
                          }]
                        },
                        "subtitle": { "runs": [{ "text": "Artist · 3.1M subscribers" }] },
                        "thumbnail": { "musicThumbnailRenderer": { "thumbnail": { "thumbnails": [{ "url": "https://lh3.googleusercontent.com/illenium.jpg" }] } } }
                      }
                    },
                    {
                      "musicShelfRenderer": {
                        "contents": [{
                          "musicResponsiveListItemRenderer": {
                            "navigationEndpoint": {
                              "browseEndpoint": {
                                "browseId": "UCrelatedGryffin12345678",
                                "browseEndpointContextSupportedConfigs": {
                                  "browseEndpointContextMusicConfig": {
                                    "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                  }
                                }
                              }
                            },
                            "flexColumns": [
                              { "musicResponsiveListItemFlexColumnRenderer": { "text": { "runs": [{ "text": "Gryffin" }] } } },
                              { "musicResponsiveListItemFlexColumnRenderer": { "text": { "runs": [{ "text": "Artist" }] } } }
                            ]
                          }
                        }]
                      }
                    }
                  ]
                }
              }
            }
          }]
        }
      }
    }
    """
    let parsedYTArtists = try! MusicCollectionParser.artists(from: Data(ytArtistSearchJSON.utf8))
    precondition(parsedYTArtists.count == 2)
    precondition(parsedYTArtists[0].id == "UCv0tIDoaBZCTXQ5LVjnJAaA" && parsedYTArtists[0].name == "ILLENIUM")
    precondition(parsedYTArtists[1].name == "Gryffin")

    // StreamingQualityMode (Auto default + Low / Medium / High) persistence & effective quality
    let streamPrefs = AudioPreferencesStore(defaults: defaults)
    precondition(streamPrefs.streamingQualityMode == .auto)
    streamPrefs.streamingQualityMode = .low
    precondition(streamPrefs.effectiveStreamingQuality == .low && streamPrefs.recommendedPeakBitRate == 64_000)
    streamPrefs.streamingQualityMode = .medium
    precondition(streamPrefs.effectiveStreamingQuality == .standard && streamPrefs.recommendedPeakBitRate == 160_000)
    streamPrefs.streamingQualityMode = .high
    precondition(streamPrefs.effectiveStreamingQuality == .high && streamPrefs.recommendedPeakBitRate == 0)
    let restoredStreamPrefs = AudioPreferencesStore(defaults: defaults)
    precondition(restoredStreamPrefs.streamingQualityMode == .high)

    // SoundCloud pagination (next_href) & artist album/playlist collection parsing
    precondition(SoundCloudInput.isSoundCloudCollectionID("sc_pl_551234"))
    precondition(!SoundCloudInput.isSoundCloudID("sc_pl_551234"))
    precondition(SoundCloudInput.numericCollectionID(from: "sc_pl_551234") == "551234")
    precondition(SoundCloudParser.extractNextHref(from: ["next_href": "https://api-v2.soundcloud.com/users/123/tracks?offset=abc&limit=50"])?.host == "api-v2.soundcloud.com")
    precondition(SoundCloudParser.extractNextHref(from: ["next_href": "https://evil.example.com/tracks"]) == nil)
    precondition(SoundCloudParser.extractNextHref(from: ["next_href": "http://api-v2.soundcloud.com/users/123/tracks"]) == nil)
    let scAlbum = SoundCloudParser.extractCollectionSummary(from: [
        "id": 884422,
        "title": "Ascend",
        "is_album": true,
        "track_count": 17,
        "artwork_url": "https://i1.sndcdn.com/artworks-999-large.jpg",
        "user": ["username": "ILLENIUM"]
    ])
    precondition(scAlbum?.id == "sc_pl_884422" && scAlbum?.kind == .album && scAlbum?.title == "Ascend")
    precondition(scAlbum?.thumbnailURL?.absoluteString == "https://i1.sndcdn.com/artworks-999-t500x500.jpg")

    // SoundCloud share-text, profile/set URL extraction & YouTube/SoundCloud share URLs
    let shareSnippet = "Listen to Fractures by ILLENIUM on #SoundCloud\nhttps://on.soundcloud.com/AbCdE123"
    precondition(SoundCloudInput.trackURL(from: shareSnippet)?.absoluteString == "https://on.soundcloud.com/AbCdE123")
    precondition(SoundCloudInput.anySoundCloudURL(from: "https://soundcloud.com/illenium")?.absoluteString == "https://soundcloud.com/illenium")
    precondition(SoundCloudInput.anySoundCloudURL(from: "https://soundcloud.com/illenium/sets/ascend")?.path == "/illenium/sets/ascend")
    precondition(SoundCloudInput.cachedShareURL(forTrackID: "dQw4w9WgXcQ")?.absoluteString == "https://youtu.be/dQw4w9WgXcQ")
    precondition(SoundCloudInput.cachedShareURL(forTrackID: "local_abc") == nil)
    if let scLink = SoundCloudParser.extractPermalinkURL(from: ["permalink_url": "https://soundcloud.com/illenium/fractures"]) {
        SoundCloudPermalinkStore.shared.store(scLink, forTrackID: "sc_424242")
        precondition(SoundCloudInput.cachedShareURL(forTrackID: "sc_424242") == scLink)
    } else {
        preconditionFailure("Expected valid SoundCloud permalink")
    }

    // Full Device-to-Device Backup v2 (likes, followed artists, recent, settings, playlist autoDownload) + v1 backwards compatibility
    let v2Backup = MusoLibraryBackup(
        playlists: [BackupPlaylist(name: "Road Trip", tracks: [trackA], autoDownload: true)],
        likedTracks: [trackA, scTrack],
        followedArtists: [BackupFollowedArtist(id: "sc_user_777", name: "DJ Test")],
        recentTracks: [trackB],
        savedTrackIDs: ["sample_1"],
        playEvents: [PlayEvent(video: trackA, playedAt: Date(), durationSeconds: 200)],
        audioSettings: BackupAudioSettings(streamingQualityMode: "auto", downloadQuality: "high", eqEnabled: true)
    )
    let v2Data = try! PlaylistTransferService.encodeBackup(v2Backup)
    let v2Decoded = try! PlaylistTransferService.decodeBackup(from: v2Data)
    precondition(v2Decoded.version == 2)
    precondition(v2Decoded.playlists.first?.autoDownload == true)
    precondition(v2Decoded.likedTracks.count == 2 && v2Decoded.followedArtists.first?.id == "sc_user_777")
    precondition(v2Decoded.recentTracks.first?.id == trackB.id && v2Decoded.savedTrackIDs == ["sample_1"])
    precondition(v2Decoded.audioSettings?.streamingQualityMode == "auto" && v2Decoded.audioSettings?.eqEnabled == true)

    let v1JSON = #"{"version":1,"exportedAt":"2026-01-01T00:00:00Z","playlists":[{"id":"11111111-1111-1111-1111-111111111111","name":"Legacy","tracks":[],"createdAt":"2026-01-01T00:00:00Z"}],"playEvents":[],"blockedTrackIDs":[],"blockedArtists":[],"customLyrics":{}}"#
    let v1Decoded = try! PlaylistTransferService.decodeBackup(from: Data(v1JSON.utf8))
    precondition(v1Decoded.version == 1 && v1Decoded.likedTracks.isEmpty && v1Decoded.followedArtists.isEmpty)
    precondition(v1Decoded.playlists.first?.autoDownload == false)

    // Higher-resolution album cover URL upgrading & ytimg HD fallback chain
    let tinyYTArt = URL(string: "https://lh3.googleusercontent.com/abc123=w60-h60-l90-rj")!
    precondition(ArtworkURLUpgrader.highResolutionURL(for: tinyYTArt)?.absoluteString == "https://lh3.googleusercontent.com/abc123=w1080-h1080-l90-rj")
    let tinyAvatar = URL(string: "http://yt3.ggpht.com/artist456=s176-c-k-c0x00ffffff-no-rj")!
    precondition(ArtworkURLUpgrader.highResolutionURL(for: tinyAvatar)?.absoluteString == "https://yt3.ggpht.com/artist456=w1080-h1080-l90-rj")
    let smallSCArt = URL(string: "http://i1.sndcdn.com/artworks-123-large.jpg")!
    precondition(ArtworkURLUpgrader.highResolutionURL(for: smallSCArt)?.absoluteString == "https://i1.sndcdn.com/artworks-123-t500x500.jpg")
    let ytimgHQ = URL(string: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")!
    let ytimgChain = ArtworkURLUpgrader.ytimgFallbackCandidates(for: ytimgHQ).map(\.lastPathComponent)
    precondition(ytimgChain == ["maxresdefault.jpg", "sddefault.jpg", "hqdefault.jpg"])

    // Persistent shuffle preference across new playlists, collections, clear, and relaunch
    let shuffleSuite = "MusoShufflePrefTests." + UUID().uuidString
    let shuffleDefaults = UserDefaults(suiteName: shuffleSuite)!
    defer { shuffleDefaults.removePersistentDomain(forName: shuffleSuite) }
    let sq = PlaybackQueueStore(defaults: shuffleDefaults)
    let st1 = MusicVideo(id: "shuftrack01", title: "Alpha", channelTitle: "Band", thumbnailURL: nil)
    let st2 = MusicVideo(id: "shuftrack02", title: "Beta", channelTitle: "Band", thumbnailURL: nil)
    let st3 = MusicVideo(id: "shuftrack03", title: "Gamma", channelTitle: "Band", thumbnailURL: nil)
    let st4 = MusicVideo(id: "shuftrack04", title: "Delta", channelTitle: "Band", thumbnailURL: nil)
    precondition(sq.isShuffled == false)
    sq.replace([QueueEntry(video: st1), QueueEntry(video: st2), QueueEntry(video: st3), QueueEntry(video: st4)], startAt: 0)
    sq.toggleShuffle()
    precondition(sq.isShuffled == true)
    // Loading another playlist keeps shuffle ON, anchors selected track at index 0, and preserves original order for unshuffle
    sq.replace([QueueEntry(video: st1), QueueEntry(video: st2), QueueEntry(video: st3), QueueEntry(video: st4)], startAt: 2)
    precondition(sq.isShuffled == true && sq.current?.video == st3 && sq.entries.count == 4)
    sq.setShuffleEnabled(false)
    precondition(sq.isShuffled == false && sq.entries.map(\.video) == [st1, st2, st3, st4] && sq.current?.video == st3)
    // Force-shuffling a collection enables and persists shuffle across clear and fresh app relaunch
    sq.replaceCollection([st1, st2, st3, st4], startingAt: 0, albumID: "ALBUM_HD", forceShuffle: true, pickRandomStartWhenShuffling: true)
    precondition(sq.isShuffled == true && sq.entries.count == 4)
    sq.clear()
    precondition(sq.isShuffled == true)
    let relaunchedQueue = PlaybackQueueStore(defaults: shuffleDefaults)
    precondition(relaunchedQueue.isShuffled == true)
    relaunchedQueue.setShuffleEnabled(false)
    let relaunchedOffQueue = PlaybackQueueStore(defaults: shuffleDefaults)
    precondition(relaunchedOffQueue.isShuffled == false)

    // Stats & Recap-driven Home recommendations (guest & signed-in, YouTube + SoundCloud seeds, top-artist boost)
    let statsHist = ListeningHistoryStore(defaults: defaults)
    statsHist.switchAccount("test_stats_" + UUID().uuidString)
    defer { statsHist.clear() }
    let ytFav = MusicVideo(id: "ytfavseed01", title: "Nightfall", channelTitle: "ILLENIUM", thumbnailURL: nil)
    let scFav = MusicVideo(id: "sc_991122", title: "Midnight Mix", channelTitle: "Seven Lions", thumbnailURL: nil)
    let localSkip = MusicVideo(id: "local_abc123", title: "Local Demo", channelTitle: "Local", thumbnailURL: nil)
    statsHist.record(ytFav, durationSeconds: 210)
    statsHist.record(ytFav, durationSeconds: 210)
    statsHist.record(scFav, durationSeconds: 240)
    statsHist.record(localSkip, durationSeconds: 180)
    let seedBundle = statsHist.recommendationSeeds()
    precondition(seedBundle.topSongs.map(\.id) == ["ytfavseed01", "sc_991122"])
    precondition(!seedBundle.topSongs.contains(where: { $0.id == "local_abc123" }))
    precondition(seedBundle.topArtists.first == "ILLENIUM")

    let ytRec = MusicVideo(id: "ytrec000001", title: "Starlight", channelTitle: "Gryffin", thumbnailURL: nil)
    let ytTopArtistRec = MusicVideo(id: "ytrec000002", title: "Fractures", channelTitle: "ILLENIUM", thumbnailURL: nil)
    let scRec = MusicVideo(id: "sc_882211", title: "Rush Over Me", channelTitle: "Seven Lions", thumbnailURL: nil)
    let statsHome = HomeViewModel(discovery: StatsDiscoveryStub(recs: [ytRec, scRec, ytTopArtistRec]))
    await statsHome.load(
        signedIn: false,
        recent: seedBundle.recentSongs,
        statsSeeds: seedBundle.topSongs,
        topArtists: seedBundle.topArtists
    )
    precondition(statsHome.isStatsPersonalized == true)
    precondition(statsHome.recommendations.count == 3)
    precondition(statsHome.recommendations.first?.id == ytTopArtistRec.id)

    let scModel = SearchViewModel(
        service: StubYouTubeService(),
        searchService: nil,
        soundCloudSearch: { _ in [scTrack] },
        soundCloudArtistSearch: { _ in [scArtist] }
    )
    scModel.source = .soundCloud
    scModel.query = "midnight"
    await scModel.search()
    precondition(scModel.results.count == 1 && scModel.results.first?.id == "sc_424242")
    precondition(scModel.artists.count == 1 && scModel.artists.first?.id == "sc_user_777")
    scModel.filter = .artists
    precondition(scModel.filteredRankedResults.count == 1)
    scModel.filter = .songs
    precondition(scModel.filteredRankedResults.count == 1)

    print("Passed: Wave 2–7 EQ/DSP, M3U/CSV/Backup v2, Stats, Blocking/Recs, Lyrics Romanization/Priority, Player Customization, SoundCloud HLS/DRM/Pagination/Albums/Links, Share URLs, YouTube Top Result Artists, Streaming Quality Mode, HD Covers, Persistent Shuffle, and Stats/Recap Home Recommendations checks.")
}
