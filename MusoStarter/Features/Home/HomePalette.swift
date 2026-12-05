import SwiftUI
import UIKit

enum HomePalette {
    static let ink = adaptive(
        light: UIColor(red: 0.10, green: 0.09, blue: 0.08, alpha: 1),
        dark: UIColor(red: 0.95, green: 0.94, blue: 0.92, alpha: 1)
    )
    static let paper = adaptive(
        light: UIColor(red: 0.97, green: 0.95, blue: 0.91, alpha: 1),
        dark: UIColor(red: 0.09, green: 0.09, blue: 0.10, alpha: 1)
    )
    static let surface = adaptive(
        light: UIColor(white: 1.0, alpha: 0.78),
        dark: UIColor(red: 0.15, green: 0.15, blue: 0.17, alpha: 0.94)
    )
    static let coral = adaptive(
        light: UIColor(red: 0.93, green: 0.31, blue: 0.22, alpha: 1),
        dark: UIColor(red: 0.97, green: 0.39, blue: 0.30, alpha: 1)
    )
    static let mustard = adaptive(
        light: UIColor(red: 0.92, green: 0.67, blue: 0.18, alpha: 1),
        dark: UIColor(red: 0.95, green: 0.74, blue: 0.28, alpha: 1)
    )
    static let muted = adaptive(
        light: UIColor(red: 0.42, green: 0.39, blue: 0.35, alpha: 1),
        dark: UIColor(red: 0.68, green: 0.66, blue: 0.62, alpha: 1)
    )
    /// Static dark stop for artwork placeholder gradients and light-badge foregrounds.
    static let artworkBase = Color(red: 0.11, green: 0.10, blue: 0.10)

    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }
}
