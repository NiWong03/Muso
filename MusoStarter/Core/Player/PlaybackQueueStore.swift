import Foundation
import Combine

enum RepeatMode: String, Codable, CaseIterable, Equatable, Sendable {
    case off
    case all
    case one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    var symbolName: String {
        switch self {
        case .off, .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var label: String {
        switch self {
        case .off: return "Repeat off"
        case .all: return "Repeat queue"
        case .one: return "Repeat song"
        }
    }
}

struct QueueEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let video: MusicVideo
    let localURL: URL?
    let albumID: String?

    init(video: MusicVideo, localURL: URL? = nil, albumID: String? = nil) {
        self.id = UUID()
        self.video = video
        self.localURL = localURL
        self.albumID = albumID
    }
}

struct RemovedQueueEntry: Equatable {
    let entry: QueueEntry
    let position: Int
}

struct SavedQueue: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var entries: [QueueEntry]
    var index: Int
    var autoplay: Bool
    var repeatMode: RepeatMode
    var isShuffled: Bool
    var unshuffledEntries: [QueueEntry]
    var savedPosition: Double
    var savedDuration: Double
    var savedTrackID: String?
    var preservesCollectionOrder: Bool
    var updatedAt: Date
}

@MainActor
final class PlaybackQueueStore: ObservableObject {
    @Published private(set) var entries: [QueueEntry] = []
    @Published private(set) var index = 0
    @Published var autoplay: Bool = true { didSet { save() } }
    @Published var repeatMode: RepeatMode = .off { didSet { save() } }
    @Published private(set) var isShuffled: Bool = false
    @Published private(set) var lastRemoved: RemovedQueueEntry?
    @Published private(set) var savedQueues: [SavedQueue] = []
    @Published private(set) var activeQueueID: UUID = UUID()

    private(set) var savedPosition: Double = 0
    private(set) var savedDuration: Double = 0
    private(set) var savedTrackID: String?
    private var unshuffledEntries: [QueueEntry] = []
    private var preservesCollectionOrder = false
    private var radioHistory: [MusicVideo] = []
    var radioExclusions: [MusicVideo] { radioHistory + entries.map(\.video) }
    private let defaults: UserDefaults
    private var key = "muso.queue.guest"
    private static let shufflePreferenceKey = "muso.playback.shuffleEnabled"

    var current: QueueEntry? { entries.indices.contains(index) ? entries[index] : nil }
    var hasNext: Bool { index + 1 < entries.count }
    var hasNextEffective: Bool {
        hasNext || (repeatMode == .all && entries.count > 1) || repeatMode == .one
    }
    var activeQueueName: String {
        savedQueues.first(where: { $0.id == activeQueueID })?.name ?? "Main Queue"
    }
    var nextEntryIsSameAlbum: Bool {
        guard let currentAlbum = current?.albumID, !currentAlbum.isEmpty,
              entries.indices.contains(index + 1) else { return false }
        return entries[index + 1].albumID == currentAlbum
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restore()
    }

    func switchAccount(_ userID: String?) {
        key = "muso.queue." + (userID ?? "guest")
        lastRemoved = nil
        restore()
    }

    func replace(
        _ entries: [QueueEntry],
        startAt: Int,
        preserveOrder: Bool = false,
        forceShuffle: Bool? = nil,
        pickRandomStartWhenShuffling: Bool = false
    ) {
        preservesCollectionOrder = preserveOrder
        radioHistory = []
        lastRemoved = nil

        if let forceShuffle {
            isShuffled = forceShuffle
            defaults.set(forceShuffle, forKey: Self.shufflePreferenceKey)
        }

        let ordered: [QueueEntry]
        let selected: QueueEntry?
        if pickRandomStartWhenShuffling && isShuffled && !entries.isEmpty {
            let deduped = preserveOrder ? entries : deduplicated(entries, preserving: entries.first)
            ordered = deduped
            selected = deduped.randomElement()
        } else {
            let initialSelected = entries.indices.contains(startAt) ? entries[startAt] : entries.first
            ordered = preserveOrder ? entries : deduplicated(entries, preserving: initialSelected)
            selected = initialSelected
        }

        if isShuffled && ordered.count > 1 {
            unshuffledEntries = ordered
            let anchor = selected ?? ordered.first
            var others = ordered.filter { $0.id != anchor?.id }
            others.shuffle()
            if let anchor {
                self.entries = [anchor] + others
            } else {
                self.entries = others
            }
            index = 0
        } else {
            unshuffledEntries = []
            self.entries = ordered
            index = selected.flatMap { chosen in self.entries.firstIndex(where: { $0.id == chosen.id }) } ?? 0
        }

        resetSavedPositionForCurrentTrack()
        save()
    }

