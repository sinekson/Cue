import SwiftUI
import Combine

final class NuvioSettingsPage: UISettingsPage {
    override func setUp() {
        watch(env.account)
        watch(env.addons)
        watch(env.progress)
        watch(env.library)
        watch(env.watched)
        watch(env.profiles)
        if let sync = NuvioSyncManager.shared { watch(sync) }
    }

    override func appeared() {
        let profiles = env.profiles
        Task { await profiles.warmAvatarCatalog() }
    }

    override func sections() -> [UISettingsSection] {
        guard case .signedIn(_, let email) = env.account.authState else {
            // Signed out: the two ways in, on the row.
            return [UISettingsSection(rows: [.actions(.init(
                id: "n.signin", title: "Account", detail: "Not signed in",
                actions: [
                    SettingsAction(title: "Sign In with Phone", icon: "qrcode") { [weak self] in self?.signIn(emailOnly: false) },
                    SettingsAction(title: "Sign In with Email", icon: "envelope") { [weak self] in self?.signIn(emailOnly: true) },
                ]))])]
        }
        let profiles = env.profiles
        var profileRows: [UISettingsRow] = profiles.profiles.map { profile in
            let active = profile.id == profiles.activeProfileID
            return .actions(.init(
                id: "n.profile.\(profile.id)",
                leading: .init(key: String(describing: profile)) { AnyView(ProfileAvatarView(profile: profile, size: 56)) },
                title: profile.name,
                detail: Self.profileDetail(profiles.notes(for: profile), pin: profile.pinEnabled),
                actions: (active ? [] : [
                    SettingsAction(title: "Switch to \(profile.name)", icon: "arrow.right.circle", key: "switch") { [weak self] in
                        self?.switchTo(profile)
                    },
                ]) + [
                    SettingsAction(title: "Edit", icon: "pencil", key: "edit") { [weak self] in
                        guard let self else { return }
                        self.host.open(UIProfileEditPage(host: self.host, profileID: profile.id))
                    },
                ]))
        }
        // A row for them all on top: Add Profile (a plus) and how many more
        // fit; at the most, the count and how to make room.
        let room = ProfileStore.maxProfiles - profiles.profiles.count
        profileRows.insert(.actions(.init(
            id: "n.profiles",
            title: profiles.canAddProfile ? "Add Profile" : "\(profiles.profiles.count) of \(ProfileStore.maxProfiles) Profiles",
            detail: !profiles.canAddProfile ? "Delete one to add another."
                : room == 1 ? "1 more can be added." : "\(room) more can be added.",
            actions: profiles.canAddProfile ? [
                SettingsAction(title: "Add Profile", icon: "plus", key: "add") { [weak self] in self?.addProfile() },
            ] : [])), at: 0)
        return [
            // The account (its email, Sync Now and Sign Out, held), then
            // what it syncs, in one card: they belong together.
            UISettingsSection(rows: [isHeld("signout")
                ? .actions(.init(id: "n.account", title: "Account", detail: "Signed out when you leave", dimmed: true,
                                 actions: [Self.undoAction("signout") { [weak self] in self?.undo("signout") }]))
                : .actions(.init(
                id: "n.account", title: "Account",
                detail: (email.isEmpty ? "Nuvio account" : email) + " · " + Self.syncState,
                actions: [
                    SettingsAction(title: "Sync Now", icon: "arrow.triangle.2.circlepath", key: "sync") {
                        Task { await NuvioSyncManager.shared?.syncNow() }
                    },
                    SettingsAction(title: "Sign Out", icon: "rectangle.portrait.and.arrow.right", danger: true, key: "signout", nudge: 2) { [weak self] in
                        guard let self else { return }
                        let account = self.env.account
                        self.hold("signout") { account.signOut() }
                    },
                ])),
                syncRow("n.addons", "Add-ons", env.addons.addons.count) { UIAddonsPage(host: $0) },
                syncRow("n.progress", "Watch Progress", env.progress.items.count) { UIWatchProgressPage(host: $0) },
                syncRow("n.library", "Library", env.library.items.count) { UILibraryPage(host: $0) },
                syncRow("n.watched", "Watched", Set(env.watched.items.values.map(\.contentID)).count) { UIWatchedPage(host: $0) },
            ]),
            // Every profile: Switch (not the active one) and Edit on its row.
            UISettingsSection(label: "Profiles", rows: profileRows),
        ]
    }

    private func syncRow(_ id: String, _ title: String, _ count: Int,
                         page: @escaping (CardSettingsController) -> UISettingsPage) -> UISettingsRow {
        .link(.init(id: id, title: title, value: count.formatted()) { [weak self] in
            guard let host = self?.host else { return }
            host.open(page(host))
        })
    }

