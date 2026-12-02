import SwiftUI
import Combine

/// A PIN's steps over everything (set, check the current, a new one),
/// gone when they are.
private struct ProfilePinFlow: View {
    let profile: UserProfile
    @State var step: ProfilePinStep?
    let onDone: () -> Void

    var body: some View {
        Group {
            if let step { ProfilePinEntry(profile: profile, current: step, step: $step) } else { Color.clear }
        }
        .onChange(of: step == nil) { _, done in if done { onDone() } }
    }
}

/// A profile: its top row (the avatar to press for its page, the name,
/// Switch and Delete), Name, the PIN, Use Primary's Add-ons; then Copy
/// Settings in place (from whom, which parts, Copy).
final class UIProfileEditPage: UISettingsPage {
    private let profileID: Int
    /// Over the gate: no Switch row (picking switches).
    private let fromGate: Bool
    private var copy: ProfileSetupCopy?
    private var copying = false

    init(host: CardSettingsController, profileID: Int, fromGate: Bool = false) {
        self.profileID = profileID
        self.fromGate = fromGate
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { "Edit Profile" }
    override func setUp() { watch(env.profiles) }

    override func appeared() {
        let profiles = env.profiles
        Task { await profiles.loadAvatarCatalog() }
    }

    override func sections() -> [UISettingsSection] {
        let profiles = env.profiles
        guard let profile = profiles.profiles.first(where: { $0.id == profileID }) else { return [] }
        let primary = profile.id == 1
        let active = profile.id == profiles.activeProfileID
        let notes = profiles.notes(for: profile)
        let env = env
        var actions: [SettingsAction] = []
        if !active, !fromGate {
            actions.append(SettingsAction(title: "Switch to This Profile", icon: "arrow.right.circle", key: "switch") { [weak self] in
                self?.switchTo(profile)
            })
        }
        let deleting = isHeld("delete")
        if deleting {
            actions = [Self.undoAction("delete") { [weak self] in self?.undo("delete") }]
        } else if !primary {
            actions.append(SettingsAction(title: "Delete Profile", icon: "trash", danger: true, key: "delete") { [weak self] in
                self?.hold("delete") { profiles.delete(id: profile.id) }
            })
        }
        var rows: [UISettingsRow] = [
            .profile(.init(id: "pe.header", key: "\(profile.avatarColorHex)|\(profile.avatarID ?? "")|\(profile.name)",
                           title: profile.name, detail: deleting ? "Deleted when you leave" : notes, dimmed: deleting,
                           avatar: { env.wrap(ProfileAvatarView(profile: profile, size: UISettingsAvatarButton.size)) },
                           onAvatar: { [weak self] in
                               guard let self, !self.isHeld("delete") else { return }
                               self.host.open(UIProfileAvatarPage(host: self.host, profileID: profile.id))
                           },
                           actions: actions)),
            .link(.init(id: "pe.name", title: "Name", value: profile.name, chevron: false) { [weak self] in
                self?.host.keyboard.ask(text: profile.name, placeholder: "Profile name") { name in
                    let name = name.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { profiles.rename(id: profile.id, to: name) }
                }
            }),
        ]
        // One PIN row, its actions spelled on it (two lit rows were before).
        rows.append(.actions(.init(
            id: "pe.pin", title: "PIN",
            detail: profile.pinEnabled ? "Asked before \(profile.name) opens." : "A 4-digit PIN before \(profile.name) opens.",
            actions: profile.pinEnabled ? [
                SettingsAction(title: "Change", icon: "pencil", key: "pinChange", spelled: true) { [weak self] in
                    self?.pin(profile, .current(thenNew: true))
                },
                SettingsAction(title: "Remove", icon: "trash", key: "pinRemove", spelled: true) { [weak self] in
                    self?.pin(profile, .current(thenNew: false))
                },
            ] : [
                SettingsAction(title: "Set PIN", icon: "lock", key: "pinSet", spelled: true) { [weak self] in
                    self?.pin(profile, .set)
                },
            ])))
        if !primary {
            rows.append(.onOff(id: "pe.primaryAddons", title: "Use Primary's Add-ons",
                               description: "Its add-ons instead of its own, kept in step.",
                               isOn: profile.usesPrimaryAddons) { profiles.setUsesPrimaryAddons(id: profile.id, $0) })
        }
        var sections = [UISettingsSection(rows: rows)]
        if profiles.profiles.count > 1 { sections.append(copySection(profile)) }
        return sections
    }

    /// Another profile's settings into this one, once: from whom (pills,
    /// a list past three, nothing with one), which parts (each On / Off), the
    /// keys' rule when keys go too, then Copy (Undo until the page is left).
    private func copySection(_ target: UserProfile) -> UISettingsSection {
        let profiles = env.profiles
        let sources = profiles.profiles.filter { $0.id != target.id }
        let copy = copy ?? ProfileSetupCopy(source: sources.first?.id ?? 1, target: target.id)
        let from = sources.first { $0.id == copy.source }?.name ?? ""
        let options = sources.map { SettingsOption(id: "\($0.id)", label: $0.name) }
        let pick: (String) -> Void = { [weak self] id in
            var next = copy
            next.source = Int(id) ?? next.source
            self?.copy = next
            self?.changed()
        }
        // One other profile: no choice to show (the Copy row names it).
        var rows: [UISettingsRow] = options.count < 2 ? [] : [
            options.count <= 3
                ? .choice(.init(id: "cp.from", title: "From", options: options, selection: "\(copy.source)", onPick: pick))
                : .link(.init(id: "cp.from", title: "From", value: from, dropdown: true) { [weak self] in
                    guard let view = self?.host.view else { return }
                    SettingsDropdown.open(from: view, options, selection: "\(copy.source)", onPick: pick)
                }),
        ]
        rows += [
            toggle("cp.tv", "TV Settings", "Cue's and NuvioTV's look, playback, subtitles and more.", copy, \.tv),
            toggle("cp.mobile", "Mobile Settings", "Nuvio Mobile's look, cards, playback and notifications.", copy, \.mobile),
            toggle("cp.desktop", "Desktop Settings", "Nuvio Desktop's look, cards, playback and notifications.", copy, \.desktop),
            toggle("cp.keys", "API Keys", "TMDB, MDBList, debrid, AnimeSkip and IntroDB; no sign-ins.", copy, \.keys),
        ]
        if copy.keys {
            rows.append(.onOff(id: "cp.replace", title: "Replace \(target.name)'s Keys",
                               description: "Keys only \(target.name) has are always kept.", isOn: copy.replaceKeys) { [weak self] on in
                var next = copy
                next.replaceKeys = on
                self?.copy = next
                self?.changed()
            })
        }
        let held = isHeld("copy")
        rows.insert(.actions(.init(
            id: "cp.copy",
            title: copying ? "Copying…" : "Copy from \(from) to \(target.name)",
            detail: held ? "Copied when you leave" : copy.isEmpty ? "Choose something to copy."
                : "Once: later changes stay separate.",
            actions: copying || (copy.isEmpty && !held) ? [] : [held
                ? Self.undoAction("copy", spelled: true) { [weak self] in self?.undo("copy") }
                : SettingsAction(title: "Copy", icon: "doc.on.doc", key: "copy", spelled: true) { [weak self] in
                    self?.hold("copy") { [weak self] in
                        guard let self, let current = self.copy else { return }
                        self.run(current)
                    }
                },
            ])), at: 0)
        return UISettingsSection(label: "Copy Settings", rows: rows)
    }

    private func toggle(_ id: String, _ title: String, _ description: String, _ copy: ProfileSetupCopy,
                        _ part: WritableKeyPath<ProfileSetupCopy, Bool>) -> UISettingsRow {
        .onOff(id: id, title: title, description: description, isOn: copy[keyPath: part]) { [weak self] on in
            var next = copy
            next[keyPath: part] = on
            self?.copy = next
            self?.changed()
        }
    }

    private func run(_ copy: ProfileSetupCopy) {
        copying = true
        changed()
        let profiles = env.profiles
        Task { [weak self] in
            let failure = await profiles.copySetup(copy)
            if let self {
                self.copying = false
                self.changed()
            }
            if let failure {
                ToastCenter.shared.show(failure, icon: "exclamationmark.triangle")
            } else {
                ToastCenter.shared.show("Settings copied", icon: "checkmark")
            }
        }
    }

    private func pin(_ profile: UserProfile, _ step: ProfilePinStep) {
        host.present(ProfilePinFlow(profile: profile, step: step) { [weak self] in self?.host.dismissPresented() })
    }

    private func switchTo(_ profile: UserProfile) {
        let profiles = env.profiles
        guard profile.pinEnabled else { profiles.setActive(profile.id); return }
        host.present(ProfilePinCheck(profile: profile) { [weak self] in
            self?.host.dismissPresented()
            profiles.setActive(profile.id)
        } onCancel: { [weak self] in self?.host.dismissPresented() })
    }
}

/// What a new profile is made of, kept until Create (nothing exists on the
/// account before: backing out leaves nothing behind).
@MainActor
final class NewProfileDraft {
    var name = ""
    var avatarID: String?
    /// nil: the free slot's colour.
    var colorHex: String?
    var pin: String?
    /// The titles it starts with, each a Love.
    var loves: [MetaItem] = []
    /// A profile whose settings it starts from (nil: fresh).
    var copyFrom: Int?
    /// What comes across from it (Copy Settings' parts): all of it by
    /// default, keys too (a profile with no TMDB key has no Home).
    var parts: ProfileSetupCopy = {
        var parts = ProfileSetupCopy(source: 0, target: 0)
        parts.keys = true
        return parts
    }()

