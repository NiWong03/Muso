import Foundation
import SwiftUI

struct DownloadsView: View {
    @ObservedObject var downloads: DownloadManager
    @ObservedObject var player: AVPlayerService
    @ObservedObject var library: LibraryStore
    @State private var showsDeleteAllConfirmation = false

    var body: some View {
        List {
            if !downloads.activeDownloads.isEmpty {
                Section("Downloading") {
                    ForEach(downloads.activeDownloads) { video in
                        ActiveDownloadRow(video: video, downloads: downloads)
                    }
                }
            }

            Section {
                if downloads.tracks.isEmpty {
                    ContentUnavailableView(
                        "No Downloaded Songs",
                        systemImage: "arrow.down.circle",
                        description: Text("Download songs from Search, Home, Playlists, or Now Playing to listen completely offline.")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(Array(downloads.tracks.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 8) {
                            Button {
                                player.playVideos(downloads.tracks.map(\.video), startAt: index)
                            } label: {
                                MusicVideoRow(
                                    video: item.video,
                                    localArtworkURL: downloads.localArtworkURL(for: item.id),
                                    isDownloaded: true
                                )
                            }
                            .buttonStyle(.plain)

                            Text(ByteCountFormatter.string(fromByteCount: item.fileSizeBytes, countStyle: .file))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)

                            TrackDetailsMenu(video: item.video, player: player, library: library, downloads: downloads)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("Delete", role: .destructive) {
                                downloads.deleteDownload(for: item.id)
                            }
                        }
                    }
                }
            } header: {
                if !downloads.tracks.isEmpty {
                    HStack {
                        Text("\(downloads.tracks.count) songs · \(downloads.formattedStorageSize)")
                        Spacer()
                        Button("Play All") {
                            player.playVideos(downloads.tracks.map(\.video))
                        }
                        Menu {
                            PlaylistQueueActions(player: player, tracks: downloads.tracks.map(\.video))
                        } label: {
                            Image(systemName: "text.append")
                        }
                        .accessibilityLabel("Queue downloaded songs")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !downloads.tracks.isEmpty || !downloads.activeDownloads.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear All", role: .destructive) {
                        showsDeleteAllConfirmation = true
                    }
                }
            }
        }
        .confirmationDialog(
            "Delete all downloaded songs?",
            isPresented: $showsDeleteAllConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete All Downloads (\(downloads.formattedStorageSize))", role: .destructive) {
                downloads.deleteAllDownloads()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes all offline audio files and cached covers from this device.")
        }
    }
}

private struct ActiveDownloadRow: View {
    let video: MusicVideo
    @ObservedObject var downloads: DownloadManager

    var body: some View {
        let state = downloads.state(for: video.id)
        HStack(spacing: 12) {
            MusicArtwork(url: video.thumbnailURL)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 6) {
                Text(video.title).font(.subheadline.weight(.medium)).lineLimit(1)
                switch state {
                case .preparing:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Preparing download…").font(.caption).foregroundStyle(.secondary)
                    }
                case .downloading(let progress):
                    ProgressView(value: progress)
                        .tint(HomePalette.coral)
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                default:
                    EmptyView()
                }
            }
            Spacer(minLength: 8)
            Button {
                downloads.cancelDownload(for: video.id)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel download for \(video.title)")
        }
        .padding(.vertical, 2)
    }
}

/// Interactive download status button for Now Playing and compact track rows.
struct DownloadActionButton: View {
    let video: MusicVideo
    @ObservedObject var downloads: DownloadManager
    var showsTitle = false

    var body: some View {
        let state = downloads.state(for: video.id)
        switch state {
        case .notDownloaded:
            Button {
                downloads.download(video)
            } label: {
                if showsTitle {
                    Label("Download", systemImage: "arrow.down.circle")
                } else {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color(.tertiarySystemFill), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Download \(video.title)")

        case .preparing:
            Button {
                downloads.cancelDownload(for: video.id)
            } label: {
                if showsTitle {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Cancel")
                    }
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel download for \(video.title)")

        case .downloading(let progress):
            Button {
                downloads.cancelDownload(for: video.id)
            } label: {
                if showsTitle {
                    HStack(spacing: 6) {
                        DownloadProgressRing(progress: progress)
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.subheadline.monospacedDigit())
                    }
                } else {
                    DownloadProgressRing(progress: progress)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Downloading \(video.title), \(Int((progress * 100).rounded())) percent. Tap to cancel.")

        case .downloaded:
            Menu {
                Button("Remove Download", systemImage: "trash", role: .destructive) {
                    downloads.deleteDownload(for: video.id)
                }
            } label: {
                if showsTitle {
                    Label("Downloaded", systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(HomePalette.coral)
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(HomePalette.coral)
                        .frame(width: 28, height: 28)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(video.title) is downloaded")

        case .failed(let message):
            Button {
                downloads.download(video)
            } label: {
                if showsTitle {
                    Label("Retry", systemImage: "exclamationmark.arrow.circlepath")
                        .foregroundStyle(.red)
                } else {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(.red)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Download failed: \(message). Tap to retry.")
        }
    }
}

private struct DownloadProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.25), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: CGFloat(min(max(progress, 0.04), 1)))
                .stroke(HomePalette.coral, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: "stop.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(HomePalette.coral)
        }
        .frame(width: 24, height: 24)
    }
}

/// Shared menu items for downloading, cancelling, or removing an offline song.
struct DownloadMenuItems: View {
    let video: MusicVideo
    @ObservedObject var downloads: DownloadManager

    var body: some View {
        switch downloads.state(for: video.id) {
        case .notDownloaded:
            Button("Download for offline", systemImage: "arrow.down.circle") {
                downloads.download(video)
            }
        case .preparing, .downloading:
            Button("Cancel download", systemImage: "xmark.circle", role: .destructive) {
                downloads.cancelDownload(for: video.id)
            }
        case .downloaded:
            Button("Remove download", systemImage: "trash", role: .destructive) {
                downloads.deleteDownload(for: video.id)
            }
        case .failed:
            Button("Retry download", systemImage: "arrow.clockwise.circle") {
                downloads.download(video)
            }
        }
    }
}
