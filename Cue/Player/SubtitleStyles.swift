import UIKit

/// A subtitle's look in precise values: what `SubtitleText` draws and where
/// `SubtitleLayer` puts it.
struct SubtitleLook: Codable, Equatable {
    /// SF Pro (the system font), 100 (ultralight) to 900 (black).
    var weight = 500
    var size: CGFloat = 48
    /// The text's colour, 0–255 a channel (`Colour`'s choices).
    var red = 240
    var green = 240
    var blue = 240
    /// Between letters, in points.
    var tracking: CGFloat = 0
    /// Between lines, in points.
    var lineSpacing: CGFloat = 0
    /// The black edge's width in points (as much again is under the fill), and its opacity in %.
    var outline: CGFloat = 1.5
    var outlineOpacity = 100
    /// A black shadow under the words: opacity in %, blur in points.
    var shadowOpacity = 0
    var shadowBlur: CGFloat = 4
    /// The black bar behind each line: opacity in % (0: none).
    var bar = 0
    /// The lines' foot over the screen's at rest, in points.
    var bottom: CGFloat = 90

    // Fixed, found in the lab (2026-12-01): no longer chosen.

    var opacity: Int { 100 }
    /// The shadow's drop.
    var shadowOffset: CGFloat { 1 }
    /// The bar's corners and its reach past the words: Classic's at 48 pt,
    /// growing with the size.
    var barRadius: CGFloat { 12 * size / 48 }
    var barSide: CGFloat { 16 * size / 48 }
    var barTop: CGFloat { 3 * size / 48 }
    var barBottom: CGFloat { 6 * size / 48 }
    /// The wrap width, in % of the screen's.
    var width: Int { 65 }

    /// The text colours to choose from.
    struct Colour {
        let name: String
        let red, green, blue: Int
    }
    static let colours = [
        Colour(name: "White", red: 255, green: 255, blue: 255),
        Colour(name: "Soft White", red: 240, green: 240, blue: 240),
        Colour(name: "Grey", red: 236, green: 236, blue: 236),
        Colour(name: "Warm", red: 255, green: 249, blue: 230),
        Colour(name: "Yellow", red: 255, green: 225, blue: 90),
    ]

    var colour: Colour? { Self.colours.first { $0.red == red && $0.green == green && $0.blue == blue } }

    var color: UIColor {
        UIColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: CGFloat(opacity) / 100)
    }

    var uiFont: UIFont {
        let weights: [(Int, UIFont.Weight)] = [(100, .ultraLight), (200, .thin), (300, .light), (400, .regular),
                                               (500, .medium), (600, .semibold), (700, .bold), (800, .heavy), (900, .black)]
        let system = weights.min { abs($0.0 - weight) < abs($1.0 - weight) }?.1 ?? .medium
        return UIFont.systemFont(ofSize: size, weight: system)
    }
}

/// The subtitles' styles (the player's Subtitles → Style, Settings →
/// Playback → Style: one menu, `SubtitleStyleMenu`): Cue's two, locked,
/// then up to three of yours, made and changed on its Manage Styles page.
/// Yours and the one in use per profile, on the device, never synced.
final class SubtitleStyles: ObservableObject {
    static let shared = SubtitleStyles()
    static let limit = 3

    struct Style: Codable, Identifiable, Equatable {
        let id: String
        var name: String
        var look: SubtitleLook
        /// Yours: the style it was made from.
        var from: String?
    }

    /// Found in the lab (2026-12-01). Modern: a thin edge and a soft
    /// shadow, neutral white, no bar. Classic: no edge, on a 70 % black bar.
    static let builtIn: [Style] = [
        Style(id: "modern", name: "Modern", look: SubtitleLook(
            weight: 500, size: 50, red: 236, green: 236, blue: 236, tracking: 0.2, lineSpacing: 4,
            outline: 1.5, outlineOpacity: 80, shadowOpacity: 65, shadowBlur: 8)),
        Style(id: "classic", name: "Classic", look: SubtitleLook(
            weight: 500, size: 48, red: 240, green: 240, blue: 240, lineSpacing: 13, outline: 0,
            bar: 70)),
    ]