    private func signIn(emailOnly: Bool) {
        host.present(NuvioSignInView(account: env.account, onSignedIn: { [weak self] in self?.host.dismissPresented() },
                                     emailOnly: emailOnly, onClose: { [weak self] in self?.host.dismissPresented() })
            .onExitCommand { [weak self] in self?.host.dismissPresented() })
    }

    private func addProfile() {
        host.present(NewProfileScreen(
            fromGate: false,
            onCreated: { [weak self] _, _ in self?.host.dismissPresented() },
            onCancel: { [weak self] in self?.host.dismissPresented() }
        )
        .ignoresSafeArea()
        .background(ATVBackground())
        .onExitCommand { NotificationCenter.default.post(name: .gateEditorBack, object: nil) })
    }

    private func switchTo(_ profile: UserProfile) {
        guard profile.pinEnabled else { env.profiles.setActive(profile.id); return }
        host.present(ProfilePinCheck(profile: profile) { [weak self] in
            self?.host.dismissPresented()
            self?.env.profiles.setActive(profile.id)
        } onCancel: { [weak self] in self?.host.dismissPresented() })
    }

    /// "Primary, Active · PIN"; neither: "Profile".
    static func profileDetail(_ notes: String, pin: Bool) -> String {
        let parts = [notes.isEmpty ? nil : notes, pin ? "PIN" : nil].compactMap { $0 }
        return parts.isEmpty ? "Profile" : parts.joined(separator: " · ")
    }

    private static var syncState: String {
        guard let sync = NuvioSyncManager.shared else { return "—" }
        if sync.isSyncing { return "Syncing…" }
        if sync.lastSyncError != nil { return "Sync failed" }
        guard let last = sync.lastSyncedAt else { return "Not synced yet" }
        return "Synced " + DateFormatter.settingsWhen.string(from: last)
    }
}

final class TMDBSettingsPage: UISettingsPage {
    private let key = KeyState()

    override func setUp() { watch(env.tmdb) }

    override func sections() -> [UISettingsSection] {
        let tmdb = env.tmdb
        let ownKey = tmdb.settings.trimmedAPIKey
        let effectiveKey = tmdb.effectiveAPIKey
        let fallback = ownKey.isEmpty && !effectiveKey.isEmpty ? "Using Primary's key" : nil
        let options = TMDBLanguages.options.map { SettingsOption(id: $0, label: TMDBLanguages.displayName($0)) }
        let description = "Titles, taglines and descriptions in this language where TMDB has it."
        let selection = tmdb.settings.language
        // One card: the key (its how-to while there's none), then Language.
        return [
            UISettingsSection(rows: [keyRow(.tmdb, key: ownKey, state: key, fallbackDetail: fallback) { tmdb.setAPIKey($0) }]
                              + (effectiveKey.isEmpty ? [.note(ServiceKey.tmdb.howTo)] : []) + [
                .link(.init(id: "t.language", title: "Language", description: description,
                            value: options.first { $0.id == selection }?.label, dropdown: true) { [weak self] in
                    guard let view = self?.host.view else { return }
                    SettingsDropdown.open(from: view, options, selection: selection) { tmdb.settings.language = $0 }
                }),
            ]),
        ]
    }
}

final class MDBListSettingsPage: UISettingsPage {
    private let key = KeyState()
    /// The provider lifted to move.
    private var moving: MDBListProvider? { didSet { TopBarLock.shared.locked = moving != nil; changed() } }

    override func setUp() {
        watch(env.mdblist)
        watch(MDBListUsage.shared)
    }

    override func disappeared() { moving = nil }

