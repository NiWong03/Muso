# Muso

### *Disclaimer: For Personal Use Only*
### *Project was created for learning purposes only*

Muso is a native iOS SwiftUI music player built for **iOS 26+** (`IPHONEOS_DEPLOYMENT_TARGET = 26.2`, Xcode 26.2) that unifies **YouTube Music**, **SoundCloud**, and **Local Device Audio Files** inside one native Apple-framework experience — complete with offline downloads (YouTube M4A + SoundCloud progressive & native HLS), Auto Adaptive Streaming, Spotify-style **Liked Songs** playlist, **Artist & Channel Search + Following**, real-time 10-band EQ & spatial DSP, multi-provider synced & romanized lyrics, on-device stats/Recap, Siri playlist voice control, Apple Watch companion sync, Apple CarPlay Audio, and **AltStore Classic / SideStore + Custom Source** support alongside direct Xcode deployment.

Open `MusoStarter.xcodeproj` in Xcode and run the **MusoStarter** scheme — or install via **AltStore Classic / SideStore** using [ALTSTORE_SIDESTORE_SETUP.md](ALTSTORE_SIDESTORE_SETUP.md).

---

## Complete Feature History Starting from `main`

Below is the full chronological breakdown of every feature added on top of `main`:

### Baseline (`main`)
- Native YouTube Music discovery via `YouTubeSDK` (Search, autocomplete suggestions, regional guest charts, signed-in Home & Liked songs, autoplay song radio, album/playlist browsing).
- Basic `AVPlayerService` audio playback via `YouTubeKit`, mini-player tab bar accessory, Up Next queue reordering, and Control Center controls.
- Local playlists (`LibraryStore`), Siri playlist shortcut (`PlayLibraryPlaylistIntent`), optional read-only Google Sign-In, and native lyrics from Lrcmux, LRCLIB, and Genius.

### Phase 1 — `feature/dark-mode-downloads-resume`
- **Full Dark Mode Support (`AppearanceStore`, `HomePalette`):** System / Light / Dark appearance picker in Account Settings, adaptive surfaces/gradients, and `AccentColor` light/dark variants.
- **Offline Song Downloads (`DownloadModels`, `DownloadManager`, `DownloadsView`):** Background `URLSession` audio downloading, local cover art caching, `isExcludedFromBackup = true`, strict HTTPS & path traversal sanitization (`DownloadPathSanitizer`), and local-first offline playback.
- **Playback Session & Long-Track Resume (`PlaybackResumePolicy`, `TrackResumeStore`, `PlaybackQueueStore`):** Persists the active queue and exact timestamp on pause/background/relaunch without auto-playing, plus remembers per-track resume points for tracks `>= 10 minutes`.

### Phase 2 — `2-feature/dark-mode-downloads-resume-fixes`
- **System Appearance Reset Fix (`AppearanceStore.applyToWindows`):** Directly updates `UIWindow.overrideUserInterfaceStyle` across all connected `UIWindowScene` windows so switching `Dark → Light → System` (and vice versa) immediately updates active screens and sheets.
- **Direct Audio Stream Resolver (`InnerTubeAudioResolver`):** Replaced broken `YouTubeKit` web signature decoding for downloads/playback with YouTube's `VISIONOS` InnerTube client chain + `sw.js_data` `visitorData` for cipher-free direct HTTPS audio streams.