    /// The parts copied, in words ("TV, Keys"; "Everything"; "Nothing").
    var partsSummary: String {
        let names = [(parts.tv, "TV"), (parts.mobile, "Mobile"), (parts.desktop, "Desktop"), (parts.keys, "Keys")]
            .filter(\.0).map(\.1)
        return names.count == 4 ? "Everything" : names.isEmpty ? "Nothing" : names.joined(separator: ", ")
    }
    var askedName = false

    /// The colour `addProfile` will give it (the first free slot's).
    func slotColour(_ profiles: ProfileStore) -> String {
        let used = Set(profiles.profiles.map(\.id))
        let id = (1...ProfileStore.maxProfiles).first { !used.contains($0) } ?? 1
        return ProfileStore.avatarColors[(id - 1) % ProfileStore.avatarColors.count]
    }

    func preview(_ profiles: ProfileStore) -> UserProfile {
        UserProfile(id: -1, name: name.isEmpty ? "New Profile" : name,
                    avatarColorHex: colorHex ?? slotColour(profiles), avatarID: avatarID)
    }
}

/// A new profile, a screen at a time, laid out as every page (the
/// controller draws where you are, the question, the profile so far and the
/// buttons): name, avatar, what it likes, whose settings to start from,
/// then a summary to check (each row back to its step) with the PIN, and
/// Create. The choices stay in the draft until then, so backing out leaves
/// nothing behind.
final class UINewProfilePage: UISettingsPage {
    private enum Step { case name, avatar, taste, copy, pin, summary }
    /// The wizard's cards (the summary, what comes across): centred.
    static let cardWidth = CardSettingsController.summaryWidth

