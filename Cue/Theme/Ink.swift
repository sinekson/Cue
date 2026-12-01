import SwiftUI
import UIKit

// The app's text: four levels (`TextLevel`) and their colour in the
// current appearance (`CueInk`). Every piece of text and every page
// fill goes through these (CLAUDE.md, Design rules: Text, Light and dark).

/// The text levels: a hierarchy, mostly off-white.
enum TextLevel {
    /// The app's four text levels, used everywhere (nothing brighter: the
    /// logo, a picture aside, nothing in the UI is pure white). Names and
    /// titles — row and page names, panels' names, a focused card's name.
    static let primary: CGFloat = 0.82
    /// Text to read: summaries, a bio, About's facts, the billboard's facts.
    static let body: CGFloat = 0.72
    /// Supporting lines: a focused card's second line, facts lines,
    /// subtitles, the tagline, Settings' values and descriptions.
    static let secondary: CGFloat = 0.62
    /// Small labels (kind labels, "SUMMARY", section labels), what's off.
    static let tertiary: CGFloat = 0.5
    /// (A focused card's caption: its name body, its line secondary; out
    /// of focus each a level down, secondary and tertiary. Row names
    /// secondary (decided 2026-11-27, measured against Apple TV's ~50 %:
    /// primary, 82 %, read too bright; between the two was wanted, the
    /// names now a level under a focused card's name). Tried: row and page names at
    /// tvOS's heading grey, 55 %, under captions and About's text at 70 % —
    /// the names dimmer than what they named; nine levels in all; 85 /
    /// 75 / 60 / 45 — bright; 75 / 65 / 55 / 45 — too muted.)

    /// A title and its info line (under the box, under a card): the name
    /// medium, the line under it regular, one size — weight and level
    /// tell them apart. Focused: the name body, the line secondary
    /// (primary and body until 2026-11-27: brighter than Apple TV's); out
    /// of focus each a level down (secondary, tertiary). (Tried: semibold; both
    /// regular, the line secondary — they read as one.)
    static func titleFont(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .medium) }
    static func infoFont(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .regular) }
    static func titleLevel(focused: Bool) -> CGFloat { focused ? body : secondary }
    static func infoLevel(focused: Bool) -> CGFloat { focused ? secondary : tertiary }
}

/// The text's colour at a level (`TextLevel`), in tvOS's appearance:
/// dark, white at the level; light, near-black (tvOS's own light grey
/// text) at 77, 69, 60, 49 % for the four levels. What sits on a picture
/// (Details, the billboard, a card's art, the player, glass) is kept dark
/// (`overrideUserInterfaceStyle`, `colorScheme`), so it stays white there.
enum CueInk {
    static func ui(_ level: CGFloat) -> UIColor {
        UIColor { trait in
            trait.userInterfaceStyle == .light
                ? UIColor.black.withAlphaComponent(onLight(level))
                : UIColor.white.withAlphaComponent(level)
        }
    }

    static func color(_ level: CGFloat) -> Color { Color(uiColor: ui(level)) }

    static let primary = color(TextLevel.primary)
    static let body = color(TextLevel.body)
    static let secondary = color(TextLevel.secondary)
    static let tertiary = color(TextLevel.tertiary)

    /// A level on light, the dark rules kept: secondary (row names) at
    /// Apple TV's light row names, measured ~60 % black (2026-11-28; the
    /// ladder was 40/46/52/58 % before: row names read 46 %, too faint),
    /// the rest in the dark ladder's steps; between them in step.
    static func onLight(_ level: CGFloat) -> CGFloat {
        let dark: [CGFloat] = [TextLevel.tertiary, TextLevel.secondary, TextLevel.body, TextLevel.primary]
        let light: [CGFloat] = [0.49, 0.60, 0.69, 0.77]
        if level <= dark[0] { return light[0] * level / dark[0] }
        for i in 1..<dark.count where level <= dark[i] {
            let t = (level - dark[i - 1]) / (dark[i] - dark[i - 1])
            return light[i - 1] + t * (light[i] - light[i - 1])
        }
        // (Past primary, to black: the controls' words, as tvOS's rows.)
        return min(1, light[3] + (level - dark[3]) / (1 - dark[3]) * (1 - light[3]))
    }

    /// A fill in the page (flat controls at rest, rows): white at `dark` on
    /// dark; on light, white at `light` (tvOS's light rows are lighter than
    /// the grey, not darker).
    static func fill(dark: CGFloat, light: CGFloat) -> Color {
        Color(uiColor: uiFill(dark: dark, light: light))
    }
    static func uiFill(dark: CGFloat, light: CGFloat) -> UIColor {
        UIColor { $0.userInterfaceStyle == .light
            ? UIColor.white.withAlphaComponent(light) : UIColor.white.withAlphaComponent(dark) }
    }
}