### Phase 3 (Wave 1) — `3-feature/liquid-glass-quality-playback-queue`
- **iOS 26 Liquid Glass & Themes (`LiquidGlassSupport`):** Native `.glassEffect(_:in:)` & `GlassEffectContainer` controls respecting `accessibilityReduceTransparency` and **Dynamic Artwork Player Background**.
- **Audio Quality & Bitrate Controls (`AudioPreferencesStore`):** Download quality preferences (`Low ~48–64 kbps`, `Standard ~128 kbps`, `High up to 256 kbps`), **Wi-Fi-only downloads** (`NWPathMonitor` + `allowsExpensiveNetworkAccess = false`), **Mix with other audio**, and live **Codec / Bitrate / Sample Rate** readout in Now Playing (enriched via `AVAssetTrack`).
- **Playback & Queue Upgrades (`PlaybackQueueStore`, `SleepTimerController`, `PlayerControlsSheets`):**
  - Shuffle (with original-order restoration) & Repeat (`Off` / `Repeat All` / `Repeat One`).
  - Sleep Timer (countdown, clock time, end of song, end of queue, `+5`/`+15 min`, smooth fade-out).
  - Track Crossfade (`Off`, `2s`–`12s`, automatically skipped between consecutive same-album tracks).
  - Multi-Queue Management (create, rename, switch, delete saved queues), **Save Queue as Playlist**, swipe-to-remove with **Undo** toast, and **Select / Bulk Remove**.
  - Playback Speed (`0.5x`–`2.0x`) & **Varispeed** pitch/tempo toggle.
  - Mid-song **Stream Resilience** automatic recovery (up to 2 retries from current timestamp) + optional authenticated fallback for age-restricted tracks.

### Phase 4 (Waves 2–5) — `4-feature/sound-library-discovery-lyrics-extras`
- **Wave 2 — Sound & Real-Time DSP (`AudioEffectsStore`, `AudioEffectsProcessor`, `SoundEffectsView`):**
  - Lock-free real-time `MTAudioProcessingTap` **10-Band Graphic Equalizer** (`32 Hz` – `16 kHz`, `-12` to `+12 dB`).
  - 7 general presets + 6 built-in Harman-target **AutoEq Headphone Profiles** (AirPods Pro 2, AirPods Max, Sony WH-1000XM5, Sennheiser HD 600, Bose QC Ultra, Beats Studio Pro).
  - **Volume Normalization** using YouTube `loudnessDb` metadata + soft-limited (`tanhf`) **Volume Boost** up to `+9 dB`.
  - **Spatial Virtual Soundstage** (`15°`–`90°` width) + optional `CMHeadphoneMotionManager` **Head Tracking**.
- **Wave 3 — Library Power Tools, Local Files, Sync & Stats:**
  - **Bulk & Auto-Downloads:** "Download All" on playlists, albums, and artist pages + **Auto-download liked songs**.
  - **Local Device Audio Files (`LocalAudioLibraryStore`, `LocalFilesView`):** Import `MP3`, `FLAC`, `M4A`, `WAV`, `AAC`, and `AIFF` via iOS Files, extract embedded tags/artwork via `AVURLAsset`, and play alongside streaming tracks.
  - **Playlist Tools (`LibraryStore`, `LibraryView`):** Custom playlist covers (`PhotosPicker`), drag-to-reorder playlists, and one-tap **Remove Duplicates**.
  - **Import / Export & Full Backup (`PlaylistTransferService`, `LibraryTransferView`):** M3U/M3U8 & Spotify/Apple Music CSV import (with automatic search matching) and export via `ShareLink`, plus full JSON library backup/restore.
  - **Two-Way YouTube Music Sync (`GoogleAuthStore`, `YouTubeSyncService`):** OAuth sign-in with optional write-scope upgrade for syncing likes, importing YouTube playlists, and uploading local playlists to YouTube.
  - **Detailed Play History, Stats & Muso Recap (`ListeningHistoryStore`, `StatsAndRecapView`):** Timestamped play log (up to 2,000 events), `7D` / `30D` / `Year` / `All Time` stats, 24-hour activity chart, Top Songs/Artists, and swipeable **Muso Recap** story cards with "Save Recap as Playlist".
- **Wave 4 — Discovery, Blocking, Artist Pages & Lyrics Upgrades:**
  - **On-Device Discovery & Blocking (`ContentFilterAndRecsStore`, `HomeView`):** Learns from completions, skips (`< 30s`), and likes; adds **Mood / Context Chips** (`All`, `Discover`, `Favorites`, `Focus`, `Chill`, `Energy`), **Familiarity Dial**, **"Discover something new"** shelf, **"Don't play this song"** / **"Block artist"** controls, and **Adaptive Live Radio** re-ranking.
  - **Artist Pages (`ArtistDetailView`, `MusicCollectionParser`):** Full artist profiles with bio, subscriber count, Top Songs, Albums & Releases discography, and Related Artists ("Fans Also Like").
  - **Lyrics Upgrades (`NativeLyricsProviders`, `LyricsPreferencesStore`, `LyricsView`):** Added **YouTube Captions** (`json3`) and **KuGou** (LRC) providers, drag-reorderable provider priority & toggles, native `CFStringTransform` **Romanization / Transliteration**, **Manual Lyrics Search**, and built-in plain/LRC **Custom Lyrics Editor**.
