import Combine
import SwiftUI

// MARK: - Discover

/// Discover: one sentence of words to change ("Show me fantasy anime movies
/// about anything…"), TMDB's titles under it. A browse page (a person, a
/// studio, a network) is the same page round its subject (`Subject`).
@MainActor
final class DiscoverModel: ObservableObject, PreparedPage {
    /// What a browse page is about (Details' cast, studios and networks,
    /// Search's people and studios): Discover's sentence round it.
    struct Subject: Hashable, Codable, Sendable {
        enum Kind: String, Codable, Sendable { case person, company, network }
        let kind: Kind
        let id: Int
        let name: String

        /// Its words in the sentence: "with Bryan Cranston", "from A24",
        /// "on HBO".
        var preposition: String {
            switch kind {
            case .person: "with"
            case .company: "from"
            case .network: "on"
            }
        }
    }

    enum Slot: String, CaseIterable, Identifiable {
        case genre, style, type, theme, origin, era, rating, order, watched
        var id: String { rawValue }

        var defaultID: String {
            switch self {
            case .type: "movies"
            case .order: "foryou"
            case .watched: "shown"
            case .genre, .style, .theme, .origin, .era, .rating: "any"
            }
        }
    }

    /// One choice in a slot: its word in the sentence, its name in the list,
    /// what it asks TMDB (films' and shows' query, `isMovie`); false: this
    /// side has nothing for it.
    struct Option {
        let id: String
        let word: String
        var name: String? = nil
        var apply: (inout [String: String], Bool) -> Bool = { _, _ in true }
        /// A season's: its year and quarter (1–4), read at the asking.
        var quarter: (() -> (year: Int, quarter: Int))? = nil

        func with(quarter: @escaping () -> (year: Int, quarter: Int)) -> Option {
            var copy = self
            copy.quarter = quarter
            return copy
        }
    }

    /// The sentence. The tab's is kept per profile (Discover opens on the
    /// last one); one opened filled in (Details' genre or tag) is its own.
    @Published private(set) var picks: [Slot: String] {
        didSet { if persists && !suppressSave { save() } }
    }
    private let persists: Bool
    private var suppressSave = false
    /// A browse page's person, studio or network (nil: Discover itself).
    let subject: Subject?
    /// A person's credits, read once (their titles come from them, not
    /// TMDB's discover).
    private var credits: Task<TMDBService.PersonCredits, Never>?
    /// Choices the lists don't have: the genre or tag it was opened with.
    private var extras: [Slot: [Option]] = [:]
    /// A Home row's titles only: no line to fill.
    private var forRow = false
    /// Starting points, three runs of five: from your taste, from what's
    /// popular this week, curveballs away from your taste.
    /// (A browse page's: read from its subject's titles, then the people
    /// it works with most, or studios or networks like it.)
    /// Shuffled, so the tail gets its turn too.
    @Published private(set) var line: [LinePill] = DiscoverModel.fixedPresets.shuffled().map(LinePill.sentence)

    enum LinePill: Hashable {
        /// A sentence to fill in.
        case sentence([Slot: String])
        /// A related person's, studio's or network's page.
        case page(Subject)
    }

    /// The tab's own sentence.
    init() {
        picks = Self.saved()
        persists = true
        subject = nil
    }

    /// Drops slots set to their default value (and ignores language when style
    /// is Anime, which forces Japanese) so equivalent sentences share the same
    /// normalized representation.
    nonisolated static func normalized(_ picks: [Slot: String]) -> [Slot: String] {
        var out = picks.filter { $0.value != $0.key.defaultID }
        if out[.style] == "anime" { out.removeValue(forKey: .origin) }
        return out
    }

    /// Filled in: `extras` added to their words' choices.
    init(picks: [Slot: String], extras: [Slot: [Option]], subject: Subject? = nil) {
        self.picks = Self.normalized(picks)
        self.extras = extras
        self.subject = subject
        persists = false
        if subject != nil { line = [] }
    }

    /// A browse page: movies and shows (a network's shows), the best known
    /// first, the rest open.
    convenience init(subject: Subject) {
        self.init(picks: Self.opening(subject), extras: [:], subject: subject)
    }

    static func opening(_ subject: Subject) -> [Slot: String] {
        [.type: subject.kind == .network ? "shows" : "both", .order: "known"]
    }

    var isReady: Bool { loadedOnce }

    /// The page's model under `subject`, kept for the page.
    static func key(_ subject: Subject) -> String { "browse|\(subject.kind)|\(subject.id)" }

    /// A press: the titles start loading and the page opens under the
    /// still, shown once they're in or after `PagePreparer.wait`.
    static func open(_ subject: Subject, push: @escaping () -> Void) {
        let model = DiscoverModel(subject: subject)
        Task { await model.start() }
        PagePreparer.shared.open(key(subject), model, push: push)
    }

    /// The model the press prepared, else a new one.
    static func prepared(_ subject: Subject) -> DiscoverModel {
        PagePreparer.shared.take(key(subject)) ?? DiscoverModel(subject: subject)
    }

    /// What Details' genre opens: its genre, films or shows (a genre the
    /// list has by name, else TMDB's own for that side).
    static func genre(id: Int, name: String, isMovie: Bool) -> DiscoverModel {
        let type = isMovie ? "movies" : "shows"
        if id == 16 { return DiscoverModel(picks: [.type: type, .style: "animation"], extras: [:]) }
        if options(.genre).contains(where: { $0.id == name }) {
            return DiscoverModel(picks: [.type: type, .genre: name], extras: [:])
        }
        let own = Option(id: "g\(id)", word: name.lowercased(), name: name) { query, side in
            guard side == isMovie else { return false }
            if let genre = Genres.genre(id) { return Genres.query(genre, isMovie: side, &query) }
            addGenre(id, &query)
            return true
        }
        return DiscoverModel(picks: [.type: type, .genre: own.id], extras: [.genre: [own]])
    }

    /// What Details' tag opens: its titles, films or shows.
    static func keyword(id: Int, name: String, isMovie: Bool) -> DiscoverModel {
        let type = isMovie ? "movies" : "shows"
        let known = options(.theme).first { $0.id == "k\(id)" }
        let own = known ?? keyword(String(id), name.lowercased(), name.prefix(1).uppercased() + name.dropFirst())
        return DiscoverModel(picks: [.type: type, .theme: own.id], extras: known == nil ? [.theme: [own]] : [:])
    }

    /// What a card's Discover opens: the title's own words — its most
    /// telling genre (a specific one over action, adventure, drama or
    /// comedy), its style (anime, animated, live action), films or shows,
    /// and a theme where one of its keywords is on the list. The rest
    /// open ("Fantasy anime shows about isekai").
    static func like(_ traits: TMDBService.TitleTraits, isMovie: Bool) -> [Slot: String] {
        var picks: [Slot: String] = [.type: isMovie ? "movies" : "shows"]
        let animated = traits.genres.contains(16)
        picks[.style] = !animated ? "live" : traits.language == "ja" ? "anime" : "animation"
        // (A lumped genre its keywords couldn't split comes last: a guess.)
        let names = (traits.genres.filter { Genres.lumped[$0] == nil }
                     + traits.genres.filter { Genres.lumped[$0] != nil }).compactMap(genreWord)
        let broad: Set<String> = ["Action", "Adventure", "Drama", "Comedy"]
        if let genre = names.first(where: { !broad.contains($0) }) ?? names.first { picks[.genre] = genre }
        let keywords = Set(traits.keywords)
        if let theme = options(.theme).dropFirst().first(where: { option in
            option.id.dropFirst().split(separator: "|").contains { Int($0).map(keywords.contains) ?? false }
        }) {
            picks[.theme] = theme.id
        }
        return picks
    }

    /// The year's joining word: "of" after a studio's "from A24".
    static func eraWord(_ subject: Subject?) -> String { subject?.kind == .company ? "of" : "from" }

    /// A genre id (Cue's or TMDB's, films' or shows') as the Genre word's
    /// choice; a lumped one unsplit as its first part (Sci-Fi & Fantasy:
    /// sci-fi, Action & Adventure: action).
    static func genreWord(_ id: Int) -> String? {
        let cue = Genres.cue([id], isMovie: false, keywords: nil).first ?? id
        guard let name = Genres.parts(cue).first.flatMap(Genres.name) else { return nil }
        return options(.genre).contains { $0.id == name } ? name : nil
    }

    /// A browse page's starting points, read from its subject's titles:
    /// the side it does less of, its two biggest genres (drama only when
    /// nothing else is), animation or anime (or live action, for an
    /// animation studio), its busiest decade, acclaimed. Only what has
    /// four titles at least; five at most.
    static func points(for subject: Subject, from titles: [TMDBService.WorkTitle]) -> [[Slot: String]] {
        let base = opening(subject)
        func with(_ slot: Slot, _ id: String) -> [Slot: String] { base.merging([slot: id]) { $1 } }
        let least = 4
        var out: [[Slot: String]] = []
        // Genres: only the known ones (a show's lumped Sci-Fi & Fantasy,
        // unread, may be neither: the page reads its keywords and would
        // come back short).
        var genres: [String: Int] = [:]
        for title in titles {
            let known = Genres.cue(title.genres, isMovie: title.isMovie, keywords: nil)
                .filter { Genres.parts($0) == [$0] }
            for word in Set(known.compactMap(genreWord)) {
                genres[word, default: 0] += 1
            }
        }
        let ranked = genres.filter { $0.value >= least }.sorted { $0.value > $1.value }.map(\.key)
        let telling = ranked.filter { $0 != "Drama" }
        out += (telling.isEmpty ? ranked : telling).prefix(2).map { with(.genre, $0) }
        // Style.
        let animated = titles.filter { $0.genres.contains(16) }
        let anime = animated.filter { $0.language == "ja" }.count
        if anime >= least, anime * 10 < titles.count * 7 {
            out.append(with(.style, "anime"))
        } else if animated.count >= least, animated.count * 10 < titles.count * 7 {
            out.append(with(.style, "animation"))
        } else if animated.count * 10 >= titles.count * 7, titles.count - animated.count >= least {
            out.append(with(.style, "live"))
        }
        // The side it does less of (both in good number).
        if subject.kind != .network {
            let movies = titles.filter(\.isMovie).count, shows = titles.count - movies
            if min(movies, shows) >= least { out.append(with(.type, movies < shows ? "movies" : "shows")) }
        }
        // Its busiest decade, when its work spans more.
        var decades: [Int: Int] = [:]
        for year in titles.compactMap(\.year) where year >= 1970 { decades[year / 10 * 10, default: 0] += 1 }
        if let (decade, count) = decades.max(by: { $0.value < $1.value }), count >= least,
           count * 10 < titles.count * 8 {
            out.append(with(.era, "\(decade)s"))
        }
        // Acclaimed (TMDB's numbers as a guess; IMDb's decide on the page).
        if titles.filter({ $0.average >= 7.5 && $0.votes >= 1_000 }).count >= least {
            out.append(with(.rating, "acclaimed"))
        }
        return Array(out.prefix(5))
    }

