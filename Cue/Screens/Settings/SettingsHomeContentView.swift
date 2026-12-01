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

/// Settings 2's Add-ons, one page: Add Add-on and Refresh on top, then
/// the add-ons in source order, each a row with its actions on it
/// (`ActionListRow`): Configure (when it has settings), Turn Off / On,
/// Move, Rename, Remove. No add-on page, no Edit mode.
struct AddonsCardPage: View {
    @EnvironmentObject private var addonManager: AddonManager
    @State private var moving: String?
    @State private var adding = false
    @State private var configuring: InstalledAddon?
    @State private var removing: InstalledAddon?
    @State private var keyboard: KeyboardRequest?
    @State private var refreshing = false
    @State private var failed = 0
    @AppStorage("cue.addons.refreshedAt") private var refreshedAt: Double = 0

    private var refreshValue: String {
        if refreshing { return "Refreshing…" }
        if failed > 0 { return failed == 1 ? "1 didn't answer" : "\(failed) didn't answer" }
        guard refreshedAt > 0 else { return "Not yet" }
        return DateFormatter.settingsWhen.string(from: Date(timeIntervalSince1970: refreshedAt))
    }

    var body: some View {
        SettingsPage(title: "Add-ons") {
            SettingsSection {
                SettingsButtonRow(title: "Add Add-on", description: "From your phone, with its link.") { adding = true }
                SettingsButtonRow(title: "Refresh Add-ons", value: refreshValue) {
                    guard !refreshing else { return }
                    refreshing = true
                    Task {
                        failed = await addonManager.refreshManifests(bypassCache: true)
                        refreshing = false
                        if failed == 0 { refreshedAt = Date().timeIntervalSince1970 }
                    }
                }
            }
            .disabled(moving != nil)
            if !addonManager.addons.isEmpty {
                SettingsSection(title: "Higher Ones Come First for Sources") {
                    ForEach(Array(addonManager.addons.enumerated()), id: \.element.id) { index, addon in
                        ActionListRow(
                            id: addon.id,
                            leading: AnyView(AddonLogo(addon: addon)),
                            title: addon.displayName,
                            detail: Self.detail(addon),
                            dimmed: !addon.enabled,
                            actions: actions(addon),
                            moving: moving == addon.id,
                            anyMoving: moving != nil,
                            onMoveStep: { addonManager.move(addon, to: index + $0) },
                            onDrop: { moving = nil })
                    }
                }
            }
        }
        .onChange(of: moving) { _, now in TopBarLock.shared.locked = now != nil }
        .onDisappear { TopBarLock.shared.locked = false }
        .background(KeyboardPresenter(request: $keyboard).frame(width: 1, height: 1))
        .fullScreenCover(isPresented: $adding) {
            AddonPhoneAddView(addonManager: addonManager) { adding = false }
        }
        .fullScreenCover(item: $configuring) { addon in
            AddonPhoneAddView(addonManager: addonManager, configuring: addon) { configuring = nil }
        }
        .alert("Remove \(removing?.displayName ?? "")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) {
                if let removing { addonManager.remove(removing) }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("It's removed from this device and your account. You can add it back later with its link.")
        }
    }

    private func actions(_ addon: InstalledAddon) -> [SettingsAction] {
        var list: [SettingsAction] = []
        if addon.configureURL != nil {
            list.append(SettingsAction(title: "Configure", icon: "gearshape") { configuring = addon })
        }
        list.append(SettingsAction(title: addon.enabled ? "Turn Off" : "Turn On",
                                   icon: addon.enabled ? "eye.slash" : "eye", key: "toggle") {
            addonManager.setEnabled(addon, !addon.enabled)
        })
        if addonManager.addons.count > 1 {
            list.append(SettingsAction(title: "Move", icon: "arrow.up.arrow.down", move: true) { moving = addon.id })
        }
        list.append(SettingsAction(title: "Rename", icon: "pencil") {
            keyboard = KeyboardRequest(text: addon.displayName, placeholder: addon.manifest.name) {
                addonManager.rename(addon, to: $0)
            }
        })
        list.append(SettingsAction(title: "Remove", icon: "trash", danger: true) { removing = addon })
        return list
    }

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
