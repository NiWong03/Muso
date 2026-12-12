import Foundation
import SwiftUI
import UIKit
import Combine

enum AppAppearance: String, CaseIterable, Identifiable, Codable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var uiInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

@MainActor
final class AppearanceStore: ObservableObject {
    @Published var mode: AppAppearance {
        didSet {
            defaults.set(mode.rawValue, forKey: Self.modeKey)
            applyToWindows()
        }
    }

    let liquidGlassEnabled: Bool = true
    let pureBlackDarkMode: Bool = false

    @Published var dynamicPlayerBackground: Bool {
        didSet { defaults.set(dynamicPlayerBackground, forKey: Self.dynamicBackgroundKey) }
    }

    private let defaults: UserDefaults
    private static let modeKey = "muso.appearance.mode"
    private static let dynamicBackgroundKey = "muso.appearance.dynamicPlayerBackground"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let raw = defaults.string(forKey: Self.modeKey),
           let stored = AppAppearance(rawValue: raw) {
            self.mode = stored
        } else {
            self.mode = .system
        }
        self.dynamicPlayerBackground = defaults.object(forKey: Self.dynamicBackgroundKey) as? Bool ?? true
        Task { @MainActor [weak self] in
            self?.applyToWindows()
        }
    }

    /// Applies the override directly on all active UIWindows so switching back to
    /// System (.unspecified) immediately updates the current screen and presented sheets.
    func applyToWindows() {
        let style = mode.uiInterfaceStyle
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}
