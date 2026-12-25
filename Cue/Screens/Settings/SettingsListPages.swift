import SwiftUI
import Combine

/// A list of titles to open or remove (Watch Progress, Library, Watched):
/// Remove All on top (confirmed), then a row per title, its poster, name
/// and detail, at its end Open (its Details), one more (a show's
/// Episodes) and the bin. A removal stays in place, faded, its bin an undo
/// arrow: it reaches the account only as you leave the page.
class UIRemovableListPage: UISettingsPage {
    struct Item {
        let id: String
        let poster: String?
        let name: String
        let detail: String
        let meta: MetaItem?
        var more: SettingsAction? = nil
    }

    var items: [Item] { [] }
    var ready: Bool { true }
    var empty: String { "" }
    /// The top row's name for the count, and what the list is for under it.
    func count(_ n: Int) -> String { n == 1 ? "1 Title" : "\(n.formatted()) Titles" }
    var summary: String { "" }
    func remove(_ id: String) {}
    func removeAll() {}

    private var pending: Set<String> = [] { didSet { changed() } }

    override func disappeared() {
        let current = items
        if !current.isEmpty, current.allSatisfy({ pending.contains($0.id) }) { removeAll() }
        else { for id in pending { remove(id) } }
        pending = []
    }

    override func sections() -> [UISettingsSection] {
        guard ready else { return [] }
        let items = items
        guard !items.isEmpty else { return [UISettingsSection(rows: [.note(empty)])] }
        // One card: a row for them all (the count, Remove All), then each.
        let removedCount = items.filter { pending.contains($0.id) }.count
        let allRemoved = removedCount == items.count
        let header: UISettingsRow = .actions(.init(
            id: "remove-all", title: count(items.count - removedCount), detail: summary,
            actions: [allRemoved
                ? Self.undoAction("all", spelled: true, title: "Undo All") { [weak self] in self?.pending = [] }
                : SettingsAction(title: "Remove All", icon: "trash", danger: true, key: "all", spelled: true) { [weak self] in
                    self?.pending = Set(items.map(\.id))
                }]))
        return [
            UISettingsSection(rows: [header] + items.map { item in
                let gone = pending.contains(item.id)
                var actions: [SettingsAction] = []
                if let meta = item.meta, let open = env.openTitle, !gone {
                    actions.append(SettingsAction(title: "Open", icon: "info.circle", key: "open") { open(meta) })
                }
                if let more = item.more, !gone { actions.append(more) }
                // One key both ways: focus stays on it as it turns.
                actions.append(gone
                    ? SettingsAction(title: "Undo", icon: "arrow.uturn.backward", key: "remove") { [weak self] in self?.pending.remove(item.id) }
                    : SettingsAction(title: "Remove", icon: "trash", danger: true, key: "remove") { [weak self] in self?.pending.insert(item.id) })
                return .actions(.init(id: item.id, leading: .poster(item.poster), title: item.name,
                                      detail: gone ? "Removed" : item.detail, dimmed: gone, actions: actions))
            }),
        ]
    }
}

final class UIWatchProgressPage: UIRemovableListPage {
    override var title: String? { "Watch Progress" }
    override func setUp() { watch(env.progress) }
    override var items: [Item] {
        env.progress.items.values.sorted { $0.updatedAt > $1.updatedAt }.map {
            Item(id: $0.id, poster: $0.poster, name: $0.name.isEmpty ? $0.metaID : $0.name,
                 detail: WatchProgressPage.detail(of: $0),
                 meta: MetaItem(id: $0.metaID, type: $0.type, name: $0.name, poster: $0.poster, background: $0.background))
        }
    }
    override var empty: String { "Nothing in progress." }
    override func count(_ n: Int) -> String { n == 1 ? "1 Title in Progress" : "\(n.formatted()) Titles in Progress" }
    override var summary: String { "Where you stopped, for Continue Watching." }
    override func remove(_ id: String) { env.progress.remove(id: id) }
    override func removeAll() { env.progress.clearAllProgress() }
}

