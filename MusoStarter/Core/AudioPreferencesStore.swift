import Foundation
import Combine
#if canImport(Network)
import Network
#endif

enum NetworkConnectionKind: String, Equatable, Sendable {
    case wifi
    case wired
    case cellular
    case constrained
    case offline
    case unknown

    nonisolated var label: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .wired: return "Ethernet"
        case .cellular: return "Cellular"
        case .constrained: return "Low Data Mode"
        case .offline: return "Offline"
        case .unknown: return "Network"
        }
    }
}

/// Pure-Foundation adaptive streaming quality policy based on network type and observed throughput.
@MainActor
enum AdaptiveStreamingPolicy {
    nonisolated static func recommendedQuality(
        connection: NetworkConnectionKind,
        observedBitrateBps: Double?
    ) -> AudioQualityPreference {
        switch connection {
        case .constrained:
            return .low
        case .wifi, .wired:
            if let bps = observedBitrateBps, bps > 0, bps < 120_000 {
                return .standard
            }
            return .high
        case .cellular:
            if let bps = observedBitrateBps, bps > 0 {
                if bps < 140_000 { return .low }
                if bps >= 450_000 { return .high }
            }
            return .standard
        case .offline, .unknown:
            return .standard
        }
    }

    nonisolated static func recommendedPeakBitRate(for quality: AudioQualityPreference) -> Double {
        switch quality {
        case .low: return 64_000
        case .standard: return 160_000
        case .high: return 0 // Unlimited: lets Apple HLS ABR pick the highest bitrate automatically.
        }
    }
}

/// Monitors live network interface type (Wi-Fi, Cellular, Low Data Mode) and observed stream throughput
/// so Muso automatically selects the optimal audio streaming quality.
@MainActor
final class NetworkQualityMonitor: ObservableObject {
    static let shared = NetworkQualityMonitor()

    @Published private(set) var connectionKind: NetworkConnectionKind = .wifi
    @Published private(set) var observedBitrateBps: Double?
    @Published private(set) var effectiveStreamingQuality: AudioQualityPreference = .high

    var recommendedPeakBitRate: Double {
        AdaptiveStreamingPolicy.recommendedPeakBitRate(for: effectiveStreamingQuality)
    }

    var statusSummary: String {
        let tier = "\(effectiveStreamingQuality.title) · \(effectiveStreamingQuality.detail)"
        return "\(connectionKind.label) → \(tier)"
    }

    #if canImport(Network)
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "muso.network.quality.monitor")
    #endif

    private init() {
        #if canImport(Network)
        monitor.pathUpdateHandler = { [weak self] path in
            let kind: NetworkConnectionKind
            if path.status != .satisfied {
                kind = .offline
            } else if path.isConstrained {
                kind = .constrained
            } else if path.usesInterfaceType(.wiredEthernet) {
                kind = .wired
            } else if path.usesInterfaceType(.wifi) && !path.isExpensive {
                kind = .wifi
            } else if path.usesInterfaceType(.cellular) || path.isExpensive {
                kind = .cellular
            } else {
                kind = .unknown
            }
            Task { @MainActor [weak self] in
                self?.updateConnectionKind(kind)
            }
        }
        monitor.start(queue: queue)
        #endif
    }

    func updateConnectionKind(_ kind: NetworkConnectionKind) {
        let changed = connectionKind != kind
        connectionKind = kind
        if changed {
            // Reset stale throughput sample when switching networks (e.g., Wi-Fi <-> Cellular).
            observedBitrateBps = nil
        }
        recomputeQuality()
    }

    func reportObservedBitrate(_ bps: Double) {
        guard bps.isFinite, bps > 1_000 else { return }
        if let prev = observedBitrateBps {
            observedBitrateBps = prev * 0.65 + bps * 0.35
        } else {
            observedBitrateBps = bps
        }
        recomputeQuality()
    }

    private func recomputeQuality() {
        let next = AdaptiveStreamingPolicy.recommendedQuality(
            connection: connectionKind,
            observedBitrateBps: observedBitrateBps
        )
        if next != effectiveStreamingQuality {
            effectiveStreamingQuality = next
        }
    }
}

