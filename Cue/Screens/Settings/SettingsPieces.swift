import SwiftUI
import Combine

/// Cache size formatter used by StorageSettingsPage, UICachePage and CacheMeter.
enum CachePage {
    static func size(_ bytes: Int64) -> String {
        bytes == 0 ? "Empty" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }
}

// MARK: - Settings 2 (UIKit, 2026-11-23)

/// Whether a page's first section has a label (Settings 2's columns line
/// up by it).
struct CardFirstLabelKey: PreferenceKey {
    static let defaultValue: Bool? = nil
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) {
        if value == nil { value = nextValue() }
    }
}

// MARK: - Shared card layout metrics

enum CardSettingsSection {
    /// A label's room above its card.
    static let labelRoom: CGFloat = 42
}

enum CardSettingsRow {
    /// A focus plate from the card's edge: its corners concentric with the
    /// card's (22 − 6 = 16).
    static let plateInset: CGFloat = 6
    /// A plate past its row, above and below: half the gap between two
    /// rows, so it covers the hairlines beside it.
    static let plateBleed: CGFloat = 6
    /// A card's padding round its rows: the plates' inset, and room for a
    /// first or last plate's bleed.
    static var cardPadding: EdgeInsets {
        EdgeInsets(top: plateInset + plateBleed, leading: plateInset,
                   bottom: plateInset + plateBleed, trailing: plateInset)
    }
    /// The words from the card's edge (Upcoming's).
    static let textInset: CGFloat = 24
}

@MainActor
final class CacheMeter: ObservableObject {
    static let shared = CacheMeter()
    @Published private(set) var parts: [CacheStorage.Part]?
    @Published private(set) var free: Int64?
    @Published private(set) var clearing = false

    func measure() async {
        parts = await CacheStorage.measure()
        free = CacheStorage.available()
    }

    func clear() {
        guard !clearing else { return }
        clearing = true
        Task {
            await CacheStorage.clear()
            await measure()
            clearing = false
        }
    }

    func summary(_ tail: String) -> String {
        if clearing { return "Clearing…" }
        guard let parts else { return "Measuring…" }
        return CachePage.size(parts.reduce(0) { $0 + $1.bytes }) + tail
    }
}
