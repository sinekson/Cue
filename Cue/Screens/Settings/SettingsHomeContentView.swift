import SwiftUI

// MARK: - Home & Details

/// The taste, laid out to fit the column without scrolling.
struct WhyTasteGrid: View {
    let saved: CueRows.Saved

    private typealias Block = (name: String, lines: [CueRows.TasteLine])

    /// The kinds with blocks (top five each), studios and networks as one;
    /// and the ones read in a line (a language or two).
    private static let blocks: [(name: String, keys: Set<String>)] = [
        ("Genres", ["g"]), ("Themes", ["k"]), ("People", ["p"]), ("Studios & Networks", ["c", "n"]),
    ]
    private static let lines: [(name: String, key: String)] = [
        ("Languages", "l"), ("Countries", "o"), ("Decades", "d"),
    ]

    var body: some View {
        let byShare = saved.taste.filter { $0.kind != nil }.sorted { $0.share > $1.share }
        let blocks: [Block] = Self.blocks.compactMap { block in
            let lines = byShare.filter { block.keys.contains($0.kind ?? "") }.prefix(6)
            return lines.isEmpty ? nil : (block.name, Array(lines))
        }
        let pairs = stride(from: 0, to: blocks.count, by: 2).map { Array(blocks[$0..<min($0 + 2, blocks.count)]) }
        VStack(alignment: .leading, spacing: 28) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                HStack(alignment: .top, spacing: 56) {
                    ForEach(pair, id: \.name) { block in
                        blockView(block).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if pair.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
            }
            let small = Self.lines.compactMap { kind -> (String, String)? in
                let found = byShare.filter { $0.kind == kind.key }.prefix(3)
                return found.isEmpty ? nil
                    : (kind.name, found.map { "\($0.label) \(Self.percent($0.share))" }.joined(separator: "  ·  "))
            }
            if !small.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(small, id: \.0) { name, value in
                        HStack(alignment: .firstTextBaseline, spacing: 16) {
                            Text(name)
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(CueInk.tertiary)
                                .frame(width: 160, alignment: .leading)
                            Text(value)
                                .font(.system(size: 24))
                                .monospacedDigit()
                                .foregroundStyle(CueInk.body)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, CardSettingsRow.textInset - CardSettingsRow.plateInset)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func blockView(_ block: Block) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(block.name)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(CueInk.tertiary)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                ForEach(block.lines, id: \.label) { line in
                    GridRow(alignment: .center) {
                        Text(line.label)
                            .font(.system(size: 24))
                            .foregroundStyle(CueInk.primary)
                            .lineLimit(1)
                            .frame(maxWidth: 240, alignment: .leading)
                        Capsule()
                            .fill(CueInk.color(0.10))
                            .frame(height: 6)
                            .overlay(alignment: .leading) {
                                GeometryReader { geo in
                                    Capsule()
                                        .fill(CueInk.body)
                                        .frame(width: max(6, geo.size.width * min(max(line.share, 0), 1)))
                                }
                            }
                            .frame(maxWidth: .infinity)
                        Text(Self.percent(line.share))
                            .font(.system(size: 24))
                            .monospacedDigit()
                            .foregroundStyle(CueInk.body)
                            .gridColumnAlignment(.trailing)
                    }
                }
            }
        }
    }

    static func percent(_ share: Double) -> String { "\(Int((share * 100).rounded())) %" }
}

// MARK: - Why These Rows' panels

// MARK: - Your rows

// MARK: - Add-ons

/// Add-ons detail helper used by UIAddonsPage.
enum AddonsCardPage {
    /// What Cue uses it for: streams, subtitles (its catalogs and show
    /// info never: Cue's own); neither, it says so.
    static func detail(_ addon: InstalledAddon) -> String {
        if AddonManager.isUnused(addon.manifest) { return "Not used by Cue: no streams" }
        let named = [addon.manifest.providesStreams ? "Streams" : nil,
                     addon.manifest.providesSubtitles ? "Subtitles" : nil].compactMap { $0 }
        return ([addon.manifest.version.map { "v\($0)" }] + [named.isEmpty ? nil : named.joined(separator: ", ")])
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// An add-on's logo, small, on the left of its row.
struct AddonLogo: View {
    let addon: InstalledAddon

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.08))
            if let logo = addon.manifest.logo {
                RemoteImage(url: logo, contentMode: .fit, maxDimension: 80, showsPlaceholder: false)
                    .padding(4)
            } else {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
        }
    }
}