- **Wave 5 — UI, System & Native Apple Extras:**
  - **Landscape & iPad Split-View Player (`NowPlayingView`):** Side-by-side player deck + Up Next queue when `width > height && width >= 640`.
  - **Customizable Player Controls, Haptics & AirPlay (`PlayerCustomizationStore`, `MusoHaptics`, `AirPlayRoutePickerButton`):** Reorder/toggle Now Playing action buttons, set haptic intensity (`Off`/`Light`/`Medium`/`Strong`), and switch outputs via native `AVRoutePickerView`.
  - **WidgetKit Shared Snapshot (`WidgetSnapshotStore`):** Publishes `NowPlayingSnapshot.json` for Home Screen Widget extensions.

### Phase 5 (Wave 6) — `5-feature/soundcloud-siri-watch-carplay`
- **SoundCloud Ad-Free Streaming (`SoundCloudService`):** Multi-source Search (`All / YouTube / SoundCloud`), SoundCloud URL paste, dynamic desktop SPA `client_id` discovery across all `*.sndcdn.com/assets/*.js` bundles, related-track radio, `-t500x500` artwork, and orange **SC** badges.
- **Siri, Apple Watch & CarPlay Foundations (`PlaylistIntents`, `WatchConnectivityManager`, `WatchApp/`, `CarPlaySceneDelegate`, `MusoPlaybackHub`, `SystemIntegrationsView`).**
- **Playback Reliability, 5-Song Queue Preloading & Lag-Free Scrubbing (`AVPlayerService`, `YouTubeService`, `NowPlayingView`):** HLS-first streaming (`-11800 / -12190` fix), 5-track lookahead preloading with 2 pre-warmed `AVPlayerItem`s, and isolated `PlaybackScrubberView`.

### Phase 6 — `6-feature/siri-carplay-artists-likes-auto-altstore`
- **Enhanced Siri Playlist & Liked Songs Support (`PlaylistIntents`, `MusoPlaybackHub`):**
  - Say *"Hey Siri, play playlist [name] in Muso"*, *"Hey Siri, play [name] playlist in Muso"*, or *"Hey Siri, play my liked songs in Muso"*.
  - `LibraryPlaylistQuery` includes the virtual **Liked Songs** playlist alongside every user playlist with fuzzy/cleaned playlist-name matching, and `LibraryStore` refreshes Siri parameters automatically whenever playlists change.
- **Full 4-Tab Apple CarPlay Audio App (`CarPlaySceneDelegate`, `Info.plist`):**
  - Fixed `UISceneDelegateClassName` to `$(PRODUCT_MODULE_NAME).CarPlaySceneDelegate`.
  - **Playlists tab** drills down into any playlist (including **Liked Songs**) showing **Play All**, **Shuffle**, and **every individual song** to pick directly on the CarPlay screen.
  - Added **Songs** (Now Playing + Liked Songs + Recently Played), **Following** (browse & play followed YouTube & SoundCloud artists/channels directly on CarPlay), and **Offline** tabs, plus dynamic Like heart state on `CPNowPlayingTemplate`.
- **Artist & Channel Searching and Following (`FollowedArtistsStore`, `FollowedArtistsView`, `SearchView`, `SearchViewModel`, `ArtistDetailView`, `MusicCollectionParser`, `SoundCloudService`):**
  - Added **Result Filter pills** (`All` / `Songs` / `Artists` / `Playlists`) in Search, YouTube Music **Top Result (`musicCardShelfRenderer`)** exact artist/channel parsing alongside artist shelves, and SoundCloud `/search/users` + `/users/<id>/tracks` artist profiles.
  - One-tap **Follow / Following** buttons on Search artist rows and Artist Detail pages, persisted per account in `FollowedArtistsStore` and accessible under **Library → Following** (and CarPlay).