final class UILibraryPage: UIRemovableListPage {
    override var title: String? { "Library" }
    override func setUp() { watch(env.library) }
    private var saved: [SavedLibraryItem] { env.library.items.values.sorted { $0.addedAt > $1.addedAt } }
    override var items: [Item] {
        saved.map {
            Item(id: $0.key, poster: $0.poster, name: $0.name,
                 detail: "Added \($0.addedAt.formatted(.dateTime.day().month(.abbreviated).year()))", meta: $0.metaItem)
        }
    }
    override var empty: String { "Nothing saved yet." }
    override func count(_ n: Int) -> String { n == 1 ? "1 Title Saved" : "\(n.formatted()) Titles Saved" }
    override var summary: String { "Saved for Later, on Home." }
    override func remove(_ id: String) {
        if let item = saved.first(where: { $0.key == id }) { env.library.remove(id: item.id, type: item.type) }
    }
    // One by one: `clearAll` is the account switch's, it queues no deletes.
    override func removeAll() { for item in saved { env.library.remove(id: item.id, type: item.type) } }
}

/// Watched: a row per title, newest first — a show's count and its last
/// episode, a film's date — Open, a show's Episodes, Remove.
final class UIWatchedPage: UIRemovableListPage {
    override var title: String? { "Watched" }
    private var metas: [String: MetaItem] = [:]
    private var known: [String: String] = [:]
    private var loaded = false
    private var asked = false

    override func setUp() { watch(env.watched) }

    private var entries: [WatchedSettingsPage.Entry] {
        Dictionary(grouping: env.watched.items.values, by: \.contentID)
            .map { WatchedSettingsPage.Entry(id: $0.key, items: $0.value) }
            .sorted { $0.latest > $1.latest }
    }

    override func appeared() {
        guard !asked else { return }
        asked = true
        known = WatchedSettingsPage.knownNames(progress: env.progress, library: env.library)
        let wanted = entries.filter { metas[$0.id] == nil }.map { ($0.id, $0.type) }
        guard !wanted.isEmpty else { loaded = true; changed(); return }
        // Shown after 1.5 s at most, the names coming in as they're found.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, !self.loaded else { return }
            self.loaded = true
            self.changed()
        }
        let addons = env.addons
        Task { [weak self] in
            await WatchedSettingsPage.resolveMetas(wanted, addonManager: addons) { id, meta in
                self?.metas[id] = meta
                if self?.loaded == true { self?.changed() }
            }
            self?.loaded = true
            self?.changed()
        }
    }

    override var ready: Bool { loaded }

    override var items: [Item] {
        entries.map { entry in
            let name = name(of: entry)
            let meta = metas[entry.id]
            return Item(id: entry.id, poster: meta?.poster, name: name, detail: detail(of: entry),
                        meta: meta ?? MetaItem(id: entry.id, type: entry.type, name: name),
                        more: entry.isShow ? SettingsAction(title: "Episodes", icon: "list.bullet") { [weak self] in
                            guard let self else { return }
                            self.host.open(UIWatchedEpisodesPage(host: self.host, id: entry.id, name: name, meta: meta))
                        } : nil)
        }
    }

    override var empty: String { "Nothing watched yet." }
    override var summary: String { "What you've finished, and episodes as you watch them." }
    override func remove(_ id: String) {
        if let entry = entries.first(where: { $0.id == id }) { env.watched.remove(keys: entry.items.map(\.key)) }
    }
    override func removeAll() {
        if let sync = NuvioSyncManager.shared {
            Task { await sync.clearWatchHistoryEverywhere() }
        } else {
            env.watched.clearAll()
        }
    }

    private func name(of entry: WatchedSettingsPage.Entry) -> String {
        if let name = metas[entry.id]?.name, !name.isEmpty { return name }
        if let name = known[entry.id] { return name }
        if !entry.isShow, let film = entry.items.first, !film.title.isEmpty { return film.title }
        return entry.id
    }

    /// "12 episodes · S2:E4, 14 Oct 2026"; a film its date.
    private func detail(of entry: WatchedSettingsPage.Entry) -> String {
        let date = entry.latest.formatted(.dateTime.day().month(.abbreviated).year())
        guard entry.isShow, let last = entry.items.max(by: { $0.watchedAt < $1.watchedAt }) else { return date }
        let count = entry.items.filter { $0.episode != nil }.count
        return "\(count == 1 ? "1 episode" : "\(count) episodes") · S\(last.season ?? 0):E\(last.episode ?? 0), \(date)"
    }
}

/// A show's watched episodes: Remove All (the show's, confirmed), then a
/// section per season, a row per episode, its bin (undone in place).
private final class UIWatchedEpisodesPage: UISettingsPage {
    private let id: String
    private let name: String
    private let meta: MetaItem?
    private var pending: Set<String> = [] { didSet { changed() } }

