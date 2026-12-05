import SwiftUI
import GoogleSignInSwift

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var auth: GoogleAuthStore
    @ObservedObject var history: ListeningHistoryStore
    @ObservedObject var appearance: AppearanceStore
    @ObservedObject var downloads: DownloadManager
    @ObservedObject var trackResume: TrackResumeStore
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
                }
                Section("Offline downloads") {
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
                        Text("YouTube Music supplies your Home recommendations, liked music, and song radio.")
                        Button("Sign out") { auth.signOut() }
                        Button("Disconnect Google and clear listening history", role: .destructive) {
                            history.clear()
                            Task { await auth.disconnect() }
                        }
                    } else {
                        Text("Sign in to connect your liked music and get personalized picks. You can browse trending without an account.")
                        GoogleSignInButton { Task { await auth.signIn() } }.disabled(auth.isBusy)
                    }
                    if auth.isBusy { ProgressView() }
                    if let error = auth.errorMessage { Text(error).font(.footnote).foregroundStyle(.red) }
                }
                Section("Lyrics") {
                    Text("Lyrics are fetched directly from online providers and saved on this device for offline use. Timed lyrics highlight automatically when available.")
                }
                if auth.isSignedIn {
                    Section("Listening history") {
                        Text("Recently played is saved on this device for your Google account. It does not import YouTube watch history.")
                        Button("Clear recently played", role: .destructive) { history.clear() }
                    }
                }
            }
            .navigationTitle("Account")
            .toolbar { Button("Done") { dismiss() } }
        }
        .onAppear { appearance.applyToWindows() }
    }
}