- **Full SoundCloud Streaming & Offline Downloading (`DownloadModels`, `SoundCloudService`, `DownloadManager`):**
  - Attaches SoundCloud's required `track_authorization` token + `client_id` to transcoding endpoints with multi-candidate fallback and automatic fresh `/tracks/<id>` retry, filters out iOS-incompatible OGG/Opus and DRM-encrypted (`ctr-encrypted-hls` / `skd://`) streams that cause `NSURLErrorDomain -1002`, and caps SoundCloud queue preloads to 4 minutes.
  - Supports both progressive SoundCloud MP3/M4A downloads AND **native pure-Swift HLS segment assembly** (`HLSPlaylistParser` + `DownloadManager.downloadHLSSegments`, including ADTS AAC detection) so HLS-only SoundCloud tracks download cleanly into standalone offline `.mp3` / `.m4a` / `.aac` files with live progress and zero external tools.
- **Spotify-Style "Liked Songs" Playlist (`YouTubeSyncService`, `LikedSongsView`, `LibraryView`, `TrackDetailsMenu`):**
  - Tapping **Like (♥)** in Now Playing, any track's `...` menu, CarPlay, or Apple Watch immediately adds the full track (YouTube, SoundCloud, or Local) to a persistent **Liked Songs** playlist pinned at the top of **Library**, complete with search/filter, Play, Shuffle, Download All, and swipe-to-unlike.
- **Streaming Quality Controls with Auto Adaptive Default (`StreamingQualityMode`, `AdaptiveStreamingPolicy`, `NetworkQualityMonitor`, `AudioPreferencesStore`, `AVPlayerService`, `SettingsView`):**
  - Defaults to **Auto** streaming powered by `NWPathMonitor` + real-time `AVPlayerItemAccessLog` throughput feedback (automatically adapting for Wi-Fi, Cellular, fast 5G, and iOS Low Data Mode), while letting users explicitly switch to **Low**, **Medium**, or **High** in Settings at any time.
- **AltStore Classic / SideStore + Custom Source (`altstore-source.json`, `.github/workflows/build-ipa.yml`, `scripts/build_unsigned_ipa.sh`, `scripts/update_altstore_source.py`, `ALTSTORE_SIDESTORE_SETUP.md`):**
  - Added a complete AltStore Source 2.0 manifest, automated GitHub Actions unsigned `.ipa` release workflow, local `.ipa` build script, and step-by-step setup guide while keeping direct Xcode deployment 100% intact.
- **Streamlined & Removed:**
  - Removed Song Recognition (ShazamKit), Listen Together, Last.fm & ListenBrainz Scrobbling, the Liquid Glass toggle button, and the Pure Black dark mode toggle button (along with unused `Info.plist` microphone/local-network permissions).

### Phase 7 — `7-feature/soundcloud-artist-pagination-performance`
- **Expanded SoundCloud Artist Discovery (`SoundCloudService`, `ArtistDetailView`, `SearchViewModel`, `MainTabView`):**
  - Fetches SoundCloud artist metadata, `/toptracks` (limit 50), `/tracks` (limit 50 + up to 3 `next_href` pagination pages targeting **60 playable full-length tracks**), `/albums`, and `/relatedartists` concurrently via `async let`.
  - Hydrates SoundCloud artist albums/playlists (`sc_pl_<id>`) in batches via `/tracks?ids=...` so tapping albums/sets on SoundCloud artist pages opens and plays every track.
  - Removed the 15-song display cap in `ArtistDetailView`, switched the track list to `LazyVStack`, added a header **Shuffle** button, and added 1-page `next_href` fallback pagination to SoundCloud track search (`limit: 40`).