    init(host: CardSettingsController, id: String, name: String, meta: MetaItem?) {
        self.id = id
        self.name = name
        self.meta = meta
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { name }
    override func setUp() { watch(env.watched) }

    override func disappeared() {
        if !pending.isEmpty { env.watched.remove(keys: Array(pending)) }
        pending = []
    }

    private var items: [WatchedItem] {
        env.watched.items.values.filter { $0.contentID == id }
            .sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
    }

    override func sections() -> [UISettingsSection] {
        let items = items
        guard !items.isEmpty else { return [UISettingsSection(rows: [.note("No episodes watched.")])] }
        let seasons = Dictionary(grouping: items) { $0.season ?? 0 }.sorted { $0.key < $1.key }
        // A card per season: a row for it (the count, Remove All: the whole
        // show is removed a level up, on its row), then its episodes.
        return seasons.map { season, episodes in
            let seasonName = season == 0 ? "Specials" : "Season \(season)"
            let left = episodes.filter { !pending.contains($0.key) }.count
            // Its name over the card; the top row how many, and when last.
            let last = episodes.filter { !pending.contains($0.key) }.map(\.watchedAt).max()
            let header: UISettingsRow = .actions(.init(
                id: "season-\(season)", title: left == 1 ? "1 Episode Watched" : "\(left) Episodes Watched",
                detail: last.map { "Last on " + $0.formatted(.dateTime.day().month(.abbreviated).year()) } ?? "All removed",
                actions: [left == 0
                    ? Self.undoAction("all", spelled: true, title: "Undo All") { [weak self] in
                        self?.pending.subtract(episodes.map(\.key))
                    }
                    : SettingsAction(title: "Remove All", icon: "trash", danger: true, key: "all", spelled: true) { [weak self] in
                        self?.pending.formUnion(episodes.map(\.key))
                    }]))
            return UISettingsSection(label: seasonName, rows: [header] + episodes.map { item in
                let gone = pending.contains(item.key)
                return .actions(.init(
                    id: item.key, title: title(of: item),
                    detail: gone ? "Removed" : item.watchedAt.formatted(.dateTime.day().month(.abbreviated).year().hour().minute()),
                    dimmed: gone,
                    actions: [gone
                        ? SettingsAction(title: "Undo", icon: "arrow.uturn.backward", key: "remove") { [weak self] in self?.pending.remove(item.key) }
                        : SettingsAction(title: "Remove", icon: "trash", danger: true, key: "remove") { [weak self] in self?.pending.insert(item.key) }]))
            })
        }
    }

    /// "E3: Episode title", else "E3".
    private func title(of item: WatchedItem) -> String {
        let number = "E\(item.episode ?? 0)"
        let video = meta?.videos?.first { $0.season == item.season && $0.episode == item.episode }
        let title = video?.title ?? (item.title == name || item.title == meta?.name ? "" : item.title)
        return title.isEmpty ? number : "\(number): \(title)"
    }
}

/// The profile's recent searches and what was opened from Search (titles,
/// people, studios): a row each, Remove (undo in place), the opened Open too.
final class UISearchHistoryPage: UISettingsPage {
    private var pending: Set<String> = [] { didSet { changed() } }

    override var title: String? { "Search History" }
    override func setUp() { watch(env.search) }

    override func disappeared() {
        for key in pending {
            if key.hasPrefix("q.") { env.search.forgetSearch(String(key.dropFirst(2))) }
            else { env.search.forgetTitle(String(key.dropFirst(2))) }
        }
        pending = []
    }

    private func remove(_ key: String, gone: Bool) -> SettingsAction {
        gone
            ? SettingsAction(title: "Undo", icon: "arrow.uturn.backward", key: "remove") { [weak self] in self?.pending.remove(key) }
            : SettingsAction(title: "Remove", icon: "trash", danger: true, key: "remove") { [weak self] in self?.pending.insert(key) }
    }

    /// A card's top row: its name and count, Remove All (Undo All once
    /// they're all removed).
    private func header(_ id: String, _ title: String, _ detail: String, keys: [String]) -> UISettingsRow {
        let all = keys.allSatisfy { pending.contains($0) }
        return .actions(.init(id: id, title: title, detail: detail, actions: [all
            ? Self.undoAction("all", spelled: true, title: "Undo All") { [weak self] in self?.pending.subtract(keys) }
            : SettingsAction(title: "Remove All", icon: "trash", danger: true, key: "all", spelled: true) { [weak self] in
                self?.pending.formUnion(keys)
            }]))
    }