    static func name(of picks: [Slot: String], extras: [Slot: [Option]] = [:], subject: Subject? = nil) -> String {
        func option(_ slot: Slot) -> Option? {
            guard let id = picks[slot], id != options(slot)[0].id else { return nil }
            return (options(slot) + (extras[slot] ?? [])).first { $0.id == id }
        }
        var words: [String] = []
        switch picks[.order] {
        case "popular": words.append("popular")
        case "new": words.append("new")
        default: break
        }
        if let rating = option(.rating) { words.append(rating.id == "gems" ? "hidden gem" : rating.word) }
        if let genre = option(.genre) { words.append(genre.word) }
        if let style = option(.style) { words.append(style.word) }
        words.append((options(.type).first { $0.id == picks[.type] } ?? options(.type)[0]).word)
        if let subject { words.append("\(subject.preposition) \(subject.name)") }
        if let theme = option(.theme) { words.append("about \(theme.word)") }
        if let origin = option(.origin), picks[.style] != "anime" { words.append("in \(origin.word)") }
        if let era = option(.era) { words.append("\(eraWord(subject)) \(era.word)") }
        let name = words.joined(separator: " ")
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// Only a sentence of the lists' own words can go on Home (a genre or
    /// tag added from Details isn't kept).
    var pinnable: Bool { extras.isEmpty }

    /// On Home; Select again takes it off.
    func togglePin() {
        if let pin = DiscoverPins.shared.pin(for: picks, subject: subject) { DiscoverPins.shared.remove(pin.id) }
        else { DiscoverPins.shared.add(picks, subject: subject) }
    }

    /// A pin's sentence, loaded.
    func load(_ pin: DiscoverPins.Pin) { apply(preset: pin.slots) }

    /// The first titles, for a Home row.
    static func titles(for picks: [Slot: String], subject: Subject? = nil) async -> [MetaItem] {
        let model = DiscoverModel(picks: picks, extras: [:], subject: subject)
        model.forRow = true
        model.hideWatched = { _ in false }
        await model.start()
        return model.items
    }

    /// A word's choices: the list's, then this sentence's own.
    func choices(_ slot: Slot) -> [Option] { Self.options(slot) + (extras[slot] ?? []) }

    private static var savedKey: String {
        ProfileScopedDefaults.key("cue.discover.sentence", ProfileScopedDefaults.activeProfileID)
    }

    private static func saved() -> [Slot: String] {
        let raw = UserDefaults.standard.dictionary(forKey: savedKey) as? [String: String] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in
            Slot(rawValue: key).flatMap { slot in
                value != slot.defaultID && options(slot).contains { $0.id == value } ? (slot, value) : nil
            }
        })
    }

    private func save() {
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: picks.map { ($0.key.rawValue, $0.value) }),
                                  forKey: Self.savedKey)
    }
    @Published private(set) var items: [MetaItem] = []
    @Published private(set) var total = 0
    @Published private(set) var hasMore = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var loadedOnce = false
    @Published private(set) var isLoading = false

    /// The next TMDB page to read (a chunk can read several).
    private var nextPage = 1
    private var generation = 0
    private var reloadTask: Task<Void, Never>?
    private var loadMoreTask: Task<(page: TMDBService.BrowsePage, next: Int), Never>?
    private var started = false
    var hideWatched: (MetaItem) -> Bool = { _ in false }

    private struct CachedChunk {
        let items: [MetaItem]
        let total: Int
        let hasMore: Bool
        let nextPage: Int
        let storedAt: Date
    }
    private static let chunkCacheLimit = 16
    private static let chunkCacheTTL: TimeInterval = 300
    private static var chunkCache: [String: CachedChunk] = [:]
    private static let cachePurgeObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification,
        object: nil, queue: .main
    ) { _ in
        Task { @MainActor in DiscoverModel.chunkCache.removeAll() }
    }

    private var cacheKey: String? {
        guard pick(.watched) != "hidden", TMDBService.hasAPIKey else { return nil }
        return "\(ProfileScopedDefaults.activeProfileID)|\(TMDBService.preferredLanguage)|\(DiscoverPins.Pin.id(of: picks, subject: subject))"
    }

    private static func cachedChunk(for key: String) -> CachedChunk? {
        guard let entry = chunkCache[key] else { return nil }
        if Date().timeIntervalSince(entry.storedAt) > chunkCacheTTL {
            chunkCache.removeValue(forKey: key)
            return nil
        }
        return entry
    }

    private static func storeChunk(_ entry: CachedChunk, for key: String) {
        _ = cachePurgeObserver
        chunkCache[key] = entry
        while chunkCache.count > chunkCacheLimit,
              let oldest = chunkCache.min(by: { $0.value.storedAt < $1.value.storedAt })?.key {
            chunkCache.removeValue(forKey: oldest)
        }
    }

    /// The sides asked: films, shows, or both.
    var sides: [Bool] {
        switch pick(.type) {
        case "shows": [false]
        case "both": [true, false]
        default: [true]
        }
    }

    var countLabel: String {
        switch pick(.type) {
        case "shows": "shows"
        case "both": "titles"
        default: "movies"
        }
    }

    func countLabel(for count: Int) -> String {
        switch pick(.type) {
        case "shows": count == 1 ? "show" : "shows"
        case "both": count == 1 ? "title" : "titles"
        default: count == 1 ? "movie" : "movies"
        }
    }

    var defaultPicks: [Slot: String] { subject.map(Self.opening) ?? [:] }

    var isFiltered: Bool {
        Slot.allCases.contains { slot in
            pick(slot) != (defaultPicks[slot] ?? slot.defaultID)
        }
    }

    func pick(_ slot: Slot) -> String { picks[slot] ?? Self.options(slot)[0].id }
    func option(_ slot: Slot) -> Option {
        let id = pick(slot)
        return choices(slot).first { $0.id == id } ?? Self.options(slot)[0]
    }
    func isSet(_ slot: Slot) -> Bool { pick(slot) != Self.options(slot)[0].id }

    @discardableResult
    private func triggerReload() -> Task<Void, Never> {
        reloadTask?.cancel()
        loadMoreTask?.cancel()
        loadMoreTask = nil
        isLoadingMore = false
        let task = Task { await reload() }
        reloadTask = task
        return task
    }

    func set(_ slot: Slot, _ id: String) {
        guard pick(slot) != id else { return }
        if id == slot.defaultID { picks.removeValue(forKey: slot) }
        else { picks[slot] = id }
        if slot == .style, id == "anime" { picks.removeValue(forKey: .origin) }
        triggerReload()
    }

    func apply(preset: [Slot: String]) {
        picks = Self.normalized(preset)
        triggerReload()
    }

    func reset() {
        guard isFiltered else { return }
        picks = Self.normalized(defaultPicks)
        triggerReload()
    }

    func start() async {
        guard !started else { return }
        started = true
        async let tasteful: Void = loadPresets()
        let task = triggerReload()
        await task.value
        await tasteful
    }

    func profileSwitched() {
        guard persists, subject == nil else { return }
        suppressSave = true
        picks = Self.saved()
        suppressSave = false
        guard started else { return }
        let task = triggerReload()
        Task {
            async let tasteful: Void = loadPresets()
            await task.value
            await tasteful
        }
    }

    /// Fifteen starting points: five from your taste (the fixed ones
    /// filling in), five from this week's trending, five curveballs; none
    /// twice.
    private func loadPresets() async {
        guard !forRow else { return }
        if let subject { return await loadPoints(subject) }
        guard persists else { return }
        async let trending = TMDBService.trendingKinds()
        let model = await CueRows.tasteModel()
        let runs = [(model.map(Self.forYou) ?? []) + Self.fixedPresets,
                    Self.popular(await trending),
                    Self.curveballs(model)]
        var seen = Set<String>()
        var out: [[Slot: String]] = []
        for run in runs {
            out += run.filter { seen.insert(DiscoverPins.Pin.id(of: $0)).inserted }.prefix(5)
        }
        line = out.shuffled().map(LinePill.sentence)
    }

    /// A browse page's line: its starting points and related pages,
    /// together (pills coming in after would move the one in focus).
    private func loadPoints(_ subject: Subject) async {
        let titles: [TMDBService.WorkTitle]
        switch subject.kind {
        case .person: titles = TMDBService.work(of: await personCredits(subject.id).value)
        case .company, .network: titles = await TMDBService.work(brand: subject.id, isNetwork: subject.kind == .network)
        }
        let points = Self.points(for: subject, from: titles)
        let found = subject.kind == .person
            ? await TMDBService.collaborators(of: subject.id, in: titles)
            : await TMDBService.kindred(brand: subject.id, isNetwork: subject.kind == .network, in: titles)
        line = (points.map(LinePill.sentence)
                + found.map { LinePill.page(Subject(kind: subject.kind, id: $0.id, name: $0.name)) }).shuffled()
    }

    /// A person's credits, read once for the page.
    private func personCredits(_ id: Int) -> Task<TMDBService.PersonCredits, Never> {
        let all = credits ?? Task { await TMDBService.personCredits(id: id) }
        credits = all
        return all
    }

    /// The options whose ids hold a trait's (`"k:9882"` in `"k9882"`,
    /// `"l:da"` in `"sv|da|no"`).
    private static func option(_ slot: Slot, feature: String) -> Option? {
        let value = feature.split(separator: ":").last.map(String.init) ?? ""
        return options(slot).dropFirst().first { option in
            let id = slot == .theme ? String(option.id.dropFirst()) : option.id
            return id.split(separator: "|").contains { $0 == value }
        }
    }

    /// The anime themes: with an anime watcher, anime.
    private static let animeThemes: Set<String> = ["k237451", "k10046", "k9914", "k291483"]

    /// Your themes, your language with your genre, your genres (well
    /// rated; from your decade, else new).
    private static func forYou(_ model: CueRows.Model) -> [[Slot: String]] {
        let shares = model.taste.shares
        let features = shares.keys.sorted { model.pull($0) > model.pull($1) }
        let animeFan = (shares["g:16"] ?? 0) > 0.2 && (shares["l:ja"] ?? 0) > 0.15
        let type = model.taste.movieShare > 0.65 ? "movies" : model.taste.movieShare < 0.35 ? "shows" : "both"
        let themes = features.filter { $0.hasPrefix("k:") }.compactMap { option(.theme, feature: $0) }
        let genres = features.compactMap { feature -> Option? in
            guard feature.hasPrefix("g:"), let id = Int(feature.dropFirst(2)), id != 16,
                  let name = Genres.name(id) else { return nil }
            return options(.genre).first { $0.id == name }
        }
        let language = features.first { $0.hasPrefix("l:") && $0 != "l:en" }.flatMap { option(.origin, feature: $0) }
        let decade = features.first { $0.hasPrefix("d:") && $0 < "d:2020" }.flatMap { feature -> String? in
            guard let year = Int(feature.dropFirst(2)) else { return nil }
            return year < 1970 ? "older" : "\(year)s"
        }

        var out: [[Slot: String]] = []
        for theme in themes.prefix(2) {
            out.append(animeFan && animeThemes.contains(theme.id)
                       ? [.type: "shows", .style: "anime", .theme: theme.id]
                       : [.type: "both", .theme: theme.id])
        }
        if let language {
            var picks: [Slot: String] = language.id == "ja" && animeFan ? [.style: "anime"] : [.origin: language.id]
            picks[.type] = type
            if let genre = genres.first { picks[.genre] = genre.id }
            out.append(picks)
        }
        if let genre = genres.first { out.append([.type: type, .genre: genre.id, .rating: "good"]) }
        if genres.count > 1 {
            out.append(decade.map { [.type: type, .genre: genres[1].id, .era: $0] }
                       ?? [.type: type, .genre: genres[1].id, .order: "new"])
        }
        return out
    }

    /// This week's trending as kinds: its films' and shows' biggest genres
    /// (drama only when nothing else is), anime, a language beyond English;
    /// popular now first.
    private static func popular(_ kinds: [TMDBService.TrendingKind]) -> [[Slot: String]] {
        var genres: [String: [String: Int]] = [:]
        var anime = 0
        var languages: [String: Int] = [:]
        for kind in kinds {
            if kind.genres.contains("Animation"), kind.language == "ja" { anime += 1; continue }
            let side = kind.isMovie ? "movies" : "shows"
            for name in kind.genres {
                // (A lumped show genre as its first part: `genreWord`.)
                let id = Genres.genre(named: name)?.id ?? Genres.lumped.first { $0.value.name == name }?.key
                guard let word = id.flatMap(genreWord) else { continue }
                genres[side, default: [:]][word, default: 0] += 1
            }
            if let code = kind.language, code != "en", let origin = option(.origin, feature: "l:" + code) {
                languages[origin.id, default: 0] += 1
            }
        }
        func top(_ side: String) -> [String] {
            let counts = genres[side] ?? [:]
            let ranked = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
            return ranked.filter { $0 != "Drama" } + ranked.filter { $0 == "Drama" }
        }
        let movies = top("movies"), shows = top("shows")
        var out: [[Slot: String]] = []
        func genre(_ side: String, _ list: [String], _ index: Int) {
            guard index < list.count else { return }
            out.append([.type: side, .genre: list[index], .order: "popular"])
        }
        genre("movies", movies, 0)
        genre("shows", shows, 0)
        if anime >= 3 { out.append([.type: "both", .style: "anime", .order: "popular"]) }
        if let (language, count) = languages.max(by: { $0.value < $1.value }), count >= 3 {
            out.append([.type: "both", .origin: language, .order: "popular"])
        }
        genre("movies", movies, 1)
        genre("shows", shows, 1)
        genre("movies", movies, 2)
        genre("shows", shows, 2)
        return out
    }

    /// Good things away from your taste, new each day: a theme, a language
    /// (with your genre), an older decade, a genre you don't watch.
    private static func curveballs(_ model: CueRows.Model?) -> [[Slot: String]] {
        let shares = model?.taste.shares ?? [:]
        let day = Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 0
        var random = SeededRandom(seed: UInt64(day) &* 7919)
        func unfamiliar(_ prefix: String, _ id: String) -> Bool {
            id.split(separator: "|").allSatisfy { (shares[prefix + $0] ?? 0) < 0.02 }
        }
        let themes = options(.theme).dropFirst().filter { unfamiliar("k:", String($0.id.dropFirst())) }
            .shuffled(using: &random)
        let languages = options(.origin).dropFirst().filter { $0.id != "en" && unfamiliar("l:", $0.id) }
            .shuffled(using: &random)
        let decades = ["older": "1960", "1970s": "1970", "1980s": "1980", "1990s": "1990"]
        let eras = decades.keys.sorted().filter { unfamiliar("d:", decades[$0]!) }.shuffled(using: &random)
        let yourGenre = model.flatMap { model in
            shares.keys.filter { $0.hasPrefix("g:") && $0 != "g:16" }.max { model.pull($0) < model.pull($1) }
        }.flatMap { Int($0.dropFirst(2)) }.flatMap(Genres.name)
            .flatMap { name in options(.genre).first { $0.id == name } }
        let otherGenres = options(.genre).dropFirst().filter { genre in
            Genres.genre(named: genre.id).map { (shares["g:\($0.id)"] ?? 0) < 0.02 } ?? false
        }.shuffled(using: &random)

        var out: [[Slot: String]] = []
        if let theme = themes.first { out.append([.type: "both", .theme: theme.id, .rating: "good"]) }
        if let language = languages.first {
            var picks: [Slot: String] = [.type: "movies", .origin: language.id, .rating: "good"]
            if let yourGenre { picks[.genre] = yourGenre.id }
            out.append(picks)
        }
        if let era = eras.first { out.append([.type: "movies", .era: era, .rating: "acclaimed"]) }
        if let genre = otherGenres.first { out.append([.type: "movies", .genre: genre.id, .rating: "acclaimed"]) }
        if languages.count > 1 { out.append([.type: "shows", .origin: languages[1].id, .rating: "good"]) }
        if themes.count > 1 { out.append([.type: "both", .theme: themes[1].id, .rating: "good"]) }
        return out
    }

    private func reload() async {
        generation += 1
        let mine = generation
        let key = cacheKey
        if let key, let cached = Self.cachedChunk(for: key) {
            guard !Task.isCancelled, mine == generation else { return }
            nextPage = cached.nextPage
            items = cached.items
            total = cached.total
            hasMore = cached.hasMore
            isLoading = false
            loadedOnce = true
            return
        }
        isLoading = true
        let (result, next) = await chunk(from: 1)
        guard !Task.isCancelled, mine == generation else { return }
        if let key, !result.items.isEmpty {
            Self.storeChunk(CachedChunk(items: result.items, total: result.total, hasMore: result.hasMore,
                                        nextPage: next, storedAt: Date()),
                            for: key)
        }
        if !forRow {
            await FixedFocusImages.prefetch(result.items.prefix(12).map {
                (url: $0.poster ?? $0.background, maxDimension: PictureSize.poster)
            }, within: .milliseconds(700))
        }
        guard !Task.isCancelled, mine == generation else { return }
        nextPage = next
        items = result.items
        total = result.total
        hasMore = result.hasMore
        isLoading = false
        loadedOnce = true
    }

    func loadMore(after item: MetaItem) async {
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              index >= items.count - 10 else { return }
        await fetchNextChunk()
    }

    func searchDeeper() async {
        await fetchNextChunk()
    }

    private func fetchNextChunk() async {
        guard hasMore, !isLoading, !isLoadingMore else { return }
        isLoadingMore = true
        let mine = generation
        let startPage = nextPage
        let task = Task { await chunk(from: startPage) }
        loadMoreTask = task
        let (result, next) = await task.value
        if mine == generation {
            loadMoreTask = nil
            isLoadingMore = false
        }
        guard !Task.isCancelled, mine == generation else { return }
        nextPage = next
        hasMore = result.hasMore
        let known = Set(items.map(\.id))
        items += result.items.filter { !known.contains($0.id) }
    }

    /// Re-filters loaded items when watched state changes while "watched hidden"
    /// is active, topping up or reloading if the visible grid thins out.
    func watchedChanged() {
        guard loadedOnce, !isLoading, pick(.watched) == "hidden" else { return }
        let filtered = items.filter { !hideWatched($0) }
        guard filtered.count != items.count else { return }
        items = filtered
        if items.isEmpty && hasMore {
            triggerReload()
        } else if items.count < 12 && hasMore && !isLoadingMore {
            Task { await fetchNextChunk() }
        }
    }

    /// TMDB's total is near the count while Cue drops only the odd title
    /// itself (no IMDb id, no poster): shown as "about".
    var totalHolds: Bool {
        pick(.rating) == "any" && pick(.watched) != "hidden" && option(.era).quarter == nil && animeGenre == nil
    }

    /// Anime with a genre word: AniList's genres decide, as on their chips
    /// (`AnimeGenres`), not TMDB's query: TMDB is asked for the anime and
    /// the other words, Cue keeps those with the genre, tested on TMDB's
    /// ids before the titles are made (AniList's answers batched, no TMDB
    /// request per title: a test through each title's traits cost two and
    /// was slow); one AniList doesn't know by TMDB's genres, as the chips. A genre AniList doesn't have (Crime, War…), or a
    /// person's page (their credits, read on the device), asks TMDB's.
    var animeGenre: Int? {
        guard pick(.style) == "anime", subject?.kind != .person, let genre = Genres.genre(named: pick(.genre)),
              Genres.aniList.values.contains(genre.id) else { return nil }
        return genre.id
    }

    /// The next titles from `start`: TMDB's pages until a screenful is
    /// kept (IMDb's ratings, watched titles and a season's long runners are
    /// Cue's to drop), at most five (a season's ten: it drops many);
    /// "best for you" and "top rated" reorder three pages at a time,
    /// fetched concurrently on the initial burst.
    private func chunk(from start: Int) async -> (page: TMDBService.BrowsePage, next: Int) {
        await IMDbRatings.ready()
        guard !Task.isCancelled else { return (TMDBService.BrowsePage(items: [], total: 0, hasMore: false), start) }
        let model = pick(.order) == "foryou" ? await CueRows.tasteModel() : nil
        guard !Task.isCancelled else { return (TMDBService.BrowsePage(items: [], total: 0, hasMore: false), start) }
        let quarter = option(.era).quarter?()
        let genre = animeGenre
        // Three pages at a time where they're reordered (best for you, top
        // rated) or most are dropped (an anime genre).
        let least = model != nil || pick(.order) == "top" || genre != nil ? 3 : 1
        let rating = pick(.rating)
        let hideSeen = pick(.watched) == "hidden"
        let pages = quarter == nil && genre == nil ? 5 : 10
        var items: [MetaItem] = []
        var known = Set<String>()
        var total = 0
        var more = true
        var page = start
        if least > 1 {
            let results = await withTaskGroup(of: (Int, TMDBService.BrowsePage).self) { group in
                for p in start ..< (start + least) {
                    group.addTask { await (p, self.fetch(page: p)) }
                }
                var all: [Int: TMDBService.BrowsePage] = [:]
                for await (p, result) in group { all[p] = result }
                return all
            }
            guard !Task.isCancelled else { return (TMDBService.BrowsePage(items: [], total: 0, hasMore: false), start) }
            var batch: [MetaItem] = []
            for p in start ..< (start + least) {
                guard let result = results[p] else { continue }
                if p == start { total = result.total }
                for item in result.items where
                    !known.contains(item.id) && Self.passes(item, rating: rating) && !(hideSeen && hideWatched(item)) {
                    known.insert(item.id)
                    batch.append(item)
                }
                more = result.hasMore
                page = p + 1
                if !more { break }
            }
            if let quarter, !batch.isEmpty {
                batch = await Self.begun(batch, in: quarter)
                guard !Task.isCancelled else { return (TMDBService.BrowsePage(items: [], total: 0, hasMore: false), start) }
            }
            items = batch
        }
        while more, !Task.isCancelled, page < start + pages, page - start < least || items.count < 18 {
            let result = await fetch(page: page)
            guard !Task.isCancelled else { return (TMDBService.BrowsePage(items: [], total: 0, hasMore: false), start) }
            if page == start { total = result.total }
            var kept = result.items.filter {
                !known.contains($0.id) && Self.passes($0, rating: rating) && !(hideSeen && hideWatched($0))
            }
            if let quarter {
                kept = await Self.begun(kept, in: quarter)
                guard !Task.isCancelled else { return (TMDBService.BrowsePage(items: [], total: 0, hasMore: false), start) }
            }
            for item in kept where known.insert(item.id).inserted { items.append(item) }
            more = result.hasMore
            page += 1
        }
        guard !Task.isCancelled else { return (TMDBService.BrowsePage(items: [], total: 0, hasMore: false), start) }
        if let model { items = await Self.rank(items, by: model) }
        if pick(.order) == "top" { items = Self.byIMDb(items) }
        return (TMDBService.BrowsePage(items: items, total: total, hasMore: more), page)
    }

    /// The rating word by IMDb's own numbers, the badges' rules.
    private static func passes(_ item: MetaItem, rating: String) -> Bool {
        guard rating != "any" else { return true }
        guard let imdb = IMDbRatings.rating(item.id) else { return false }
        switch rating {
        case "good": return imdb.value >= 7 && imdb.votes >= 1_000
        case "acclaimed": return imdb.value >= 8 && imdb.votes >= 50_000
        case "gems": return imdb.value >= 7.5 && (1_000...20_000).contains(imdb.votes)
        default: return true
        }
    }

    /// A season's shows: only those that began something in it, not every
    /// show with an episode out. Anime by AniList, where each cour is its
    /// own entry dated by its start (a new cour counts; Detective Conan,
    /// One Piece, a cour begun the season before don't); TMDB's seasons
    /// lump cours and split long runners by year. Other shows: a season of
    /// TMDB's premiering in it. Films pass (their date is the release).
    private static func begun(_ items: [MetaItem], in quarter: (year: Int, quarter: Int)) async -> [MetaItem] {
        guard items.contains(where: { $0.type != "movie" }) else { return items }
        let anime = await AniList.begun(AniList.Season(quarter: quarter.quarter, year: quarter.year))
        let first = String(format: "%04d-%02d-01", quarter.year, (quarter.quarter - 1) * 3 + 1)
        let last = "\(quarter.year)-\(["03-31", "06-30", "09-30", "12-31"][quarter.quarter - 1])"
        let keep = await boundedConcurrentMap(items, limit: 8) { item -> Bool in
            guard item.type != "movie" else { return true }
            guard let found = await TMDBService.cueTraits(imdbID: item.id, type: item.type) else { return false }
            // (AniList unreached: TMDB's seasons rather than none.)
            if found.traits.genres.contains(16), found.traits.language == "ja", !anime.isEmpty {
                return anime.contains(imdb: item.id, tmdb: found.tmdbID, name: item.name)
            }
            return await TMDBService.seasonPremieres(tmdbID: found.tmdbID).contains { $0 >= first && $0 <= last }
        }
        return zip(items, keep).filter(\.1).map(\.0)
    }

    /// Top rated: TMDB's list, ordered by IMDb's weighted rating, Cue's
    /// one measure of quality (TMDB's averages run high where few vote:
    /// anime, fan favourites). A title IMDb doesn't know goes after, in
    /// TMDB's order.
    private static func byIMDb(_ items: [MetaItem]) -> [MetaItem] {
        let scores = items.map { CueRows.standing($0.id) ?? -1 }
        return zip(items, scores).enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map(\.element.0)
    }

    /// Best for you: the rows' fit for your taste, a little of the quality.
    private static func rank(_ items: [MetaItem], by model: CueRows.Model) async -> [MetaItem] {
        let keys = items.map { [$0.id, $0.type] }
        let scores = await boundedConcurrentMap(keys, limit: 8) { key -> Double in
            guard let found = await TMDBService.cueTraits(imdbID: key[0], type: key[1]) else { return -1 }
            let title = TMDBService.CueTitle(item: MetaItem(id: key[0], type: key[1], name: "", poster: nil, background: nil),
                                             tmdbID: found.tmdbID, isMovie: found.isMovie, traits: found.traits)
            return 0.7 * model.affinity(title) + 0.3 * CueRows.quality(found.traits)
        }
        return zip(items, scores).enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map(\.element.0)
    }

    /// A page of each side asked, mixed: one of each in turn (TMDB orders
    /// each side alone).
    private func fetch(page: Int) async -> TMDBService.BrowsePage {
        let pages = await withTaskGroup(of: (Bool, TMDBService.BrowsePage).self) { group in
            for side in sides { group.addTask { await (side, self.fetch(page: page, isMovie: side)) } }
            var all: [Bool: TMDBService.BrowsePage] = [:]
            for await (side, result) in group { all[side] = result }
            return all
        }
        // Only titles with an IMDb id: Cue plays by it, and its ratings
        // are IMDb's (the rows and Search leave the rest out too).
        let asked = sides.compactMap { pages[$0] }
        let lists = asked.map { $0.items.filter { $0.id.hasPrefix("tt") } }
        var items: [MetaItem] = []
        for index in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where index < list.count { items.append(list[index]) }
        }
        return TMDBService.BrowsePage(items: items, total: asked.reduce(0) { $0 + $1.total },
                                      hasMore: asked.contains(where: \.hasMore))
    }

    private func fetch(page: Int, isMovie: Bool) async -> TMDBService.BrowsePage {
        var query: [String: String] = [:]
        // Order first: a rating's vote floor may raise its own.
        let skipGenre = animeGenre != nil
        for slot in [Slot.order] + Slot.allCases.filter({ $0 != .order }) {
            if slot == .genre, skipGenre { continue }
            guard option(slot).apply(&query, isMovie) else {
                return TMDBService.BrowsePage(items: [], total: 0, hasMore: false)
            }
        }
        if pick(.order) == "new" { Self.capNewest(&query, isMovie: isMovie) }
        // "16,14": every genre asked (Style's Animation and the Genre slot).
        if let genres = query["with_genres"] {
            query["with_genres"] = genres.split(separator: ",").map(String.init).uniqued().joined(separator: ",")
        }
        switch subject?.kind {
        case .person:
            return await TMDBService.credits(await personCredits(subject!.id).value, filter: query,
                                             isMovie: isMovie, page: page)
        case .company:
            query["with_companies"] = String(subject!.id)
        case .network:
            guard !isMovie else { return TMDBService.BrowsePage(items: [], total: 0, hasMore: false) }
            query["with_networks"] = String(subject!.id)
        case nil:
            break
        }
        guard let genre = animeGenre else {
            return await TMDBService.browse(filter: query, isMovie: isMovie, page: page)
        }
        // The chips' rule (`Genres.cue`): AniList's, else TMDB's (a lumped
        // one as both its parts).
        return await TMDBService.browse(filter: query, isMovie: isMovie, page: page) { item in
            let anime = await AnimeGenres.genres(tmdbID: item.tmdbID, isMovie: item.isMovie)
            return Genres.cue(item.genreIDs, isMovie: item.isMovie, keywords: nil, anime: anime)
                .flatMap(Genres.parts).contains(genre)
        }
    }

    /// Newest: nothing not out yet, whatever the year word says (the
    /// 2020s ran to 2029, unreleased films first). A span that starts after
    /// today (Next Season) is all to come: left as it is, or a show's cap on
    /// its first air date would drop every new show in it.
    private static func capNewest(_ query: inout [String: String], isMovie: Bool) {
        let today = Date().formatted(.iso8601.year().month().day())
        let key = isMovie ? "primary_release_date" : "first_air_date"
        let start = query["\(key).gte"] ?? (isMovie ? nil : query["air_date.gte"])
        if let start, start > today { return }
        query["\(key).lte"] = min(query["\(key).lte"] ?? today, today)
    }

    // MARK: The choices

    /// Keywords as one more condition (`,`: and); each list's own `|`: any.
    static func addKeywords(_ ids: String, _ query: inout [String: String]) {
        Genres.add(ids, to: "with_keywords", &query)
    }

    static func addGenre(_ id: Int, _ query: inout [String: String]) {
        Genres.add(String(id), to: "with_genres", &query)
    }

    /// A Genre word: Cue's genre (`Genres`), each side its own way.
    private static func genre(_ name: String, _ word: String) -> Option {
        Option(id: name, word: word, name: name) { query, isMovie in
            guard let genre = Genres.genre(named: name) else { return false }
            return Genres.query(genre, isMovie: isMovie, &query)
        }
    }

    static func keyword(_ id: String, _ word: String, _ name: String) -> Option {
        Option(id: "k\(id)", word: word, name: name) { query, _ in
            addKeywords(id, &query)
            return true
        }
    }

    private static func language(_ code: String, _ word: String) -> Option {
        Option(id: code, word: word) { query, _ in
            if query["with_original_language"] == nil { query["with_original_language"] = code }
            return true
        }
    }

    private static func years(_ id: String, _ word: String, _ from: Int?, _ to: Int?) -> Option {
        Option(id: id, word: word) { query, isMovie in
            let key = isMovie ? "primary_release_date" : "first_air_date"
            if let from { query["\(key).gte"] = "\(from)-01-01" }
            if let to { query["\(key).lte"] = "\(to)-12-31" }
            return true
        }
    }

    /// The year's quarters by AniList's names: winter January–March, then
    /// spring, summer, fall.
    static let seasonNames = ["Winter", "Spring", "Summer", "Fall"]

    /// The quarter `ahead` of today's (0: this one): its year and number (1–4).
    static func quarter(ahead: Int) -> (year: Int, quarter: Int) {
        let parts = Calendar.current.dateComponents([.year, .month], from: Date())
        let index = (parts.year ?? 2026) * 4 + ((parts.month ?? 1) - 1) / 3 + ahead
        return (index / 4, index % 4 + 1)
    }

    /// A quarter: films released in it; shows on air in it (an episode
    /// out), then only those that began something in it (`begun`): new
    /// shows, new seasons and cours, no long runners. `when` read at the
    /// asking: "this season" moves on.
    private static func season(_ id: String, _ word: String, _ name: String,
                               _ when: @escaping () -> (year: Int, quarter: Int)) -> Option {
        Option(id: id, word: word, name: name) { query, isMovie in
            let (year, quarter) = when()
            let first = (quarter - 1) * 3 + 1
            let last = ["03-31", "06-30", "09-30", "12-31"][quarter - 1]
            let key = isMovie ? "primary_release_date" : "air_date"
            query["\(key).gte"] = String(format: "%04d-%02d-01", year, first)
            query["\(key).lte"] = "\(year)-\(last)"
            return true
        }
        .with(quarter: when)
    }

    private static func seasonLabel(_ when: (year: Int, quarter: Int)) -> String {
        "\(seasonNames[when.quarter - 1]) \(when.year)"
    }

    /// The year an era's id is in ("y2019", "2019-q3"), for the list's
    /// checks on its decades and years.
    static func year(ofEra id: String) -> Int? {
        if id.hasPrefix("y") { return Int(id.dropFirst()) }
        if id.contains("-q") { return Int(id.prefix(4)) }
        return nil
    }

    /// The years with pages of their own in Year's list (each with its
    /// seasons), newest first.
    static var listedYears: [Int] {
        Array((1970...Calendar.current.component(.year, from: Date())).reversed())
    }

    private static func floor(_ votes: Int, _ query: inout [String: String]) {
        query["vote_count.gte"] = String(max(votes, Int(query["vote_count.gte"] ?? "0") ?? 0))
    }

    static func options(_ slot: Slot) -> [Option] {
        let year = Calendar.current.component(.year, from: Date())
        switch slot {
        case .type:
            return [Option(id: "movies", word: "movies", name: "Movies"),
                    Option(id: "shows", word: "shows", name: "Shows"),
                    Option(id: "both", word: "movies & shows", name: "Movies & Shows")]
        case .style:
            return [
                Option(id: "any", word: "any style", name: "Any Style"),
                Option(id: "live", word: "live-action", name: "Live Action") { query, _ in
                    Genres.add("16", to: "without_genres", &query); return true
                },
                Option(id: "animation", word: "animated", name: "Animation") { query, _ in
                    addGenre(16, &query); return true
                },
                Option(id: "anime", word: "anime", name: "Anime") { query, _ in
                    addGenre(16, &query); query["with_original_language"] = "ja"; return true
                },
            ]
        case .genre:
            return [Option(id: "any", word: "any genre", name: "Any Genre")] + [
                ("Action", "action"), ("Adventure", "adventure"), ("Comedy", "comedy"), ("Crime", "crime"),
                ("Documentary", "documentary"), ("Drama", "drama"), ("Family", "family"),
                ("Fantasy", "fantasy"), ("History", "historical"), ("Horror", "horror"),
                ("Mystery", "mystery"), ("Romance", "romance"), ("Science Fiction", "sci-fi"),
                ("Thriller", "thriller"), ("War", "war"), ("Western", "western"),
            ].map { genre($0.0, $0.1) }
        case .theme:
            return [Option(id: "any", word: "anything", name: "Anything")] + Themes.discover.compactMap { pick in
                Themes.theme(pick.id).map { keyword($0.keywords, pick.word, $0.name) }
            }
        case .origin:
            return [Option(id: "any", word: "any language", name: "Any Language")] + [
                ("en", "English"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"), ("hi", "Hindi"),
                ("fr", "French"), ("es", "Spanish"), ("de", "German"), ("it", "Italian"), ("tr", "Turkish"),
                ("sv|da|no", "Scandinavian"),
            ].map { language($0.0, $0.1) }
        case .era:
            let now = quarter(ahead: 0), next = quarter(ahead: 1)
            return [
                years("any", "any year", nil, nil),
                season("season-now", "this season", "This Season · \(seasonLabel(now))") { quarter(ahead: 0) },
                season("season-next", "next season", "Next Season · \(seasonLabel(next))") { quarter(ahead: 1) },
                years("now", "this year", year, nil),
                years("recent", "the last 5 years", year - 4, nil),
                years("2020s", "the 2020s", 2020, 2029), years("2010s", "the 2010s", 2010, 2019),
                years("2000s", "the 2000s", 2000, 2009), years("1990s", "the '90s", 1990, 1999),
                years("1980s", "the '80s", 1980, 1989), years("1970s", "the '70s", 1970, 1979),
                years("older", "before 1970", nil, 1969),
            ] + listedYears.flatMap { listed in
                [years("y\(listed)", String(listed), listed, listed)] + (1...4).map { number in
                    season("\(listed)-q\(number)", seasonLabel((listed, number)), seasonLabel((listed, number))) {
                        (listed, number)
                    }
                }
            }
        case .rating:
            return [
                Option(id: "any", word: "any rating", name: "Any Rating"),
                // IMDb decides (`passes`); TMDB only narrows loosely
                // first: its votes are far fewer, its scores close.
                Option(id: "good", word: "well rated", name: "Well Rated (7+)") { query, _ in
                    query["vote_average.gte"] = "6.5"; floor(50, &query); return true
                },
                Option(id: "acclaimed", word: "acclaimed", name: "Acclaimed (8+)") { query, _ in
                    query["vote_average.gte"] = "7.2"; floor(500, &query); return true
                },
                Option(id: "gems", word: "hidden gems", name: "Hidden Gems") { query, _ in
                    query["vote_average.gte"] = "6.8"; floor(20, &query); query["vote_count.lte"] = "3000"; return true
                },
            ]
        case .order:
            return [
                Option(id: "foryou", word: "best for you first", name: "Best for You") { query, _ in
                    query["sort_by"] = "vote_count.desc"; return true
                },
                Option(id: "known", word: "best known first", name: "Best Known") { query, _ in
                    query["sort_by"] = "vote_count.desc"; return true
                },
                Option(id: "popular", word: "popular now first", name: "Popular Now") { query, _ in
                    query["sort_by"] = "popularity.desc"; floor(20, &query); return true
                },
                Option(id: "top", word: "top rated first", name: "Top Rated") { query, _ in
                    query["sort_by"] = "vote_average.desc"; floor(300, &query); return true
                },
                // (Capped at today once every word is in: `capNewest`.)
                Option(id: "new", word: "newest first", name: "Newest") { query, isMovie in
                    let key = isMovie ? "primary_release_date" : "first_air_date"
                    query["sort_by"] = "\(key).desc"
                    floor(10, &query)
                    return true
                },
            ]
        case .watched:
            return [Option(id: "shown", word: "watched included", name: "Include Watched"),
                    Option(id: "hidden", word: "watched hidden", name: "Hide Watched")]
        }
    }

    /// Starting points with no taste yet: the sentence filled in.
    static let fixedPresets: [[Slot: String]] = [
        [.type: "movies", .style: "anime", .genre: "Fantasy"],
        [.type: "shows", .style: "anime", .theme: "k237451"],
        [.type: "movies", .genre: "Thriller", .origin: "ko"],
        [.type: "movies", .era: "1980s", .rating: "good"],
        [.type: "movies", .rating: "gems"],
    ]
}