- **App-Wide Performance & Efficiency Optimizations:**
  - **Native `ArtworkImageCache` (`MusicArtwork.swift`, `LiquidGlassSupport.swift`, `AVPlayerService.swift`):** Replaced uncached `AsyncImage` + main-thread `UIImage(contentsOfFile:)` + per-row `GeometryReader` with a 48 MB `NSCache` + 64 MB disk `URLCache`, off-main-thread `ImageIO` downsampling (`CGImageSourceCreateThumbnailAtIndex`), in-flight request coalescing, and cached Now Playing tint palettes.
  - **O(1) Download Lookups & Throttled Progress (`DownloadManager.swift`, `MainTabView.swift`):** Replaced per-row O(N) array scans and main-thread `FileManager.fileExists` syscalls with in-memory `tracksByID` / `artworkURLByID` indexes, throttled download progress updates to `>= 2%` increments, and removed `@ObservedObject` download subscriptions from the root `MainTabView`.
  - **Memoized Search Ranking & Precompiled Regex (`SearchViewModel.swift`, `SearchView.swift`):** Cached ranked results so SwiftUI body updates no longer re-run regex folding/sorting on every frame.
  - **Coalesced SoundCloud `client_id` & Short-TTL Caches (`SoundCloudService.swift`):** Deduplicated concurrent cold-start `client_id` discovery via `clientIDTask` and cached search & artist profiles in memory.
  - **Fast-Path `ArtistName`, Parallel `VideoArtistResolver`, Single-Pass `HomeView` Shelves, Zero-Redraw Position Saves & Background I/O (`MusicVideoRow.swift`, `VideoArtistResolver.swift`, `HomeView.swift`, `PlaybackQueueStore.swift`, `LibraryStore.swift`, `FollowedArtistsStore.swift`, `NativeLyricsService.swift`, `ListeningHistoryStore.swift`):** Eliminated unnecessary `ObservableObject` row subscriptions and 5-second `@Published savedQueues` redraw storms during playback, indexed playlist cover URLs and followed artist IDs in memory (O(1)), batched oEmbed lookups (6 concurrent), computed Home shelves once per render, and moved lyrics cache and 2,000-event play-log writes off the main thread.