    override func sections() -> [UISettingsSection] {
        let mdblist = env.mdblist
        let usage = MDBListUsage.shared
        let apiKey = mdblist.settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // The key on its row; what MDBList last said of the account under it, only to read.
        var account: [UISettingsRow] = [keyRow(.mdblist, key: apiKey, state: key) { new in
            mdblist.settings.apiKey = new
            // Kept true for older Cue versions, which still read it.
            mdblist.settings.enabled = !new.isEmpty
        }]
        if apiKey.isEmpty {
            account.append(.note(ServiceKey.mdblist.howTo))
        } else {
            if let plan = usage.account, !plan.plan.isEmpty {
                account.append(.info(title: "Plan", value: plan.username.isEmpty ? plan.plan : "\(plan.username) · \(plan.plan)"))
            }
            if let snapshot = usage.snapshot {
                account.append(.info(title: "Requests Today", value: snapshot.requestsToday))
            }
        }
        // Ratings, one card: where they show on top, then the sources in
        // order (the first three on titles, the rest standing in; Move on
        // each) — only with a key (without one, IMDb's alone) and ratings on.
        let place: UISettingsRow = .choice(.init(
            id: "m.place", title: "Show Ratings", description: "Everywhere, on Details only, or nowhere.",
            options: RatingsPlace.allCases.reversed().map { SettingsOption(id: $0.rawValue, label: $0.label) },
            selection: mdblist.settings.place.rawValue) { mdblist.settings.place = RatingsPlace(rawValue: $0) ?? .everywhere })
        let providers = apiKey.isEmpty || mdblist.settings.place == .off ? [] : mdblist.settings.orderedProviders
        return [
            UISettingsSection(rows: account),
            UISettingsSection(label: "Ratings", rows: [place] + providers.enumerated().map { index, provider in
                .actions(.init(
                    id: "m.p.\(provider.id)",
                    leading: .init(key: provider.id) { AnyView(RatingMark(provider: provider).frame(height: 24)) },
                    title: provider.fullName,
                    detail: index < FixedFocusBillboardText.ratingsShown ? "Shown on titles" : "Stands in when one is missing",
                    actions: [SettingsAction(title: "Move", icon: "arrow.up.arrow.down", move: true) { [weak self] in
                        self?.moving = provider
                    }],
                    moving: moving == provider, anyMoving: moving != nil,
                    onMove: { mdblist.settings.move(provider, by: $0) },
                    onDrop: { [weak self] in self?.moving = nil }))
            }),
        ]
    }
}

final class AppearanceSettingsPage: UISettingsPage {
    /// Saved ones removed here, done when the page is left (undo in place).
    private var pending: Set<String> = [] { didSet { changed() } }

    override func disappeared() {
        for id in pending { BackgroundStore.shared.unsave(id) }
        pending = []
    }

    override func setUp() {
        watch(BackgroundStore.shared)
        watchDefaults()
    }

    private static let defaults = UserDefaults.standard
    /// A saved one's page: its bands large.

    override func sections() -> [UISettingsSection] {
        let background = BackgroundStore.shared
        let outline = FixedFocusRing.outlines
        let atLaunch = Self.defaults.string(forKey: BackgroundPicks.AtLaunch.key) ?? BackgroundPicks.AtLaunch.home.rawValue
        // Appearance and Card Outlines first (not about the background),
        // then the background: the one up large, Change at Launch, the saved ones.
        return [
            UISettingsSection(rows: [
                .choice(.init(
                    id: "a.appearance", title: "Appearance", description: "Light or dark, for Cue alone.",
                    options: AppAppearance.allCases.map {
                        SettingsOption(id: $0.rawValue, label: $0.label, detail: Self.appearanceDetail($0))
                    },
                    selection: AppAppearance.current.rawValue) { [weak self] in
                        AppAppearance.current = AppAppearance(rawValue: $0) ?? .automatic
                        self?.changed()
                    }),
                .choice(.init(
                    id: "a.outlines", title: "Card Outlines", description: "How cards are framed, at rest and in focus.",
                    options: [
                        SettingsOption(id: FixedFocusRing.Outlines.off.rawValue, label: "Off",
                                       detail: "No edges: the pictures alone."),
                        SettingsOption(id: FixedFocusRing.Outlines.low.rawValue, label: "Edges Only",
                                       detail: "A thin edge on every card, none brighter."),
                        SettingsOption(id: FixedFocusRing.Outlines.high.rawValue, label: "Edges and Focus",
                                       detail: "A thin edge on every card, a bright one in focus."),
                    ],
                    selection: outline.rawValue) { [weak self] in
                        FixedFocusRing.outlines = FixedFocusRing.Outlines(rawValue: $0) ?? .high
                        self?.changed()
                    }),
            ]),
            UISettingsSection(label: "Background", rows: [
                current(background),
                .choice(.init(
                    id: "a.launch", title: "Change at Launch", description: "What each launch brings.",
                    options: BackgroundPicks.AtLaunch.allCases.reversed()
                        .filter { $0 != .saved || !background.saved.isEmpty }
                        .map { SettingsOption(id: $0.rawValue, label: $0.label, detail: Self.launchDetail($0)) },
                    selection: atLaunch) { [weak self] in
                        Self.defaults.set($0, forKey: BackgroundPicks.AtLaunch.key)
                        self?.changed()
                    }),
            ]),
        ] + savedSection(background)
    }

    private static func appearanceDetail(_ appearance: AppAppearance) -> String {
        switch appearance {
        case .automatic: "As tvOS's Appearance setting."
        case .light: "Light, whatever tvOS is set to."
        case .dark: "Dark, whatever tvOS is set to."
        }
    }