    @Published private(set) var own: [Style] = []
    @Published private(set) var currentID = "modern"
    private var profile: Int?

    private static let ownKey = "cue.subtitle.own"
    private static let currentKey = "cue.subtitle.style"

    init() {
        // Earlier tries' keys: each setting on its own, tuned styles, styles of your own.
        let defaults = UserDefaults.standard
        for key in ["font", "weight", "size", "color", "outline", "outlineOpacity", "background", "tuned", "tuned.2"] {
            defaults.removeObject(forKey: "cue.subtitle." + key)
        }
        for profile in 1...20 { defaults.removeObject(forKey: ProfileScopedDefaults.key("cue.subtitle.styles", profile)) }
    }

    var all: [Style] { loaded(); return Self.builtIn + own }

    /// Yours, for the profile up.
    var yours: [Style] { loaded(); return own }

    var current: Style { all.first { $0.id == currentID } ?? Self.builtIn[0] }

    /// What the subtitles draw: the look being changed on Manage Styles
    /// while it's open, else the one in use.
    var look: SubtitleLook { preview ?? current.look }

    /// Manage Styles' look, not yet kept.
    var preview: SubtitleLook?

    func style(_ id: String) -> Style? { all.first { $0.id == id } }

    func isOwn(_ id: String) -> Bool { loaded(); return own.contains { $0.id == id } }

    var canMake: Bool { loaded(); return own.count < Self.limit }

    func use(_ id: String) {
        guard all.contains(where: { $0.id == id }), id != currentID else { return }
        currentID = id
        save()
    }

    /// A new one of yours, now in use; nil at the limit.
    @discardableResult
    func add(name: String, look: SubtitleLook, from: String?) -> Style? {
        guard canMake else { return nil }
        let style = Style(id: UUID().uuidString, name: Self.trimmed(name) ?? nextName, look: look, from: from)
        own.append(style)
        currentID = style.id
        save()
        return style
    }

    /// The name a new one is offered: the first "Custom N" free.
    var nextName: String {
        let taken = Set(yours.map(\.name))
        return (1...).lazy.map { "Custom \($0)" }.first { !taken.contains($0) }!
    }

    /// Its look and name, and the Cue style it comes from (`from`: what
    /// deleting it falls back to).
    func update(_ id: String, _ look: SubtitleLook, name: String, from: String?) {
        guard let index = own.firstIndex(where: { $0.id == id }) else { return }
        own[index].look = look
        if let name = Self.trimmed(name) { own[index].name = name }
        if let from { own[index].from = from }
        save()
    }

    /// Names to 16 characters: five fit as Playback's Style pills.
    static let nameLimit = 16

    static func trimmed(_ name: String) -> String? {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(nameLimit))
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The one in use going: back to the style it was made from.
    func delete(_ id: String) {
        guard let style = own.first(where: { $0.id == id }) else { return }
        own.removeAll { $0.id == id }
        if currentID == id { currentID = Self.builtIn.first { $0.name == style.from }?.id ?? Self.builtIn[0].id }
        save()
    }

    // MARK: Kept

    /// Read for the profile up (a switch reads the new one's).
    private func loaded() {
        let active = ProfileScopedDefaults.activeProfileID
        guard profile != active else { return }
        profile = active
        let defaults = UserDefaults.standard
        own = defaults.data(forKey: ProfileScopedDefaults.key(Self.ownKey, active))
            .flatMap { try? JSONDecoder().decode([Style].self, from: $0) } ?? []
        var id = defaults.string(forKey: ProfileScopedDefaults.key(Self.currentKey, active)) ?? "modern"
        // Earlier tries' styles: the bar one is Classic, the rest Modern.
        if id == "clear" { id = "classic" }
        currentID = (Self.builtIn + own).contains { $0.id == id } ? id : "modern"
    }

    private func save() {
        guard let profile else { return }
        let defaults = UserDefaults.standard
        defaults.set(try? JSONEncoder().encode(own), forKey: ProfileScopedDefaults.key(Self.ownKey, profile))
        defaults.set(currentID, forKey: ProfileScopedDefaults.key(Self.currentKey, profile))
    }
}
