import SwiftUI

/// A locked profile's PIN, full screen; `onUnlocked` once it's right.
struct ProfilePinCheck: View {
    @EnvironmentObject private var profiles: ProfileStore
    let profile: UserProfile
    let onUnlocked: () -> Void
    let onCancel: () -> Void

    var body: some View {
        PinEntryView(
            title: "Enter PIN",
            subtitle: profile.name,
            onSubmit: { pin in
                let outcome = await profiles.verifyPin(id: profile.id, pin: pin)
                if outcome.unlocked {
                    onUnlocked()
                    return nil
                }
                if outcome.retryAfterSeconds > 0 {
                    return "Too many attempts. Try again in \(outcome.retryAfterSeconds)s."
                }
                return outcome.message ?? "Incorrect PIN"
            },
            onCancel: onCancel
        )
    }
}

/// The profile page's header: a card in a deep shade of the profile's
/// colour (dark always: words on it white), the avatar large, the name and
/// what applies beside it. Not focusable: it shows what you pick.
struct ProfileEditHeader: View {
    let profile: UserProfile
    let notes: String
    var avatarSize: CGFloat = 150
    /// The top of a card (the avatar picker's): only the top corners round.
    var topOnly = false

    var body: some View {
        HStack(spacing: 32) {
            ProfileAvatarView(profile: profile, size: avatarSize)
            VStack(alignment: .leading, spacing: 6) {
                Text(profile.name)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
                if !notes.isEmpty {
                    Text(notes)
                        .font(.system(size: 24))
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            UnevenRoundedRectangle(topLeadingRadius: Spotlight.cornerRadius,
                                   bottomLeadingRadius: topOnly ? 0 : Spotlight.cornerRadius,
                                   bottomTrailingRadius: topOnly ? 0 : Spotlight.cornerRadius,
                                   topTrailingRadius: Spotlight.cornerRadius, style: .continuous)
                .fill(Self.shade(profile.avatarColorHex))
        }
        .animation(.easeOut(duration: 0.25), value: profile.avatarColorHex)
    }

    /// The colour's deep shade: its hue, a little less saturated, dark.
    static func shade(_ hex: String) -> Color {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(Color(profileHex: hex)).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: h, saturation: s * 0.75, brightness: 0.26)
    }
}

/// Avatar catalog grouping helper used by the UIKit avatar pickers.
enum AvatarChoices {
    /// The catalog's kinds in its order.
    static func groups(_ catalog: [AvatarCatalogItem]) -> [(name: String, items: [AvatarCatalogItem])] {
        var order: [String] = []
        var byKind: [String: [AvatarCatalogItem]] = [:]
        for item in catalog {
            if byKind[item.category] == nil { order.append(item.category) }
            byKind[item.category, default: []].append(item)
        }
        return order.map { (name: $0.capitalized, items: byKind[$0] ?? []) }
    }
}

/// A PIN change's steps, full screen (`ProfilePinEntry`).
enum ProfilePinStep: Identifiable {
    case set, current(thenNew: Bool), new(current: String)
    var id: String {
        switch self {
        case .set: return "set"
        case .current(let thenNew): return "current-\(thenNew)"
        case .new: return "new"
        }
    }
}

/// The PIN pad for a step: Set, Change (the current one, then the new),
/// Remove (the current one). Done: `step` to nil.
struct ProfilePinEntry: View {
    @EnvironmentObject private var profiles: ProfileStore
    let profile: UserProfile
    let current: ProfilePinStep
    @Binding var step: ProfilePinStep?

    var body: some View {
        ZStack {
            ATVBackground()
            switch current {
            case .set, .new:
                PinEntryView(title: "Choose a 4-digit PIN", subtitle: profile.name, onSubmit: { pin in
                    var old: String?
                    if case .new(let value) = current { old = value }
                    switch await profiles.setPin(id: profile.id, pin: pin, currentPin: old) {
                    case .success: step = nil; return nil
                    case .currentPinRequired: return "This profile already has a PIN."
                    case .failure(let message): return message
                    }
                }, onCancel: { step = nil })
                .id(current.id)
            case .current(let thenNew):
                PinEntryView(title: "Enter the current PIN", subtitle: profile.name, onSubmit: { pin in
                    if thenNew {
                        let outcome = await profiles.verifyPin(id: profile.id, pin: pin)
                        guard outcome.unlocked else { return outcome.message ?? "Incorrect PIN" }
                        step = .new(current: pin)
                        return nil
                    }
                    if await profiles.clearPin(id: profile.id, currentPin: pin) { step = nil; return nil }
                    return "Incorrect PIN, or it couldn't be removed."
                }, onCancel: { step = nil })
                .id(current.id)
            }
        }
    }
}

/// Watched helpers used by UIWatchedPage.
@MainActor
enum WatchedSettingsPage {
    /// One title: a film, or a show's watched episodes.
    struct Entry: Identifiable {
        let id: String
        let items: [WatchedItem]
        var isShow: Bool { items.contains { $0.episode != nil } }
        var latest: Date { items.map(\.watchedAt).max() ?? .distantPast }
        var type: String {
            let type = items.first?.contentType ?? ""
            return type.isEmpty ? (isShow ? "series" : "movie") : type
        }
    }

    /// Names Continue Watching or the library already know.
    static func knownNames(progress: ProgressStore, library: LibraryStore) -> [String: String] {
        var known: [String: String] = [:]
        for item in progress.items.values where !item.name.isEmpty { known[item.metaID] = item.name }
        for item in library.items.values where !item.name.isEmpty { known[item.id] = item.name }
        return known
    }

    /// Each title's record as it comes: the add-on's, else TMDB's.
    static func resolveMetas(_ wanted: [(String, String)], addonManager: AddonManager,
                             found: @MainActor (String, MetaItem) -> Void) async {
        let addons = Dictionary(wanted.map { ($0.0, addonManager.metaAddons(for: $0.1, id: $0.0).first) },
                                uniquingKeysWith: { first, _ in first })
        await withTaskGroup(of: (String, MetaItem?).self) { group in
            for (id, type) in wanted {
                let addon = addons[id] ?? nil
                group.addTask {
                    if let addon, let meta = try? await StremioAPI.meta(addon: addon, type: type, id: id),
                       !meta.name.isEmpty {
                        return (id, meta)
                    }
                    return (id, await TMDBService.metaItem(imdbID: id, type: type))
                }
            }
            for await (id, meta) in group {
                if let meta { await found(id, meta) }
            }
        }
    }
}

/// Formatting helper used by UIWatchProgressPage.
enum WatchProgressPage {
    /// "S1:E1, 14:43 of 25:00, 14 Oct 2026"; a film without the episode.
    static func detail(of item: WatchProgress) -> String {
        var parts = ["\(clock(item.positionSeconds)) of \(clock(item.durationSeconds))",
                     item.updatedAt.formatted(.dateTime.day().month(.abbreviated).year())]
        if let season = item.season, let episode = item.episode {
            parts.insert("S\(season):E\(episode)", at: 0)
        }
        return parts.joined(separator: ", ")
    }

    /// "14:43", "1:02:09".
    private static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        let minutes = String(format: "%02d", total / 60 % 60), rest = String(format: "%02d", total % 60)
        return total >= 3600 ? "\(total / 3600):\(minutes):\(rest)" : "\(total / 60):\(rest)"
    }
}

// MARK: - Shared pieces