    /// The saved ones in a card of their own: a row on top (the count,
    /// Remove All), then each.
    private func savedSection(_ background: BackgroundStore) -> [UISettingsSection] {
        let saved = background.saved
        guard !saved.isEmpty else { return [] }
        let left = saved.count - pending.count
        let header: UISettingsRow = .actions(.init(
            id: "a.savedHeader", title: left == 1 ? "1 Saved" : "\(left) Saved",
            detail: "Up to \(BackgroundPicks.savedLimit). Change at Launch can pick from them.",
            actions: [left == 0
                ? Self.undoAction("all", spelled: true, title: "Undo All") { [weak self] in self?.pending = [] }
                : SettingsAction(title: "Remove All", icon: "trash", danger: true, key: "all", spelled: true) { [weak self] in
                    self?.pending = Set(saved.map(\.id))
                }]))
        return [UISettingsSection(label: "Saved", rows: [header] + saved.map { self.saved($0, background) })]
    }

    /// The one up: its colours, how it came; Shuffle and Save on the row.
    private func current(_ background: BackgroundStore) -> UISettingsRow {
        let shown = background.shown
        let isSaved = shown.map { background.isSaved($0.id) && !pending.contains($0.id) } ?? false
        return .actions(.init(
            id: "a.background",
            leading: .init(key: shown?.id ?? "grey", size: BackgroundColours.size) { AnyView(BackgroundColours(entry: shown)) },
            title: shown?.name ?? "Grey",
            detail: Self.reason(background),
            actions: [
                SettingsAction(title: "Shuffle", icon: "shuffle", key: "shuffle") { background.another() },
            ] + (shown == nil ? [] : [
                SettingsAction(title: isSaved ? "Saved" : "Save", icon: isSaved ? "bookmark.fill" : "bookmark", key: "save") { [weak self] in
                    guard let self else { return }
                    if let id = shown?.id, self.pending.contains(id) { self.pending.remove(id) } else { background.toggleSaved() }
                },
            ])))
    }

    /// A saved one: Use (a checkmark on the one up), Remove (undo in place).
    private func saved(_ entry: BackgroundPicks.Entry, _ background: BackgroundStore) -> UISettingsRow {
        let gone = pending.contains(entry.id)
        let up = background.shown?.id == entry.id
        return .actions(.init(
            id: "a.saved.\(entry.id)",
            leading: .init(key: entry.id, size: BackgroundColours.size) { AnyView(BackgroundColours(entry: entry)) },
            title: entry.name,
            detail: gone ? "Removed" : "",
            dimmed: gone,
            actions: (gone ? [] : [
                SettingsAction(title: up ? "In Use" : "Use", icon: up ? "checkmark" : "paintbrush", key: "use") {
                    if !up { background.set(entry) }
                },
            ]) + [
                gone
                    ? SettingsAction(title: "Undo", icon: "arrow.uturn.backward", key: "remove") { [weak self] in self?.pending.remove(entry.id) }
                    : SettingsAction(title: "Remove", icon: "trash", danger: true, key: "remove") { [weak self] in self?.pending.insert(entry.id) },
            ]))
    }

    private static func reason(_ background: BackgroundStore) -> String {
        guard background.shown != nil else { return "Until a title is picked" }
        switch background.source {
        case .home: return "From Home"
        case .saved: return "From Saved"
        case .chosen: return "Chosen by you"
        }
    }

    private static func launchDetail(_ choice: BackgroundPicks.AtLaunch) -> String {
        switch choice {
        case .home: "A title on Home, a new one each launch."
        case .saved: "One of your saved ones, never twice running."
        case .never: "The one up now stays."
        }
    }
}

/// Home & Details, one card: Trailers, Auto-Advance, Hide Spoilers, Hide
/// Watched, Continue Watching Order, then Your Rows and For You (pages).
final class HomeSettingsPage: UISettingsPage {
    private static let defaults = UserDefaults.standard

    override func setUp() {
        watch(env.home)
        watch(DiscoverPins.shared)
        watchDefaults()
    }

    private func flag(_ key: String, _ fallback: Bool) -> Bool {
        Self.defaults.object(forKey: key) as? Bool ?? fallback
    }

    private func set(_ key: String) -> (Bool) -> Void {
        { [weak self] in Self.defaults.set($0, forKey: key); self?.changed() }
    }