private extension Array where Element: Hashable {
    func uniqued() -> [Element] { var seen = Set<Element>(); return filter { seen.insert($0).inserted } }
}

struct DiscoverView: View {
    @StateObject private var model: DiscoverModel
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var profiles: ProfileStore
    @Environment(\.pageBack) private var pageBack
    @Environment(\.dismiss) private var dismiss
    @State private var gridBack = GridBack()
    let onOpenInPlace: (MetaItem) -> Void
    let onBack: () -> Void
    /// A browse page's related pill: that page.
    private var onOpenSubject: ((DiscoverModel.Subject) -> Void)? = nil
    /// Opened filled in from Details (a genre, a tag): a page pushed on
    /// Details' bands (that title's picture), no bar above it.
    private let opened: Bool
    private let backdrop: String?

    /// The tab.
    init(onOpenInPlace: @escaping (MetaItem) -> Void, onBack: @escaping () -> Void) {
        _model = StateObject(wrappedValue: DiscoverModel())
        opened = false
        backdrop = nil
        self.onOpenInPlace = onOpenInPlace
        self.onBack = onBack
    }

    /// Filled in, from Details (Back: the page's own way back).
    init(_ model: @autoclosure @escaping () -> DiscoverModel, backdrop: String?,
         onOpenInPlace: @escaping (MetaItem) -> Void,
         onOpenSubject: ((DiscoverModel.Subject) -> Void)? = nil) {
        _model = StateObject(wrappedValue: model())
        opened = true
        self.backdrop = backdrop
        self.onOpenInPlace = onOpenInPlace
        self.onOpenSubject = onOpenSubject
        onBack = {}
    }