    override func sections() -> [UISettingsSection] {
        let search = env.search
        var sections: [UISettingsSection] = []
        if !search.hasHistory { sections.append(UISettingsSection(rows: [.note("Nothing yet.")])) }
        // A card each under its name: how many and Remove All on top, then each.
        let searches = search.recentSearches.map { "q." + $0 }
        if !searches.isEmpty {
            let left = searches.filter { !pending.contains($0) }.count
            sections.append(UISettingsSection(label: "Recent Searches", rows: [
                header("s.searches", left == 1 ? "1 Search" : "\(left) Searches",
                       "What you typed, offered again in Search.", keys: searches),
            ] + search.recentSearches.map { query in
                let key = "q." + query
                let gone = pending.contains(key)
                return .actions(.init(id: key, title: query, detail: gone ? "Removed" : "", dimmed: gone,
                                      actions: [remove(key, gone: gone)]))
            }))
        }
        let titles = search.recentTitles.map { "t." + $0.id }
        if !titles.isEmpty {
            let left = titles.filter { !pending.contains($0) }.count
            sections.append(UISettingsSection(label: "Opened from Search", rows: [
                header("s.titles", left == 1 ? "1 Opened" : "\(left) Opened",
                       "Shown in Search before you type.", keys: titles),
            ] + search.recentTitles.map { item in
                let key = "t." + item.id
                let gone = pending.contains(key)
                let open = env.openTitle
                return .actions(.init(
                    id: key, leading: .poster(item.poster), title: item.name,
                    detail: gone ? "Removed" : Self.kind(item), dimmed: gone,
                    actions: (gone || open == nil ? [] : [
                        SettingsAction(title: "Open", icon: "info.circle", key: "open") { open?(item) },
                    ]) + [remove(key, gone: gone)]))
            }))
        }
        return sections
    }

    private static func kind(_ item: MetaItem) -> String {
        switch item.type {
        case "movie": return "Movie"
        case "person": return "Person"
        case "company": return "Studio"
        default: return "Series"
        }
    }
}

/// Every cache by kind, its size and allowance, to read; Clear on top.
final class UICachePage: UISettingsPage {
    override var title: String? { "Cache" }
    override func setUp() { watch(CacheMeter.shared) }

    override func sections() -> [UISettingsSection] {
        let cache = CacheMeter.shared
        return [UISettingsSection(rows: [
            .actions(.init(id: "c.all", title: "Cache", detail: cache.summary(" · Your account and settings stay"), actions: [
                SettingsAction(title: "Clear Cache", icon: "trash", danger: true, key: "clear") { cache.clear() },
            ])),
        ] + (cache.parts ?? []).map { .info(title: $0.name, value: Self.value($0)) })]
    }

    private static func value(_ part: CacheStorage.Part) -> String {
        guard let limit = part.limit else { return CachePage.size(part.bytes) }
        let limitText = ByteCountFormatter.string(fromByteCount: limit, countStyle: .memory)
        return part.bytes == 0 ? "Empty, up to \(limitText)" : "\(CachePage.size(part.bytes)) of \(limitText)"
    }
}

/// The log's sessions, newest first: Clear Log, then a row each.
final class UILogSessionsPage: UISettingsPage {
    private var sessions: [CueLog.Session]?

    override var title: String? { "Sessions" }

    override func appeared() {
        Task { [weak self] in
            self?.sessions = await CueLog.sessions()
            self?.changed()
        }
    }