    func replaceCollection(
        _ videos: [MusicVideo],
        startingAt index: Int,
        albumID: String? = nil,
        forceShuffle: Bool? = nil,
        pickRandomStartWhenShuffling: Bool = false
    ) {
        guard videos.indices.contains(index) else { return }
        let slice = (pickRandomStartWhenShuffling && (forceShuffle ?? isShuffled))
            ? videos
            : Array(videos[index...])
        replace(
            slice.map { QueueEntry(video: $0, albumID: albumID) },
            startAt: 0,
            preserveOrder: true,
            forceShuffle: forceShuffle,
            pickRandomStartWhenShuffling: pickRandomStartWhenShuffling
        )
    }

    func append(_ videos: [MusicVideo]) {
        let added = QueueDeduplicator.filter(videos, excluding: radioExclusions).map { QueueEntry(video: $0) }
        entries += added
        if isShuffled {
            unshuffledEntries += added
        }
        // Trim old played entries, never upcoming tracks, as autoplay grows the queue.
        if entries.count > 200 && index > 0 {
            let count = min(index, entries.count - 200)
            let removedIDs = Set(entries.prefix(count).map(\.id))
            radioHistory = Array((radioHistory + entries.prefix(count).map(\.video)).suffix(1000))
            entries.removeFirst(count)
            index -= count
            if isShuffled {
                unshuffledEntries.removeAll { removedIDs.contains($0.id) }
            }
        }
        save()
    }

    /// An explicitly queued playlist retains its order and repeated tracks, including after restore.
    func enqueueCollection(_ videos: [MusicVideo], next: Bool = false, albumID: String? = nil) {
        guard !videos.isEmpty else { return }
        preservesCollectionOrder = true
        let newEntries = videos.map { QueueEntry(video: $0, albumID: albumID) }
        let destination = next && current != nil ? index + 1 : entries.count
        entries.insert(contentsOf: newEntries, at: destination)
        if isShuffled {
            unshuffledEntries.append(contentsOf: newEntries)
        }
        save()
    }

    /// Explicit enqueue relocates an existing posting instead of adding a duplicate.
    @discardableResult func enqueue(_ video: MusicVideo, next: Bool = false) -> Bool {
        if let current, matches(current.video, video) { return false }
        let entry: QueueEntry
        if let position = entries.firstIndex(where: { matches($0.video, video) }) {
            entry = entries.remove(at: position)
            if position < index { index -= 1 }
        } else {
            entry = QueueEntry(video: video)
            if isShuffled { unshuffledEntries.append(entry) }
        }
        let destination = next && !entries.isEmpty ? min(index + 1, entries.count) : entries.count
        entries.insert(entry, at: destination)
        save()
        return true
    }

    func toggleShuffle() {
        setShuffleEnabled(!isShuffled)
    }

