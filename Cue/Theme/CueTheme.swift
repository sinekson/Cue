import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

/// Primitive color tokens ported from Cue's Android design system.
enum CuePrimitives {
    static let white = Color(hex: 0xFFFFFF)
    static let neutral950 = Color(hex: 0x0D0D0D)
    static let neutral850 = Color(hex: 0x222222)
    static let neutral100 = Color(hex: 0xF5F5F5)
    static let red300 = Color(hex: 0xFF5252)
    static let imdb = Color(hex: 0xF5C518)
    static let success = Color(hex: 0x4CAF50)
    static let error = Color(hex: 0xCF6679)
}

/// The app's one look: neutral white, no accent colour, always dark.
enum CuePalette {
    static let secondary = CuePrimitives.neutral100
    static let focusRing = CuePrimitives.white
    static let focusBackground = Color(hex: 0x303030)
    static let background = CuePrimitives.neutral950
    static let backgroundCard = CuePrimitives.neutral850
    /// The app's text levels (`FixedFocusText`).
    static let textPrimary = CueInk.primary
    static let textSecondary = CueInk.secondary
    static let textTertiary = CueInk.tertiary
}

/// The synced slice of the old theme settings. Fixed now, but still written so
/// the preferences blob keeps its shape; nothing reads it back.
struct ThemeSnapshot: Codable, Equatable {
    var paletteID: String
    var amoled: Bool
    var font: String

    static let fixed = ThemeSnapshot(paletteID: "white", amoled: false, font: "system")
}

/// Spacing scale ported from Cue's SpacingTokens.
enum CueSpacing {
    static let xs: CGFloat = 6
    static let sm: CGFloat = 10
    static let md: CGFloat = 14
    static let lg: CGFloat = 20
    static let xl: CGFloat = 28
    static let huge: CGFloat = 64
}

enum CueRadius {
    static let md: CGFloat = 12
}