    /// One card: how many and Clear All on top (every session but this
    /// one, when the page is left; Undo All till then), then each.
    override func sections() -> [UISettingsSection] {
        // At once: the count (the files, unread) and a word while they're read.
        guard let sessions else {
            let count = CueLog.sessionCount()
            return [UISettingsSection(rows: [
                .actions(.init(id: "log.all", title: count == 1 ? "1 Session" : "\(count) Sessions",
                               detail: "A week at most. This one is kept.", actions: [])),
                .note("Reading them…"),
            ])]
        }
        let clearing = isHeld("clear")
        let left = clearing ? sessions.filter(\.isCurrent).count : sessions.count
        let header: UISettingsRow = .actions(.init(
            id: "log.all", title: left == 1 ? "1 Session" : "\(left) Sessions",
            detail: "A week at most. This one is kept.",
            actions: sessions.count < 2 ? [] : [clearing
                ? Self.undoAction("all", spelled: true, title: "Undo All") { [weak self] in self?.undo("clear") }
                : SettingsAction(title: "Clear All", icon: "trash", danger: true, key: "all", spelled: true) { [weak self] in
                    self?.hold("clear") { CueLog.clear() }
                }]))
        return [UISettingsSection(rows: [header] + sessions.map { session in
            if clearing, !session.isCurrent {
                return .actions(.init(id: session.url.absoluteString, title: LogSessionsPage.title(session),
                                      detail: "Removed", dimmed: true, actions: []))
            }
            return .link(.init(id: session.url.absoluteString, title: LogSessionsPage.title(session),
                               value: LogSessionsPage.value(session)) { [weak self] in
                guard let self else { return }
                self.host.open(UILogSessionPage(host: self.host, session: session))
            })
        })]
    }
}

/// One session: what stood out in it, in order, its time on the right.
private final class UILogSessionPage: UISettingsPage {
    private let session: CueLog.Session

    init(host: CardSettingsController, session: CueLog.Session) {
        self.session = session
        super.init(host: host)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var title: String? { LogSessionsPage.title(session) }

    override func sections() -> [UISettingsSection] {
        [UISettingsSection(rows: session.notable.isEmpty
            ? [.info(title: "Nothing stood out", value: "")]
            : session.notable.enumerated().map { index, line in
                .info(id: "log.\(index)", title: LogSessionPage.label(line), value: String(line.time.prefix(8)))
            })]
    }
}

/// Only to read: focus stays on the page, unseen.
/// Privacy, only to read and on one screen: that nothing's collected, the
/// log, then each service Cue talks to and what for, their policies' line
/// under them. A service added to Cue goes here too.
final class UIPrivacyPage: UISettingsPage {
    override var title: String? { "Privacy" }
    private static let services = [
        ("Nuvio", "Syncs your account"), ("Your Add-ons", "Streams, subtitles"),
        ("TMDB", "Search, details, pictures"), ("Cinemeta", "Episode lists"),
        ("MDBList", "Ratings, with your key"), ("IMDb", "Ratings for the rows"),
        ("AniList", "Anime seasons, genres"), ("GitHub", "Anime id list"),
        ("IntroDB", "Intros and credits"), ("MetaHub", "Title logos"),
        ("YouTube", "Trailers"),
    ]
    override func sections() -> [UISettingsSection] {
        [
            UISettingsSection(rows: [
                .info(title: "Cue collects nothing about you", value: "No analytics, no tracking"),
                .info(title: "The log stays on this Apple TV", value: "Unless you share it in Developer"),
            ]),
            UISettingsSection(label: "What Cue Talks To", rows: [
                .hosted(.init(id: "privacy.services", key: "services", readOnly: true) {
                    AnyView(PairsGrid(pairs: Self.services))
                }),
                .note("What they receive is covered by their own privacy policies."),
            ]),
        ]
    }
}

/// Licenses & Credits: Cue's licence, its source and TMDB's notice (its
/// terms ask for it, so it's never below the fold), then everything Cue is
/// built with, each opening its licence's full text on Details' About panel (the
/// licences ask for it in the app). The texts are in `Cue/Licenses`; a new package needs its own.
final class UILicensesPage: UISettingsPage {
    override var title: String? { "Licenses & Credits" }
    /// Name, licence, and the texts' files, one after the other.
    private static let parts: [(name: String, licence: String, files: [String])] = [
        ("AetherEngine", "LGPLv3", ["AetherEngine"]),
        ("combine-schedulers", "MIT", ["PointFree"]),
        ("dav1d", "BSD", ["dav1d"]),
        ("Expat", "MIT", ["Expat"]),
        ("FFmpeg", "LGPLv2.1", ["FFmpeg", "LGPL-2.1"]),
        ("Fontconfig", "MIT", ["Fontconfig"]),
        ("FreeType", "FTL", ["FreeType"]),
        ("FriBidi", "LGPLv2.1", ["FriBidi", "LGPL-2.1"]),
        ("HarfBuzz", "MIT", ["HarfBuzz"]),
        ("libass", "ISC", ["libass"]),
        ("libdovi", "MIT", ["libdovi"]),
        ("libpng", "libpng", ["libpng"]),
        ("libzvbi", "LGPLv2.1", ["libzvbi", "LGPL-2.1"]),
        ("swift-ass-renderer", "MIT", ["swift-ass-renderer"]),
        ("YouTubeKit", "MIT", ["YouTubeKit"]),
        ("zimg", "WTFPL", ["zimg"]),
    ]
    override func sections() -> [UISettingsSection] {
        [
            UISettingsSection(rows: [
                licence("Cue", "GNU GPL v3", ["GPL-3.0"]),
                .info(title: "Source Code", value: DiagnosticsService.sourceAddress),
                .hosted(.init(id: "lic.tmdb", key: "tmdb", readOnly: true) { AnyView(TMDBCredit()) }),
            ]),
            UISettingsSection(label: "Built With", rows: Self.parts.map { licence($0.name, $0.licence, $0.files) }),
        ]
    }