    private let draft = NewProfileDraft()
    private let fromGate: Bool
    private let onCreated: (UserProfile) -> Void
    private var step = Step.name
    private var creating = false
    private var titles: [MetaItem] = []
    private var tasteLoaded = false
    /// Opened from the summary: picking goes back there.
    private var reviewing = false

    init(host: CardSettingsController, fromGate: Bool, onCreated: @escaping (UserProfile) -> Void) {
        self.fromGate = fromGate
        self.onCreated = onCreated
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { "New Profile" }
    override func setUp() { watch(env.profiles) }

    /// A step with nothing to press on the page (the name, the PIN) leaves
    /// focus to its buttons: the page holding it, unseen, as Settings'
    /// pages do, trapped it (it reaches past the buttons).
    override var canBecomeFocused: Bool { false }

    /// The screens it has: Start From needs another profile and an account.
    private var steps: [Step] {
        let profiles = env.profiles
        var steps: [Step] = [.name, .avatar, .taste]
        if profiles.accountAvailable, !profiles.profiles.isEmpty { steps.append(.copy) }
        if profiles.accountAvailable { steps.append(.pin) }
        return steps + [.summary]
    }

    override func appeared() {
        let profiles = env.profiles
        Task { await profiles.loadAvatarCatalog() }
        loadTaste()
        changed()
        guard !draft.askedName else { return }
        draft.askedName = true
        // Keys and language come along by default: a profile with no TMDB
        // key has no Home. "Start Fresh" starts it bare.
        if profiles.accountAvailable, profiles.profiles.contains(where: { $0.id == 1 }) { draft.copyFrom = 1 }
        askName()
    }

    // MARK: Moving

    private func go(to next: Step, ask: Bool = true) {
        step = next
        if next == .summary { reviewing = false }
        UIView.performWithoutAnimation { alpha = 0 }
        reset()
        host.setWizardLayout(next == .summary ? .summary : .plain)
        changed()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            UIView.animate(withDuration: Motion.fadeDuration) { self.alpha = 1 }
            self.host.refocusPage(buttons: next == .summary)
        }
        if next == .name && ask { askName() } else { host.setChromeHidden(false) }
    }

