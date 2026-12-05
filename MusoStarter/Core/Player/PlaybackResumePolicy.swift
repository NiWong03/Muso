import Foundation
import Combine

struct TrackResumePoint: Codable, Equatable {
    let position: Double
    let duration: Double
    let updatedAt: Date
}

enum PerTrackResumeAction: Equatable {
    case save(Double)
    case clear
    case ignore
}

/// Pure, unit-testable playback resume rules (inspired by InterTune's ResumePoint).
enum PlaybackResumePolicy {
    /// Positions within this slack of track completion restart from 0 on resume.
    static let endSlackSeconds: Double = 2.0
    /// Minimum duration (10 minutes) for remembering per-track resume points across sessions.
    static let longTrackThresholdSeconds: Double = 600.0
    /// Edge margin (15 seconds from start or end) for long-track per-track resume points.
    static let longTrackEdgeMarginSeconds: Double = 15.0

    /// Guard against overwriting a saved session timestamp with 0 when the app is opened
    /// and closed without ever loading or playing the restored queue.
    static func positionToPersistOnStop(
        loadedTrackID: String?,
        queueTrackID: String?,
        playerPosition: Double,
        savedPosition: Double
    ) -> Double {
        guard let loadedTrackID, let queueTrackID, loadedTrackID == queueTrackID,
              playerPosition.isFinite, playerPosition >= 0 else {
            return savedPosition.isFinite && savedPosition >= 0 ? savedPosition : 0
        }
        return playerPosition
    }

    /// Computes a safe seek target for a restored session timestamp.
    static func effectiveResumePosition(savedPosition: Double, duration: Double) -> Double {
        guard savedPosition.isFinite, savedPosition > 0 else { return 0 }
        if duration.isFinite, duration > 0 {
            if savedPosition >= duration - endSlackSeconds {
                return 0
            }
            return min(savedPosition, max(0, duration - endSlackSeconds))
        }
        return savedPosition
    }

    /// Decides whether a track position qualifies for long-track per-track resume persistence.
    static func perTrackResumeAction(position: Double, duration: Double) -> PerTrackResumeAction {
        guard position.isFinite, duration.isFinite, duration >= longTrackThresholdSeconds else {
            return .ignore
        }
        if position >= duration - longTrackEdgeMarginSeconds {
            return .clear
        }
        if position >= longTrackEdgeMarginSeconds {
            return .save(position)
        }
        return .ignore
    }
}

/// Persists per-track resume timestamps for long tracks and mixes (>= 10 minutes), scoped per account.
@MainActor
final class TrackResumeStore: ObservableObject {
    @Published private(set) var points: [String: TrackResumePoint] = [:]
    private let defaults: UserDefaults
    private var key = "muso.trackResume.guest"
    private let maxEntries = 100

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        restore()
    }

    func switchAccount(_ userID: String?) {
        key = "muso.trackResume." + (userID ?? "guest")
        restore()
    }

    func resumePoint(for trackID: String) -> TrackResumePoint? {
        guard let point = points[trackID] else { return nil }
        let effective = PlaybackResumePolicy.effectiveResumePosition(
            savedPosition: point.position,
            duration: point.duration
        )
        return effective > 0 ? point : nil
    }

    func record(trackID: String, position: Double, duration: Double, now: Date = Date()) {
        switch PlaybackResumePolicy.perTrackResumeAction(position: position, duration: duration) {
        case .save(let clamped):
            points[trackID] = TrackResumePoint(position: clamped, duration: duration, updatedAt: now)
            trimIfNeeded()
            save()
        case .clear:
            if points.removeValue(forKey: trackID) != nil {
                save()
            }
        case .ignore:
            break
        }
    }

    func clear(trackID: String) {
        if points.removeValue(forKey: trackID) != nil {
            save()
        }
    }

    func clearAll() {
        points = [:]
        defaults.removeObject(forKey: key)
    }

    private func trimIfNeeded() {
        guard points.count > maxEntries else { return }
        let sortedKeys = points.sorted { $0.value.updatedAt > $1.value.updatedAt }.map(\.key)
        let keep = Set(sortedKeys.prefix(maxEntries))
        points = points.filter { keep.contains($0.key) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(points) {
            defaults.set(data, forKey: key)
        }
    }

    private func restore() {
        points = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: TrackResumePoint].self, from: $0) } ?? [:]
    }
}
