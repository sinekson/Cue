import SwiftUI
import Combine

/// Every cache by kind with its size and allowance, and one clear for all
/// of it (`CacheStorage`): everything here loads again as needed.
struct CachePage: View {
    /// The total, back to Storage's row.
    let measured: (Int64) -> Void
    @State private var parts: [CacheStorage.Part] = []
    @State private var done = false
    @State private var clearing = false

    var body: some View {
        SettingsPage(title: "Cache",
                     subtitle: "Cue keeps pictures and title details on this Apple TV so pages open at once. "
                        + "Clearing them is safe: they load again as needed.") {
            SettingsSection {
                SettingsButtonRow(title: "Clear Cache",
                                  description: "Removes everything below. Your account, profiles, progress, "
                                    + "library and settings stay.",
                                  value: clearing ? "Clearing…" : (done ? Self.size(total) : nil)) {
                    clear()
                }
            }
            SettingsSection(title: "Cache") {
                SettingsInfoRows {
                    ForEach(parts) { part in
                        SettingsInfoRow(title: part.name, value: Self.value(part))
                    }
                }
            }
        }
        .task { await measure() }
    }

    private var total: Int64 { parts.reduce(0) { $0 + $1.bytes } }

    private func measure() async {
        parts = await CacheStorage.measure()
        done = true
        measured(total)
    }

    private func clear() {
        guard !clearing else { return }
        clearing = true
        Task {
            await CacheStorage.clear()
            await measure()
            clearing = false
        }
    }

    static func size(_ bytes: Int64) -> String {
        bytes == 0 ? "Empty" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }

    private static func value(_ part: CacheStorage.Part) -> String {
        guard let limit = part.limit else { return size(part.bytes) }
        let limitText = ByteCountFormatter.string(fromByteCount: limit, countStyle: .memory)
        return part.bytes == 0 ? "Empty, up to \(limitText)" : "\(size(part.bytes)) of \(limitText)"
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

// MARK: - Pieces the SwiftUI pages still draw

/// One section of Settings 2: its label, then its rows on one card, a
/// hairline between two rows unless one of them has focus or is selected.
/// Whether a page's first section has a label (Settings 2's columns
/// line up by it).
struct CardSettingsSection: View {
    /// A label's room above its card.
    static let labelRoom: CGFloat = 42
    var label: String? = nil
    /// Below the card, to the next section.
    var gap: CGFloat = 40
    let rows: [CardSettingsRow]
    var focused: FocusState<String?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label {
                Text(label)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(CueInk.tertiary)
                    .padding(.leading, CardSettingsRow.textInset)
                    .frame(height: Self.labelRoom - 12, alignment: .top)
                    .padding(.bottom, 12)
            }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        let quiet = [row, rows[index - 1]].contains { focused.wrappedValue == $0.id || $0.selected }
                        Rectangle()
                            .fill(CueInk.color(0.10))
                            .frame(height: 1)
                            .padding(.horizontal, CardSettingsRow.textInset - CardSettingsRow.plateInset)
                            .padding(.vertical, 5)
                            .opacity(quiet ? 0 : 1)
                    }
                    row.focused(focused, equals: row.id)
                }
            }
            .padding(CardSettingsRow.cardPadding)
            .background(RoundedRectangle(cornerRadius: Spotlight.cornerRadius, style: .continuous)
                .fill(CardFocusPlate.cardFill))
        }
        .padding(.bottom, gap)
        .preference(key: CardFirstLabelKey.self, value: label != nil)
    }
}

/// white plate, dark words.
struct CardSettingsRow: View {
    let id: String
    let title: String
    var description: String? = nil
    var value: String? = nil
    var chevron = false
    /// The category shown beside it (focus in its settings): the selected grey.
    var selected = false
    var reachable = true
    /// Shorter (the categories: all in view).
    var compact = false
    let action: () -> Void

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

    var body: some View {
        Button(action: action) { CardSettingsRowFace(row: self) }
            .buttonStyle(CardSettingsRowStyle())
            .disabled(!reachable)
    }
}

private struct CardSettingsRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

private struct CardSettingsRowFace: View {
    @Environment(\.isFocused) private var isFocused
    let row: CardSettingsRow

    var body: some View {
        let ink = isFocused ? Color.black : CueInk.primary
        let quiet = isFocused ? Color.black.opacity(0.6) : CueInk.body
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                Text(row.title)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(ink)
                Spacer(minLength: 24)
                if let value = row.value {
                    Text(value)
                        .font(.system(size: 24))
                        .foregroundStyle(quiet)
                }
                if row.chevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(quiet)
                }
            }
            if let description = row.description {
                Text(description)
                    .font(.system(size: 24))
                    .foregroundStyle(quiet)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, CardSettingsRow.textInset - CardSettingsRow.plateInset)
        .padding(.vertical, row.compact ? 9 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { CardFocusPlate(lit: isFocused, selected: row.selected) }
        .animation(.easeOut(duration: 0.12), value: isFocused)
    }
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