    override func sections() -> [UISettingsSection] {
        let settings = env.home
        let trailers = !settings.heroTrailersEnabled ? "off" : settings.heroTrailerSound ? "sound" : "silent"
        // One card, by how often it's changed, the related side by side:
        // what moves, what's hidden, the rows (their pages last).
        return [UISettingsSection(rows: [
            .choice(.init(
                id: "h.trailers", title: "Trailers",
                options: [
                    SettingsOption(id: "off", label: "Off", detail: "The pictures stay still."),
                    SettingsOption(id: "silent", label: "Silent",
                                   detail: "On the billboard, Details and the cards, when you rest; muted."),
                    SettingsOption(id: "sound", label: "With Sound",
                                   detail: "On the billboard, Details and the cards, when you rest; with sound."),
                ],
                selection: trailers) { pick in
                    settings.heroTrailersEnabled = pick != "off"
                    if pick != "off" { settings.heroTrailerSound = pick == "sound" }
                }),
            .onOff(id: "h.advance", title: "Auto-Advance Billboard",
                   description: "The next title every \(Int(BillboardAutoPage.interval)) seconds.",
                   isOn: flag(BillboardAutoPage.key, true), set: set(BillboardAutoPage.key)),
            .onOff(id: "h.spoilers", title: "Hide Spoilers",
                   description: "Blurs the pictures of episodes you haven't watched, on Home and in Details.",
                   isOn: flag(DetailHideSpoilers.key, false), set: set(DetailHideSpoilers.key)),
            .onOff(id: "h.hide", title: "Hide Watched Titles",
                   description: "Watched films and finished shows stay out of the rows.",
                   isOn: flag(HomeHideWatched.key, false), set: set(HomeHideWatched.key)),
            .choice(.init(
                id: "h.order", title: "Continue Watching Order",
                options: [
                    SettingsOption(id: ContinueWatchingSortMode.recentlyWatched.rawValue, label: "Last Watched",
                                   detail: "What you watched last comes first."),
                    SettingsOption(id: ContinueWatchingSortMode.streamingStyle.rawValue, label: "In Progress First",
                                   detail: "Started titles first, next episodes after."),
                ],
                selection: settings.continueWatchingSortMode.rawValue) {
                    settings.continueWatchingSortMode = ContinueWatchingSortMode(rawValue: $0) ?? .recentlyWatched
                }),
            .link(.init(id: "h.yourRows", title: "Your Rows", description: "Your sentences from Discover, as rows on Home.",
                        value: "\(DiscoverPins.shared.all.count) of \(DiscoverPins.limit)") { [weak self] in
                guard let host = self?.host else { return }
                host.open(YourRowsSettingsPage(host: host))
            }),
            .link(.init(id: "h.forYou", title: "For You",
                        description: "What Cue learns from your watching, and why each row on Home is there.") { [weak self] in
                guard let host = self?.host else { return }
                host.open(ForYouSettingsPage(host: host))
            }),
        ])]
    }
}

/// Your Rows: Add from Discover on top (a plus to the tab; at the most,
/// the count), then each sentence in its order: Open in Discover, Move,
/// Rename, Remove (undo in place until the page is left).
private final class YourRowsSettingsPage: UISettingsPage {
    override var title: String? { "Your Rows" }
    private var moving: String? { didSet { TopBarLock.shared.locked = moving != nil; changed() } }
    private var pending: Set<String> = [] { didSet { changed() } }

    override func setUp() { watch(DiscoverPins.shared) }

    override func disappeared() {
        for id in pending { DiscoverPins.shared.remove(id) }
        pending = []
        moving = nil
    }

    override func sections() -> [UISettingsSection] {
        let pins = DiscoverPins.shared
        let rows = pins.all
        let count = rows.count - pending.count
        let room = DiscoverPins.limit - count
        let header: UISettingsRow = .actions(.init(
            id: "yr.add",
            title: room > 0 ? "Add from Discover" : "\(count) of \(DiscoverPins.limit) Rows",
            detail: room <= 0 ? "Remove one to add another."
                : rows.isEmpty ? "In Discover, Add to Home puts a sentence on Home."
                : room == 1 ? "1 more can be added." : "\(room) more can be added.",
            actions: room > 0 ? [SettingsAction(title: "Add from Discover", icon: "plus", key: "add") {
                pins.showDiscover.send()
            }] : []))
        return [UISettingsSection(rows: [header] + rows.map { pin in
            let gone = pending.contains(pin.id)
            let name = pin.rowName
            return .actions(.init(
                id: "h.pin.\(pin.id)", title: name,
                detail: gone ? "Removed" : DiscoverPins.titleCase(pin.name) == name ? "" : pin.name,
                dimmed: gone,
                actions: actions(pin, name: name, gone: gone, count: rows.count),
                moving: moving == pin.id, anyMoving: moving != nil,
                onMove: { pins.move(pin.id, by: $0) },
                onDrop: { [weak self] in self?.moving = nil }))
        })]
    }

