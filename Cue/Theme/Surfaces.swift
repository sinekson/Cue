import SwiftUI

// What sits in or above the page: flat controls in it, glass over it
// (CLAUDE.md, Design rules: Glass only for what floats above the page),
// and the few fixed colours that aren't text.

/// THE FLAT CONTROL — everything in the page that you press (buttons,
/// pills, tabs, keys, rows, tiles): translucent white at rest, solid white
/// with dark content when focused. Each control keeps its own shape and
/// size; these are its colours (docs/UI-DESIGN.md §1).
enum FlatControl {
    /// (Light: white over the grey, as tvOS's light rows.)
    static let rest = CueInk.fill(dark: 0.13, light: 0.32)
    /// Lists of many (Settings rows): fainter, or the page turns grey.
    static let restSubtle = CueInk.fill(dark: 0.07, light: 0.24)
    /// The current one of a set (a selected pill or tab).
    static let selected = CueInk.fill(dark: 0.28, light: 0.55)
    static let focus = Color.white
    static let content = CueInk.color(1)
    static let contentOnFocus = Color.black
    static let focusChange: Animation = .easeOut(duration: 0.18)
}

/// The app's ONE glass language — every glass element (top bar, action
/// buttons, row end cards, …) uses these, so surface, highlight and text
/// never drift apart:
/// - `glassSurface`: the material (real Liquid Glass where available);
/// - `glassHighlight`: the selection / focus marker ON glass — itself glass,
///   tinted: bright when focused (tvOS focus look, like the system glass
///   buttons), faint when merely current;
/// - `AppGlass` text colours: `text` (white), `textMuted` (grey),
///   `textOnFocus` (dark, on the bright focus highlight).
enum AppGlass {
    static let focusTint = Color.white.opacity(0.92)
    static let currentTint = Color.white.opacity(0.18)
    /// (Nothing in the UI is pure white — `TextLevel.primary`.)
    static let text = CueInk.primary
    static let textMuted = CueInk.secondary
    static let textOnFocus = Color.black.opacity(0.85)
    /// THE glass: every Liquid Glass surface in the app is this one —
    /// `.regular`, darkened by this tint (text stays crisp over bright art;
    /// tried: untinted, Apple's as it is).
    /// Only floating things are glass (docs/UI-DESIGN.md §1).
    static let surfaceTint = Color.black.opacity(0.3)
    /// A solid stand-in for live glass on the slower boxes.
    static let fallback = Color(hex: 0x14171D, alpha: 0.94)

    /// Real Liquid Glass is used (tvOS 26+, boxes that can afford it).
    static var isReal: Bool {
        if #available(tvOS 26.0, *) {
            return !(PerformanceProfile.isLowPower || PerformanceProfile.isMidPower)
        }
        return false
    }
}

/// Fixed colours outside the text levels: status, and the older screens'
/// symbols (sign-in, onboarding, the add-on and key pages).
enum CueColor {
    /// Symbols on those screens.
    static let symbol = Color(hex: 0xF5F5F5)
    static let success = Color(hex: 0x4CAF50)
    /// Errors: the system's red, which follows light and dark (tvOS's own
    /// error colour; Cue's red stays the badges').
    static let error = Color(uiColor: .systemRed)
    /// The plain dark page behind the dev launch screens.
    static let darkPage = Color(hex: 0x0D0D0D)
}

extension Color {
    /// An sRGB colour from `0xRRGGBB`.
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}