    /// On to the next step, or back to the summary it was opened from.
    private func next() {
        if reviewing { go(to: .summary); return }
        let all = steps
        guard let i = all.firstIndex(of: step), i + 1 < all.count else { return }
        go(to: all[i + 1])
    }

    /// From the summary to a step, coming back once it's done.
    private func review(_ target: Step) {
        go(to: target)
        reviewing = true
    }

    override func handleBack() -> Bool {
        guard !creating else { return true }
        if reviewing { go(to: .summary); return true }
        let all = steps
        guard let i = all.firstIndex(of: step), i > 0 else { return false }
        go(to: all[i - 1], ask: false)
        return true
    }

    // MARK: The name

    /// The keyboard at once, nothing of the name's screen under it as it
    /// comes in; the screen shows only if the keyboard goes with a name
    /// kept (Change Name, Continue).
    private func askName() {
        host.setChromeHidden(true)
        host.keyboard.ask(text: draft.name, placeholder: "Profile name") { [weak self] text in
            guard let self, self.step == .name else { return }
            let name = text.trimmingCharacters(in: .whitespaces)
            if name.isEmpty {
                // Nothing typed, nothing before: no profile after all.
                if self.draft.name.isEmpty {
                    NotificationCenter.default.post(name: .gateEditorBack, object: nil)
                } else {
                    self.host.setChromeHidden(false)
                }
                return
            }
            self.draft.name = name
            self.next()
        }
    }

    // MARK: The titles

    /// A mix to like from: the best-known titles of the last twelve years
    /// in each kind of film and show (TMDB's discover by votes), a few
    /// each, films and shows taking turns, the kinds spread along the row
    /// (popular alone was this week's few, mostly one kind).
    private static let lanes: [(movie: Bool, query: [String: String])] = [
        (true, ["with_genres": "28"]),                                   // action
        (false, ["with_genres": "18"]),                                  // drama
        (true, ["with_genres": "35"]),                                   // comedy
        (false, ["with_genres": "80"]),                                  // crime
        (true, ["with_genres": "878"]),                                  // sci-fi
        (false, ["with_genres": "16", "with_original_language": "ja"]),  // anime
        (true, ["with_genres": "27"]),                                   // horror
        (false, ["with_genres": "35"]),                                  // comedy
        (true, ["with_genres": "16"]),                                   // animation
        (false, ["with_genres": "10765"]),                               // sci-fi & fantasy
        (true, ["with_genres": "10749"]),                                // romance
        (false, ["with_genres": "9648"]),                                // mystery
        (true, ["with_genres": "53"]),                                   // thriller
        (false, ["with_genres": "10759"]),                               // action & adventure
        (true, ["with_genres": "18"]),                                   // drama
        (false, ["with_genres": "99"]),                                  // documentary
        (true, ["with_genres": "14"]),                                   // fantasy
        (false, ["with_genres": "10751"]),                               // family
        (true, ["with_genres": "99"]),                                   // documentary
        (true, ["with_genres": "10751"]),                                // family
    ]