    private func actions(_ pin: DiscoverPins.Pin, name: String, gone: Bool, count: Int) -> [SettingsAction] {
        let pins = DiscoverPins.shared
        var list: [SettingsAction] = []
        if !gone {
            list.append(SettingsAction(title: "Open in Discover", icon: "safari", key: "open") { pins.opening = pin })
            if count > 1 {
                list.append(SettingsAction(title: "Move", icon: "arrow.up.arrow.down", move: true, key: "move") { [weak self] in
                    self?.moving = pin.id
                })
            }
            list.append(SettingsAction(title: "Rename", icon: "pencil", key: "rename") { [weak self] in
                self?.host.keyboard.ask(text: name, placeholder: DiscoverPins.titleCase(pin.name)) { pins.rename(pin.id, to: $0) }
            })
        }
        list.append(gone
            ? SettingsAction(title: "Undo", icon: "arrow.uturn.backward", key: "remove") { [weak self] in self?.pending.remove(pin.id) }
            : SettingsAction(title: "Remove from Home", icon: "trash", danger: true, key: "remove") { [weak self] in
                self?.pending.insert(pin.id)
            })
        return list
    }
}

final class PlaybackSettingsPage: UISettingsPage {
    override func setUp() {
        watch(env.player)
        watch(SubtitleStyles.shared)
    }

    override func sections() -> [UISettingsSection] {
        let store = env.player
        let settings = store.settings
        let language = settings.language.isEmpty ? "Device Language"
            : PlayerSettings.languages(including: settings.language).first { $0.code == settings.language }?.name
                ?? settings.language
        let description = "For audio and subtitles. A track you pick in the player is kept."
        // Everything else is chosen in the player.
        let formatterRow: [UISettingsRow] = SourceCardStyle.current == .styled ? [
            .link(.init(id: "p.formatter", title: "AIOStreams Formatter",
                        description: "Scan a QR code on your phone to copy the Name and Description templates.",
                        value: "Get on Phone") { [weak self] in
                self?.openFormatterShare()
            }),
        ] : []
        return [UISettingsSection(rows: [
            // Many languages: a list under its button.
            .link(.init(id: "p.language", title: "Language", description: description, value: language, dropdown: true) { [weak self] in
                guard let view = self?.host.view else { return }
                SettingsDropdown.open(
                    from: view,
                    [SettingsOption(id: "", label: "Device Language")]
                        + PlayerSettings.languages(including: settings.language).map { SettingsOption(id: $0.code, label: $0.name) },
                    selection: settings.language) { store.settings.language = $0 }
            }),
            .choice(.init(
                id: "p.original", title: "Original Audio",
                options: [
                    SettingsOption(id: PlayerSettings.OriginalAudio.off.rawValue, label: "Off",
                                   detail: "Audio in your language where there is some."),
                    SettingsOption(id: PlayerSettings.OriginalAudio.anime.rawValue, label: "Anime",
                                   detail: "Anime in Japanese, the rest in your language."),
                    SettingsOption(id: PlayerSettings.OriginalAudio.all.rawValue, label: "All Titles",
                                   detail: "Every title in the language it was made in."),
                ],
                selection: settings.originalAudio.rawValue) { store.settings.originalAudio = PlayerSettings.OriginalAudio(rawValue: $0) ?? .off }),
            // How the sources read, before and while playing (from Appearance, 2026-11-23).
            .choice(.init(
                id: "p.sources", title: "Source Cards", description: "How links read when you pick a source.",
                options: [
                    SettingsOption(id: SourceCardStyle.raw.rawValue, label: "Raw",
                                   detail: "The add-on's own text, as it sends it."),
                    SettingsOption(id: SourceCardStyle.styled.rawValue, label: "Styled",
                                   detail: "Cue's clean card layout. Best with Cue's AIOStreams formatter."),
                ],
                selection: SourceCardStyle.current.rawValue) { [weak self] in
                    UserDefaults.standard.set($0, forKey: SourceCardStyle.key)
                    self?.changed()
                }),
        ] + formatterRow + [
            .onOff(id: "p.cachedOnly", title: "Only Cached Links",
                   description: "Play skips links the add-on marks as not cached. Pick one by hand to play it anyway.",
                   isOn: CachedOnly.isOn) { [weak self] in
                UserDefaults.standard.set($0, forKey: CachedOnly.key)
                self?.changed()
            },
        ]), subtitlesSection(settings, store)]
    }

    private func openFormatterShare() {
        let configureURL = env.addons.addons.first {
            $0.displayName.localizedCaseInsensitiveContains("aiostreams")
                || $0.manifestURL.localizedCaseInsensitiveContains("aiostreams")
        }?.configureURL
        host.present(AIOStreamsFormatterView(configureURL: configureURL) { [weak self] in
            self?.host.dismissPresented()
        })
    }

