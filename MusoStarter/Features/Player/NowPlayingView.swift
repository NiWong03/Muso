import Foundation
import SwiftUI

struct NowPlayingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showsLyrics = false
    @State private var showsSleepTimer = false
    @State private var showsSpeedSheet = false
    @State private var showsEffects = false
    @State private var showsQueues = false
    @State private var showsSaveQueueAlert = false
    @State private var saveQueueName = ""
    @State private var saveQueueNotice: String?
    @State private var queueEditMode: EditMode = .inactive
    @State private var isBulkSelecting = false
    @State private var selectedQueueIDs: Set<UUID> = []

    @ObservedObject var library: LibraryStore
    @ObservedObject var player: AVPlayerService
    @ObservedObject var downloads: DownloadManager
    @ObservedObject var appearance: AppearanceStore
    @ObservedObject var auth: GoogleAuthStore
    @ObservedObject private var syncService: YouTubeSyncService = YouTubeSyncService.shared
    @ObservedObject private var customization: PlayerCustomizationStore = PlayerCustomizationStore.shared
    @ObservedObject private var sleepTimer: SleepTimerController
    @ObservedObject private var preferences: AudioPreferencesStore
    @ObservedObject private var effects: AudioEffectsStore

    init(
        player: AVPlayerService,
        library: LibraryStore,
        downloads: DownloadManager,
        appearance: AppearanceStore,
        auth: GoogleAuthStore
    ) {
        self.library = library
        self.player = player
        self.downloads = downloads
        self.appearance = appearance
        self.auth = auth
        self.sleepTimer = player.sleepTimer
        self.preferences = player.preferences
        self.effects = player.effectsStore
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let isSplitLayout = geo.size.width > geo.size.height && geo.size.width >= 640

                ZStack(alignment: .bottom) {
                    DynamicArtworkBackground(
                        url: player.queueStore.current?.video.thumbnailURL,
                        localURL: player.queueStore.current.flatMap {
                            downloads.localArtworkURL(for: $0.video.id) ?? LocalAudioLibraryStore.shared.artworkURL(for: $0.video.id)
                        },
                        pureBlack: appearance.pureBlackDarkMode,
                        enabled: appearance.dynamicPlayerBackground
                    )

                    if let entry = player.queueStore.current {
                        if isSplitLayout {
                            HStack(spacing: 0) {
                                ScrollView {
                                    playerDeck(for: entry, maxArtwork: min(260, geo.size.height * 0.42))
                                        .padding(20)
                                }
                                .frame(width: geo.size.width * 0.48)

                                Divider()

                                List {
                                    queue
                                }
                                .environment(\.editMode, $queueEditMode)
                                .listStyle(.plain)
                                .scrollContentBackground(.hidden)
                                .frame(maxWidth: .infinity)
                            }
                        } else {
                            List {
                                playerDeck(for: entry, maxArtwork: 340)
                                    .frame(maxWidth: 560)
                                    .frame(maxWidth: .infinity)
                                    .padding(20)
                                    .listRowInsets(EdgeInsets())
                                    .listRowSeparator(.hidden)
                                    .listRowBackground(Color.clear)

                                queue
                            }
                            .environment(\.editMode, $queueEditMode)
                            .listStyle(.plain)
                            .scrollContentBackground(.hidden)
                        }
                    } else {
                        ContentUnavailableView("Nothing queued", systemImage: "music.note.list", description: Text("Play a mix from Home or choose a song in Search."))
                    }

                    if let removed = player.queueStore.lastRemoved {
                        HStack(spacing: 12) {
                            Text("Removed \"\(removed.entry.video.title)\"")
                                .font(.subheadline)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Button("Undo") {
                                withAnimation { _ = player.queueStore.undoLastRemove() }
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(HomePalette.coral)
                            Button {
                                withAnimation { player.queueStore.dismissUndo() }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss undo")
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .musoGlass(
                            enabled: appearance.liquidGlassEnabled,
                            in: Capsule(),
                            interactive: true,
                            fallback: Color(.secondarySystemBackground)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .navigationTitle("Now Playing")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showsLyrics) {
                if let entry = player.queueStore.current {
                    LyricsView(video: entry.video, timeline: player.timeline, pureBlackDarkMode: appearance.pureBlackDarkMode)
                        .id(entry.video.id)
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                } else {
                    ContentUnavailableView("Nothing playing", systemImage: "music.note")
                }
            }
            .sheet(isPresented: $showsSleepTimer) {
                SleepTimerSheet(sleepTimer: sleepTimer)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showsSpeedSheet) {
                PlaybackSpeedSheet(preferences: preferences, activeAudioInfo: player.activeAudioInfo)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showsEffects) {
                SoundEffectsView(effects: effects, trackLoudnessDB: player.activeAudioInfo?.loudnessDb)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showsQueues) {
                MultiQueueSheet(player: player, library: library)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .alert("Save Queue as Playlist", isPresented: $showsSaveQueueAlert) {
                TextField("Playlist name", text: $saveQueueName)
                Button("Save") { saveQueueAsPlaylist() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Creates a library playlist with all \(player.queueStore.entries.count) songs in this queue.")
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "chevron.down") }
                        .accessibilityLabel("Minimize player")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showsQueues = true } label: { Image(systemName: "rectangle.stack") }
                        .accessibilityLabel("Manage queues")
                }
            }
        }
    }

    @ViewBuilder
    private func playerDeck(for entry: QueueEntry, maxArtwork: CGFloat) -> some View {
        VStack(spacing: 18) {
            MusicArtwork(
                url: entry.video.thumbnailURL,
                localURL: downloads.localArtworkURL(for: entry.video.id)
                    ?? LocalAudioLibraryStore.shared.artworkURL(for: entry.video.id),
                maxPixelSize: 1080
            )
            .frame(maxWidth: maxArtwork, maxHeight: maxArtwork)
            .frame(maxWidth: .infinity)
            .shadow(color: .black.opacity(0.22), radius: 18, y: 10)

            VStack(alignment: .leading, spacing: 6) {
                Text(entry.video.title).font(.title2.bold()).lineLimit(3)
                HStack(spacing: 8) {
                    ArtistName(video: entry.video).lineLimit(2).foregroundStyle(.secondary)
                    if player.isPlayingOffline || downloads.isDownloaded(entry.video.id) {
                        Label("Offline", systemImage: "arrow.down.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(HomePalette.coral)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(HomePalette.coral.opacity(0.14), in: Capsule())
                    }
                }
                HStack(spacing: 8) {
                    if let audioSummary = player.activeAudioInfo?.formattedSummary, !audioSummary.isEmpty {
                        Text(audioSummary)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                    if let sleepLabel = sleepTimer.statusLabel {
                        Button { showsSleepTimer = true } label: {
                            Label(sleepLabel, systemImage: "moon.zzz.fill")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(HomePalette.coral)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(HomePalette.coral.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)

            if player.isRecoveringStream {
                ProgressView("Reconnecting stream…")
                    .font(.footnote)
            } else if player.isPreparing {
                ProgressView("Preparing audio…")
            }
            if let error = player.errorMessage {
                Text(error).font(.footnote).foregroundStyle(.red)
                Button("Retry playback") { player.playEntry(entry.id) }
            }
            if case .failed(let downloadError) = downloads.state(for: entry.video.id) {
                Text(downloadError).font(.footnote).foregroundStyle(.red)
            }
            if let saveQueueNotice {
                Text(saveQueueNotice).font(.footnote).foregroundStyle(HomePalette.coral)
            }

            PlaybackScrubberView(
                timeline: player.timeline,
                isPreparing: player.isPreparing,
                onSeek: { player.seek(to: $0) }
            )

            // Transport controls: Shuffle, Previous, Play/Pause, Next, Repeat
            MusoGlassGroup(enabled: appearance.liquidGlassEnabled, spacing: 14) {
                HStack(spacing: 18) {
                    Button { MusoHaptics.trigger(); player.toggleShuffle() } label: {
                        Image(systemName: "shuffle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(player.queueStore.isShuffled ? HomePalette.coral : .secondary)
                            .frame(width: 40, height: 40)
                            .musoGlass(
                                enabled: appearance.liquidGlassEnabled,
                                in: Circle(),
                                tint: player.queueStore.isShuffled ? HomePalette.coral.opacity(0.25) : nil,
                                interactive: true,
                                fallback: player.queueStore.isShuffled ? HomePalette.coral.opacity(0.14) : Color(.tertiarySystemFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.queueStore.isShuffled ? "Shuffle on" : "Shuffle off")

                    Button { MusoHaptics.trigger(); player.previous() } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.title3)
                            .frame(width: 48, height: 48)
                            .musoGlass(
                                enabled: appearance.liquidGlassEnabled,
                                in: Circle(),
                                interactive: true,
                                fallback: Color(.tertiarySystemFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous track")

                    Button {
                        MusoHaptics.trigger()
                        if player.isPlaying { player.pause() } else { player.play() }
                    } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .frame(width: 68, height: 68)
                            .foregroundStyle(.white)
                            .musoGlass(
                                enabled: appearance.liquidGlassEnabled,
                                in: Circle(),
                                tint: HomePalette.coral,
                                interactive: true,
                                fallback: HomePalette.coral
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                    Button { MusoHaptics.trigger(); player.next() } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.title3)
                            .frame(width: 48, height: 48)
                            .musoGlass(
                                enabled: appearance.liquidGlassEnabled,
                                in: Circle(),
                                interactive: true,
                                fallback: Color(.tertiarySystemFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!player.queueStore.hasNextEffective && (!player.queueStore.autoplay || player.isPreparing))
                    .accessibilityLabel("Next track")

                    Button { MusoHaptics.trigger(); player.cycleRepeatMode() } label: {
                        Image(systemName: player.queueStore.repeatMode.symbolName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(player.queueStore.repeatMode == .off ? .secondary : HomePalette.coral)
                            .frame(width: 40, height: 40)
                            .musoGlass(
                                enabled: appearance.liquidGlassEnabled,
                                in: Circle(),
                                tint: player.queueStore.repeatMode != .off ? HomePalette.coral.opacity(0.25) : nil,
                                interactive: true,
                                fallback: player.queueStore.repeatMode != .off ? HomePalette.coral.opacity(0.14) : Color(.tertiarySystemFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(player.queueStore.repeatMode.label)
                }
            }

            // Customizable action controls bar
            ScrollView(.horizontal, showsIndicators: false) {
                MusoGlassGroup(enabled: appearance.liquidGlassEnabled, spacing: 10) {
                    HStack(spacing: 10) {
                        ForEach(customization.visibleOrderedActions) { action in
                            actionControl(action, for: entry)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func actionControl(_ action: PlayerActionItem, for entry: QueueEntry) -> some View {
        switch action {
        case .like:
            Button {
                MusoHaptics.trigger()
                let wasLiked = syncService.isLiked(entry.video.id)
                ContentFilterAndRecsStore.shared.recordLike(entry.video, liked: !wasLiked)
                Task { await syncService.toggleLike(video: entry.video, auth: auth) }
            } label: {
                let liked = syncService.isLiked(entry.video.id)
                Label(liked ? "Liked" : "Like", systemImage: liked ? "heart.fill" : "heart")
                    .font(.subheadline)
                    .foregroundStyle(liked ? HomePalette.coral : .primary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .musoGlass(
                enabled: appearance.liquidGlassEnabled,
                in: Capsule(),
                tint: syncService.isLiked(entry.video.id) ? HomePalette.coral.opacity(0.22) : nil,
                interactive: true,
                fallback: Color(.tertiarySystemFill)
            )
            .accessibilityLabel(syncService.isLiked(entry.video.id) ? "Unlike track" : "Like track")

        case .playlist:
            AddToPlaylistMenu(library: library, track: entry.video, showsTitle: true)
                .musoGlass(
                    enabled: appearance.liquidGlassEnabled,
                    in: Capsule(),
                    interactive: true,
                    fallback: Color(.tertiarySystemFill)
                )

        case .download:
            if !LocalAudioLibraryStore.shared.isLocalTrackID(entry.video.id) {
                DownloadActionButton(video: entry.video, downloads: downloads, showsTitle: true)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .musoGlass(
                        enabled: appearance.liquidGlassEnabled,
                        in: Capsule(),
                        interactive: true,
                        fallback: Color(.tertiarySystemFill)
                    )
            }

        case .share:
            if !LocalAudioLibraryStore.shared.isLocalTrackID(entry.video.id) {
                if let directURL = SoundCloudInput.cachedShareURL(forTrackID: entry.video.id) {
                    ShareLink(item: directURL) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .musoGlass(
                        enabled: appearance.liquidGlassEnabled,
                        in: Capsule(),
                        interactive: true,
                        fallback: Color(.tertiarySystemFill)
                    )
                    .accessibilityLabel("Share song link")
                } else {
                    Button {
                        MusoHaptics.trigger()
                        TrackSharePresenter.share(entry.video)
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .musoGlass(
                        enabled: appearance.liquidGlassEnabled,
                        in: Capsule(),
                        interactive: true,
                        fallback: Color(.tertiarySystemFill)
                    )
                    .accessibilityLabel("Share song link")
                }
            }

        case .lyrics:
            Button { MusoHaptics.trigger(); showsLyrics = true } label: {
                Label("Lyrics", systemImage: "text.quote")
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .musoGlass(
                enabled: appearance.liquidGlassEnabled,
                in: Capsule(),
                interactive: true,
                fallback: Color(.tertiarySystemFill)
            )

        case .equalizer:
            Button { MusoHaptics.trigger(); showsEffects = true } label: {
                Label("EQ", systemImage: "slider.vertical.3")
                    .font(.subheadline)
                    .foregroundStyle(isAnyAudioEffectActive ? HomePalette.coral : .primary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .musoGlass(
                enabled: appearance.liquidGlassEnabled,
                in: Capsule(),
                interactive: true,
                fallback: Color(.tertiarySystemFill)
            )

        case .speed:
            Button { MusoHaptics.trigger(); showsSpeedSheet = true } label: {
                Label(String(format: "%.2gx", preferences.playbackRate), systemImage: "gauge.with.needle")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(abs(preferences.playbackRate - 1.0) > 0.005 || preferences.varispeedEnabled ? HomePalette.coral : .primary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .musoGlass(
                enabled: appearance.liquidGlassEnabled,
                in: Capsule(),
                interactive: true,
                fallback: Color(.tertiarySystemFill)
            )

        case .sleepTimer:
            Button { MusoHaptics.trigger(); showsSleepTimer = true } label: {
                Label(sleepTimer.statusLabel ?? "Sleep", systemImage: sleepTimer.isActive ? "moon.zzz.fill" : "moon")
                    .font(.subheadline)
                    .foregroundStyle(sleepTimer.isActive ? HomePalette.coral : .primary)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .musoGlass(
                enabled: appearance.liquidGlassEnabled,
                in: Capsule(),
                interactive: true,
                fallback: Color(.tertiarySystemFill)
            )

        case .queues:
            Button { MusoHaptics.trigger(); showsQueues = true } label: {
                Label(player.queueStore.activeQueueName, systemImage: "rectangle.stack")
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .musoGlass(
                enabled: appearance.liquidGlassEnabled,
                in: Capsule(),
                interactive: true,
                fallback: Color(.tertiarySystemFill)
            )

        case .airPlay:
            AirPlayRoutePickerButton()
                .frame(width: 44, height: 44)
                .musoGlass(
                    enabled: appearance.liquidGlassEnabled,
                    in: Circle(),
                    interactive: true,
                    fallback: Color(.tertiarySystemFill)
                )
                .accessibilityLabel("AirPlay and audio output")
        }
    }

    private var isAnyAudioEffectActive: Bool {
        effects.eqEnabled || effects.loudnessNormalizationEnabled || effects.volumeBoostDB > 0.1 || effects.spatialAudioEnabled
    }

    private var upcomingEntries: [QueueEntry] {
        Array(player.queueStore.entries.dropFirst(player.queueStore.index + 1))
    }

    private var queue: some View {
        Section {
            Toggle("Autoplay", isOn: Binding(get: { player.queueStore.autoplay }, set: { player.queueStore.autoplay = $0 }))
                .listRowBackground(Color.clear)

            if isBulkSelecting {
                HStack {
                    Text("\(selectedQueueIDs.count) selected")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Remove Selected", role: .destructive) {
                        player.queueStore.remove(ids: selectedQueueIDs)
                        selectedQueueIDs.removeAll()
                        isBulkSelecting = false
                    }
                    .disabled(selectedQueueIDs.isEmpty)
                }
                .listRowBackground(Color.clear)
            }

            ForEach(upcomingEntries) { entry in
                HStack(spacing: 10) {
                    if isBulkSelecting {
                        Button {
                            if selectedQueueIDs.contains(entry.id) {
                                selectedQueueIDs.remove(entry.id)
                            } else {
                                selectedQueueIDs.insert(entry.id)
                            }
                        } label: {
                            Image(systemName: selectedQueueIDs.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(selectedQueueIDs.contains(entry.id) ? HomePalette.coral : .secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        if isBulkSelecting {
                            if selectedQueueIDs.contains(entry.id) {
                                selectedQueueIDs.remove(entry.id)
                            } else {
                                selectedQueueIDs.insert(entry.id)
                            }
                        } else {
                            player.playEntry(entry.id)
                        }
                    } label: {
                        MusicVideoRow(
                            video: entry.video,
                            localArtworkURL: downloads.localArtworkURL(for: entry.video.id),
                            isDownloaded: downloads.isDownloaded(entry.video.id)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(queueEditMode.isEditing)

                    Spacer(minLength: 0)
                    if !queueEditMode.isEditing && !isBulkSelecting {
                        QueueOptionsButton(entry: entry, queue: player.queueStore, library: library)
                    }
                }
                .listRowBackground(Color.clear)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    if !isBulkSelecting {
                        Button("Remove", role: .destructive) {
                            withAnimation { player.queueStore.remove(entry.id) }
                        }
                    }
                }
            }
            .onMove { offsets, destination in
                player.queueStore.moveUpcoming(from: offsets, to: destination)
            }

            if !player.queueStore.hasNext {
                Text(player.queueStore.autoplay ? "More songs will be added after this track." : "This is the last track.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }
        } header: {
            HStack(spacing: 12) {
                Text("Up next").font(.title2.bold())
                Spacer()
                Button {
                    saveQueueName = player.queueStore.activeQueueName
                    showsSaveQueueAlert = true
                } label: {
                    Image(systemName: "text.badge.plus")
                        .font(.subheadline.weight(.semibold))
                }
                .disabled(player.queueStore.entries.isEmpty)
                .accessibilityLabel("Save queue as playlist")

                if !upcomingEntries.isEmpty {
                    Button(isBulkSelecting ? "Cancel" : "Select") {
                        withAnimation {
                            if isBulkSelecting {
                                isBulkSelecting = false
                                selectedQueueIDs.removeAll()
                            } else {
                                queueEditMode = .inactive
                                isBulkSelecting = true
                            }
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                }

                Button(queueEditMode.isEditing ? "Done" : "Reorder") {
                    withAnimation {
                        isBulkSelecting = false
                        selectedQueueIDs.removeAll()
                        queueEditMode = queueEditMode.isEditing ? .inactive : .active
                    }
                }
                .font(.subheadline.weight(.semibold))
                .disabled(!queueEditMode.isEditing && upcomingEntries.count < 2)
                .accessibilityLabel(queueEditMode.isEditing ? "Finish reordering queue" : "Reorder queue")
            }.textCase(nil)
        } footer: {
            Text("Swipe left to remove with Undo, tap Select for bulk removal, or tap Reorder to drag tracks.")
        }
    }

    private func saveQueueAsPlaylist() {
        let base = saveQueueName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return }
        var name = base
        var suffix = 2
        var created = library.createPlaylist(name)
        while created == nil && suffix < 50 {
            name = "\(base) \(suffix)"
            created = library.createPlaylist(name)
            suffix += 1
        }
        guard let playlist = created else { return }
        library.setTracks(player.queueStore.entries.map(\.video), for: playlist.id)
        saveQueueNotice = "Saved \(player.queueStore.entries.count) songs to \"\(playlist.name)\"."
    }
}

/// Isolated playback timeline scrubber so timer updates and drag gestures never re-render NowPlayingView's artwork, glass controls, or queue list.
private struct PlaybackScrubberView: View {
    @ObservedObject var timeline: PlaybackTimeline
    let isPreparing: Bool
    let onSeek: (Double) -> Void

    @State private var isDragging = false
    @State private var dragValue: Double = 0
    @State private var pendingCommitValue: Double?

    private var safeDuration: Double {
        max(1, timeline.duration)
    }

    private var displayedTime: Double {
        if isDragging {
            return min(max(0, dragValue), safeDuration)
        }
        if let pending = pendingCommitValue {
            if abs(timeline.elapsedTime - pending) < 1.2 {
                return min(max(0, timeline.elapsedTime), safeDuration)
            }
            return min(max(0, pending), safeDuration)
        }
        return min(max(0, timeline.elapsedTime), safeDuration)
    }

    var body: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { newValue in
                        dragValue = newValue
                        if !isDragging {
                            pendingCommitValue = newValue
                            onSeek(newValue)
                        }
                    }
                ),
                in: 0...safeDuration,
                onEditingChanged: { editing in
                    if editing {
                        isDragging = true
                        dragValue = displayedTime
                    } else {
                        let target = min(max(0, dragValue), safeDuration)
                        isDragging = false
                        pendingCommitValue = target
                        onSeek(target)
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(600))
                            if pendingCommitValue == target {
                                pendingCommitValue = nil
                            }
                        }
                    }
                }
            )
            .disabled(timeline.duration <= 0 || isPreparing)
            .accessibilityLabel("Playback position")

            HStack {
                Text(Self.formatTime(displayedTime))
                Spacer()
                Text(timeline.duration > 0 ? Self.formatTime(timeline.duration) : "--:--")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Attach presentation to the tapped row, so iPhone keeps a compact, anchored menu.
private struct QueueOptionsButton: View {
    let entry: QueueEntry
    @ObservedObject var queue: PlaybackQueueStore
    @ObservedObject var library: LibraryStore
    @State private var isPresented = false
    @State private var choosingPlaylist = false
    @State private var showsCreatePlaylist = false

    var body: some View {
        Button {
            choosingPlaylist = false
            isPresented = true
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color(.tertiarySystemFill), in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Queue actions for \(entry.video.title)")
        .accessibilityHint("Tap for playlist and queue options.")
        .accessibilityAction(named: "Move up") { queue.moveUp(entry.id) }
        .accessibilityAction(named: "Move to end") { queue.moveToEnd(entry.id) }
        .popover(isPresented: $isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
            VStack(spacing: 0) {
                if choosingPlaylist {
                    option("Back", symbol: "chevron.left") { choosingPlaylist = false }
                    Divider()
                    if !library.playlists.isEmpty {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(library.playlists) { playlist in
                                    option(playlist.name, symbol: "music.note.list") {
                                        library.add(entry.video, to: playlist.id)
                                        isPresented = false
                                    }
                                }
                            }
                        }.frame(height: min(CGFloat(library.playlists.count) * 44, 220))
                    }
                    option("New playlist…", symbol: "plus") {
                        isPresented = false
                        showsCreatePlaylist = true
                    }
                } else {
                    option("Add to playlist", symbol: "text.badge.plus") { choosingPlaylist = true }
                    Divider()
                    option("Play next", symbol: "text.line.first.and.arrowtriangle.forward") {
                        isPresented = false
                        if let first = queue.entries.dropFirst(queue.index + 1).first {
                            queue.move(entry.id, to: first.id)
                        }
                    }
                    option("Move to end", symbol: "text.append") {
                        isPresented = false
                        queue.moveToEnd(entry.id)
                    }
                    Divider()
                    option("Remove from queue", symbol: "trash", destructive: true) {
                        isPresented = false
                        queue.remove(entry.id)
                    }
                }
            }
            .padding(6)
            .frame(width: 224)
            .presentationCompactAdaptation(.popover)
        }
        .sheet(isPresented: $showsCreatePlaylist) {
            CreatePlaylistView(library: library) { playlist in
                library.add(entry.video, to: playlist.id)
            }.presentationDetents([.medium])
        }
    }

    private func option(_ title: String, symbol: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(role: destructive ? .destructive : nil, action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18)
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(destructive ? Color.red : Color.primary)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
