import Foundation
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var auth: GoogleAuthStore
    @ObservedObject var history: ListeningHistoryStore
    @ObservedObject var appearance: AppearanceStore
    @ObservedObject var downloads: DownloadManager
    @ObservedObject var trackResume: TrackResumeStore
    @ObservedObject var audioPreferences: AudioPreferencesStore = AudioPreferencesStore.shared
    @ObservedObject var audioEffects: AudioEffectsStore = AudioEffectsStore.shared
    @ObservedObject var networkQuality: NetworkQualityMonitor = NetworkQualityMonitor.shared
    @State private var showsSoundEffects = false
    @State private var cacheSizeText = "Calculating…"
    @State private var isClearingCache = false
    @State private var showsClearCacheConfirm = false
    @State private var cacheNotice: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Theme", selection: $appearance.mode) {
                        ForEach(AppAppearance.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Dynamic artwork player background", isOn: $appearance.dynamicPlayerBackground)
                    NavigationLink {
                        PlayerCustomizationSettingsView()
                    } label: {
                        Label("Player Controls & Haptics", systemImage: "hand.tap")
                    }
                }

                Section("Audio & playback") {
                    Button {
                        showsSoundEffects = true
                    } label: {
                        HStack {
                            Label("Equalizer, Loudness & Spatial Audio", systemImage: "slider.vertical.3")
                            Spacer()
                            Text(audioEffectsSummary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("Streaming quality", selection: $audioPreferences.streamingQualityMode) {
                        ForEach(StreamingQualityMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Text(audioPreferences.streamingQualityMode == .auto
                         ? "Adapts automatically to your connection and speed (\(networkQuality.statusSummary))."
                         : audioPreferences.streamingQualityMode.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Picker("Track crossfade", selection: $audioPreferences.crossfadeDuration) {
                        ForEach(CrossfadeDuration.allCases) { duration in
                            Text(duration.title).tag(duration)
                        }
                    }
                    Text("Smoothly fades between songs and skips automatically within consecutive album tracks.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Toggle("Mix with other audio", isOn: $audioPreferences.mixWithOtherAudio)
                    Text("Allows Muso to keep playing alongside other apps such as videos or games.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Toggle("Use account fallback for restricted tracks", isOn: $audioPreferences.authenticatedPlaybackFallback)
                }

                Section("Offline downloads") {
                    Picker("Download quality", selection: $audioPreferences.downloadQuality) {
                        ForEach(AudioQualityPreference.allCases) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }
                    Text(audioPreferences.downloadQuality.detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    Toggle("Download over Wi-Fi only", isOn: $audioPreferences.wifiOnlyDownloads)
                    Toggle("Auto-download liked songs", isOn: Binding(
                        get: { audioPreferences.autoDownloadLikedSongs },
                        set: { enabled in
                            audioPreferences.autoDownloadLikedSongs = enabled
                            if enabled {
                                let downloadable = YouTubeSyncService.shared.likedTracks.filter {
                                    !LocalAudioLibraryStore.shared.isLocalTrackID($0.id)
                                }
                                if !downloadable.isEmpty {
                                    downloads.downloadAll(downloadable)
                                }
                            }
                        }
                    ))
                    LabeledContent("Downloaded songs", value: "\(downloads.tracks.count)")
                    LabeledContent("Storage used", value: downloads.formattedStorageSize)
                    Text("Downloaded audio files are stored locally on this device and excluded from iCloud backup.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !downloads.tracks.isEmpty || !downloads.activeDownloads.isEmpty {
                        Button("Delete all downloads", role: .destructive) {
                            downloads.deleteAllDownloads()
                        }
                    }
                }

                Section("Storage & cache") {
                    LabeledContent("Cache size", value: cacheSizeText)
                    Button("Delete cache", role: .destructive) {
                        showsClearCacheConfirm = true
                    }
                    .disabled(isClearingCache)
                    if let cacheNotice {
                        Text(cacheNotice)
                            .font(.footnote)
                            .foregroundStyle(HomePalette.coral)
                    }
                    Text("Clears cached artwork, online lyrics cache, temporary files, and network caches. Your playlists, Liked Songs, followed artists, and offline downloads are not affected.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Playback resume") {
                    LabeledContent("Saved long-track positions", value: "\(trackResume.points.count)")
                    Text("Muso remembers your active queue and exact timestamp on relaunch without auto-playing, and saves resume points for tracks 10 minutes or longer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !trackResume.points.isEmpty {
                        Button("Clear saved long-track positions", role: .destructive) {
                            trackResume.clearAll()
                        }
                    }
                }

                Section("Your music, connected") {
                    if auth.isSignedIn {
                        Label(auth.displayName, systemImage: "person.crop.circle.fill")
                        Text(auth.hasWriteScope
                             ? "Two-way YouTube Music sync is active for liked songs and playlists."
                             : "Signed in with read-only access. Grant write access to like songs and upload playlists to YouTube.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if !auth.hasWriteScope {
                            Button("Enable YouTube Write Sync") {
                                Task { _ = await auth.requestWriteAccess() }
                            }
                        }
                        Button("Sign out") { auth.signOut() }
                        Button("Disconnect Google and clear listening history", role: .destructive) {
                            history.clear()
                            Task { await auth.disconnect() }
                        }
                    } else {
                        Text("Sign in to connect your liked music, sync likes/playlists, and get personalized picks.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await auth.signIn() }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "person.badge.key.fill")
                                    .foregroundStyle(HomePalette.coral)
                                Text(auth.isBusy ? "Signing in…" : "Sign in with Google")
                                    .font(.headline)
                                Spacer()
                                if auth.isBusy {
                                    ProgressView()
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .disabled(auth.isBusy)
                    }
                    if auth.isBusy && auth.isSignedIn { ProgressView() }
                    if let error = auth.errorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
                }

                Section("Discovery & Integrations") {
                    NavigationLink {
                        SystemIntegrationsView()
                    } label: {
                        Label("Siri, Apple Watch & CarPlay", systemImage: "waveform.circle.fill")
                    }
                    NavigationLink {
                        BlockedContentSettingsView()
                    } label: {
                        Label("Blocked Songs & Artists", systemImage: "hand.raised")
                    }
                }

                Section("Lyrics") {
                    NavigationLink {
                        LyricsSettingsView()
                    } label: {
                        Label("Providers, Priority & Romanization", systemImage: "text.quote")
                    }
                    Text("Supports Lrcmux, LRCLIB, YouTube Captions, KuGou, Genius, custom saved lyrics, and automatic romanization.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                if auth.isSignedIn || !history.playEvents.isEmpty {
                    Section("Listening history") {
                        Text("Recently played and Stats play logs are saved on this device.")
                        Button("Clear listening history & stats", role: .destructive) { history.clear() }
                    }
                }
            }
            .navigationTitle("Account")
            .toolbar { Button("Done") { dismiss() } }
            .sheet(isPresented: $showsSoundEffects) {
                SoundEffectsView(effects: audioEffects, trackLoudnessDB: nil)
            }
            .confirmationDialog(
                "Delete Cache?",
                isPresented: $showsClearCacheConfirm,
                titleVisibility: .visible
            ) {
                Button("Delete Cache", role: .destructive) {
                    Task {
                        isClearingCache = true
                        let freed = await AppCacheManager.clearAllCaches()
                        cacheSizeText = await AppCacheManager.formattedCacheSize()
                        let freedLabel = ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)
                        cacheNotice = freed > 0 ? "Deleted \(freedLabel) of cached data." : "Cache cleared."
                        isClearingCache = false
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears cached artwork, online lyrics cache, temporary files, and network caches. Offline downloads, playlists, and settings are kept.")
            }
        }
        .onAppear { appearance.applyToWindows() }
        .task {
            cacheSizeText = await AppCacheManager.formattedCacheSize()
        }
    }

    private var audioEffectsSummary: String {
        var active: [String] = []
        if audioEffects.eqEnabled { active.append("EQ") }
        if audioEffects.loudnessNormalizationEnabled { active.append("Norm") }
        if audioEffects.volumeBoostDB > 0.1 { active.append("Boost") }
        if audioEffects.spatialAudioEnabled { active.append("Spatial") }
        return active.isEmpty ? "Off" : active.joined(separator: " · ")
    }
}

/// Measures and safely clears Muso's ephemeral caches without touching playlists, likes, followed artists, or offline downloads.
@MainActor
private enum AppCacheManager {
    static func totalCacheBytes() async -> Int64 {
        let artworkURLCacheBytes = ArtworkImageCache.shared.currentDiskUsageBytes
        let sharedURLCacheBytes = Int64(URLCache.shared.currentDiskUsage)
        let lyricsURL = LyricsDiskCache.defaultURL

        let diskExtras = await Task.detached(priority: .utility) { () -> Int64 in
            let fm = FileManager.default
            var total: Int64 = 0
            if let lyricsURL,
               let attrs = try? fm.attributesOfItem(atPath: lyricsURL.path),
               let size = (attrs[.size] as? NSNumber)?.int64Value {
                total += size
            }
            let tmpDir = fm.temporaryDirectory
            if let items = try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
                for item in items where Self.isMusoTempFile(item) {
                    if let size = try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        total += Int64(size)
                    }
                }
            }
            return total
        }.value

        return artworkURLCacheBytes + sharedURLCacheBytes + diskExtras
    }

    static func formattedCacheSize() async -> String {
        let bytes = await totalCacheBytes()
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func clearAllCaches() async -> Int64 {
        let before = await totalCacheBytes()
        ArtworkImageCache.shared.clearAllCaches()
        URLCache.shared.removeAllCachedResponses()
        ArtworkColorExtractor.clearCache()
        NativeLyricsService.shared.clearCache()
        VideoArtistResolver.shared.clearCache()
        await SoundCloudService.shared.clearCaches()

        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let tmpDir = fm.temporaryDirectory
            if let items = try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for item in items where Self.isMusoTempFile(item) {
                    try? fm.removeItem(at: item)
                }
            }
        }.value

        return before
    }

    nonisolated private static func isMusoTempFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        return name == "Muso-Library-Backup.json"
            || name.hasPrefix("muso-hls-")
            || ext == "m3u8"
            || ext == "csv"
    }
}