    private var showsPlaceholder: Bool { !model.loadedOnce || model.isLoading }

    /// The bar's room above the grid (none on a pushed page).
    private var barRoom: CGFloat { opened ? 0 : DiscoverSentence.barRoom }
    private var headerTop: CGFloat { opened ? DiscoverSentence.top - DiscoverSentence.barRoom : DiscoverSentence.top }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if opened { TitleBandsBackground(url: backdrop) } else { ATVBackground() }
            FolderPosterGrid(
                // Filled in: focus starts on the first title (the sentence
                // is written; the titles are what you came for), the words
                // out of focus's way until they're in.
                header: AnyView(DiscoverSentence(model: model, waitsForTitles: opened, onOpenSubject: onOpenSubject)),
                headerHeight: DiscoverSentence.height,
                // Loading (the first titles, or a word changed): placeholders
                // in the grid's place, as Search's — the old titles no
                // longer match the sentence.
                items: showsPlaceholder ? FolderPosterGrid.placeholderItems : model.items,
                subtitles: Dictionary(model.items.compactMap { item in item.year.map { (item.id, $0) } },
                                      uniquingKeysWith: { first, _ in first }),
                onSelect: { _ in },
                onOpenDetails: { item in DetailTransition.shared.open(item) { onOpenInPlace(item) } },
                onDisplay: { item in Task { await model.loadMore(after: item) } },
                placeholder: showsPlaceholder,
                back: gridBack,
                // The tab: the words first, and Back's way up; filled in,
                // the titles, Back leaving from their first line.
                headerFirst: !opened,
                headerTop: headerTop,
                // The bar is on the page: it goes up with it, as Home's.
                onScroll: opened ? nil : { TopBarFollow.shared.set(-$0, for: "discover") },
                bleedTop: barRoom,
                barTab: opened ? nil : .discover)
                .padding(.top, barRoom)
                .ignoresSafeArea()
            if model.loadedOnce, !model.isLoading, model.items.isEmpty {
                VStack(spacing: 24) {
                    Text(model.hasMore
                         ? (model.isLoadingMore ? "Searching deeper…" : "Nothing matched in the first few pages.")
                         : "Nothing matches all of that. Try changing a word.")
                        .font(.system(size: 28, weight: .medium))
                        .foregroundStyle(CueInk.secondary)
                    if model.hasMore {
                        let name = model.isLoadingMore ? "Searching…" : "Search deeper"
                        TiltPillButton(pressLift: LineChip.focusScale(name: name, icon: "magnifyingglass"),
                                       action: {
                                           guard !model.isLoadingMore else { return }
                                           Task { await model.searchDeeper() }
                                       }) { focused in
                            LineChip(name: name, icon: "magnifyingglass", focused: focused)
                        }
                    } else if model.isFiltered {
                        TiltPillButton(pressLift: LineChip.focusScale(name: "Reset", icon: "arrow.counterclockwise"),
                                       action: { model.reset() }) { focused in
                            LineChip(name: "Reset", icon: "arrow.counterclockwise", focused: focused)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, headerTop + DiscoverSentence.height + 100)
            }
        }
        .task {
            let watchedStore = watched
            var cachedRevision = -1
            var cachedIDs = Set<String>()
            model.hideWatched = { item in
                if watchedStore.revision != cachedRevision {
                    cachedRevision = watchedStore.revision
                    cachedIDs = Set(watchedStore.items.values.map(\.contentID))
                }
                return cachedIDs.contains(item.id)
            }
            if !opened { await LaunchPreloader.shared.lifted() }
            guard !Task.isCancelled else { return }
            await model.start()
        }
        .onChange(of: watched.revision) { _, _ in
            model.watchedChanged()
        }
        // The tab: one of your rows opened from Settings (Your Rows).
        .onReceive(DiscoverPins.shared.$opening) { pin in
            guard !opened, let pin, pin.subject == nil else { return }
            model.load(pin)
            DispatchQueue.main.async { DiscoverPins.shared.opening = nil }
        }
        .onChange(of: profiles.activeProfileID) { _, _ in
            guard !opened else { return }
            model.profileSwitched()
        }
        .onExitCommand {
            // The tab: the page up to its top on the way, focus on the bar
            // (never the sentence), as every tab.
            guard !gridBack.handle(then: opened ? nil : onBack) else { return }
            if !opened { onBack() } else if let pageBack { pageBack() } else { dismiss() }
        }
    }
}