- **Delete Cache Button (`SettingsView`, `ArtworkImageCache`, `ArtworkColorExtractor`, `NativeLyricsService`, `SoundCloudService`, `VideoArtistResolver`):** Added a **Storage & cache** section in Account Settings displaying live cache size and a **Delete cache** button that clears artwork memory/disk caches, HTTP `URLCache`, Now Playing tint cache, cached online lyrics, SoundCloud API caches, oEmbed metadata cache, and temporary scratch files without touching playlists, Liked Songs, followed artists, custom lyrics, or offline downloads.
- **Playlist Renaming (`LibraryStore`, `LibraryView`, `UserPlaylistView`):** Rename any playlist from the Library context menu or the playlist header while automatically syncing updates to Siri App Shortcuts, CarPlay, and Apple Watch.
- **Siri Voice Fix (`Info.plist`, `PlaylistIntents`, `MusoPlaybackHub`, `SystemIntegrationsView`):** Removed the unentitled legacy `INPlayMediaIntent` `Info.plist` declaration that caused iOS to fail with *"Muso hasn't added support for that yet with Siri"*, conformed `LibraryPlaylistQuery` to `EnumerableEntityQuery`, added cold-launch action queuing in `MusoPlaybackHub` with spoken Siri dialogs, and added `SiriTipView` in Settings.
- **Full Device-to-Device Export & Import (`PlaylistTransferService`, `LibraryTransferView`, `FollowedArtistsStore`, `YouTubeSyncService`, `ListeningHistoryStore`):** Upgraded `MusoLibraryBackup` to v2 (backwards-compatible with v1) so a single `.json` file transfers all playlists, songs, Liked Songs, followed artists, recently played tracks, play history, blocked items, custom lyrics, and audio/EQ settings between devices via AirDrop or Files.
- **YouTube & SoundCloud Share Links (`SoundCloudPermalinkStore`, `TrackDetailsMenu`, `NowPlayingView`, `PlayerCustomizationStore`):** Added native **Share link** buttons in every song's `...` menu and the Now Playing action bar, sharing `https://youtu.be/<id>` for YouTube tracks and canonical `https://soundcloud.com/...` permalinks for SoundCloud tracks.
- **Full SoundCloud Link Search (`SoundCloudInput`, `SoundCloudService`, `SearchViewModel`):** Pasting any SoundCloud link (track URL, `on.soundcloud.com` short link, multi-line SoundCloud app share text, `/sets/...` album/playlist, or `soundcloud.com/<artist>` profile) into Search automatically expands short links and displays the resolved track, collection, or artist.
- **Higher-Resolution Album Covers (`ArtworkURLUpgrader`, `ArtworkImageCache`, `DownloadManager`, `AVPlayerService`, `NowPlayingView`, `HomeView`):** Automatically upgrades YouTube Music (`lh3.googleusercontent.com` / `yt3.ggpht.com`) thumbnails to `1080×1080`, SoundCloud thumbnails to `500×500`, and YouTube `i.ytimg.com` covers to `maxresdefault.jpg` (`1280×720`) with automatic `sddefault` → `hqdefault` fallback across Now Playing (`1080px`), Lock Screen/CarPlay (`1080px`), Home/Playlists/Albums/Artists, and offline downloaded cover caches.
- **Playlist & Album Shuffle Buttons + Persistent Shuffle Preference (`PlaybackQueueStore`, `AVPlayerService`, `UserPlaylistView`, `LikedSongsView`, `MusicCollectionView`, `ArtistDetailView`):** Added dedicated **Shuffle** buttons beside **Play** in custom playlists, albums/online playlists, Liked Songs, and artist pages. Turning shuffle on or off is persisted across new playlists, albums, song queues, queue clears, and app relaunches while preserving original order for unshuffling.
- **Automatic Downloads for Playlists & Liked Songs (`LibraryStore`, `UserPlaylistView`, `LikedSongsView`, `SettingsView`, `PlaylistTransferService`):** Added an **Auto-Download Songs** toggle inside every custom playlist (and **Auto-Download Liked Songs** directly inside Liked Songs) that downloads existing tracks immediately and automatically downloads any new song added or liked, with per-playlist `autoDownload` preserved in full device backup/restore.
- **Stats & Recap–Driven Home Recommendations (`ListeningHistoryStore`, `YouTubeDiscoveryService`, `HomeViewModel`, `HomeView`, `MainTabView`):** Seeds Home **Top picks**, **Discover something new**, and **Stations** directly from your most-played Listening Stats & Recap songs and artists (supporting both YouTube Music radio and SoundCloud related tracks, whether signed in or browsing as a guest), adds an **On repeat** Recap shelf with play counts, populates **Recently played** from your play log even without sign-in, and auto-refreshes Home as your listening history grows.
- **Runtime Reliability Cleanups (`AudioSessionManager`, `WatchConnectivityManager`, `SDKMusicProvider`):** Removed the invalid `.allowAirPlay` option from `.playback` audio sessions (fixing `OSStatus -50`), moved `AVAudioSession` activation/deactivation onto a serial background queue to avoid main-thread stalls, guarded `WCSession.updateApplicationContext` when no Watch app is installed, and switched guest trending discovery from `charts.youtube.com` (`403`/`400`) to public YouTube Music InnerTube charts/explore.

---

## Architecture & Dependencies