    private func licence(_ name: String, _ value: String, _ files: [String]) -> UISettingsRow {
        .link(.init(id: "lic.\(name)", title: name, value: value) { [weak self] in
            Task {
                let text = await Task.detached { LicenseText.load(files) }.value
                guard let host = self?.host, host.presentedViewController == nil else { return }
                host.present(DetailSummaryPanel(title: name, genres: value, summary: text, facts: EmptyView()) { [weak host] in
                    host?.dismissPresented()
                }, over: true)
            }
        })
    }
}

/// A licence's text for reading on About's panel: the files are broken at
/// 72 letters a line, so a paragraph's lines are joined again (a short line
/// ends one: a copyright, a heading); rules of "====" left out.
private enum LicenseText {
    static func load(_ files: [String]) -> String {
        files.compactMap { file in
            Bundle.main.url(forResource: file, withExtension: "txt")
                .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }.map(joined).joined(separator: "\n\n")
    }

    private static func joined(_ text: String) -> String {
        var paragraphs: [String] = [], current = "", last = 0
        func end() {
            if !current.isEmpty { paragraphs.append(current) }
            current = ""
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { end(); continue }
            if line.count > 3, line.allSatisfy({ "=-*_".contains($0) }) { continue }
            if current.isEmpty { current = line }
            else { current += (last < 50 ? "\n" : " ") + line }
            last = raw.count
        }
        end()
        return paragraphs.joined(separator: "\n\n")
    }
}

/// TMDB's own logo, its colours as they are (its brand rules), and the
/// notice its terms ask for, as an info row.
private struct TMDBCredit: View {
    var body: some View {
        HStack(spacing: 12) {
            Image("TMDBLogo").resizable().scaledToFit().frame(height: 20)
                .accessibilityLabel("TMDB")
            Spacer(minLength: 12)
            Text("Uses the TMDB API; not endorsed or certified by TMDB")
                .font(.system(size: UISettings.textSize)).foregroundStyle(CueInk.body)
        }
        .padding(.horizontal, UISettings.rowInset)
        .padding(.vertical, UISettings.rowVertical)
    }
}

/// Names and what goes with them, two columns, as the read-only rows' words
/// (the name medium, the rest at body).
private struct PairsGrid: View {
    let pairs: [(String, String)]

    var body: some View {
        let half = (pairs.count + 1) / 2
        HStack(alignment: .top, spacing: 48) {
            column(Array(pairs.prefix(half)))
            column(Array(pairs.dropFirst(half)))
        }
        .padding(.horizontal, UISettings.rowInset)
        .padding(.vertical, UISettings.rowVertical)
    }