    /// When they show, then how they look: Style opens the player's own
    /// Style menu over a still (`SubtitleStyleScreen`).
    private func subtitlesSection(_ settings: PlayerSettings, _ store: PlayerSettingsStore) -> UISettingsSection {
        let styles = SubtitleStyles.shared
        return UISettingsSection(label: "Subtitles", rows: [
            .choice(.init(
                id: "p.subtitles", title: "Subtitles",
                options: [
                    SettingsOption(id: PlayerSettings.Subtitles.off.rawValue, label: "Off",
                                   detail: "None until you turn them on in the player."),
                    SettingsOption(id: PlayerSettings.Subtitles.auto.rawValue, label: "Auto",
                                   detail: "When the audio isn't your language; else only forced ones."),
                    SettingsOption(id: PlayerSettings.Subtitles.always.rawValue, label: "Always",
                                   detail: "In your language, whatever the audio."),
                ],
                selection: settings.subtitles.rawValue) { store.settings.subtitles = PlayerSettings.Subtitles(rawValue: $0) ?? .auto }),
            .choice(.init(
                id: "p.fileStyling", title: "File's Styling",
                options: [
                    SettingsOption(id: PlayerSettings.FileStyling.off.rawValue, label: "Off",
                                   detail: "Your style for dialogue; ASS signs stay as drawn."),
                    SettingsOption(id: PlayerSettings.FileStyling.ass.rawValue, label: "ASS Only",
                                   detail: "ASS tracks use their fonts, colours and places; others use your style."),
                    SettingsOption(id: PlayerSettings.FileStyling.all.rawValue, label: "All",
                                   detail: "ASS as authored; SRT and WebVTT keep their colours and bold."),
                ],
                selection: settings.fileStyling.rawValue) { store.settings.fileStyling = PlayerSettings.FileStyling(rawValue: $0) ?? .off }),
            .link(.init(id: "p.subtitleStyle", title: "Style", value: styles.current.name) { [weak self] in
                self?.host.present(SubtitleStyleScreen(), animated: true)
            }),
        ])
    }
}

/// Storage (every bin red): a row each for the cache and the search
/// history, its summary and Clear on it, its page one press away; then
/// what's free.
final class StorageSettingsPage: UISettingsPage {
    override func setUp() {
        watch(CacheMeter.shared)
        watch(env.search)
    }

    override func appeared() { Task { await CacheMeter.shared.measure() } }

    override func sections() -> [UISettingsSection] {
        let cache = CacheMeter.shared
        let search = env.search
        return [UISettingsSection(rows: [
            .actions(.init(id: "s.cache", title: "Cache", detail: cache.summary(" · Loads again as needed"), actions: [
                SettingsAction(title: "Show Cache", icon: "list.bullet", key: "more") { [weak self] in
                    guard let host = self?.host else { return }
                    host.open(UICachePage(host: host))
                },
                SettingsAction(title: "Clear Cache", icon: "trash", danger: true, key: "clear") { cache.clear() },
            ])),
            isHeld("search")
            ? .actions(.init(id: "s.search", title: "Search History", detail: "Cleared when you leave", dimmed: true,
                             actions: [Self.undoAction("clear") { [weak self] in self?.undo("search") }]))
            : .actions(.init(id: "s.search", title: "Search History", detail: Self.historyDetail(search),
                           actions: search.hasHistory ? [
                SettingsAction(title: "Show Search History", icon: "list.bullet", key: "more") { [weak self] in
                    guard let host = self?.host else { return }
                    host.open(UISearchHistoryPage(host: host))
                },
                SettingsAction(title: "Clear Search History", icon: "trash", danger: true, key: "clear") { [weak self] in
                    self?.hold("search") { search.clearHistory() }
                },
            ] : [])),
            .info(title: "Free on This Apple TV", value: cache.free.map(CachePage.size) ?? "—"),
        ])]
    }