enum StreamingQualityMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case low
    case medium
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Auto"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    var detail: String {
        switch self {
        case .auto: return "Adapts automatically to your connection and speed"
        case .low: return "Data saver (~48–64 kbps)"
        case .medium: return "Balanced (~128 kbps)"
        case .high: return "Best available (up to 256 kbps)"
        }
    }

    nonisolated var fixedAudioQuality: AudioQualityPreference? {
        switch self {
        case .auto: return nil
        case .low: return .low
        case .medium: return .standard
        case .high: return .high
        }
    }
}

enum AudioQualityPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case low
    case standard
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "Low"
        case .standard: return "Medium"
        case .high: return "High"
        }
    }

    var detail: String {
        switch self {
        case .low: return "Data saver (~48–64 kbps)"
        case .standard: return "Balanced (~128 kbps)"
        case .high: return "Best available (up to 256 kbps)"
        }
    }
}

enum CrossfadeDuration: Int, CaseIterable, Identifiable, Codable, Sendable {
    case off = 0
    case s2 = 2
    case s4 = 4
    case s6 = 6
    case s8 = 8
    case s10 = 10
    case s12 = 12

    var id: Int { rawValue }

    var title: String {
        rawValue == 0 ? "Off" : "\(rawValue)s"
    }

    var seconds: Double { Double(rawValue) }
}

struct AudioStreamMetadata: Codable, Equatable, Sendable {
    let codec: String
    let container: String
    let bitrateKbps: Int?
    let sampleRateHz: Int?
    let channels: Int?
    let isOffline: Bool
    let loudnessDb: Double?

    nonisolated init(
        codec: String,
        container: String,
        bitrateKbps: Int? = nil,
        sampleRateHz: Int? = nil,
        channels: Int? = nil,
        isOffline: Bool = false,
        loudnessDb: Double? = nil
    ) {
        self.codec = codec
        self.container = container
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.channels = channels
        self.isOffline = isOffline
        self.loudnessDb = loudnessDb
    }

    nonisolated func withOffline(_ offline: Bool) -> AudioStreamMetadata {
        AudioStreamMetadata(
            codec: codec,
            container: container,
            bitrateKbps: bitrateKbps,
            sampleRateHz: sampleRateHz,
            channels: channels,
            isOffline: offline,
            loudnessDb: loudnessDb
        )
    }

    var formattedSummary: String {
        var parts: [String] = []
        if isOffline { parts.append("Offline") }
        if !container.isEmpty { parts.append(container) }
        if !codec.isEmpty && codec.caseInsensitiveCompare(container) != .orderedSame {
            parts.append(codec)
        }
        if let bitrateKbps, bitrateKbps > 0 {
            parts.append("\(bitrateKbps) kbps")
        }
        if let sampleRateHz, sampleRateHz > 0 {
            let khz = Double(sampleRateHz) / 1000.0
            if sampleRateHz % 1000 == 0 {
                parts.append("\(sampleRateHz / 1000) kHz")
            } else {
                parts.append(String(format: "%.1f kHz", khz))
            }
        }
        return parts.joined(separator: " · ")
    }
}

@MainActor
final class AudioPreferencesStore: ObservableObject {
    static let shared = AudioPreferencesStore()

    /// User-selectable streaming quality mode: Auto (default adaptive) or explicit Low / Medium / High.
    @Published var streamingQualityMode: StreamingQualityMode {
        didSet { defaults.set(streamingQualityMode.rawValue, forKey: Self.streamingQualityModeKey) }
    }

    /// Effective streaming quality: adapts automatically when `streamingQualityMode == .auto`, or honors the user's explicit choice.
    var effectiveStreamingQuality: AudioQualityPreference {
        streamingQualityMode.fixedAudioQuality ?? NetworkQualityMonitor.shared.effectiveStreamingQuality
    }

