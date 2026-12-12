import Foundation
import Combine

enum HapticIntensity: String, CaseIterable, Identifiable, Codable, Sendable {
    case off
    case light
    case medium
    case strong

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .light: return "Light"
        case .medium: return "Medium"
        case .strong: return "Strong"
        }
    }
}

enum PlayerActionItem: String, CaseIterable, Identifiable, Codable, Sendable {
    case like
    case playlist
    case download
    case share
    case lyrics
    case equalizer
    case speed
    case sleepTimer
    case queues
    case airPlay

    var id: String { rawValue }

    var title: String {
        switch self {
        case .like: return "Like"
        case .playlist: return "Add to Playlist"
        case .download: return "Download"
        case .share: return "Share Link"
        case .lyrics: return "Lyrics"
        case .equalizer: return "Equalizer & Sound"
        case .speed: return "Speed & Pitch"
        case .sleepTimer: return "Sleep Timer"
        case .queues: return "Saved Queues"
        case .airPlay: return "AirPlay Output"
        }
    }

    var symbolName: String {
        switch self {
        case .like: return "heart"
        case .playlist: return "text.badge.plus"
        case .download: return "arrow.down.circle"
        case .share: return "square.and.arrow.up"
        case .lyrics: return "text.quote"
        case .equalizer: return "slider.vertical.3"
        case .speed: return "gauge.with.needle"
        case .sleepTimer: return "moon"
        case .queues: return "rectangle.stack"
        case .airPlay: return "airplayaudio"
        }
    }
}

/// Persists customizable Now Playing action bar order/visibility and haptic intensity.
@MainActor
final class PlayerCustomizationStore: ObservableObject {
    static let shared = PlayerCustomizationStore()

    @Published var hapticIntensity: HapticIntensity {
        didSet { defaults.set(hapticIntensity.rawValue, forKey: Self.hapticKey) }
    }
    @Published var actionOrder: [PlayerActionItem] {
        didSet { defaults.set(actionOrder.map(\.rawValue), forKey: Self.orderKey) }
    }
    @Published var hiddenActions: Set<PlayerActionItem> {
        didSet { defaults.set(hiddenActions.map(\.rawValue), forKey: Self.hiddenKey) }
    }

    private let defaults: UserDefaults
    private static let hapticKey = "muso.ui.hapticIntensity"
    private static let orderKey = "muso.ui.playerActionOrder.v1"
    private static let hiddenKey = "muso.ui.playerHiddenActions.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.hapticIntensity = defaults.string(forKey: Self.hapticKey)
            .flatMap(HapticIntensity.init(rawValue:)) ?? .medium
        let storedOrder = (defaults.stringArray(forKey: Self.orderKey) ?? [])
            .compactMap(PlayerActionItem.init(rawValue:))
        var merged = storedOrder
        for item in PlayerActionItem.allCases where !merged.contains(item) {
            merged.append(item)
        }
        self.actionOrder = merged
        self.hiddenActions = Set((defaults.stringArray(forKey: Self.hiddenKey) ?? [])
            .compactMap(PlayerActionItem.init(rawValue:)))
    }

    var visibleOrderedActions: [PlayerActionItem] {
        actionOrder.filter { !hiddenActions.contains($0) }
    }

    func isVisible(_ item: PlayerActionItem) -> Bool {
        !hiddenActions.contains(item)
    }

    func setVisible(_ visible: Bool, for item: PlayerActionItem) {
        if visible {
            hiddenActions.remove(item)
        } else {
            hiddenActions.insert(item)
        }
    }

    func moveActions(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let moving = offsets.sorted().compactMap { actionOrder.indices.contains($0) ? actionOrder[$0] : nil }
        guard !moving.isEmpty else { return }
        var remaining: [PlayerActionItem] = []
        var adjustedDest = destination
        for (idx, item) in actionOrder.enumerated() {
            if offsets.contains(idx) {
                if idx < destination { adjustedDest -= 1 }
            } else {
                remaining.append(item)
            }
        }
        let insertIndex = max(0, min(adjustedDest, remaining.count))
        remaining.insert(contentsOf: moving, at: insertIndex)
        actionOrder = remaining
    }

    func resetDefaults() {
        hapticIntensity = .medium
        actionOrder = PlayerActionItem.allCases
        hiddenActions = []
    }
}