    static func historyDetail(_ search: SearchViewModel) -> String {
        let searches = search.recentSearches.count, titles = search.recentTitles.count
        guard searches + titles > 0 else { return "Empty" }
        return [searches > 0 ? (searches == 1 ? "1 search" : "\(searches) searches") : nil,
                titles > 0 ? "\(titles) opened" : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

final class AboutSettingsPage: UISettingsPage {
    override func sections() -> [UISettingsSection] {
        [
            // One card: the two to press first, then what's only to read.
            UISettingsSection(rows: [
                .link(.init(id: "b.privacy", title: "Privacy", description: "Cue collects nothing about you.") { [weak self] in
                    guard let host = self?.host else { return }
                    host.open(UIPrivacyPage(host: host))
                }),
                .link(.init(id: "b.licenses", title: "Licenses & Credits",
                            description: "Free software under the GPLv3, and what it's built with.") { [weak self] in
                    guard let host = self?.host else { return }
                    host.open(UILicensesPage(host: host))
                }),
                .info(title: "Version", value: DiagnosticsService.appVersion),
                .info(title: "Source Code", value: DiagnosticsService.sourceAddress),
                .info(title: "Device", value: DiagnosticsService.deviceName),
                .info(title: "Software", value: DiagnosticsService.systemVersion),
            ]),
        ]
    }
}

final class DeveloperSettingsPage: UISettingsPage {
    private var logOn = ProbeGate.isEnabled
    private var sessionCount: Int?

    override func appeared() {
        sessionCount = CueLog.sessionCount()
        changed()
    }

    override func setUp() {
        watch(PerformanceSettingsStore.shared)
    }

    override func sections() -> [UISettingsSection] {
        let store = PerformanceSettingsStore.shared
        var log: [UISettingsRow] = [
            .onOff(id: "d.log", title: "Log", description: "What the app does, to a file here, a week at most.",
                   isOn: logOn) { [weak self] in
                self?.logOn = $0
                ProbeGate.store($0)
                self?.changed()
            },
            .link(.init(id: "d.sessions", title: "Sessions", value: sessionCount.map(String.init)) { [weak self] in
                guard let self else { return }
                self.host.open(UILogSessionsPage(host: self.host))
            }),
        ]
        if logOn {
            log.insert(.onOff(id: "d.mark", title: "Mark with Play/Pause",
                              description: "Three presses mark a moment in the log. Play/Pause plays nothing while browsing.",
                              isOn: UserDefaults.standard.bool(forKey: PlayButton.markKey)) { [weak self] in
                UserDefaults.standard.set($0, forKey: PlayButton.markKey)
                self?.changed()
            }, at: 1)
        }
        if logOn {
            log.append(.onOff(id: "d.network", title: "Read over Network",
                              description: "Anyone on your network can read the log, what you watch included.",
                              isOn: LogServer.isShared) { [weak self] in
                LogServer.shared.share($0)
                self?.changed()
            })
            if LogServer.isShared, let address = LogServer.address { log.append(.info(title: "Address", value: address)) }
        }
        var playback: [UISettingsSection] = []
        #if DEBUG
        playback.append(UISettingsSection(label: "Playback", rows: [
            .onOff(id: "d.testStream", title: "Test Stream",
                   description: "Apple's BipBop stream as a tab of its own in every source list. Nothing saved or synced.",
                   isOn: StreamEntry.testShown) { [weak self] in
                UserDefaults.standard.set($0, forKey: StreamEntry.testKey)
                self?.changed()
            },
        ]))
        #endif
        return [
            UISettingsSection(label: "Overlays", rows: [
                .choice(.init(
                    id: "d.fps", title: "Frame Rate",
                    options: [
                        SettingsOption(id: "off", label: "Off", detail: "No counter."),
                        SettingsOption(id: "compact", label: "Compact", detail: "Frames per second, top right."),
                        SettingsOption(id: "full", label: "Full", detail: "Adds frame times, CPU and memory."),
                    ],
                    selection: store.settings.frameRate.rawValue) {
                        store.settings.frameRate = PerformanceSettingsStore.FrameRate(rawValue: $0) ?? .off
                    }),
                .onOff(id: "d.hud", title: "Playback HUD", description: "Live numbers over the video: decoding, drops, bitrate.",
                       isOn: store.settings.showPlaybackHUD) { store.settings.showPlaybackHUD = $0 },
            ]),
        ] + playback + [
            UISettingsSection(label: "Log", rows: log),
        ]
    }
}

/// Shows a local QR code so the user can open Cue's AIOStreams formatter
/// templates on their phone and copy them with one tap.
private struct AIOStreamsFormatterView: View {
    let configureURL: String?
    let onClose: () -> Void
    @StateObject private var server = FormatterShareServer()

    private var status: PhoneHandoffStatus {
        if server.lastError != nil { return .error("Network unavailable") }
        if server.phoneConnected { return .connected }
        if server.address != nil { return .waiting }
        return .starting
    }

    var body: some View {
        PhoneHandoffStage(
            title: "AIOStreams Formatter for Cue",
            subtitle: "Copy Cue's official Name and Description templates on your phone, then paste them into AIOStreams.",
            qrAddress: server.address,
            displayAddress: server.displayAddress,
            status: status,
            error: server.lastError
        ) {
            VStack(alignment: .leading, spacing: 10) {
                stepRow(1, "Scan the QR code to open the templates on your phone.")
                stepRow(2, "Open AIOStreams → Formatter → Custom.")
                stepRow(3, "Tap Copy for Name and Description, paste both, and save.")
            }
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(FlatControl.restSubtle))
        } actions: {
            PhoneHandoffButton("Done", icon: "checkmark", action: onClose)
        }
        .onAppear {
            server.configureURL = configureURL
            server.start()
        }
        .onDisappear { server.stop() }
        .onExitCommand(perform: onClose)
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number).")
                .font(.system(size: 21, weight: .bold, design: .monospaced))
                .foregroundStyle(CueInk.tertiary)
            Text(text)
                .font(.system(size: 21))
                .foregroundStyle(CueInk.body)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