### Swift Packages (3 Existing — Zero New Third-Party Dependencies Added)
- [YouTubeSDK](https://github.com/atpugvaraa/YouTubeSDK) (`fa9bd98bafe98cd8d0918d22382001d10cdbe375`) — YouTube Music catalog search, suggestions, charts, collections, artist pages, and radio.
- [GoogleSignIn-iOS](https://github.com/google/GoogleSignIn-iOS) (`9.2.0`) — optional OAuth sign-in & token refresh.
- [YouTubeKit](https://github.com/alexeichhorn/YouTubeKit) (`e5b7d0396ce12bf3444f0d209e8436c83373b7af`) — playback metadata & HLS/fallback stream resolver.

### Native Apple Frameworks Used
`SwiftUI`, `UIKit`, `AVFoundation`, `AVKit`, `MediaPlayer`, `MediaToolbox`, `CoreMedia`, `CoreAudioTypes`, `CoreMotion`, `Network`, `PhotosUI`, `UniformTypeIdentifiers`, `AppIntents`, `Intents`, `WatchConnectivity`, `CarPlay`.

### On-Device Storage Locations
| Data | Location | Backup Policy |
| --- | --- | --- |
| Offline downloads (YouTube & SoundCloud audio + artwork) | `Application Support/Muso/Downloads/` | Excluded from iCloud backup |
| Imported local audio files & extracted artwork | `Application Support/Muso/LocalAudio/` | Excluded from iCloud backup |
| Custom playlist covers | `Application Support/Muso/PlaylistCovers/` | Excluded from iCloud backup |
| Timestamped listening play log (up to 2,000 events) | `Application Support/Muso/PlayLog-<account>.json` | Excluded from iCloud backup |
| Cached online lyrics (up to 200 tracks) | `Application Support/Muso/Lyrics-v1.json` | Local cache |
| User-edited custom lyrics | `Application Support/Muso/CustomLyrics-v1.json` | Excluded from iCloud backup |
| WidgetKit Now Playing snapshot | `Application Support/Muso/NowPlayingSnapshot.json` (+ App Group if enabled) | Ephemeral |
| Liked Songs, followed artists, queues, resume points, EQ, preferences, playlists, blocked items | `UserDefaults` (`muso.*`, account-scoped where applicable) | Standard app prefs |

---

## Installation: Xcode, AltStore Classic & SideStore

See **[ALTSTORE_SIDESTORE_SETUP.md](ALTSTORE_SIDESTORE_SETUP.md)** for full step-by-step instructions covering:
1. **Direct Xcode Deployment:** Open `MusoStarter.xcodeproj` → select your Apple Developer **Team** in **Signing & Capabilities** → press **⌘R**.
2. **AltStore Classic + Custom Source:** Add `https://raw.githubusercontent.com/EthanHom/Muso/main/altstore-source.json` under **Browse → Sources → `+`** in AltStore.
3. **SideStore + Custom Source (PC-Free Refresh):** Add the same source URL under **Sources → `+`** in SideStore.
4. **Publishing New Builds:** Push a version tag (`git tag v1.0.0 && git push origin v1.0.0`), run the GitHub Actions workflow, or build locally with `sh scripts/build_unsigned_ipa.sh`.

### Optional Capabilities & Setup
- **Optional Google Sign-In & YouTube Sync:** Follow [GOOGLE_SETUP.md](GOOGLE_SETUP.md) to configure `Config/Google.local.xcconfig`.
- **Siri Voice Control:** App Shortcuts (`"Hey Siri, play playlist [name] in Muso"`) work immediately with **zero special entitlements**. Optionally add the **Siri** capability in Xcode for legacy SiriKit media requests.
- **Apple CarPlay Audio:** Enable Apple's `com.apple.developer.carplay-audio` entitlement in your Apple Developer provisioning profile to launch [CarPlaySceneDelegate](MusoStarter/Core/CarPlay/CarPlaySceneDelegate.swift) on a CarPlay head unit or Xcode's CarPlay Simulator (`I/O → External Displays → CarPlay`).
- **Optional Apple Watch Companion Target (`WatchApp/`):**
  - Built-in Apple Watch Now Playing works automatically with zero extra setup.
  - To install the dedicated **Muso Watch App**, add a watchOS App target in Xcode and include the 4 files in [`WatchApp/`](WatchApp/).

---

## Running Unit Tests (macOS)

```sh
sh Tests/run.sh
```

Includes automated verification for YouTube search/ranking, collections, artist parsing, OAuth isolation, queue & collection ordering, offline downloads, HLS M3U8 segment parsing, SoundCloud transcoding/artists/client_id extraction, Auto Adaptive Streaming policy, EQ/DSP math, M3U/CSV/JSON library transfer, listening stats, recommendations/blocking, lyrics providers/romanization, and player customization.

## Security Hygiene

```sh
python3 scripts/check_secrets.py
```

All sensitive local configuration files (`Config/Google.local.xcconfig`, `*.p8`, `*.p12`, `*.mobileprovision`) are git-ignored. No API keys, tokens, or secrets are hardcoded anywhere in the repository.