    var recommendedPeakBitRate: Double {
        AdaptiveStreamingPolicy.recommendedPeakBitRate(for: effectiveStreamingQuality)
    }

    /// Retained for persistence compatibility with earlier versions and tests.
    @Published var streamingQuality: AudioQualityPreference {
        didSet { defaults.set(streamingQuality.rawValue, forKey: Self.streamingQualityKey) }
    }

    @Published var downloadQuality: AudioQualityPreference {
        didSet { defaults.set(downloadQuality.rawValue, forKey: Self.downloadQualityKey) }
    }

    @Published var wifiOnlyDownloads: Bool {
        didSet { defaults.set(wifiOnlyDownloads, forKey: Self.wifiOnlyDownloadsKey) }
    }

    @Published var autoDownloadLikedSongs: Bool {
        didSet { defaults.set(autoDownloadLikedSongs, forKey: Self.autoDownloadLikedKey) }
    }

    @Published var crossfadeDuration: CrossfadeDuration {
        didSet { defaults.set(crossfadeDuration.rawValue, forKey: Self.crossfadeKey) }
    }

    @Published var mixWithOtherAudio: Bool {
        didSet { defaults.set(mixWithOtherAudio, forKey: Self.mixAudioKey) }
    }

    @Published var authenticatedPlaybackFallback: Bool {
        didSet { defaults.set(authenticatedPlaybackFallback, forKey: Self.authFallbackKey) }
    }

    @Published var playbackRate: Float {
        didSet {
            let clamped = min(max(playbackRate, 0.5), 2.0)
            if clamped != playbackRate {
                playbackRate = clamped
                return
            }
            defaults.set(clamped, forKey: Self.playbackRateKey)
        }
    }

    @Published var varispeedEnabled: Bool {
        didSet { defaults.set(varispeedEnabled, forKey: Self.varispeedKey) }
    }

    private let defaults: UserDefaults
    private static let streamingQualityModeKey = "muso.audio.streamingQualityMode"
    private static let streamingQualityKey = "muso.audio.streamingQuality"
    private static let downloadQualityKey = "muso.audio.downloadQuality"
    private static let wifiOnlyDownloadsKey = "muso.downloads.wifiOnly"
    private static let autoDownloadLikedKey = "muso.downloads.autoDownloadLiked"
    private static let crossfadeKey = "muso.audio.crossfadeSeconds"
    private static let mixAudioKey = "muso.audio.mixWithOthers"
    private static let authFallbackKey = "muso.audio.authFallback"
    private static let playbackRateKey = "muso.audio.playbackRate"
    private static let varispeedKey = "muso.audio.varispeed"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.streamingQualityMode = defaults.string(forKey: Self.streamingQualityModeKey)
            .flatMap(StreamingQualityMode.init(rawValue:)) ?? .auto
        self.streamingQuality = defaults.string(forKey: Self.streamingQualityKey)
            .flatMap(AudioQualityPreference.init(rawValue:)) ?? .high
        self.downloadQuality = defaults.string(forKey: Self.downloadQualityKey)
            .flatMap(AudioQualityPreference.init(rawValue:)) ?? .high
        self.wifiOnlyDownloads = defaults.object(forKey: Self.wifiOnlyDownloadsKey) as? Bool ?? false
        self.autoDownloadLikedSongs = defaults.object(forKey: Self.autoDownloadLikedKey) as? Bool ?? false
        self.crossfadeDuration = CrossfadeDuration(rawValue: defaults.integer(forKey: Self.crossfadeKey)) ?? .off
        self.mixWithOtherAudio = defaults.object(forKey: Self.mixAudioKey) as? Bool ?? false
        self.authenticatedPlaybackFallback = defaults.object(forKey: Self.authFallbackKey) as? Bool ?? true
        let storedRate = defaults.object(forKey: Self.playbackRateKey) as? Float ?? 1.0
        self.playbackRate = min(max(storedRate, 0.5), 2.0)
        self.varispeedEnabled = defaults.object(forKey: Self.varispeedKey) as? Bool ?? false
    }
}