    private func loadTaste() {
        guard !tasteLoaded else { return }
        let since = "\(Calendar.current.component(.year, from: Date()) - 12)-01-01"
        Task { [weak self] in
            let lists = await withTaskGroup(of: (Int, [MetaItem]).self) { group in
                for (index, lane) in Self.lanes.enumerated() {
                    group.addTask {
                        var query = lane.query
                        query["sort_by"] = "vote_count.desc"
                        query[lane.movie ? "primary_release_date.gte" : "first_air_date.gte"] = since
                        let list = await TMDBService.cueList(lane.movie ? "/discover/movie" : "/discover/tv",
                                                             query: query, isMovie: lane.movie, limit: 8)
                        return (index, list.titles.map(\.item))
                    }
                }
                var lists = Array(repeating: [MetaItem](), count: Self.lanes.count)
                for await (index, items) in group { lists[index] = items }
                return lists
            }
            // Two rounds along the lanes: each lane's best not taken yet.
            var seen = Set<String>(), mixed: [MetaItem] = []
            for _ in 0..<2 {
                for list in lists {
                    guard let item = list.first(where: { !seen.contains($0.id) }) else { continue }
                    seen.insert(item.id)
                    mixed.append(item)
                }
            }
            self?.titles = mixed
            self?.tasteLoaded = true
            self?.changed()
        }
    }

    // MARK: The screens

    private func spelled(_ title: String, _ key: String, _ action: @escaping () -> Void) -> SettingsAction {
        SettingsAction(title: title, icon: "", key: key, spelled: true, action: action)
    }

    /// A profile (or the draft) as a round tile's face.
    private func face(_ profile: UserProfile) -> UISettingsRow.Tile.Face {
        if let url = env.profiles.avatarURL(for: profile) { return .avatar(url: url, name: profile.name) }
        return .colour(hex: profile.avatarColorHex, initial: profile.initial)
    }

    private func posters(_ id: String, _ label: String?, _ items: [MetaItem], picked: Set<String>) -> UISettingsSection {
        UISettingsSection(rows: [.posters(.init(id: id, title: label, items: items.map { item in
            .init(id: item.id, title: item.name,
                  detail: item.type == "movie" ? "Movie" : "Series",
                  poster: item.poster, on: picked.contains(item.id)) { [weak self] in
                guard let self else { return }
                if self.draft.loves.contains(where: { $0.id == item.id }) {
                    self.draft.loves.removeAll { $0.id == item.id }
                } else {
                    self.draft.loves.append(item)
                }
                self.changed()
            }
        }))], bare: true)
    }