/// The sentence: plain words joining the slots' words, each slot a flat
/// pill (set ones on the selected grey), then the starting points.
private struct DiscoverSentence: View {
    @ObservedObject var model: DiscoverModel
    /// Filled in: out of focus's way until the titles are in (they take
    /// it first). Here, not on the grid's side: its header is made once.
    var waitsForTitles = false
    /// A related person's, studio's or network's page.
    var onOpenSubject: ((DiscoverModel.Subject) -> Void)? = nil
    @ObservedObject private var pins = DiscoverPins.shared
    /// Each word's place on the screen: its list opens under it.
    @State private var anchors = DiscoverAnchors()
    /// Coming in: the sentence's first word. Only it is bound (a focus
    /// value for every word redrew the whole sentence and its line on each
    /// move between words); a scope's default only held the first time.
    @FocusState private var onFirst: Bool

    /// From the screen's top to the first line (the grid's room above
    /// the header): its pills' tops where Home's billboard card's top is.
    static var top: CGFloat { StagePictureView.homeCard.minY - (sentenceLine - pill) / 2 }
    /// The starting points' line.
    static let line: CGFloat = 72
    /// Each of the sentence's two lines: its pills 16 pt apart (in 72 pt
    /// lines the 64 pt pills were 8 apart, about 4 with one grown).
    static let sentenceLine: CGFloat = 80
    /// A word's pill: tvOS's own (Search's suggestions, measured): the
    /// descenders as far from its edge as there (58 put a g or y close to it).
    static let pill: CGFloat = 64
    /// Above and below the recommendation pills: 32 pt above, 48 pt below
    /// (8 pt below the 64 pt sentence pills + 14 + 10 pt above the 52 pt chips = 32 pt;
    /// 10 pt below the chips + 26 + 12 pt `FolderGridController.firstLineGap` = 48 pt).
    private static let pillsTop: CGFloat = 14
    private static let pillsBottom: CGFloat = 26
    /// The top bar's room: the grid's frame starts under it.
    static let barRoom: CGFloat = 110
    static let height: CGFloat = sentenceLine * 2 + line + pillsTop + pillsBottom

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                // The count at the first line's end, on the rows' right edge.
                HStack(spacing: 0) {
                    line(firstLine)
                    Spacer(minLength: 24)
                    statusView
                }
                line(secondLine)
            }
            .padding(.horizontal, FixedFocusMetrics.titleInset)
            // Side-scrolling, as Search's: Add to Home (On Home once it
            // is: Select takes it off), then the starting points.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LineChip.gap) {
                    if model.pinnable {
                        let pinned = pins.pin(for: model.picks, subject: model.subject) != nil
                        if pinned || !pins.full {
                            let name = pinned ? "On Home" : "＋ Add to Home"
                            TiltPillButton(pressLift: LineChip.focusScale(name: name, checked: pinned),
                                           action: { model.togglePin() }) { focused in
                                LineChip(name: name, checked: pinned, active: pinned, focused: focused)
                            }
                        } else {
                            // (Eight on Home: room is made in Settings.)
                            Text("Home has \(DiscoverPins.limit) of your rows")
                                .font(.system(size: 24))
                                .foregroundStyle(CueInk.tertiary)
                                .padding(.horizontal, 8)
                        }
                    }
                    if model.isFiltered {
                        TiltPillButton(pressLift: LineChip.focusScale(name: "Reset", icon: "arrow.counterclockwise"),
                                       action: {
                                           model.reset()
                                           onFirst = true
                                       }) { focused in
                            LineChip(name: "Reset", icon: "arrow.counterclockwise", focused: focused)
                        }
                    }
                    let currentID = DiscoverPins.Pin.id(of: model.picks, subject: model.subject)
                    ForEach(model.line, id: \.self) { pill in
                        switch pill {
                        case let .sentence(picks):
                            let name = DiscoverModel.name(of: picks, subject: model.subject)
                            let active = DiscoverPins.Pin.id(of: picks, subject: model.subject) == currentID
                            TiltPillButton(pressLift: LineChip.focusScale(name: name),
                                           action: { model.apply(preset: picks) }) { focused in
                                LineChip(name: name, active: active, focused: focused)
                            }
                        case let .page(other):
                            let icon = Self.icon(other.kind)
                            TiltPillButton(pressLift: LineChip.focusScale(name: other.name, icon: icon),
                                           action: { onOpenSubject?(other) }) { focused in
                                LineChip(name: other.name, icon: icon, focused: focused)
                            }
                        }
                    }
                }
                .padding(.horizontal, FixedFocusMetrics.titleInset)
                .frame(height: Self.line)
            }
            .scrollClipDisabled()
            .padding(.top, Self.pillsTop)
            .focusSection()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disabled(waitsForTitles && !model.loadedOnce)
        .defaultFocus($onFirst, true)
        // The tab's (a filled-in page has no bar to come from).
    }

    /// Discover's: "Show me [genre] [style] [movies] about [theme]"; a
    /// browse page's: "Show me [genre] [style] [movies & shows] with Bryan
    /// Cranston".
    private var firstLine: [Part] {
        guard let subject = model.subject else {
            return [.word("Show me"), .slot(.genre), .slot(.style), .slot(.type), .word("about"), .slot(.theme)]
        }
        var parts: [Part] = [.word("Show me"), .slot(.genre), .slot(.style)]
        parts.append(subject.kind == .network ? .word("shows") : .slot(.type))
        parts += [.word(subject.preposition), .name(subject.name)]
        return parts
    }

    /// The rest (browse pages and anime hide language, since anime forces Japanese).
    private var showsOrigin: Bool {
        model.subject == nil && model.pick(.style) != "anime"
    }

    private var secondLine: [Part] {
        (showsOrigin ? [.word("in"), .slot(.origin)] : [])
            + [.word(DiscoverModel.eraWord(model.subject)), .slot(.era), .word("·"), .slot(.rating), .word("·"), .slot(.order),
               .word("·"), .slot(.watched)]
    }

    /// A related pill's symbol: it opens a page, not a sentence.
    private static func icon(_ kind: DiscoverModel.Subject.Kind) -> String {
        switch kind {
        case .person: "person.fill"
        case .company: "building.2.fill"
        case .network: "tv.fill"
        }
    }

    private struct Status: Equatable {
        var lead: String? = nil
        let number: String?
        let label: String
    }

    /// TMDB's total, rounded to two figures ("about 1,200"): Cue drops a
    /// few titles of it itself, so it's a size, not a count.
    private static func about(_ total: Int) -> String {
        guard total >= 100 else { return total.formatted(.number) }
        let step = Int(pow(10, floor(log10(Double(total))) - 1))
        return (Int((Double(total) / Double(step)).rounded()) * step).formatted(.number)
    }

    @ViewBuilder
    private var statusView: some View {
        let status = status
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            if let lead = status.lead {
                Text(lead)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(CueInk.secondary)
            }
            if let number = status.number {
                Text(number)
                    .font(.system(size: 28, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(CueInk.body)
            }
            Text(status.label)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(CueInk.secondary)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .animation(Motion.fade, value: status)
    }

    private var status: Status {
        guard model.loadedOnce, !model.isLoading else {
            return Status(number: nil, label: "Looking…")
        }
        var lead: String? = nil
        let number: String?
        let baseLabel: String
        if model.totalHolds, model.hasMore {
            lead = "About"
            number = Self.about(model.total)
            baseLabel = model.countLabel(for: model.total)
        } else if model.items.isEmpty {
            number = model.hasMore ? nil : "0"
            baseLabel = model.hasMore ? "Filtered" : model.countLabel
        } else if model.hasMore {
            number = "\(model.items.count.formatted(.number))+"
            baseLabel = model.countLabel
        } else {
            number = model.items.count.formatted(.number)
            baseLabel = model.countLabel(for: model.items.count)
        }
        let label = model.isLoadingMore ? "\(baseLabel) · Loading…" : baseLabel
        return Status(lead: lead, number: number, label: label)
    }

    /// The word's choices in the menus' glass panel, under it; a pick
    /// changes the sentence and the titles under it, the page staying.
    private func open(_ slot: DiscoverModel.Slot) {
        guard let view = anchors.views[slot.rawValue], view.window != nil else { return }
        let current = model.pick(slot)
        let entries = slot == .era ? eraEntries(current) : model.choices(slot).map { option in
            MenuEntry(title: option.name ?? option.word.capitalized, icon: "", checked: option.id == current) {
                model.set(slot, option.id)
            }
        }
        HoldMenu.shared.open(HoldMenuRequest(entries: entries, anchor: view.convert(view.bounds, to: nil),
                                             below: true))
    }

    /// Year's list in pages: the relative and broad choices, then each
    /// decade's page (all of it, then its years), each year's page (all
    /// of it, then its four seasons). A decade or year holding the pick
    /// has its check.
    private func eraEntries(_ current: String) -> [MenuEntry] {
        let options = Dictionary(model.choices(.era).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let pickedYear = DiscoverModel.year(ofEra: current)
        func choice(_ id: String, _ title: String? = nil) -> MenuEntry? {
            guard let option = options[id] else { return nil }
            return MenuEntry(title: title ?? option.name ?? option.word.capitalized, icon: "",
                             checked: id == current) { model.set(.era, id) }
        }
        func yearPage(_ year: Int) -> MenuEntry {
            MenuEntry(title: String(year), icon: "", checked: pickedYear == year, run: {},
                      pageTitle: String(year)) {
                [choice("y\(year)", "All of \(year)")].compactMap { $0 } + (1...4).compactMap { number in
                    choice("\(year)-q\(number)", DiscoverModel.seasonNames[number - 1])
                }
            }
        }
        let years = DiscoverModel.listedYears
        let decades = [("2020s", 2020), ("2010s", 2010), ("2000s", 2000), ("1990s", 1990), ("1980s", 1980), ("1970s", 1970)]
        let decadePages = decades.map { id, start in
            MenuEntry(title: id, icon: "",
                      checked: current == id || pickedYear.map { (start...start + 9).contains($0) } == true,
                      run: {}, pageTitle: id) {
                [choice(id, "All of the \(id)")].compactMap { $0 }
                    + years.filter { (start...start + 9).contains($0) }.map(yearPage)
            }
        }
        return ["any", "season-now", "season-next", "now", "recent"].compactMap { choice($0) }
            + decadePages + [choice("older")].compactMap { $0 }
    }

    enum Part: Hashable { case word(String), slot(DiscoverModel.Slot), name(String) }

    /// Between two pills: room for one grown (10 pt a side at most) to
    /// stay clear of the other. Between a pill and a word or a dot a little
    /// less; between plain words, a space's worth.
    private static let pillGap: CGFloat = 20
    private static let wordGap: CGFloat = 16
    private static let plainGap: CGFloat = 12

    private static func gap(before part: Part, in parts: [Part]) -> CGFloat {
        guard let index = parts.firstIndex(of: part), index > 0 else { return 0 }
        switch (parts[index - 1], part) {
        case (.slot, .slot): return pillGap
        case (.slot, _), (_, .slot): return wordGap
        default: return plainGap
        }
    }

    private func line(_ parts: [Part]) -> some View {
        HStack(spacing: 0) {
            ForEach(parts, id: \.self) { part in
                linePart(part).padding(.leading, Self.gap(before: part, in: parts))
            }
        }
        .frame(height: Self.sentenceLine)
        .focusSection()
    }

    @ViewBuilder
    private func linePart(_ part: Part) -> some View {
                switch part {
                case let .word(text):
                    Text(text)
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(CueInk.secondary)
                case let .name(text):
                    Text(text)
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(CueInk.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                case let .slot(slot):
                    let word = TiltPillButton(
                        pressLift: SentenceWord.focusScale(model.option(slot).word, set: model.isSet(slot)),
                        action: { open(slot) },
                        onAnchor: { anchors.views[slot.rawValue] = $0 }
                    ) { focused in
                        SentenceWord(text: model.option(slot).word, set: model.isSet(slot), focused: focused)
                    }
                    if slot == .genre { word.focused($onFirst) } else { word }
                }
    }
}

/// A word of the sentence, tvOS's own pill (Search's suggestions, measured):
/// 24 pt each side, focused grown about 13 % with a larger, softer shadow;
/// a long word grows 10 pt a side at most, so it never reaches its
/// neighbour 12 pt away (the line's chips' rule).
private struct SentenceWord: View {
    let text: String
    let set: Bool
    let focused: Bool

    private static let padding: CGFloat = 24
    private static let grow: CGFloat = 10
    private static let maxScale: CGFloat = 1.13

    private static func font(set: Bool) -> UIFont {
        .systemFont(ofSize: 34, weight: set ? .semibold : .regular)
    }

    static func focusScale(_ text: String, set: Bool) -> CGFloat {
        let width = (text as NSString).size(withAttributes: [.font: font(set: set)]).width + padding * 2
        return min(maxScale, 1 + 2 * grow / width)
    }

    var body: some View {
        Text(text)
            .font(.system(size: 34, weight: set ? .semibold : .regular))
            .lineLimit(1)
            .padding(.horizontal, Self.padding)
            .frame(height: DiscoverSentence.pill)
            .modifier(FlatPillFocus(lit: focused,
                                    rest: set ? CueInk.primary : CueInk.tertiary,
                                    fill: set ? FlatControl.selected : FlatControl.rest,
                                    scale: Self.focusScale(text, set: set),
                                    shadow: .native))
    }
}

/// The sentence's words as UIKit sees them (the list opens under the one
/// pressed, in window points).
@MainActor
private final class DiscoverAnchors {
    var views: [String: UIView] = [:]
}

/// A pill in Discover's line: a sentence (a check before one on Home), or
/// Add to Home. A name too long for its room runs while focused.
private struct LineChip: View {
    let name: String
    var checked = false
    var active = false
    /// A symbol before the name (a related page's kind).
    var icon: String? = nil
    let focused: Bool

    private static let font = UIFont.systemFont(ofSize: 24, weight: .medium)
    /// The words' room at most: about half the screen.
    private static let room: CGFloat = 760
    /// Between pills; focused, one grows at most `grow` each side (6 % of
    /// a long one ate the gap and touched its neighbours), leaving 8 pt
    /// (24 apart read loose).
    static let gap: CGFloat = 18
    private static let grow: CGFloat = 10

    static func focusScale(name: String, checked: Bool = false, icon: String? = nil) -> CGFloat {
        let width = (name as NSString).size(withAttributes: [.font: font]).width
        let pill = min(width, room) + 44 + (checked || icon != nil ? 32 : 0)
        return min(1.06, 1 + 2 * grow / pill)
    }

    var body: some View {
        let restInk = active ? CueInk.primary : CueInk.body
        let ink = focused ? FlatControl.contentOnFocus : restInk
        let width = (name as NSString).size(withAttributes: [.font: Self.font]).width
        let long = width > Self.room
        let scale = Self.focusScale(name: name, checked: checked, icon: icon)
        HStack(spacing: 10) {
            if checked || icon != nil {
                Image(systemName: icon ?? "checkmark")
                    .font(.system(size: 22, weight: .semibold))
            }
            Text(name)
                .font(.system(size: 24, weight: .medium))
                .lineLimit(1)
                .frame(width: long ? Self.room : nil, alignment: .leading)
                .opacity(focused && long ? 0 : 1)
                .overlay {
                    if focused, long { RunningText(text: name, color: UIColor(ink)) }
                }
        }
        .padding(.horizontal, 22)
        .frame(height: 52)
        .modifier(FlatPillFocus(lit: focused,
                                rest: restInk,
                                fill: active ? FlatControl.selected : FlatControl.rest,
                                scale: scale))
    }
}

/// The player's running line (`RunningLine`) in SwiftUI: too long for its
/// place, it runs after a short rest.
private struct RunningText: UIViewRepresentable {
    let text: String
    let color: UIColor

    func makeUIView(context: Context) -> RunningLine {
        let line = RunningLine(font: .systemFont(ofSize: 24, weight: .medium), rest: 0.8)
        line.setContentHuggingPriority(.defaultLow, for: .horizontal)
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return line
    }

    func updateUIView(_ line: RunningLine, context: Context) {
        line.text = text
        line.color = color
        line.running = true
    }
}

/// Your rows: Discover's sentences put on Home (per profile, eight at
/// most), each a large row from Home's second large-row slot on (after
/// Because You Watched), in your order, its name after the Discover compass:
/// the sentence in title case, or a name of your own. Arranged in Settings →
/// Home & Details → Your Rows. Their titles are fetched at launch and when
/// one is added.
@MainActor
final class DiscoverPins: ObservableObject {
    static let shared = DiscoverPins()
    static let limit = 8
    static let rowPrefix = "discover.pin."

    struct Pin: Codable, Equatable, Sendable {
        let picks: [String: String]
        /// A name of your own (nil: the sentence).
        var title: String? = nil
        /// A browse page's person, studio or network.
        var subject: DiscoverModel.Subject? = nil

        var id: String { Self.id(of: slots, subject: subject) }
        static func id(of picks: [DiscoverModel.Slot: String], subject: DiscoverModel.Subject? = nil) -> String {
            let words = DiscoverModel.normalized(picks)
                .sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.key.rawValue)=\($0.value)" }
            return ((subject.map { ["\($0.kind.rawValue)=\($0.id)"] } ?? []) + words).joined(separator: "&")
        }
        var slots: [DiscoverModel.Slot: String] {
            Dictionary(uniqueKeysWithValues: picks.compactMap { key, value in
                DiscoverModel.Slot(rawValue: key).map { ($0, value) }
            })
        }
        /// The sentence, in its own case ("Fantasy anime movies about isekai").
        @MainActor var name: String { DiscoverModel.name(of: slots, subject: subject) }
        /// Its name on Home (a subject's own name kept as it is: "the" in
        /// a studio's isn't the sentence's).
        @MainActor var rowName: String {
            if let title { return title }
            guard let subject else { return DiscoverPins.titleCase(name) }
            let mark = "\u{1}"
            return DiscoverPins.titleCase(DiscoverModel.name(of: slots, subject: DiscoverModel.Subject(
                kind: subject.kind, id: subject.id, name: mark))).replacingOccurrences(of: mark, with: subject.name)
        }
    }

    @Published private(set) var pins: [Pin] = [] { didSet { madeRows = nil } }
    /// A pin to open in Discover's tab (Your Rows' Open in Discover).
    @Published var opening: Pin?
    /// Your Rows' Add from Discover: the tab, at its sentence.
    let showDiscover = PassthroughSubject<Void, Never>()
    /// Each pin's titles, by its id.
    @Published private(set) var titles: [String: [MetaItem]] = [:] { didSet { madeRows = nil } }
    /// `rows` as last made, and the day (a name can say "This Season"):
    /// Home's body asks on every run, a tab switch too, and the names are
    /// worked out from Discover's lists (~15 ms each time in Debug).
    private var madeRows: (key: String, rows: [HomeRow])?
    private var loadedFor: Int?
    private var inFlight = Set<String>()

    private init() { load() }

    private func key(for profile: Int) -> String {
        ProfileScopedDefaults.key("cue.discover.pins", profile)
    }

    private var key: String {
        key(for: loadedFor ?? ProfileScopedDefaults.activeProfileID)
    }

    private static func decodePins(from data: Data?) -> (pins: [Pin], changed: Bool) {
        guard let decoded = data.flatMap({ try? JSONDecoder().decode([Pin].self, from: $0) }) else {
            return ([], false)
        }
        var changed = false
        var seen = Set<String>()
        var out: [Pin] = []
        for pin in decoded {
            let normalizedSlots = DiscoverModel.normalized(pin.slots)
            let normalizedPicks = Dictionary(uniqueKeysWithValues: normalizedSlots.map { ($0.key.rawValue, $0.value) })
            if normalizedPicks != pin.picks { changed = true }
            let clean = Pin(picks: normalizedPicks, title: pin.title, subject: pin.subject)
            if seen.insert(clean.id).inserted {
                out.append(clean)
            } else {
                changed = true
            }
        }
        return (out, changed)
    }

    /// The profile's pins (read again when the profile changed).
    private func load() {
        let profile = ProfileScopedDefaults.activeProfileID
        guard loadedFor != profile else { return }
        loadedFor = profile
        let decoded = Self.decodePins(from: UserDefaults.standard.data(forKey: key(for: profile)))
        pins = decoded.pins
        titles = [:]
        inFlight = []
        if decoded.changed { save() }
    }

    func setProfile(_ id: Int) {
        guard loadedFor != id else { return }
        loadedFor = id
        let decoded = Self.decodePins(from: UserDefaults.standard.data(forKey: key(for: id)))
        pins = decoded.pins
        titles = [:]
        inFlight = []
        if decoded.changed { save() }
        guard !pins.isEmpty else { return }
        Task { await refresh() }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(pins), forKey: key)
    }

    func pin(for picks: [DiscoverModel.Slot: String], subject: DiscoverModel.Subject? = nil) -> Pin? {
        let id = Pin.id(of: picks, subject: subject)
        return pins.first { $0.id == id }
    }

    /// On Home, last of your rows; never past the limit.
    func add(_ picks: [DiscoverModel.Slot: String], subject: DiscoverModel.Subject? = nil) {
        load()
        let normalized = DiscoverModel.normalized(picks)
        let pin = Pin(picks: Dictionary(uniqueKeysWithValues: normalized.map { ($0.key.rawValue, $0.value) }),
                      subject: subject)
        guard !pins.contains(where: { $0.id == pin.id }), pins.count < Self.limit else { return }
        pins.append(pin)
        save()
        let targetProfile = loadedFor
        inFlight.insert(pin.id)
        Task { await fetch(pin, for: targetProfile) }
    }

    var full: Bool { pins.count >= Self.limit }

    /// Up (−) or down (+) by `step` places (a lifted row, at its drop).
    func move(_ id: String, by step: Int) {
        load()
        guard let index = pins.firstIndex(where: { $0.id == id }), pins.indices.contains(index + step), step != 0 else { return }
        pins.insert(pins.remove(at: index), at: index + step)
        save()
    }

    /// A name of your own; empty or the sentence's: the sentence again.
    func rename(_ id: String, to title: String) {
        load()
        guard let index = pins.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let pin = pins[index]
        pins[index].title = trimmed.isEmpty || trimmed == Self.titleCase(pin.name) || trimmed == pin.name
            ? nil : trimmed
        save()
    }

    /// Your rows as they stand (Settings).
    var all: [Pin] { pins }

    func remove(_ id: String) {
        load()
        pins.removeAll { $0.id == id }
        titles[id] = nil
        save()
    }

    /// Every pin's titles (Home's load), fetched concurrently with a small window.
    func refresh() async {
        load()
        let profile = loadedFor
        let missing = pins.filter { titles[$0.id] == nil && !inFlight.contains($0.id) }
        guard !missing.isEmpty else { return }
        missing.forEach { inFlight.insert($0.id) }
        let limit = PerformanceProfile.isLowPower ? 2 : 3
        await withTaskGroup(of: Void.self) { group in
            var next = 0
            let window = min(limit, missing.count)
            while next < window {
                let pin = missing[next]
                next += 1
                group.addTask { await self.fetch(pin, for: profile) }
            }
            for await _ in group {
                if next < missing.count {
                    let pin = missing[next]
                    next += 1
                    group.addTask { await self.fetch(pin, for: profile) }
                }
            }
        }
    }

    private func fetch(_ pin: Pin, for profile: Int? = nil) async {
        let target = profile ?? loadedFor
        defer { if loadedFor == target { inFlight.remove(pin.id) } }
        // A row's 25 and the titles next in line (Home's refill).
        let fetched = Array(await DiscoverModel.titles(for: pin.slots, subject: pin.subject)
            .prefix(Self.rowLength + CueRows.spareLength))
        guard loadedFor == target else { return }
        titles[pin.id] = fetched
    }

    private static let rowLength = 25

    /// Home's rows: large rows. Not for Me is out, as from every row Cue
    /// makes; a sentence hiding what you've watched leaves it out on Home
    /// too, refilled from the titles next in line (`fresh`, `spare`).
    var rows: [HomeRow] {
        let notForMe = Set(TitleRatings.shared.snapshot().filter { $0.value.rating == .notForMe }.keys)
        let key = CueRows.dayKey(Date()) + "|" + notForMe.sorted().joined(separator: ",")
        if let made = madeRows, made.key == key { return made.rows }
        let rows = pins.compactMap { pin -> HomeRow? in
            let kept = (titles[pin.id] ?? []).filter { !notForMe.contains($0.id) }
            guard !kept.isEmpty else { return nil }
            var row = HomeRow(id: Self.rowPrefix + pin.id, title: pin.rowName,
                              items: Array(kept.prefix(Self.rowLength)))
            row.spare = Array(kept.dropFirst(Self.rowLength))
            row.fresh = pin.slots[.watched] == "hidden"
            return row
        }
        madeRows = (key, rows)
        return rows
    }

    /// Home's rows' names: title case, small words lower but first
    /// ("Fantasy Anime Movies About Isekai from the 2010s").
    static func titleCase(_ text: String) -> String {
        let small: Set<String> = ["a", "an", "and", "as", "at", "but", "by", "for", "from", "in", "into", "of",
                                  "on", "or", "the", "to", "with", "&"]
        return text.split(separator: " ", omittingEmptySubsequences: false).enumerated().map { index, word in
            let bare = word.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if index > 0, small.contains(bare) { return word.lowercased() }
            return word.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
        }.joined(separator: " ")
    }
}

/// AniList's seasons (no key): the season's anime, the most popular
/// first, with its next airing (a moment: shown on its day here) — the
/// calendar's anime. Asked once a run per list.
@MainActor
enum AniList {
    struct Season: Hashable {
        let name: String
        let year: Int
        init(name: String, year: Int) { self.name = name; self.year = year }
        /// Quarter 1–4: winter to fall.
        init(quarter: Int, year: Int) { self.init(name: AniList.names[quarter - 1], year: year) }
    }

    /// What began in a season, to match TMDB's shows against: Fribb's
    /// ids, else the names (a season's suffix aside).
    struct Begun: Sendable {
        let imdb: Set<String>
        let tmdb: Set<Int>
        let names: Set<String>
        var isEmpty: Bool { imdb.isEmpty && tmdb.isEmpty && names.isEmpty }
        func contains(imdb: String, tmdb: Int, name: String) -> Bool {
            self.imdb.contains(imdb) || self.tmdb.contains(tmdb) || names.contains(AniList.plain(name))
        }
    }

    /// A name compared across AniList and TMDB: lower case, letters and
    /// digits, "2nd Season", "Part 2" or a trailing number dropped.
    nonisolated static func plain(_ text: String) -> String {
        var text = text.lowercased()
        for suffix in [#"\s*(\d+(st|nd|rd|th)\s+)?season(\s+\d+)?$"#, #"\s*part\s+\d+$"#, #"\s+\d+$"#] {
            text = text.replacingOccurrences(of: suffix, with: "", options: .regularExpression)
        }
        return text.filter { $0.isLetter || $0.isNumber }
    }

    /// Every series that began in the season (TV, shorts, web series; up
    /// to 400, a season has fewer), as Discover's season word asks.
    static func begun(_ season: Season) async -> Begun {
        async let listed = list("""
        query($season: MediaSeason, $year: Int, $page: Int) { Page(page: $page, perPage: 50) {
          pageInfo { hasNextPage }
          media(season: $season, seasonYear: $year, type: ANIME, isAdult: false, sort: POPULARITY_DESC,
                format_in: [TV, TV_SHORT, ONA]) { \(fields) } } }
        """, ["season": season.name, "year": season.year], pages: 8)
        let ids = await AnimeIDs.map()
        var imdb = Set<String>(), tmdb = Set<Int>(), names = Set<String>()
        for show in await listed {
            if let ref = ids[show.id] {
                if let id = ref.imdb { imdb.insert(id) }
                if let id = ref.tmdb, !ref.isMovie { tmdb.insert(id) }
            }
            for name in [show.english, show.romaji].compactMap({ $0 }) {
                let plain = plain(name)
                if plain.count >= 4 { names.insert(plain) }
            }
        }
        return Begun(imdb: imdb, tmdb: tmdb, names: names)
    }

    struct Show: Sendable {
        let id: Int
        let english: String?
        let romaji: String?
        let banner: String?
        let cover: String?
        let format: String?
        let episodes: Int?
        let next: Date?
        let nextEpisode: Int?

        var name: String { english ?? romaji ?? "" }
        var isFilm: Bool { ["MOVIE", "SPECIAL", "OVA"].contains(format ?? "") }
    }

    fileprivate nonisolated static let names = ["WINTER", "SPRING", "SUMMER", "FALL"]

    /// AniList's: winter January–March, then spring, summer, fall.
    static func season(of date: Date) -> Season {
        let parts = Calendar.current.dateComponents([.year, .month], from: date)
        return Season(name: names[((parts.month ?? 1) - 1) / 3], year: parts.year ?? 2026)
    }

    private static let fields = """
    id title { romaji english } bannerImage coverImage { extraLarge } format episodes
    nextAiringEpisode { airingAt episode }
    """

    /// What began in the season (TV, shorts, web series, films, specials).
    /// Two pages: the 100 most popular.
    static func shows(_ season: Season) async -> [Show] {
        await list("""
        query($season: MediaSeason, $year: Int, $page: Int) { Page(page: $page, perPage: 50) {
          pageInfo { hasNextPage }
          media(season: $season, seasonYear: $year, type: ANIME, isAdult: false, sort: POPULARITY_DESC,
                format_in: [TV, TV_SHORT, ONA, MOVIE, SPECIAL, OVA]) { \(fields) } } }
        """, ["season": season.name, "year": season.year], pages: 2)
    }

    /// Shows begun before the season, still airing in it.
    static func continuing(_ season: Season) async -> [Show] {
        let month = (names.firstIndex(of: season.name) ?? 0) * 3 + 1
        return await list("""
        query($before: FuzzyDateInt, $page: Int) { Page(page: $page, perPage: 30) {
          pageInfo { hasNextPage }
          media(type: ANIME, status: RELEASING, startDate_lesser: $before, isAdult: false, sort: POPULARITY_DESC,
                format_in: [TV, TV_SHORT, ONA]) { \(fields) } } }
        """, ["before": season.year * 10000 + month * 100 + 1], pages: 1)
    }

    private static var asked: [String: Task<[Show], Never>] = [:]

    private static func list(_ query: String, _ variables: [String: AnyHashable], pages: Int) async -> [Show] {
        let key = query + variables.map { "\($0.key)=\($0.value)" }.sorted().joined()
        if let task = asked[key] { return await task.value }
        let task = Task { await fetch(query, variables, pages: pages) }
        asked[key] = task
        let shows = await task.value
        if shows.isEmpty { asked[key] = nil }
        return shows
    }

    private static func fetch(_ query: String, _ variables: [String: AnyHashable], pages: Int) async -> [Show] {
        struct Body: Decodable {
            struct DataPart: Decodable { let Page: PagePart }
            struct PagePart: Decodable { let pageInfo: Info; let media: [Media] }
            struct Info: Decodable { let hasNextPage: Bool }
            struct Media: Decodable {
                struct Title: Decodable { let romaji: String?; let english: String? }
                struct Cover: Decodable { let extraLarge: String? }
                struct Airing: Decodable { let airingAt: Int; let episode: Int }
                let id: Int
                let title: Title
                let bannerImage: String?
                let coverImage: Cover?
                let format: String?
                let episodes: Int?
                let nextAiringEpisode: Airing?
            }
            let data: DataPart
        }
        var out: [Show] = []
        for page in 1...pages {
            var request = URLRequest(url: URL(string: "https://graphql.anilist.co")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var all: [String: Any] = variables
            all["page"] = page
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": all])
            guard let (data, _) = try? await URLSession.shared.data(for: request),
                  let body = try? JSONDecoder().decode(Body.self, from: data) else {
                AppProbe.warn("anilist", "\(variables) page \(page) failed")
                break
            }
            for media in body.data.Page.media {
                out.append(Show(
                    id: media.id, english: media.title.english, romaji: media.title.romaji,
                    banner: media.bannerImage, cover: media.coverImage?.extraLarge,
                    format: media.format, episodes: media.episodes,
                    next: media.nextAiringEpisode.map { Date(timeIntervalSince1970: TimeInterval($0.airingAt)) },
                    nextEpisode: media.nextAiringEpisode?.episode))
            }
            guard body.data.Page.pageInfo.hasNextPage else { break }
        }
        return out
    }
}

/// AniList's ids to IMDb's and TMDB's: the community's list (Fribb's
/// anime-lists, ~6 MB), kept on disk a week, read once a run.
enum AnimeIDs {
    /// `films`: a film entry's TMDB ids (the list gives them as a list:
    /// `{"movie": [372058]}`; a show's as one number).
    struct Ref: Sendable {
        let imdb: String?
        let tmdb: Int?
        let isMovie: Bool
        var films: [Int] = []
    }

    @MainActor private static var task: Task<[Int: Ref], Never>?

    @MainActor static func map() async -> [Int: Ref] {
        if let task { return await task.value }
        let task = Task.detached(priority: .utility) { await read() }
        self.task = task
        return await task.value
    }

    private static let source = URL(string: "https://raw.githubusercontent.com/Fribb/anime-lists/master/anime-list-mini.json")!
    private static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    private static func read() async -> [Int: Ref] {
        let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CueCache/anime-ids.json")
        let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            .map { Date().timeIntervalSince($0) } ?? .infinity
        @Sendable func download() async -> Data? {
            guard let (fresh, _) = try? await URLSession.shared.data(from: source) else { return nil }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fresh.write(to: file)
            return fresh
        }
        // A week-old copy is read as it is, the new one fetched for the
        // next run: genres, Details and the rows wait on this list, never
        // on a 6 MB download (only the first ever).
        var data = try? Data(contentsOf: file)
        if data == nil {
            data = await download()
        } else if age > maxAge {
            Task.detached(priority: .background) { _ = await download() }
        }
        guard let data, let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var out: [Int: Ref] = [:]
        for entry in list {
            guard let anilist = entry["anilist_id"] as? Int else { continue }
            let imdb = (entry["imdb_id"] as? [String])?.first ?? entry["imdb_id"] as? String
            let ids = entry["themoviedb_id"] as? [String: Any]
            func numbers(_ value: Any?) -> [Int] { (value as? [Int]) ?? (value as? Int).map { [$0] } ?? [] }
            let films = numbers(ids?["movie"])
            let tmdb = numbers(ids?["tv"]).first ?? films.first
            guard imdb != nil || tmdb != nil else { continue }
            out[anilist] = Ref(imdb: imdb, tmdb: tmdb, isMovie: !films.isEmpty && ids?["tv"] == nil, films: films)
        }
        return out
    }
}

extension AnimeIDs {
    /// IMDb's id to AniList's entries (a show's seasons and cours share
    /// it; its films have their own).
    @MainActor private static var byIMDb: Task<[String: [Int]], Never>?

    @MainActor static func anilist(imdb: String) async -> [Int] {
        if byIMDb == nil {
            byIMDb = Task {
                let all = await map()
                return await Task.detached(priority: .utility) {
                    var out: [String: [Int]] = [:]
                    for (id, ref) in all where !ref.isMovie { if let imdb = ref.imdb { out[imdb, default: []].append(id) } }
                    return out
                }.value
            }
        }
        return await byIMDb?.value[imdb] ?? []
    }
}

extension AnimeIDs {
    /// TMDB's id ("t:1234" a show, "m:1234" a film) to AniList's entries
    /// (a show's seasons and cours share it).
    @MainActor private static var byTMDB: Task<[String: [Int]], Never>?

    @MainActor static func anilist(tmdb: Int, isMovie: Bool) async -> [Int] {
        if byTMDB == nil {
            byTMDB = Task {
                let all = await map()
                return await Task.detached(priority: .utility) {
                    var out: [String: [Int]] = [:]
                    for (id, ref) in all {
                        if ref.isMovie {
                            for film in ref.films { out["m:\(film)", default: []].append(id) }
                        } else if let tmdb = ref.tmdb {
                            out["t:\(tmdb)", default: []].append(id)
                        }
                    }
                    return out
                }.value
            }
        }
        return await byTMDB?.value["\(isMovie ? "m" : "t"):\(tmdb)"] ?? []
    }
}

/// An anime's genres, AniList's (decided 2026-12-08): curated per title,
/// nothing lumped (TMDB's Sci-Fi & Fantasy, and no Romance for shows at
/// all, read from its keywords, mislabelled: Spice and Wolf lost Fantasy
/// and Romance). An anime is a title on Fribb's list (`AnimeIDs`); its
/// genres those of at least half its entries (a show's seasons), kept on
/// disk a month. Nil: not an anime, or AniList didn't answer (TMDB's then,
/// asked again next time). `Genres.anime` reads them.
@MainActor
enum AnimeGenres {
    private static let cache = DiskCache<[String]>(name: "anilist-genres")
    private static let keep: TimeInterval = 30 * 24 * 60 * 60
    /// One lookup a title at a time, however many ask.
    private static var asking: [String: Task<[String]?, Never>] = [:]
    /// AniList failed (down, or its limit): not asked until then.
    private static var heldUntil = Date.distantPast
    /// The longest a reader waits (Details' opening, the rows, Discover's
    /// page): the lookup runs on and is kept for the next read; TMDB's
    /// genres until then.
    private static let wait: Duration = .seconds(2)

    static func genres(tmdbID: Int, isMovie: Bool) async -> [String]? {
        let key = "\(isMovie ? "m" : "t"):\(tmdbID)"
        if let hit = await cache.value(for: key, ttl: keep) { return hit }
        let entries = await AnimeIDs.anilist(tmdb: tmdbID, isMovie: isMovie)
        guard !entries.isEmpty, Date() >= heldUntil else { return nil }
        let task = asking[key] ?? Task { @MainActor in
            defer { asking[key] = nil }
            guard let found = await AnimeFranchise.nodes(entries) else {
                heldUntil = Date().addingTimeInterval(60)
                return nil
            }
            let list = Self.genres(of: entries.compactMap { found[$0]?.genres })
            await cache.store(list, for: key)
            return list
        }
        asking[key] = task
        return await withTaskGroup(of: [String]?.self) { group in
            group.addTask { await task.value }
            group.addTask { try? await Task.sleep(for: wait); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// AniList's order, those on at least half the entries.
    private static func genres(of lists: [[String]]) -> [String] {
        var counts: [String: Int] = [:]
        for list in lists { for genre in Set(list) { counts[genre, default: 0] += 1 } }
        return lists.flatMap { $0 }.reduce(into: [String]()) { out, genre in
            if !out.contains(genre), counts[genre, default: 0] * 2 >= lists.count { out.append(genre) }
        }
    }
}

/// An anime's franchise as AniList sees it (decided 2026-11-29): TMDB's
/// "Ended" is the TV show's, while the story may go on (Demon Slayer's
/// Infinity Castle films). Its entries (`AnimeIDs`) and the sequels after
/// them, followed a few links on, in batches (AniList allows about 30
/// requests a minute): something still to come keeps the show from
/// reading as ended. Failing, TMDB's answer stands.
@MainActor
enum AnimeFranchise {
    struct State: Codable, Equatable, Sendable {
        /// "RETURNING": a part of the show itself to come (a cour, a
        /// season); "CONTINUES": a sequel of its own (a film, a show IMDb
        /// lists apart) airing or to come; "HIATUS": its latest part on
        /// hiatus. Nil: nothing more (or not an anime).
        var status: String?
        /// The show's next part's first day (Returns Mar 4).
        var next: Date?
        /// Its next episode's air time (an airing part).
        var airing: Date?
    }

    struct Link: Sendable { let id: Int; let status: String?; let anime: Bool }
    struct Node: Sendable {
        let id: Int
        let genres: [String]
        let status: String?
        let format: String?
        let start: Date?
        let airing: Date?
        let sequels: [Link]
    }

    /// Nil: AniList didn't answer (asked again next time).
    static func state(imdb: String) async -> State? {
        let own = await AnimeIDs.anilist(imdb: imdb)
        guard !own.isEmpty else { return State() }
        guard let ownNodes = await nodes(own) else { return nil }
        let parts = own.compactMap { ownNodes[$0] }
        var state = State()
        let now = Date()
        state.airing = parts.compactMap(\.airing).filter { $0 > now }.min()
        let coming = parts.filter { $0.status == "NOT_YET_RELEASED" }
        if !coming.isEmpty {
            state.status = "RETURNING"
            state.next = coming.compactMap(\.start).filter { $0 > now }.min()
            return state
        }
        if parts.max(by: { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) })?.status == "HIATUS" {
            state.status = "HIATUS"
            return state
        }
        // Its sequels outside the show, a few links on (a finished film
        // leads to the next).
        var seen = Set(own)
        var frontier = parts.flatMap(\.sequels).filter { $0.anime && !seen.contains($0.id) }
        for _ in 0..<3 where !frontier.isEmpty {
            if frontier.contains(where: { ["RELEASING", "NOT_YET_RELEASED", "HIATUS"].contains($0.status ?? "") }) {
                state.status = "CONTINUES"
                return state
            }
            let next = Array(Set(frontier.map(\.id))).filter { !seen.contains($0) }
            seen.formUnion(next)
            guard let found = await nodes(next) else { return nil }
            frontier = next.compactMap { found[$0] }.flatMap(\.sequels).filter { $0.anime && !seen.contains($0.id) }
        }
        return state
    }

    // MARK: Asking, in batches

    private static var known: [Int: Node] = [:]
    private static var knownSince = Date()
    private static var pending = Set<Int>()
    private static var waiting: [(ids: [Int], done: CheckedContinuation<[Int: Node]?, Never>)] = []
    private static var flush: Task<Void, Never>?
    private static var failed = Set<Int>()

    /// The entries, from this run's answers or the next batch (gathered
    /// for 0.4 s, 50 a request).
    static func nodes(_ ids: [Int]) async -> [Int: Node]? {
        // Answers kept a few hours (the records ask once a day).
        if Date().timeIntervalSince(knownSince) > 6 * 60 * 60 { known = [:]; knownSince = Date() }
        let missing = ids.filter { known[$0] == nil }
        if missing.isEmpty { return known.filter { ids.contains($0.key) } }
        pending.formUnion(missing)
        if flush == nil {
            flush = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                await send()
            }
        }
        return await withCheckedContinuation { waiting.append((ids, $0)) }
    }

    private static func send() async {
        let ids = Array(pending)
        pending = []
        let waiters = waiting
        waiting = []
        flush = nil
        failed = []
        for chunk in stride(from: 0, to: ids.count, by: 50).map({ Array(ids[$0..<min($0 + 50, ids.count)]) }) {
            if let found = await fetch(chunk) {
                for node in found { known[node.id] = node }
            } else {
                failed.formUnion(chunk)
            }
        }
        for waiter in waiters {
            if waiter.ids.contains(where: failed.contains) { waiter.done.resume(returning: nil); continue }
            waiter.done.resume(returning: known.filter { waiter.ids.contains($0.key) })
        }
    }

    private static func fetch(_ ids: [Int]) async -> [Node]? {
        struct Body: Decodable {
            struct DataPart: Decodable { let Page: PagePart }
            struct PagePart: Decodable { let media: [Media] }
            struct Day: Decodable { let year: Int?; let month: Int?; let day: Int? }
            struct Airing: Decodable { let airingAt: Int }
            struct Edge: Decodable { let relationType: String?; let node: Target }
            struct Target: Decodable { let id: Int; let type: String?; let status: String? }
            struct Relations: Decodable { let edges: [Edge] }
            struct Media: Decodable {
                let id: Int
                let genres: [String]?
                let status: String?
                let format: String?
                let startDate: Day?
                let nextAiringEpisode: Airing?
                let relations: Relations?
            }
            let data: DataPart
        }
        let query = """
        query($ids: [Int]) { Page(perPage: 50) { media(id_in: $ids, type: ANIME) {
          id genres status format startDate { year month day } nextAiringEpisode { airingAt }
          relations { edges { relationType node { id type status } } } } } }
        """
        var request = URLRequest(url: URL(string: "https://graphql.anilist.co")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": ["ids": ids]])
        for attempt in 0..<2 {
            guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
            if (response as? HTTPURLResponse)?.statusCode == 429, attempt == 0 {
                let wait = Double((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 30
                try? await Task.sleep(for: .seconds(min(wait, 60)))
                continue
            }
            guard let body = try? JSONDecoder().decode(Body.self, from: data) else {
                AppProbe.warn("anilist", "franchise \(ids.count) ids failed")
                return nil
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
            return body.data.Page.media.map { media in
                let start = media.startDate.flatMap { day -> Date? in
                    guard let year = day.year, let month = day.month, let date = day.day else { return nil }
                    return calendar.date(from: DateComponents(year: year, month: month, day: date))
                }
                return Node(id: media.id, genres: media.genres ?? [], status: media.status, format: media.format, start: start,
                            airing: media.nextAiringEpisode.map { Date(timeIntervalSince1970: TimeInterval($0.airingAt)) },
                            sequels: (media.relations?.edges ?? []).filter { $0.relationType == "SEQUEL" }
                                .map { Link(id: $0.node.id, status: $0.node.status, anime: $0.node.type == "ANIME") })
            }
        }
        return nil
    }
}