    func setShuffleEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Self.shufflePreferenceKey)
        guard enabled != isShuffled else { return }
        guard entries.count > 1 else {
            isShuffled = enabled
            save()
            return
        }
        if enabled {
            unshuffledEntries = entries
            let currentEntry = current
            var others = entries.filter { $0.id != currentEntry?.id }
            others.shuffle()
            if let currentEntry {
                entries = [currentEntry] + others
                index = 0
            } else {
                entries = others
                index = 0
            }
            isShuffled = true
        } else {
            let currentID = current?.id
            let existingByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
            var restored = unshuffledEntries.compactMap { existingByID[$0.id] }
            let restoredIDs = Set(restored.map(\.id))
            restored += entries.filter { !restoredIDs.contains($0.id) }
            entries = restored
            if let currentID, let restoredIndex = entries.firstIndex(where: { $0.id == currentID }) {
                index = restoredIndex
            } else {
                index = min(index, max(0, entries.count - 1))
            }
            unshuffledEntries = []
            isShuffled = false
        }
        save()
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    /// SwiftUI List offsets are relative to the upcoming section, never the playing track.
    func moveUpcoming(from offsets: IndexSet, to destination: Int) {
        let start = min(index + 1, entries.count)
        var upcoming = Array(entries.dropFirst(start))
        guard !offsets.isEmpty, offsets.allSatisfy({ upcoming.indices.contains($0) }),
              (0...upcoming.count).contains(destination) else { return }
        let moving = offsets.sorted().map { upcoming[$0] }
        let insertion = destination - offsets.filter { $0 < destination }.count
        for offset in offsets.sorted(by: >) { upcoming.remove(at: offset) }
        upcoming.insert(contentsOf: moving, at: insertion)
        entries = Array(entries.prefix(start)) + upcoming
        save()
    }

    func move(_ id: UUID, to targetID: UUID) {
        guard let source = entries.firstIndex(where: { $0.id == id }), source > index,
              let target = entries.firstIndex(where: { $0.id == targetID }), target > index,
              source != target else { return }
        let entry = entries.remove(at: source)
        entries.insert(entry, at: target)
        save()
    }

    func moveToEnd(_ id: UUID) {
        guard let last = entries.last else { return }
        move(id, to: last.id)
    }

    /// Filters blocked tracks and adaptively re-ranks upcoming entries when autoplay radio is active.
    func rerankUpcoming(scorer: (MusicVideo) -> Double, isBlocked: (MusicVideo) -> Bool) {
        let start = min(index + 1, entries.count)
        guard start < entries.count else { return }
        let prefix = Array(entries.prefix(start))
        let upcoming = Array(entries.dropFirst(start)).filter { !isBlocked($0.video) }
        guard upcoming.count > 1 else {
            if upcoming.count != entries.count - start {
                entries = prefix + upcoming
                save()
            }
            return
        }
        let ranked = upcoming.enumerated().sorted { lhs, rhs in
            let lScore = scorer(lhs.element.video) - Double(lhs.offset) * 0.15
            let rScore = scorer(rhs.element.video) - Double(rhs.offset) * 0.15
            if abs(lScore - rScore) > 0.05 { return lScore > rScore }
            return lhs.offset < rhs.offset
        }.map(\.element)
        entries = prefix + ranked
        save()
    }

    private func matches(_ lhs: MusicVideo, _ rhs: MusicVideo) -> Bool {
        QueueDeduplicator.isDuplicate(lhs, rhs)
    }

    private func deduplicated(_ values: [QueueEntry], preserving selected: QueueEntry?) -> [QueueEntry] {
        var ids = Set<String>()
        var songs = Set<String>()
        return values.filter { entry in
            if let selected, entry.id != selected.id, matches(entry.video, selected.video) { return false }
            guard !ids.contains(entry.video.id), !songs.contains(entry.video.songIdentity) else { return false }
            ids.insert(entry.video.id); songs.insert(entry.video.songIdentity)
            return true
        }
    }

    func select(_ id: UUID) {
        if let next = entries.firstIndex(where: { $0.id == id }) {
            let changed = next != index
            index = next
            if changed { resetSavedPositionForCurrentTrack() }
            save()
        }
    }

    @discardableResult func advance() -> Bool {
        advance(respectingRepeat: false)
    }

    @discardableResult func advance(respectingRepeat: Bool) -> Bool {
        if hasNext {
            index += 1
            resetSavedPositionForCurrentTrack()
            save()
            return true
        }
        if respectingRepeat && repeatMode == .all && !entries.isEmpty {
            index = 0
            resetSavedPositionForCurrentTrack()
            save()
            return true
        }
        return false
    }

    @discardableResult func previous() -> Bool {
        if index > 0 {
            index -= 1
            resetSavedPositionForCurrentTrack()
            save()
            return true
        }
        if repeatMode == .all && entries.count > 1 {
            index = entries.count - 1
            resetSavedPositionForCurrentTrack()
            save()
            return true
        }
        return false
    }

    func remove(_ id: UUID) {
        guard let position = entries.firstIndex(where: { $0.id == id }), position != index else { return }
        let removed = entries.remove(at: position)
        if position < index { index -= 1 }
        if isShuffled {
            unshuffledEntries.removeAll { $0.id == id }
        }
        lastRemoved = RemovedQueueEntry(entry: removed, position: position)
        save()
    }

    @discardableResult func undoLastRemove() -> Bool {
        guard let removed = lastRemoved else { return false }
        let insertionIndex = min(max(0, removed.position), entries.count)
        entries.insert(removed.entry, at: insertionIndex)
        if insertionIndex <= index {
            index += 1
        }
        if isShuffled {
            unshuffledEntries.append(removed.entry)
        }
        lastRemoved = nil
        save()
        return true
    }

    func dismissUndo() {
        lastRemoved = nil
    }

    func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let currentID = current?.id
        let removable = ids.subtracting(currentID.map { [$0] } ?? [])
        guard !removable.isEmpty else { return }
        let removedBeforeCurrent = entries.prefix(index).filter { removable.contains($0.id) }.count
        entries.removeAll { removable.contains($0.id) }
        index = max(0, min(index - removedBeforeCurrent, max(0, entries.count - 1)))
        if isShuffled {
            unshuffledEntries.removeAll { removable.contains($0.id) }
        }
        lastRemoved = nil
        save()
    }

    func moveUp(_ id: UUID) {
        guard let position = entries.firstIndex(where: { $0.id == id }), position > index + 1 else { return }
        entries.swapAt(position, position - 1); save()
    }

    func clear() {
        entries = []
        unshuffledEntries = []
        radioHistory = []
        index = 0
        lastRemoved = nil
        savedPosition = 0
        savedDuration = 0
        savedTrackID = nil
        save()
    }

    // MARK: - Multi-Queue Management

    @discardableResult
    func createQueue(named rawName: String) -> SavedQueue {
        syncActiveIntoSavedQueues()
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? "Queue \(savedQueues.count + 1)" : trimmed
        let newQueue = SavedQueue(
            id: UUID(),
            name: name,
            entries: [],
            index: 0,
            autoplay: true,
            repeatMode: repeatMode,
            isShuffled: isShuffled,
            unshuffledEntries: [],
            savedPosition: 0,
            savedDuration: 0,
            savedTrackID: nil,
            preservesCollectionOrder: false,
            updatedAt: Date()
        )
        savedQueues.insert(newQueue, at: 0)
        loadFromSavedQueue(newQueue)
        save()
        return newQueue
    }

    @discardableResult
    func switchQueue(to id: UUID) -> Bool {
        guard id != activeQueueID,
              let target = savedQueues.first(where: { $0.id == id }) else { return false }
        syncActiveIntoSavedQueues()
        loadFromSavedQueue(target)
        lastRemoved = nil
        save()
        return true
    }

    func renameQueue(_ id: UUID, to rawName: String) {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = savedQueues.firstIndex(where: { $0.id == id }) else { return }
        savedQueues[idx].name = trimmed
        save()
    }

    func deleteQueue(_ id: UUID) {
        guard savedQueues.count > 1,
              let idx = savedQueues.firstIndex(where: { $0.id == id }) else { return }
        savedQueues.remove(at: idx)
        if activeQueueID == id, let fallback = savedQueues.first {
            loadFromSavedQueue(fallback)
        }
        save()
    }

    // MARK: - Session Timestamp Persistence

    func updatePlaybackPosition(_ position: Double, duration: Double, forTrackID trackID: String) {
        guard current?.video.id == trackID else { return }
        savedTrackID = trackID
        savedPosition = position.isFinite && position >= 0 ? position : 0
        savedDuration = duration.isFinite && duration > 0 ? duration : savedDuration
        save(syncPublishedQueues: false)
    }

    func clearPlaybackPosition() {
        savedPosition = 0
        savedDuration = 0
        savedTrackID = current?.video.id
        save(syncPublishedQueues: false)
    }

    func restoredPlaybackPosition() -> (elapsed: Double, duration: Double) {
        guard let current, savedTrackID == current.video.id else {
            return (0, 0)
        }
        let duration = savedDuration.isFinite && savedDuration > 0 ? savedDuration : 0
        let elapsed = PlaybackResumePolicy.effectiveResumePosition(
            savedPosition: savedPosition,
            duration: duration
        )
        return (elapsed, duration)
    }

    private func resetSavedPositionForCurrentTrack() {
        savedPosition = 0
        savedDuration = 0
        savedTrackID = current?.video.id
    }

    private func mergedSavedQueuesSnapshot() -> [SavedQueue] {
        var copy = savedQueues
        let now = Date()
        if let idx = copy.firstIndex(where: { $0.id == activeQueueID }) {
            copy[idx].entries = entries
            copy[idx].index = index
            copy[idx].autoplay = autoplay
            copy[idx].repeatMode = repeatMode
            copy[idx].isShuffled = isShuffled
            copy[idx].unshuffledEntries = unshuffledEntries
            copy[idx].savedPosition = savedPosition
            copy[idx].savedDuration = savedDuration
            copy[idx].savedTrackID = savedTrackID
            copy[idx].preservesCollectionOrder = preservesCollectionOrder
            copy[idx].updatedAt = now
        } else {
            let defaultQueue = SavedQueue(
                id: activeQueueID,
                name: "Main Queue",
                entries: entries,
                index: index,
                autoplay: autoplay,
                repeatMode: repeatMode,
                isShuffled: isShuffled,
                unshuffledEntries: unshuffledEntries,
                savedPosition: savedPosition,
                savedDuration: savedDuration,
                savedTrackID: savedTrackID,
                preservesCollectionOrder: preservesCollectionOrder,
                updatedAt: now
            )
            copy.insert(defaultQueue, at: 0)
        }
        return copy
    }

    private func syncActiveIntoSavedQueues() {
        savedQueues = mergedSavedQueuesSnapshot()
    }

    private var isRestoring = false

    private func loadFromSavedQueue(_ queue: SavedQueue) {
        isRestoring = true
        defer { isRestoring = false }
        activeQueueID = queue.id
        entries = queue.entries
        index = min(max(0, queue.index), max(0, queue.entries.count - 1))
        autoplay = queue.autoplay
        repeatMode = queue.repeatMode
        isShuffled = queue.isShuffled
        unshuffledEntries = queue.unshuffledEntries
        preservesCollectionOrder = queue.preservesCollectionOrder
        radioHistory = []
        if let currentID = current?.video.id, queue.savedTrackID == currentID {
            savedTrackID = currentID
            savedPosition = queue.savedPosition.isFinite && queue.savedPosition >= 0 ? queue.savedPosition : 0
            savedDuration = queue.savedDuration.isFinite && queue.savedDuration > 0 ? queue.savedDuration : 0
        } else {
            savedTrackID = current?.video.id
            savedPosition = 0
            savedDuration = 0
        }
    }

    private struct State: Codable {
        let entries: [QueueEntry]
        let index: Int
        let autoplay: Bool
        let radioHistory: [MusicVideo]?
        let preservesCollectionOrder: Bool?
        let savedPosition: Double?
        let savedDuration: Double?
        let savedTrackID: String?
        let savedAt: Date?
        let repeatMode: RepeatMode?
        let isShuffled: Bool?
        let unshuffledEntries: [QueueEntry]?
        let activeQueueID: UUID?
        let savedQueues: [SavedQueue]?
    }

    private func save(syncPublishedQueues: Bool = true) {
        guard !isRestoring else { return }
        let queuesForPersistence: [SavedQueue]
        if syncPublishedQueues {
            syncActiveIntoSavedQueues()
            queuesForPersistence = savedQueues
        } else {
            queuesForPersistence = mergedSavedQueuesSnapshot()
        }
        let snapshot = State(
            entries: entries,
            index: index,
            autoplay: autoplay,
            radioHistory: radioHistory,
            preservesCollectionOrder: preservesCollectionOrder,
            savedPosition: savedPosition,
            savedDuration: savedDuration,
            savedTrackID: savedTrackID,
            savedAt: Date(),
            repeatMode: repeatMode,
            isShuffled: isShuffled,
            unshuffledEntries: unshuffledEntries,
            activeQueueID: activeQueueID,
            savedQueues: queuesForPersistence
        )
        if let data = try? JSONEncoder().encode(snapshot) { defaults.set(data, forKey: key) }
    }

    private func restore() {
        isRestoring = true
        defer { isRestoring = false }
        let state = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(State.self, from: $0) }
        radioHistory = state?.radioHistory ?? []
        preservesCollectionOrder = state?.preservesCollectionOrder ?? false
        let saved = state?.entries ?? []
        let savedIndex = min(max(0, state?.index ?? 0), max(0, saved.count - 1))
        let selected = saved.indices.contains(savedIndex) ? saved[savedIndex] : nil
        entries = preservesCollectionOrder ? saved : deduplicated(saved, preserving: selected)
        index = selected.flatMap { current in entries.firstIndex(where: { $0.id == current.id }) } ?? 0
        autoplay = state?.autoplay ?? true
        repeatMode = state?.repeatMode ?? .off
        let savedShufflePref = defaults.object(forKey: Self.shufflePreferenceKey) as? Bool
        isShuffled = savedShufflePref ?? state?.isShuffled ?? false
        unshuffledEntries = state?.unshuffledEntries ?? []
        if let currentID = current?.video.id, state?.savedTrackID == currentID {
            savedTrackID = currentID
            savedPosition = (state?.savedPosition).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? 0
            savedDuration = (state?.savedDuration).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        } else {
            savedTrackID = current?.video.id
            savedPosition = 0
            savedDuration = 0
        }
        if let queues = state?.savedQueues, !queues.isEmpty {
            savedQueues = queues
            activeQueueID = state?.activeQueueID ?? queues[0].id
            if !savedQueues.contains(where: { $0.id == activeQueueID }) {
                activeQueueID = queues[0].id
            }
        } else {
            activeQueueID = state?.activeQueueID ?? UUID()
            savedQueues = []
            syncActiveIntoSavedQueues()
        }
    }
}