    override func sections() -> [UISettingsSection] {
        let profiles = env.profiles
        let all = steps
        let index = all.firstIndex(of: step) ?? 0
        let name = draft.name
        let who = name.isEmpty ? "it" : name
        func chrome(_ heading: String, _ line: String?, _ buttons: [SettingsAction] = []) {
            host.setChrome(heading, line, step: index, count: all.count)
            host.setButtons(buttons)
            host.setPreview(step == .name ? nil : draft.preview(profiles))
        }
        switch step {
        case .name:
            chrome("What's your name?", "It's how this profile shows on Who's Watching.", name.isEmpty
                ? [spelled("Enter a Name", "name") { [weak self] in self?.askName() }]
                : [spelled("Change Name", "name") { [weak self] in self?.askName() },
                   spelled("Continue", "go") { [weak self] in self?.next() }])
            return []

        case .avatar:
            chrome("Pick an avatar", "Select one to go on.")
            let preview = draft.preview(profiles)
            // The preview follows focus; Select keeps it and goes on.
            func show(hex: String?, avatar: String?) {
                var shown = preview
                if let hex { shown.avatarColorHex = hex }
                shown.avatarID = avatar
                host.setPreview(shown)
            }
            let colours = ProfileStore.avatarColors.map { hex in
                UISettingsRow.Tile(id: "c." + hex, face: .colour(hex: hex, initial: preview.initial),
                                   chosen: draft.avatarID == nil && preview.avatarColorHex.uppercased() == hex.uppercased(),
                                   onFocus: { show(hex: hex, avatar: nil) }) { [weak self] in
                    self?.draft.colorHex = hex
                    self?.draft.avatarID = nil
                    self?.next()
                }
            }
            let kinds = AvatarChoices.groups(profiles.avatarCatalog).map { group in
                (name: group.name, tiles: group.items.map { item in
                    UISettingsRow.Tile(id: "a." + item.id, face: .avatar(url: item.imageURL, name: item.displayName),
                                       chosen: draft.avatarID == item.id,
                                       onFocus: { show(hex: nil, avatar: item.id) }) { [weak self] in
                        self?.draft.avatarID = item.id
                        self?.next()
                    }
                })
            }
            return [UISettingsSection(rows: [
                .tiles(.init(id: "np.avatars", groups: [(name: "Colours", tiles: colours)] + kinds, round: 120)),
            ], bare: true)]

        case .taste:
            let picked = Set(draft.loves.map(\.id))
            chrome("What do you like?", "Pick a few you love. Home starts from them.", [
                spelled(picked.isEmpty ? "Skip" : "Continue (\(picked.count))", "go") { [weak self] in self?.next() },
            ])
            guard !titles.isEmpty else {
                return [UISettingsSection(rows: [.note(tasteLoaded ? "Nothing to show: this profile has no TMDB key yet." : "Loading…")])]
            }
            return [posters("np.titles", nil, titles, picked: picked)]

        case .copy:
            // Select on a profile picks it and goes down to what comes
            // across; Start Fresh goes on. Continue once one is picked.
            chrome("Start from another profile?", "Choose what comes across, once. Never what it watched.",
                   draft.copyFrom == nil ? [] : [spelled("Continue", "go") { [weak self] in self?.next() }])
            var tiles: [UISettingsRow.Tile] = profiles.profiles.map { other in
                UISettingsRow.Tile(id: "cp.\(other.id)", face: face(other), chosen: draft.copyFrom == other.id,
                                   caption: other.name) { [weak self] in
                    guard let self else { return }
                    self.draft.copyFrom = other.id
                    self.changed()
                    if self.prefer(row: "cp.tv") { self.host.refocusPage() }
                }
            }
            tiles.append(UISettingsRow.Tile(id: "cp.none", face: .symbol("sparkles"), chosen: draft.copyFrom == nil,
                                            caption: "Start Fresh") { [weak self] in
                self?.draft.copyFrom = nil
                self?.next()
            })
            var sections = [UISettingsSection(rows: [.tiles(.init(id: "np.copy", groups: [(name: "", tiles: tiles)], round: 150))],
                                              bare: true)]
            if let source = draft.copyFrom.flatMap({ id in profiles.profiles.first { $0.id == id } }) {
                func part(_ id: String, _ title: String, _ description: String,
                          _ key: WritableKeyPath<ProfileSetupCopy, Bool>) -> UISettingsRow {
                    .onOff(id: id, title: title, description: description, isOn: draft.parts[keyPath: key]) { [weak self] on in
                        self?.draft.parts[keyPath: key] = on
                        self?.changed()
                    }
                }
                sections.append(UISettingsSection(label: "From \(source.name)", rows: [
                    part("cp.tv", "TV Settings", "Cue's and NuvioTV's look, playback, subtitles and more.", \.tv),
                    part("cp.mobile", "Mobile Settings", "Nuvio Mobile's look, cards, playback and notifications.", \.mobile),
                    part("cp.desktop", "Desktop Settings", "Nuvio Desktop's look, cards, playback and notifications.", \.desktop),
                    part("cp.keys", "API Keys", "TMDB, MDBList, debrid, AnimeSkip and IntroDB; no sign-ins. Without a TMDB key there's no Home.", \.keys),
                ], width: Self.cardWidth))
            }
            return sections

        case .pin:
            let locked = draft.pin != nil
            let setPin: () -> Void = { [weak self] in
                guard let self else { return }
                self.host.present(NewProfilePinFlow(name: who, onDone: { [weak self] pin in
                    self?.draft.pin = pin
                    self?.host.dismissPresented()
                    self?.next()
                }, onCancel: { [weak self] in self?.host.dismissPresented() }))
            }
            chrome("Lock this profile?", "A 4-digit PIN before \(who) opens. You can change it later in Edit Profile.", locked
                ? [spelled("Remove PIN", "off") { [weak self] in self?.draft.pin = nil; self?.changed() },
                   spelled("Change PIN", "set", setPin),
                   spelled("Continue", "go") { [weak self] in self?.next() }]
                : [spelled("Not Now", "go") { [weak self] in self?.draft.pin = nil; self?.next() },
                   spelled("Set a PIN", "set", setPin)])
            return [UISettingsSection(rows: [.hosted(.init(id: "np.lock", key: locked ? "on" : "off") {
                AnyView(VStack(spacing: 22) {
                    Circle()
                        .fill(FlatControl.rest)
                        .overlay {
                            Image(systemName: locked ? "lock.fill" : "lock.open")
                                .font(.system(size: 64, weight: .semibold))
                                .foregroundStyle(FlatControl.content)
                        }
                        .overlay { Circle().strokeBorder(Color.white.opacity(0.30), lineWidth: 2) }
                        .frame(width: 180, height: 180)
                    Text(locked ? "PIN set" : "No PIN")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(CueInk.color(TextLevel.secondary))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24))
            })], bare: true)]

        case .summary:
            chrome("Ready, \(who)?", "Check it over, then create it.", [
                spelled(creating ? "Creating…" : fromGate ? "Start Watching" : "Create Profile", "create") { [weak self] in
                    self?.create()
                },
            ])
            // Edit Profile's card: the profile on top (its avatar to press),
            // then what to change, each back to its step.
            let preview = draft.preview(profiles)
            let env = env
            let loves = draft.loves.count
            let sourceName = draft.copyFrom.flatMap { id in profiles.profiles.first { $0.id == id }?.name }
            var rows: [UISettingsRow] = [
                .profile(.init(id: "sm.header", key: "\(preview.avatarColorHex)|\(preview.avatarID ?? "")|\(preview.name)",
                               title: preview.name,
                               detail: sourceName.map { "New profile, from \($0)" } ?? "New profile",
                               avatar: { env.wrap(ProfileAvatarView(profile: preview, size: UISettingsAvatarButton.size)) },
                               onAvatar: { [weak self] in self?.review(.avatar) },
                               actions: [])),
                .link(.init(id: "sm.name", title: "Name", value: name, chevron: false) { [weak self] in
                    guard let self else { return }
                    self.host.keyboard.ask(text: self.draft.name, placeholder: "Profile name") { [weak self] text in
                        let text = text.trimmingCharacters(in: .whitespaces)
                        guard let self, !text.isEmpty else { return }
                        self.draft.name = text
                        self.changed()
                    }
                }),
                .link(.init(id: "sm.likes", title: "Likes", value: loves == 0 ? "None" : loves == 1 ? "1 title" : "\(loves) titles") { [weak self] in
                    self?.review(.taste)
                }),
            ]
            if all.contains(.copy) {
                rows.append(.link(.init(id: "sm.copy", title: "Starts From",
                                        value: sourceName.map { "\($0) · \(draft.partsSummary)" } ?? "Fresh") { [weak self] in
                    self?.review(.copy)
                }))
            }
            if all.contains(.pin) {
                rows.append(.link(.init(id: "sm.pin", title: "PIN", value: draft.pin == nil ? "Off" : "On") { [weak self] in
                    self?.review(.pin)
                }))
            }
            return [UISettingsSection(rows: rows)]
        }
    }