    private func column(_ items: [(String, String)]) -> some View {
        VStack(spacing: 22) {
            ForEach(items, id: \.0) { item in
                HStack {
                    Text(item.0).font(.system(size: UISettings.textSize, weight: .medium)).foregroundStyle(CueInk.primary)
                    Spacer(minLength: 12)
                    Text(item.1).font(.system(size: UISettings.textSize)).foregroundStyle(CueInk.body)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// The add-ons, one page: Add Add-on and Refresh on top, then the add-ons
/// in source order, each a row with its actions on it: Configure (when it
/// has settings), Turn Off / On, Move, Rename, Remove.
final class UIAddonsPage: UISettingsPage {
    private var moving: String? { didSet { TopBarLock.shared.locked = moving != nil; changed() } }
    private var refreshing = false
    private var failed = 0
    private static let refreshedKey = "cue.addons.refreshedAt"

    override var title: String? { "Add-ons" }
    override func setUp() { watch(env.addons) }
    override func disappeared() { moving = nil }

    private var refreshValue: String {
        if refreshing { return "Refreshing…" }
        if failed > 0 { return failed == 1 ? "1 didn't answer" : "\(failed) didn't answer" }
        let at = UserDefaults.standard.double(forKey: Self.refreshedKey)
        guard at > 0 else { return "Not refreshed yet" }
        return "Refreshed " + DateFormatter.settingsWhen.string(from: Date(timeIntervalSince1970: at))
    }

    override func sections() -> [UISettingsSection] {
        let manager = env.addons
        // One card: a row for them all (Refresh and Add on it, when they were
        // last refreshed, that the order counts), then each add-on.
        let header: UISettingsRow = .actions(.init(
            id: "a.header", title: manager.addons.count == 1 ? "1 Add-on" : "\(manager.addons.count) Add-ons",
            detail: manager.addons.isEmpty ? "Add one from your phone, with its link."
                : (manager.addons.count > 1 ? "Higher ones come first for sources · " : "") + refreshValue,
            actions: (manager.addons.isEmpty ? [] : [
                SettingsAction(title: "Refresh Add-ons", icon: "arrow.triangle.2.circlepath", key: "refresh") { [weak self] in
                    self?.refresh()
                },
            ]) + [
                SettingsAction(title: "Add Add-on", icon: "plus", key: "add") { [weak self] in
                    self?.host.present(AddonPhoneAddView(addonManager: manager) { self?.host.dismissPresented() })
                },
            ]))
        let rows: [UISettingsRow] = manager.addons.enumerated().map { index, addon in
            let held = "addon." + addon.id
            if isHeld(held) {
                return .actions(.init(
                    id: addon.id,
                    leading: .init(key: addon.id + (addon.manifest.logo ?? "") + "false") { AnyView(AddonLogo(addon: addon)) },
                    title: addon.displayName, detail: "Removed", dimmed: true,
                    actions: [Self.undoAction("remove") { [weak self] in self?.undo(held) }]))
            }
            return .actions(.init(
                id: addon.id,
                leading: .init(key: addon.id + (addon.manifest.logo ?? "") + "\(addon.enabled)") { AnyView(AddonLogo(addon: addon)) },
                title: addon.displayName, detail: AddonsCardPage.detail(addon),
                dimmed: !addon.enabled || AddonManager.isUnused(addon.manifest),
                actions: actions(addon),
                moving: moving == addon.id, anyMoving: moving != nil,
                onMove: { manager.move(addon, to: index + $0) },
                onDrop: { [weak self] in self?.moving = nil }))
        }
        let sections = [UISettingsSection(rows: [header] + rows)]
        return sections
    }

    private func refresh() {
        guard !refreshing else { return }
        refreshing = true
        changed()
        let manager = env.addons
        Task { [weak self] in
            let failed = await manager.refreshManifests(bypassCache: true)
            guard let self else { return }
            self.failed = failed
            self.refreshing = false
            if failed == 0 { UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.refreshedKey) }
            self.changed()
        }
    }

    private func actions(_ addon: InstalledAddon) -> [SettingsAction] {
        let manager = env.addons
        var list: [SettingsAction] = []
        if addon.configureURL != nil {
            list.append(SettingsAction(title: "Configure", icon: "gearshape") { [weak self] in
                self?.host.present(AddonPhoneAddView(addonManager: manager, configuring: addon) { self?.host.dismissPresented() })
            })
        }
        list.append(SettingsAction(title: addon.enabled ? "Turn Off" : "Turn On",
                                   icon: addon.enabled ? "eye.slash" : "eye", key: "toggle") {
            manager.setEnabled(addon, !addon.enabled)
        })
        if manager.addons.count > 1 {
            list.append(SettingsAction(title: "Move", icon: "arrow.up.arrow.down", move: true) { [weak self] in
                self?.moving = addon.id
            })
        }
        list.append(SettingsAction(title: "Rename", icon: "pencil") { [weak self] in
            self?.host.keyboard.ask(text: addon.displayName, placeholder: addon.manifest.name) { manager.rename(addon, to: $0) }
        })
        list.append(SettingsAction(title: "Remove", icon: "trash", danger: true, key: "remove") { [weak self] in
            self?.hold("addon." + addon.id) { manager.remove(addon) }
        })
        return list
    }
}