    // MARK: Create

    private func create() {
        guard !creating else { return }
        let name = draft.name
        guard !name.isEmpty else { review(.name); return }
        let profiles = env.profiles
        guard let created = profiles.addProfile(name: name) else {
            ToastCenter.shared.show("Can't add a profile just yet — try again in a moment",
                                    icon: "person.crop.circle.badge.exclamationmark")
            return
        }
        creating = true
        changed()
        if let avatar = draft.avatarID { profiles.setAvatar(id: created.id, avatarID: avatar) }
        else if let hex = draft.colorHex { profiles.setColor(id: created.id, hex: hex) }
        // Add-ons only supply streams: the primary's, until it picks its own.
        profiles.setUsesPrimaryAddons(id: created.id, true)
        TitleRatings.shared.seedStarter(draft.loves, for: created.id)
        let draft = draft
        Task { [weak self] in
            if let pin = draft.pin,
               case .failure(let message) = await profiles.setPin(id: created.id, pin: pin, currentPin: nil) {
                ToastCenter.shared.show("PIN not set — \(message)", icon: "lock.slash")
            }
            if let source = draft.copyFrom, !draft.parts.isEmpty {
                var copy = draft.parts
                copy.source = source
                copy.target = created.id
                if let failure = await profiles.copySetup(copy) {
                    ToastCenter.shared.show(failure, icon: "exclamationmark.triangle")
                }
            }
            let profile = profiles.profiles.first { $0.id == created.id } ?? created
            self?.onCreated(profile)
        }
    }
}

/// A new profile's PIN: twice, then it's kept until Create.
private struct NewProfilePinFlow: View {
    let name: String
    let onDone: (String) -> Void
    let onCancel: () -> Void
    @State private var first: String?

    var body: some View {
        if let first {
            PinEntryView(title: "Enter it again", subtitle: name,
                         onSubmit: { value in
                             guard value == first else { return "The PINs didn't match." }
                             onDone(value)
                             return nil
                         },
                         onCancel: { self.first = nil })
                .id("again")
        } else {
            PinEntryView(title: "Choose a 4-digit PIN", subtitle: name,
                         onSubmit: { value in first = value; return nil },
                         onCancel: onCancel)
                .id("first")
        }
    }
}

/// A profile's avatar: the initials on a colour, or one of the avatars, in
/// one card under a preview that stays put (its top, in its colour) while
/// the grid scrolls inside, so a pick shows at once.
private final class UIProfileAvatarPage: UISettingsPage {
    private let profileID: Int
    private var preview: UISettingsHosted?
    private static let previewHeight: CGFloat = 156

    init(host: CardSettingsController, profileID: Int) {
        self.profileID = profileID
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { "Avatar" }
    override func setUp() { watch(env.profiles) }

    override func appeared() {
        let profiles = env.profiles
        Task { await profiles.loadAvatarCatalog() }
    }

    override func sections() -> [UISettingsSection] {
        let profiles = env.profiles
        guard let profile = profiles.profiles.first(where: { $0.id == profileID }) else { return [] }
        let header = env.wrap(ProfileEditHeader(profile: profile, notes: profiles.avatarName(for: profile),
                                                avatarSize: 100, topOnly: true)
            .frame(height: Self.previewHeight))
        if let preview { preview.set(header) } else {
            let view = UISettingsHosted(header)
            preview = view
            pin(view, height: Self.previewHeight)
        }
        // The initials on a colour, a group as the avatars' (picking one is
        // the initials on it), then every kind of avatar.
        let colours = ProfileStore.avatarColors.map { hex in
            UISettingsRow.Tile(id: "c." + hex, face: .colour(hex: hex, initial: profile.initial),
                               chosen: profile.avatarID == nil && profile.avatarColorHex.uppercased() == hex.uppercased()) {
                profiles.setColor(id: profile.id, hex: hex)
                profiles.setAvatar(id: profile.id, avatarID: nil)
            }
        }
        let kinds = AvatarChoices.groups(profiles.avatarCatalog).map { group in
            (name: group.name, tiles: group.items.map { item in
                UISettingsRow.Tile(id: "a." + item.id, face: .avatar(url: item.imageURL, name: item.displayName),
                                   chosen: profile.avatarID == item.id) {
                    profiles.setAvatar(id: profile.id, avatarID: item.id)
                }
            })
        }
        return [UISettingsSection(rows: [
            .tiles(.init(id: "pe.avatars", groups: [(name: "Colours", tiles: colours)] + kinds)),
        ])]
    }
}
