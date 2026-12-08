import Foundation

/// One title on the billboard, with why it's there.
struct BillboardPick: Identifiable, Equatable, Codable {
    let item: MetaItem
    let reason: BillboardReason?
    var id: String { item.id }
}

/// Why a title is on the billboard — shown small above its logo: what kind
/// of pick (muted) and the detail that makes it concrete (white); trending
/// with its rank.
enum BillboardReason: Equatable, Codable {
    case newEpisode(season: Int, episode: Int, aired: Date)
    case newSeason(season: Int, aired: Date)
    case because(title: String)
    /// Today's trending rank (1 = first).
    case trending(rank: Int)
    /// From one of Home's rows (no picks without TMDB).
    case row(title: String)
    /// The row's own reason for it, as its card's badge ("With Bryan
    /// Cranston", "Anime", "Premiere"): said better than the row's name.
    case card(CardBadge)

    /// The kind of pick: "NEW EPISODE", "BECAUSE YOU WATCHED", …
    var lead: String {
        switch self {
        case .newEpisode: return "New episode"
        case .newSeason: return "New season"
        case .because: return "Because you watched"
        case .trending: return "Trending today"
        case .row(let title): return title
        case .card(let badge): return badge.text
        }
    }

    /// The detail: "S3 E7 · Yesterday", "Dark", …
    var detail: String? {
        switch self {
        case .newEpisode(let season, let episode, let aired):
            return "S\(season) E\(episode) · \(Self.day(aired))"
        case .newSeason(let season, let aired):
            return "Season \(season) · \(Self.day(aired))"
        case .because(let title):
            return title
        case .trending, .row, .card:
            return nil
        }
    }

    /// "Today", "Yesterday", the weekday within a week, else the date.
    private static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: Date())).day ?? 0
        return (days < 7 ? weekdayFormat : dateFormat).string(from: date)
    }
    /// Made once (a formatter per call loaded its locale's data each time).
    private static let weekdayFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEE")
        return formatter
    }()
    private static let dateFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("d MMM")
        return formatter
    }()
}

/// THE BILLBOARD'S PICKS — Cue's own, from what you watch and TMDB, no
/// catalog needed:
/// - New for you, first: a new episode or season of a show you're watching,
///   have watched or saved (aired in the last `newWindow`, not seen yet).
/// - Then, alternating: Because you watched (TMDB's recommendations for your
///   last few titles) and Trending (today's, minus what you've seen) — so
///   paging through varies.
/// Every pick has a backdrop (and a logo where one exists). Without TMDB
/// only the new episodes; with too little to go on, the highlights of
/// Home's rows fill in.
@MainActor
enum BillboardPicks {
    /// What the picks are made from, read from the stores.
    @MainActor
    struct History {
        /// Series you follow: in Continue Watching, watched or saved — most
        /// recent first.
        let following: [MetaItem]
        /// Your last titles, for "Because you watched" (the day draws its
        /// seeds from them, `becausePicks`).
        let recent: [MetaItem]
        /// Everything you've watched or started (by title id).
        let seen: Set<String>
        /// Whether an episode is watched.
        let watchedEpisode: @MainActor (_ id: String, _ season: Int, _ episode: Int) -> Bool
        /// Every title watched, started or saved: how much and when (what
        /// Cue's own rows read a taste from, `CueRows.Taste`).
        let watches: [Watch]

        struct Watch: Sendable {
            let id: String
            let type: String
            var last: Date
            /// Episodes watched; a film, 1 once watched.
            var watched = 0
            var started = false
            var saved = false
            /// How far into the latest started film or episode (0…1).
            var progress = 0.0
            var name = ""
        }

        init(progress: ProgressStore, watched: WatchedStore, library: LibraryStore) {
            let started = progress.latestUnfinished
            // Most recent first: started titles and watched ones, by date.
            var events: [(id: String, type: String, name: String, date: Date, item: MetaItem?)] = []
            for entry in started {
                events.append((entry.metaID, entry.type, entry.name, entry.updatedAt,
                               MetaItem(id: entry.metaID, type: entry.type, name: entry.name,
                                        poster: entry.poster, background: entry.background,
                                        logo: entry.logo)))
            }
            // A watched episode's title can be the episode's ("Shaula /
            // Hero" for Re:Zero), not the show's: no name from it (looked
            // up by id where one's needed, `displayName`).
            func showName(_ item: WatchedItem) -> String { item.episode == nil ? item.title : "" }
            for item in watched.items.values {
                events.append((item.contentID, item.contentType, showName(item), item.watchedAt, nil))
            }
            events.sort { $0.date > $1.date }

            var seenIDs = Set<String>()
            var recent: [MetaItem] = []
            var following: [MetaItem] = []
            var followed = Set<String>()
            for event in events where seenIDs.insert(event.id).inserted {
                let item = event.item ?? MetaItem(id: event.id, type: event.type, name: event.name)
                if recent.count < BillboardPicks.seedCount { recent.append(item) }
                if item.isSeries, followed.insert(item.id).inserted { following.append(item) }
            }
            for saved in library.sorted where saved.type == "series" && followed.insert(saved.id).inserted {
                following.append(MetaItem(id: saved.id, type: saved.type, name: saved.name,
                                          poster: saved.poster, background: saved.background,
                                          description: saved.description))
            }
            self.following = following
            self.recent = recent
            self.seen = seenIDs
            self.watchedEpisode = { watched.isWatched(contentID: $0, season: $1, episode: $2) }

            var watches: [String: Watch] = [:]
            func note(_ id: String, _ type: String, _ name: String, _ date: Date, _ change: (inout Watch) -> Void) {
                var watch = watches[id] ?? Watch(id: id, type: type, last: date)
                if date > watch.last { watch.last = date }
                if watch.name.isEmpty { watch.name = name }
                change(&watch)
                watches[id] = watch
            }
            for entry in started {
                note(entry.metaID, entry.type, entry.name, entry.updatedAt) { $0.started = true; $0.progress = entry.fraction }
            }
            for item in watched.items.values { note(item.contentID, item.contentType, showName(item), item.watchedAt) { $0.watched += 1 } }
            for saved in library.sorted { note(saved.id, saved.type, saved.name, saved.addedAt) { $0.saved = true } }
            self.watches = watches.values.sorted { $0.last > $1.last }
        }
    }

    /// How many picks there are (the tabs filter them by type).
    static let count = 10
    static let newCap = 4
    static let becauseCap = 4
    /// "Because you watched": the latest title and two more of the last
    /// eight, the day choosing; of each seed's TMDB's first twenty, those
    /// clearing the bar (`CueRows.pickBar`), two of them by taste and
    /// goodness (`bangerScore`) and a little of the day's chance.
    static let seedCount = 8
    static let seedsUsed = 3
    static let recommendationsRead = 20
    /// Trending: the day draws from TMDB's first twenty.
    static let trendingRead = 20
    /// A title on the billboard's first pages rests this many days after;
    /// news (a new episode or season) never rests.
    static let restDays = 4
    static let restedPages = 5
    /// "New" means aired within this long.
    static let newWindow: TimeInterval = 10 * 24 * 60 * 60
    /// Shows checked for a new episode (a request each).
    static let followCap = 12
    private static let cacheFresh: TimeInterval = 2 * 60 * 60

    private struct SavedPicks: Codable {
        let day: String
        let at: Date
        let fingerprint: String
        let picks: [BillboardPick]
    }

    private static var cacheURL: URL {
        let profile = UserDefaults.standard.object(forKey: ProfileStore.activeKey) as? Int ?? 1
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CueCache/cue-rows/billboard-p\(profile).json")
    }

    private static func loadSaved(day: String, fingerprint: String) async -> [BillboardPick]? {
        let url = cacheURL
        let saved: SavedPicks? = await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(SavedPicks.self, from: data)
        }.value
        guard let saved, saved.day == day, saved.fingerprint == fingerprint,
              Date().timeIntervalSince(saved.at) < cacheFresh, !saved.picks.isEmpty
        else { return nil }
        return saved.picks
    }

    private static func savePicks(_ picks: [BillboardPick], day: String, fingerprint: String) {
        let url = cacheURL
        let saved = SavedPicks(day: day, at: Date(), fingerprint: fingerprint, picks: picks)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// The picks, best first; `fallback` (Home's highlights) fills in.
    static func make(history: History, addonManager: AddonManager, tmdb: Bool,
                     fallback: [BillboardPick]) async -> [BillboardPick] {
        let notForMe = Set(TitleRatings.shared.snapshot().filter { $0.value.rating == .notForMe }.keys)
        let today = CueRows.dayKey(Date())
        let fingerprint = [
            // The picks' rules (2: the bar and the mix, 2026-12-08).
            "2",
            tmdb ? "1" : "0",
            history.following.prefix(followCap).map(\.id).joined(separator: ","),
            history.recent.map(\.id).joined(separator: ","),
            String(history.seen.count),
            notForMe.sorted().joined(separator: ","),
            fallback.prefix(4).map(\.id).joined(separator: ","),
        ].joined(separator: "|")
        if let cached = await loadSaved(day: today, fingerprint: fingerprint) {
            return cached
        }

        var shown = await loadShown()
        let restSince = CueRows.dayKey(Date().addingTimeInterval(-Double(restDays) * 86_400))
        let resting = Set(shown.filter { $0.value < today && $0.value >= restSince }.keys)

        var picks: [BillboardPick] = []
        // Not for Me: never on the billboard.
        var used = notForMe
        func add(_ pick: BillboardPick, rests: Bool = true) {
            guard pick.item.background != nil, !(rests && resting.contains(pick.id)),
                  used.insert(pick.id).inserted else { return }
            picks.append(BillboardPick(item: withLogo(pick.item), reason: pick.reason))
        }

        // The rows build's taste, when it has made one (never built here:
        // the launch waits on the picks).
        let model: CueRows.Model? = tmdb ? await MainActor.run { CueRows.latestModel } : nil
        // Passed over (rows' and the billboard's own): a little further back.
        let passes = await MainActor.run { CueRows.Memory.shared.snapshot() }
        async let newItems = newForYou(history, addonManager: addonManager)
        async let becauseItems: [BillboardPick] = tmdb
            ? becausePicks(history, model: model, passes: passes, day: today, resting: resting.union(notForMe)) : []
        async let trendingItems: [BillboardPick] = tmdb
            ? trendingPicks(seen: history.seen, passes: passes, day: today) : []
        let pool = tmdb ? await MainActor.run { CueRows.latestPool } : []
        let excluded = history.seen.union(resting).union(notForMe)
        let (newPicks, because, trending) = await (newItems, becauseItems, trendingItems)
        let (forYou, acclaimed) = poolPicks(pool, model: model, seen: excluded, passes: passes, day: today)

        // THE MIX (decided 2026-12-08): your shows' news first (theirs to
        // follow: no bar), then for you (Because You Watched and your best
        // matches in turn), everyone's talking about (trending), for you,
        // acclaimed, …: some always fit you, all clear the bar.
        let news = Set(newPicks.map(\.id))
        var slots: [String: String] = [:]
        func add(_ pick: BillboardPick, slot: String, rests: Bool = true) {
            let before = picks.count
            add(pick, rests: rests)
            if picks.count > before { slots[pick.id] = slot }
        }
        for pick in newPicks { add(pick, slot: "news", rests: false) }
        var queues: [String: [BillboardPick]] = [
            "for you": interleave(because, forYou), "talked about": trending, "acclaimed": acclaimed,
        ]
        let pattern = ["for you", "talked about", "for you", "acclaimed"]
        var turn = 0
        while queues.values.contains(where: { !$0.isEmpty }), picks.count < count + 4 {
            // Its own kind, else the next that has any.
            let order = (0..<pattern.count).map { pattern[(turn + $0) % pattern.count] }
            turn += 1
            guard let slot = order.first(where: { !(queues[$0] ?? []).isEmpty }) else { break }
            add(queues[slot]!.removeFirst(), slot: slot)
        }
        // Home's rows' highlights fill in, only those clearing the bar
        // (all of them without TMDB: no bar to read).
        for pick in fallback where !tmdb || CueRows.clears(pick.id) { add(pick, slot: "rows") }

        let capped = Array(picks.prefix(count + 4))
        async let chosenPictures = fetchTMDBPictures(capped)
        async let chosenLogos = fetchTMDBLogos(capped)
        let (pictures, logos) = await (chosenPictures, chosenLogos)
        let result = capped.map { pick in
            let item = pick.item
            let bg = pictures[pick.id] ?? item.background
            let logo = logos[pick.id] ?? item.logo
            guard bg != item.background || logo != item.logo else { return pick }
            return BillboardPick(item: MetaItem(id: item.id, type: item.type, name: item.name, poster: item.poster,
                                                background: bg, logo: logo,
                                                description: item.description, releaseInfo: item.releaseInfo,
                                                imdbRating: item.imdbRating, runtime: item.runtime, genres: item.genres,
                                                cast: item.cast, videos: item.videos),
                                 reason: pick.reason)
        }
        for (index, pick) in result.prefix(count).enumerated() {
            PlayerProbe.event("picks", "billboard \(index + 1) [\(slots[pick.id] ?? "?")] \(pick.item.name) — "
                              + CueRows.describe(pick.id))
        }
        savePicks(result, day: today, fingerprint: fingerprint)
        // The first pages rest from tomorrow (the tabs and Today's Pick
        // filter a few out: a page or two over).
        for pick in result.prefix(restedPages) where !news.contains(pick.id) { shown[pick.id] = today }
        saveShown(shown.filter { $0.value >= restSince })
        return result
    }

    // MARK: Rest

    private static var shownURL: URL {
        cacheURL.deletingLastPathComponent()
            .appendingPathComponent(cacheURL.lastPathComponent.replacingOccurrences(of: "billboard-", with: "billboard-shown-"))
    }

    /// Title id: the last day it was on the billboard's first pages.
    private static func loadShown() async -> [String: String] {
        let url = shownURL
        return await Task.detached(priority: .userInitiated) {
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        }.value
    }

    private static func saveShown(_ shown: [String: String]) {
        let url = shownURL
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(shown) { try? data.write(to: url, options: .atomic) }
        }
    }

    // MARK: Sources

    /// The latest title always, then the day's draw of the rest.
    private static func becauseSeeds(_ recent: [MetaItem], day: String) -> [MetaItem] {
        guard let latest = recent.first else { return [] }
        let others = recent.dropFirst().sorted {
            CueRows.jitter(day, "billboard.seed", $0.id) < CueRows.jitter(day, "billboard.seed", $1.id)
        }
        return [latest] + others.prefix(seedsUsed - 1)
    }

    private static func becausePicks(_ history: History, model: CueRows.Model?, passes: CueRows.Passes, day: String,
                                     resting: Set<String>) async -> [BillboardPick] {
        let seeds = becauseSeeds(history.recent, day: day)
        let seen = history.seen
        let perSeed = await withTaskGroup(of: (Int, [BillboardPick]).self) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask {
                    // Watched rows synced from elsewhere can carry only the id
                    // as their name: ask TMDB, or leave this seed out.
                    guard let name = await displayName(of: seed) else { return (index, []) }
                    let recommended = await TMDBService.recommendations(imdbID: seed.id, type: seed.type,
                                                                        limit: recommendationsRead)
                    let unseen = recommended.filter {
                        !seen.contains($0.id) && !resting.contains($0.id) && $0.background != nil
                    }
                    // Their traits (TMDB's, 30 days on disk): the bar reads a
                    // new title's TMDB score, the taste its fit.
                    let found = await withTaskGroup(of: (String, CueRows.Title?).self) { traits in
                        for item in unseen {
                            traits.addTask {
                                guard let found = await TMDBService.cueTraits(imdbID: item.id, type: item.type)
                                else { return (item.id, nil) }
                                return (item.id, CueRows.Title(item: item, tmdbID: found.tmdbID,
                                                               isMovie: found.isMovie, traits: found.traits))
                            }
                        }
                        var all: [String: CueRows.Title] = [:]
                        for await (id, title) in traits { all[id] = title }
                        return all
                    }
                    let candidates = unseen.filter { CueRows.clears($0.id, traits: found[$0.id]?.traits) }
                    var fits: [String: Double] = [:]
                    if let model {
                        for (id, title) in found { fits[id] = model.affinity(title) }
                    }
                    let best = max(fits.values.max() ?? 0, 0.0001)
                    func score(_ index: Int, _ item: MetaItem) -> Double {
                        // TMDB's order without a taste.
                        let fit = model == nil
                            ? 1 - Double(index) / Double(max(candidates.count, 1))
                            : (fits[item.id] ?? 0) / best
                        return CueRows.bangerScore(fit: fit, item.id, traits: found[item.id]?.traits)
                            + 0.1 * CueRows.jitter(day, "billboard.because", item.id)
                            - passes.rotation(item.id)
                    }
                    let items = candidates.enumerated()
                        .sorted { score($0.offset, $0.element) > score($1.offset, $1.element) }
                        .prefix(2)
                        .map { BillboardPick(item: $0.element, reason: .because(title: name)) }
                    return (index, Array(items))
                }
            }
            var byIndex: [Int: [BillboardPick]] = [:]
            for await (index, items) in group { byIndex[index] = items }
            return byIndex
        }
        var out: [BillboardPick] = []
        for index in seeds.indices {
            for pick in perSeed[index] ?? [] where out.count < becauseCap {
                out.append(pick)
            }
        }
        return out
    }

    /// TMDB's first twenty that clear the bar, in the day's order: the
    /// higher a little more often first.
    private static func trendingPicks(seen: Set<String>, passes: CueRows.Passes, day: String) async -> [BillboardPick] {
        let trending = await TMDBService.trending(limit: trendingRead)
        let traits = await withTaskGroup(of: (String, CueRows.Traits?).self) { group in
            for item in trending where !seen.contains(item.id) {
                group.addTask { (item.id, await TMDBService.cueTraits(imdbID: item.id, type: item.type)?.traits) }
            }
            var all: [String: CueRows.Traits] = [:]
            for await (id, found) in group { all[id] = found }
            return all
        }
        let ranked = trending.enumerated().compactMap { index, item in
            seen.contains(item.id) || !CueRows.clears(item.id, traits: traits[item.id]) ? nil
                : (index, BillboardPick(item: item, reason: .trending(rank: index + 1)))
        }
        func score(_ entry: (Int, BillboardPick)) -> Double {
            CueRows.jitter(day, "billboard.trending", entry.1.id) * (1 - Double(entry.0) / Double(trendingRead * 2))
                - passes.rotation(entry.1.id)
        }
        return ranked.sorted { score($0) > score($1) }.map(\.1)
    }

    /// From the titles the taste was read against (`CueRows.latestPool`):
    /// your best matches (Top Picks' rule) and the acclaimed nearest you.
    private static func poolPicks(_ pool: [CueRows.Title], model: CueRows.Model?, seen: Set<String>,
                                  passes: CueRows.Passes, day: String)
        -> (forYou: [BillboardPick], acclaimed: [BillboardPick]) {
        guard let model, !pool.isEmpty else { return ([], []) }
        let picks = CueRows.topPicks(pool, model: model, seen: seen, passes: passes, day: day)
            .filter { CueRows.clears($0.item.id, traits: $0.traits) }
            .map { BillboardPick(item: $0.item, reason: .row(title: "Top Picks for You")) }
        let taken = Set(picks.map(\.id))
        var unique = Set<String>()
        let top = max(pool.map(model.affinity).max() ?? 0, 0.0001)
        let acclaimed = pool
            .filter { !seen.contains($0.item.id) && !taken.contains($0.item.id)
                && CueRows.isAcclaimed($0.item.id) && unique.insert($0.item.id).inserted }
            .map { ($0, CueRows.bangerScore(fit: model.affinity($0) / top, $0.item.id)
                    + 0.2 * CueRows.jitter(day, "billboard.acclaimed", $0.item.id) - passes.rotation($0.item.id)) }
            .sorted { $0.1 > $1.1 }
            .map { BillboardPick(item: $0.0.item, reason: .card(CardBadge(kind: .acclaimed, text: "Acclaimed"))) }
        return (picks, acclaimed)
    }

    /// One of each in turn.
    private static func interleave(_ a: [BillboardPick], _ b: [BillboardPick]) -> [BillboardPick] {
        var out: [BillboardPick] = []
        for index in 0..<max(a.count, b.count) {
            if index < a.count { out.append(a[index]) }
            if index < b.count { out.append(b[index]) }
        }
        return out
    }

    /// Cue's own rows: each pick's logo TMDB's, as the rows' (MetaHub's
    /// where TMDB has none).
    private static func fetchTMDBLogos(_ picks: [BillboardPick]) async -> [String: String] {
        await withTaskGroup(of: (String, String?).self) { group in
            for pick in picks {
                let (id, type) = (pick.item.id, pick.item.type)
                group.addTask { (id, await TMDBService.cueLogo(imdbID: id, type: type)) }
            }
            var all: [String: String] = [:]
            for await (id, logo) in group { if let logo { all[id] = logo } }
            return all
        }
    }

    /// Each pick's picture TMDB's (`TitlePictures` — Details opened from
    /// here keeps it); the add-on's where TMDB has none.
    private static func fetchTMDBPictures(_ picks: [BillboardPick]) async -> [String: String] {
        await withTaskGroup(of: (String, String?).self) { group in
            for pick in picks {
                group.addTask { (pick.id, await TitlePictures.shared.picture(for: pick.item)) }
            }
            var all: [String: String] = [:]
            for await (id, url) in group { if let url { all[id] = url } }
            return all
        }
    }

    /// A title's name for a reason line — nil when all we have is its id.
    private static func displayName(of item: MetaItem) async -> String? {
        let looksLikeID = item.name.isEmpty || item.name == item.id
            || item.name.range(of: #"^tt\d+$"#, options: [.regularExpression, .caseInsensitive]) != nil
        guard looksLikeID else { return item.name }
        // (TMDB's traits: on disk 30 days.)
        return await TMDBService.cueTraits(imdbID: item.id, type: item.type)?.traits.name
    }

    /// New episodes / seasons of the shows you follow, newest first — from
    /// each show's episode list (`SeriesEpisodes`, the Episodes page's), so
    /// "S3 E7" here is the S3 E7 there.
    private static func newForYou(_ history: History, addonManager: AddonManager) async -> [BillboardPick] {
        let now = Date()
        let shows = Array(history.following.prefix(followCap))
        let metas = await boundedConcurrentMap(shows, limit: 6) { show in
            await SeriesEpisodes.fullMeta(for: show, addonManager: addonManager)
        }
        var hits: [(meta: MetaItem, episode: MetaVideo, aired: Date)] = []
        for meta in metas {
            guard let latest = SeriesEpisodes.latestAired(in: meta),
                  let season = latest.episode.season, let number = latest.episode.episode,
                  now.timeIntervalSince(latest.aired) <= newWindow,
                  !history.watchedEpisode(meta.id, season, number) else { continue }
            hits.append((meta, latest.episode, latest.aired))
        }
        hits.sort { $0.aired > $1.aired }

        return hits.prefix(newCap).map { hit in
            // The add-on's full title; Continue Watching's artwork where it
            // has none.
            let show = history.following.first { $0.id == hit.meta.id }
            let item = MetaItem(
                id: hit.meta.id, type: "series", name: hit.meta.name,
                poster: hit.meta.poster ?? show?.poster,
                background: hit.meta.background ?? show?.background,
                logo: hit.meta.logo ?? show?.logo,
                description: hit.meta.description, releaseInfo: hit.meta.releaseInfo,
                imdbRating: hit.meta.imdbRating, runtime: hit.meta.runtime, genres: hit.meta.genres)
            let season = hit.episode.season ?? 1, number = hit.episode.episode ?? 1
            let reason: BillboardReason = number == 1 && season > 1
                ? .newSeason(season: season, aired: hit.aired)
                : .newEpisode(season: season, episode: number, aired: hit.aired)
            return BillboardPick(item: item, reason: reason)
        }
    }

    /// MetaHub's logo for an IMDb title (nil for other ids).
    static func metaHubLogo(_ id: String) -> String? {
        id.hasPrefix("tt") ? "https://images.metahub.space/logo/medium/\(id)/img" : nil
    }

    /// A logo for IMDb titles that came without one (MetaHub's; the billboard
    /// falls back to the name when it doesn't load).
    private static func withLogo(_ item: MetaItem) -> MetaItem {
        guard item.logo == nil, item.id.hasPrefix("tt") else { return item }
        return MetaItem(id: item.id, type: item.type, name: item.name, poster: item.poster,
                        background: item.background,
                        logo: metaHubLogo(item.id),
                        description: item.description, releaseInfo: item.releaseInfo,
                        imdbRating: item.imdbRating, runtime: item.runtime, genres: item.genres,
                        cast: item.cast, videos: item.videos)
    }
}

/// CUE'S OWN ROWS — Home's rows made by Cue from TMDB and what you watch.
/// A taste is read from your watching (`Taste`); a catalogue of named
/// rows (`catalogue`) is scored against it, with a daily seeded share of
/// chance so rows rotate; each row's titles are ordered for you. Each tab
/// has its own rows (`tabs`). Built on a new day or when your ratings
/// change, checked at launch, coming back to the app and back from the
/// player, never while Home sits open; saved per profile, so
/// a launch paints the last ones at once.
enum CueRows {
    typealias Title = TMDBService.CueTitle
    typealias Traits = TMDBService.TitleTraits
    typealias Watch = BillboardPicks.History.Watch

    struct Row: Codable, Sendable {
        let id: String
        let title: String
        /// "home", "movie", "series"; nil: every tab.
        let tabs: [String]?
        let items: [MetaItem]
        /// A card's badge made with the row, by title id: For You's reason;
        /// elsewhere someone in your taste, or today's top 10.
        var badges: [String: CardBadge]? = nil
        /// A tall or ranked card's picture where it isn't the backdrop
        /// (`TMDBService.cardScene`).
        var art: [String: String]? = nil
        /// Its cards; nil: posters.
        var shape: CardShape? = nil
        /// An episode row's episode per show (`episode` cards).
        var episodes: [String: EpisodeCard]? = nil
        /// The line under a `plain` card, by title id ("Finished 8 months ago").
        var subtitles: [String: String]? = nil
        /// Why each title is in it, by title id, for the Why page ("With
        /// Bryan Cranston", "Like Frieren"); none where the list's own order
        /// is the point (trending, new): the row's reason says it.
        var whys: [String: String]? = nil
        /// The titles next in line, for Hide Watched Titles to refill from
        /// (posters only: the other cards are made for their titles).
        var spare: [MetaItem]? = nil
        /// Leaves out what you've seen (finished or being watched): what
        /// you watch after the build leaves it at once on Home.
        var fresh: Bool? = nil
    }

    /// A row's cards, by what the row is for: tall showcase cards for what's
    /// chosen for you, posters opening into a wide card for browsing (large
    /// rows), Top 10's ranked grid, and Continue Watching's landscape card
    /// for a row of episodes (New Episodes, Airing Today: the episode's
    /// still, "S2:E5" and its day on it, the show over its title under it).
    /// A row's cards. `poster`: on Home a large row; `plain`: plain posters
    /// with moving focus and a second line under them, Saved for Later's
    /// (what you've watched already: nothing to inspect).
    enum CardShape: String, Codable, Sendable { case poster, plain, tall, ranked, episode, spotlight }

    /// A show's newest episode, for its card in an episode row.
    struct EpisodeCard: Codable, Sendable, Equatable {
        let season: Int
        let episode: Int
        let name: String?
        let still: String?
        let aired: Date?
    }

    /// Why a row is there (Home & Details → Why These Rows).
    struct Why: Codable, Sendable {
        let tab: String
        let title: String
        /// One plain sentence ("Anime is 64 % of what you watch.").
        let reason: String
        /// What else went into it: how you've used the row lately.
        var notes: [String]? = nil
    }

    /// A title left out of the rows, for the Why page: dropped (`note`:
    /// how far you got).
    struct LeftOut: Codable, Sendable {
        let id: String
        let type: String
        let name: String
        var note: String? = nil
        var until: Date? = nil
    }

    struct TasteLine: Codable, Sendable {
        let label: String
        let share: Double
        /// The trait's kind, its feature's first letter: g genre, k theme,
        /// l language, o country, d decade, c studio, n network, p person
        /// (nil: saved before it was kept).
        var kind: String? = nil
        /// How many times more it is in yours than in what's popular.
        var lift: Double? = nil
    }

    struct Saved: Codable, Sendable {
        let builtAt: Date
        /// The titles "Because you watched" was made from.
        let seeds: [String]
        let rows: [Row]
        /// The day the rows were chosen for; the catalogue's rows shown
        /// that day, and the day before's (rotated away from).
        let day: String
        let picked: [String]
        let previous: [String]
        /// What the taste was read from, for the Why page.
        let titles: Int
        let taste: [TasteLine]
        let why: [Why]
        /// Titles you dropped, by name (nil: saved before they were read).
        var dropped: [String]?
        /// The same with their ids and details (nil: saved before).
        var droppedTitles: [LeftOut]? = nil
        /// The rows' make (`CueRows.version`): another, and they're made again.
        var version: Int?
        /// Today's Pick's titles and when each was first up (a week apart).
        var spotlights: [String: Date]? = nil
        /// TMDB failed too many of its lists (`Health`): kept only while no
        /// whole rows are saved, and made again at the next load.
        var degraded: Bool? = nil
        /// How its lists went, for the probe.
        var health: String? = nil
    }

    /// Raised when a change to how rows are made should show at once.
    static let version = 36
    /// Today's Pick (the full-width card) doesn't show a title again for
    /// this long.
    static let spotlightRest: TimeInterval = 7 * 24 * 60 * 60
    /// A ranked row's places (Top 10).
    static let rankedLength = 10
    /// A row needs this many titles to show; your own (Pick Back Up, Watch
    /// Again) fewer: they're about you, not a catalogue running out.
    static let minimumTitles = 10
    static let minimumOwn = 5
    static let rowLength = 25
    /// Titles kept after a row's own, for Hide Watched Titles to refill from.
    static let spareLength = 10
    /// Home's large rows, the catalogue's and your own together.
    static let homeLarge = 10
    /// The best-ten grids: a person's and a studio's or network's on Home,
    /// each from the most pulling this many of its family in your taste;
    /// IMDb's votes a title needs at least (a studio's catalogue is larger:
    /// more). Ranked by IMDb's weighted rating (the Top 250's: pulled to
    /// `gridMean` by `gridWeight` votes' worth), some days (`essentialsChance`)
    /// by votes instead ("Essentials").
    static let gridChoice = 3
    static let personVotes = 2_000
    static let studioVotes = 5_000
    static let gridWeight = 25_000.0
    static let gridMean = 7.0
    static let essentialsChance = 0.35
    /// The weighted draw: a pick (a grid's subject, a large row, a slot's
    /// stand-in) comes from your taste this often, else from outside it —
    /// fresher, it finds something new, and a slot always fills. Seeded by
    /// the day: the same answer all day. (Rows named for you, Top Picks,
    /// Today's Pick, Coming Soon for You, stay all taste.)
    static let tasteShare = 0.7
    static func fromTaste(_ day: String, _ key: String) -> Bool { jitter(day, "draw", key) < tasteShare }
    /// Home's fixed rows by shape, in the places they keep (a large row
    /// after each), and each shape's rows with their weights: the day draws
    /// which goes where, the heavier first more often (Top 10 first of the
    /// grids half the days, Top Picks first of the tall rows 55 %).
    static let fixedPattern = ["tall", "ranked", "single", "tall", "ranked", "single", "tall", "single", "ranked"]
    static let fixedWeights: [String: [(String, Double)]] = [
        "tall": [("picks", 3), ("newnotable", 1.5), ("comingsoon", 1)],
        "ranked": [("top10", 2), ("person", 1), ("studio", 1)],
        "single": [("ontheair", 2), ("spotlight", 1.5), ("rewatch", 1)],
    ]
    /// The entries in the day's order: each place drawn by weight from
    /// those left.
    static func weightedOrder(_ entries: [(String, Double)], day: String, key: String) -> [String] {
        var left = entries
        var out: [String] = []
        while !left.isEmpty {
            var roll = jitter(day, key, String(out.count)) * left.reduce(0) { $0 + $1.1 }
            var index = left.count - 1
            for (position, entry) in left.enumerated() {
                if roll < entry.1 { index = position; break }
                roll -= entry.1
            }
            out.append(left.remove(at: index).0)
        }
        return out
    }
    /// Shorter films aren't what anyone means by someone's best.
    static let shortFilm = 40
    /// Studios a grid may be about besides the catalogue's own studios and
    /// networks: anime's, by TMDB's name (a title's companies are mostly
    /// its production committee — TOHO, Shueisha, TOKYO MX — not studios).
    static let animeStudios: Set<String> = [
        "mappa", "madhouse", "ufotable", "kyoto animation", "bones", "wit studio", "cloverworks",
        "production i.g", "trigger", "studio trigger", "a-1 pictures", "toei animation", "sunrise",
        "pierrot", "studio pierrot", "david production", "shaft", "white fox", "p.a. works", "science saru",
        "comix wave films", "studio ghibli", "kinema citrus", "lerche", "j.c.staff", "doga kobo",
        "studio bind", "cygamespictures", "orange", "studio 4°c", "polygon pictures",
    ]
    /// What a list is fetched until (unseen titles), at most `maxPages` pages:
    /// room for a title being in two rows already.
    static let fetchUntil = 30
    static let maxPages = 3

    private static var fileURL: URL {
        let profile = UserDefaults.standard.object(forKey: ProfileStore.activeKey) as? Int ?? 1
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CueCache/cue-rows/p\(profile).json")
    }

    static func saved() async -> Saved? {
        let url = fileURL
        return await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Saved.self, from: data)
        }.value
    }

    /// Why These Rows' Rebuild Rows (or a title let back in): new rows the
    /// next time Home comes into view, whatever else says.
    static let rebuildKey = "cue.rows.rebuild"
    static var rebuildRequested: Bool {
        get { UserDefaults.standard.bool(forKey: rebuildKey) }
        set { UserDefaults.standard.set(newValue, forKey: rebuildKey) }
    }

    static func save(_ saved: Saved) {
        rebuildRequested = false
        let url = fileURL
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(saved) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// What the rows are made again for besides a new day: your ratings
    /// (Not for Me). Your watching isn't (decided 2026-11-29: new rows
    /// whenever you came back from watching something new were too much);
    /// it reaches the rows the next day, and what you watch leaves the
    /// rows that leave out what you've seen at once (`Row.fresh`, Home).
    @MainActor static func seeds() -> [String] {
        TitleRatings.shared.signature
    }

    /// Time for new rows: none saved, degraded, from another day, or other
    /// ratings. (Every 6 hours too was before: a rebuild while you
    /// browsed, the rows changing under you; after watching too, until
    /// 2026-11-29.)
    static func due(_ saved: Saved?, seeds: [String], now: Date = Date()) -> Bool {
        guard let saved else { return true }
        return saved.degraded == true
            || rebuildRequested
            || saved.version != version
            || saved.day != dayKey(now)
            || saved.seeds != seeds
    }

    static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// The country for cinemas and services.
    static var region: String { Locale.current.region?.identifier ?? "US" }

    /// The same chance all day for the same thing (0…1): rows and titles
    /// rotate by day, not by launch. FNV-1a, since Swift's hash changes
    /// every launch.
    static func jitter(_ parts: String...) -> Double {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in parts.joined(separator: "|").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Double(hash % 10_000) / 10_000
    }

    // MARK: Traits

    /// A trait's weight in a match, by its family: genre, language, keyword,
    /// network, studio, country, decade.
    static func weight(_ feature: String) -> Double {
        switch feature.first {
        case "g": return 1.0
        case "l": return 0.9
        case "k": return 0.7
        case "n": return 0.6
        case "c": return 0.5
        case "o": return 0.4
        case "d": return 0.3
        case "p": return 0.5
        default: return 0
        }
    }

    /// TMDB's show genres as the film genres they stand for (Sci-Fi &
    /// Fantasy: both), so a film and a show share a taste.
    static func genre(_ id: Int) -> [String] {
        switch id {
        case 10759: return ["g:28", "g:12"]
        case 10765: return ["g:878", "g:14"]
        case 10768: return ["g:10752"]
        default: return ["g:\(id)"]
        }
    }

    static let genreNames: [Int: String] = [
        28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy", 80: "Crime",
        99: "Documentary", 18: "Drama", 10751: "Family", 14: "Fantasy", 36: "History",
        27: "Horror", 10402: "Music", 9648: "Mystery", 10749: "Romance", 878: "Science Fiction",
        10770: "TV Movie", 53: "Thriller", 10752: "War", 37: "Western", 10762: "Kids",
        10763: "News", 10764: "Reality", 10766: "Soap", 10767: "Talk",
    ]

    static func features(_ traits: Traits) -> Set<String> {
        var out = Set<String>()
        for id in traits.genres { out.formUnion(genre(id)) }
        for id in traits.keywords.prefix(20) { out.insert("k:\(id)") }
        for id in traits.companies.prefix(3) { out.insert("c:\(id)") }
        for id in traits.networks.prefix(2) { out.insert("n:\(id)") }
        if let language = traits.language { out.insert("l:\(language)") }
        for country in traits.countries.prefix(2) { out.insert("o:\(country)") }
        if let year = traits.year { out.insert("d:\(year / 10 * 10)") }
        for id in people(traits) { out.insert("p:\(id)") }
        return out
    }

    /// Its top cast (three) and its directors or creators; animation only
    /// the latter (voice actors say little about it).
    static func people(_ traits: Traits) -> [Int] {
        (traits.genres.contains(16) ? [] : Array((traits.cast ?? []).prefix(3))) + (traits.crew ?? [])
    }

    static func label(_ feature: String, _ taste: Taste) -> String {
        let value = String(feature.dropFirst(2))
        switch feature.first {
        case "g": return genreNames[Int(value) ?? 0] ?? feature
        case "l": return Locale.current.localizedString(forLanguageCode: value) ?? value
        case "o": return Locale.current.localizedString(forRegionCode: value) ?? value
        case "d": return "The \(value)s"
        default: return taste.labels[feature].map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? feature
        }
    }

    // MARK: Taste

    struct Taste: Sendable {
        /// Each trait's share of your watching, weighed (0…1).
        var shares: [String: Double] = [:]
        /// Films' share of it.
        var movieShare = 0.5
        var titles = 0
        var labels: [String: String] = [:]
        /// Each title's traits with its say (summing to 1): for rows that
        /// leave something out (Japanese dramas, not anime).
        var watched: [(features: Set<String>, weight: Double)] = []
        var isEmpty: Bool { titles == 0 }

        /// The share of your watching meeting every condition (any of its
        /// traits) and with none of `none`.
        func share(_ conditions: [[String]], none: [String]) -> Double {
            watched.reduce(0) { sum, title in
                conditions.contains { title.features.isDisjoint(with: $0) }
                    || !title.features.isDisjoint(with: none) ? sum : sum + title.weight
            }
        }
    }

    /// A title you watched, with its say in the taste and its traits.
    struct Known: Sendable {
        let watch: Watch
        let weight: Double
        let tmdbID: Int
        let isMovie: Bool
        let traits: Traits
    }

    private struct KnownBox: Sendable { let known: Known? }

    /// The titles a taste is read from, at most (the weightiest).
    static let tasteTitles = 60

    /// How much a title says about you: a film watched counts fully, a show
    /// more with every episode (full at 10), started or saved a little;
    /// halved every 120 days, never under a fifth (old favourites still count).
    static func engagement(_ watch: Watch, now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(watch.last)) / 86_400
        return amount(watch) * max(0.2, pow(0.5, days / 120))
    }

    /// How much of a title you watched, however long ago.
    static func amount(_ watch: Watch) -> Double {
        if watch.type == "movie" { return watch.watched > 0 ? 1 : watch.started ? 0.45 : 0.3 }
        if watch.watched > 0 { return 0.35 + 0.65 * Double(min(watch.watched, 10)) / 10 }
        return watch.started ? 0.4 : 0.3
    }

    /// A rating's say: liked and loved count more (no longer set; older
    /// ones still count), Not for Me against (`taste` takes its traits
    /// off). Dropped says nothing about the taste (time, mood, a bad
    /// stream: not the genre): not counted. A new profile's picks
    /// (`starter`) as a loved title, fading as real watching comes in
    /// (`starterFade`).
    static func rated(_ weight: Double, _ rating: TitleRatings.Rating?, dropped: Bool = false,
                      starterFade: Double = 1) -> Double {
        switch rating {
        case .love: return weight * 2
        case .like: return weight * 1.5
        case .starter: return weight * 2 * starterFade
        case .notForMe: return -0.5 * max(weight, 0.5)
        case nil: return dropped ? 0 : weight
        }
    }
    /// A new profile's picks step aside as real watching comes in: gone
    /// at `starterUntil` titles watched or started, or `starterDays` old.
    static let starterUntil = 20
    static let starterDays: Double = 90
    static func starterFade(_ entry: TitleRatings.Entry, watches: [Watch], now: Date) -> Double {
        let real = watches.filter { $0.watched > 0 || $0.started }.count
        guard now.timeIntervalSince(entry.at) < starterDays * 86_400 else { return 0 }
        return max(0, 1 - Double(real) / Double(starterUntil))
    }

    /// Rated titles not in your watching count too, as a saved one.
    static func known(_ watches: [Watch], ratings: [String: TitleRatings.Entry], dropped: Set<String>,
                      now: Date) async -> [Known] {
        var all = watches
        let watched = Set(watches.map(\.id))
        for (id, entry) in ratings where !watched.contains(id) {
            all.append(Watch(id: id, type: entry.type, last: entry.at, saved: true))
        }
        let weighed = all.map { watch -> (Watch, Double) in
            let entry = ratings[watch.id]
            let fade = entry.map { starterFade($0, watches: watches, now: now) } ?? 1
            return (watch, rated(engagement(watch, now: now), entry?.rating, dropped: dropped.contains(watch.id),
                                 starterFade: fade))
        }
            .filter { $0.1 != 0 }
            .sorted { abs($0.1) > abs($1.1) }
            .prefix(tasteTitles)
        let boxes = await boundedConcurrentMap(Array(weighed), limit: 8) { pair -> KnownBox in
            guard let found = await TMDBService.cueTraits(imdbID: pair.0.id, type: pair.0.type) else {
                return KnownBox(known: nil)
            }
            return KnownBox(known: Known(watch: pair.0, weight: pair.1, tmdbID: found.tmdbID,
                                         isMovie: found.isMovie, traits: found.traits))
        }
        return boxes.compactMap(\.known)
    }

    /// Not for Me (a negative weight) takes its traits off, never below none.
    static func taste(_ known: [Known]) -> Taste {
        var taste = Taste()
        let liked = known.filter { $0.weight > 0 }
        let total = liked.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return taste }
        var movies = 0.0
        for title in liked {
            let features = features(title.traits)
            for feature in features { taste.shares[feature, default: 0] += title.weight / total }
            taste.watched.append((features, title.weight / total))
            if title.isMovie { movies += title.weight }
            taste.labels.merge(title.traits.labels) { old, _ in old }
        }
        for title in known where title.weight < 0 {
            for feature in features(title.traits) where taste.shares[feature] != nil {
                taste.shares[feature] = max(0, (taste.shares[feature] ?? 0) + title.weight / total)
            }
        }
        taste.shares = taste.shares.filter { $0.value > 0 }
        taste.movieShare = movies / total
        taste.titles = liked.count
        return taste
    }

    /// The taste read against what's popular now: a trait counts for more
    /// where it's rarer there (anime says more about you than drama).
    struct Model: Sendable {
        let taste: Taste
        let base: [String: Double]
        let poolSize: Double
        let tasteNorm: Double

        init(taste: Taste, pool: [Title]) {
            var counts: [String: Double] = [:]
            for title in pool { for feature in features(title.traits) { counts[feature, default: 0] += 1 } }
            let size = Double(max(pool.count, 1))
            let base = counts.mapValues { $0 / size }
            self.taste = taste
            self.base = base
            self.poolSize = size
            var norm = 0.0
            for (feature, share) in taste.shares {
                let x = share * CueRows.weight(feature) * Self.idf(feature, base: base, size: size)
                norm += x * x
            }
            tasteNorm = norm.squareRoot()
        }

        static func idf(_ feature: String, base: [String: Double], size: Double) -> Double {
            log((size + 1) / ((base[feature] ?? 0) * size + 1)) + 1
        }

        func idf(_ feature: String) -> Double { Self.idf(feature, base: base, size: poolSize) }

        /// How many times more a trait is in your watching than in what's
        /// popular.
        func lift(_ feature: String) -> Double {
            (taste.shares[feature] ?? 0) / max(base[feature] ?? 0, 0.03)
        }

        /// How much a trait is yours: its share, more where it's rarer than
        /// in what's popular (at most twice).
        func pull(_ feature: String) -> Double {
            let share = taste.shares[feature] ?? 0
            let lift = lift(feature)
            return share * min(lift, 4).squareRoot()
        }

        /// How well a title matches the taste (a cosine), leaning to films or
        /// shows as you do.
        func affinity(_ title: Title) -> Double {
            guard !taste.isEmpty, tasteNorm > 0 else { return 0 }
            var dot = 0.0
            var norm = 0.0
            for feature in features(title.traits) {
                let x = CueRows.weight(feature) * idf(feature)
                norm += x * x
                dot += (taste.shares[feature] ?? 0) * x * x
            }
            guard norm > 0 else { return 0 }
            let media = title.isMovie ? taste.movieShare : 1 - taste.movieShare
            return dot / (tasteNorm * norm.squareRoot()) * (0.6 + 0.8 * media)
        }
    }

    /// The taste as the rows read it, for Discover's "best for you": made
    /// by the last rows build, else once on asking (`modelSource`, set by
    /// Home with what it builds the rows from).
    @MainActor static var latestModel: Model?
    /// The titles the taste was read against (today's popular, trending
    /// and top rated; the rows build's whole pool once it's made): the
    /// billboard's picks for you come from it.
    @MainActor static var latestPool: [Title] = []
    @MainActor static var modelSource: (@MainActor () async -> Model)?

    @MainActor static func tasteModel() async -> Model? {
        if let latestModel { return latestModel }
        guard let source = modelSource else { return nil }
        let model = await source()
        latestModel = model
        return model
    }

    /// The rows build's taste, without the rows.
    static func model(watches: [Watch], standings full: Standings,
                      ratings: [String: TitleRatings.Entry]) async -> Model {
        let standings = full.states
        let dropped = Set(standings.filter { $0.value == .dropped }.keys).filter { ratings[$0] == nil }
        async let knownTask = known(watches, ratings: ratings, dropped: dropped, now: Date())
        async let fixedTask = fixed(region: region)
        await IMDbRatings.ready()
        let pool = await fixedTask.pool
        await MainActor.run { if latestPool.isEmpty { latestPool = pool } }
        return Model(taste: taste(await knownTask), pool: pool)
    }

    /// IMDb's rating (`IMDbRatings`), steadied by its votes (few lean to
    /// 6.5), as 0…1; TMDB's only for a title IMDb doesn't have yet.
    static func quality(_ traits: Traits) -> Double {
        let (rating, votes, steadying): (Double, Double, Double) = IMDbRatings.rating(traits.imdbID)
            .map { ($0.value, Double($0.votes), 1000) } ?? (traits.rating, Double(traits.votes), 400)
        let steady = (votes / (votes + steadying)) * rating + (steadying / (votes + steadying)) * 6.5
        return min(max((steady - 5.5) / 3, 0), 1)
    }

    /// Hidden gem and Acclaimed, on IMDb's rating alone.
    static func isGem(_ imdbID: String?) -> Bool {
        guard let rating = IMDbRatings.rating(imdbID) else { return false }
        return rating.value >= 7.5 && (1_000...20_000).contains(rating.votes)
    }

    static func isAcclaimed(_ imdbID: String?) -> Bool {
        guard let rating = IMDbRatings.rating(imdbID) else { return false }
        return rating.value >= 8 && rating.votes >= 50_000
    }

    // MARK: Bangers

    /// The billboard, Top Picks and Today's Pick are for titles that are
    /// really good (decided 2026-12-08: taste alone let weak ones through;
    /// no lean to new titles: The Godfather is a pick as much as this
    /// year's): a title clears a bar on IMDb's weighted rating (the grids'
    /// and IMDb's Top 250's, `weighted`) before taste orders them.
    static let pickBar = 7.2
    /// Today's Pick, one a day: higher, and known by many.
    static let todayBar = 7.6
    static let todayVotes = 20_000
    /// Too new for IMDb (under `newVotes` there, from this year or last):
    /// TMDB's score stands in, 7.3 on 200 votes clearing `pickBar`.
    static let newVotes = 2_000
    static let newScore = 7.3
    static let newScoreVotes = 200

    /// IMDb's weighted rating: its own, pulled to `gridMean` by
    /// `gridWeight` votes' worth.
    static func weighted(_ value: Double, votes: Int) -> Double {
        (Double(votes) * value + gridWeight * gridMean) / (Double(votes) + gridWeight)
    }

    /// Where a title stands against the bars: IMDb's weighted rating; a
    /// new title TMDB's word clearing `pickBar` just; nil: not known.
    static func standing(_ imdbID: String?, traits: Traits? = nil) -> Double? {
        let imdb = IMDbRatings.rating(imdbID ?? traits?.imdbID)
        if let imdb, imdb.votes >= newVotes { return weighted(imdb.value, votes: imdb.votes) }
        if let traits, (traits.year ?? 0) >= Calendar.current.component(.year, from: Date()) - 1,
           traits.votes >= newScoreVotes, traits.rating >= newScore { return pickBar }
        return imdb.map { weighted($0.value, votes: $0.votes) }
    }

    static func clears(_ imdbID: String?, traits: Traits? = nil, bar: Double = pickBar) -> Bool {
        (standing(imdbID, traits: traits) ?? 0) >= bar
    }

    /// Fit for Today's Pick: `todayBar` and `todayVotes`.
    static func todayGrade(_ imdbID: String?) -> Bool {
        guard let imdb = IMDbRatings.rating(imdbID) else { return false }
        return imdb.votes >= todayVotes && weighted(imdb.value, votes: imdb.votes) >= todayBar
    }

    /// How good, 0…1: the bar about 0.2, 8.0 about 0.55, The Godfather 1.
    static func goodness(_ imdbID: String?, traits: Traits? = nil) -> Double {
        min(max(((standing(imdbID, traits: traits) ?? 0) - 6.8) / 2.2, 0), 1)
    }

    /// Fit and goodness multiplied: neither carries a title alone.
    static func bangerScore(fit: Double, _ imdbID: String?, traits: Traits? = nil) -> Double {
        (0.2 + fit) * (0.2 + goodness(imdbID, traits: traits))
    }

    /// The Log's line for a pick: "IMDb 8.1, 120,000 votes → 7.9".
    static func describe(_ imdbID: String?, traits: Traits? = nil) -> String {
        if let imdb = IMDbRatings.rating(imdbID ?? traits?.imdbID), imdb.votes >= newVotes {
            return "IMDb \(String(format: "%.1f", imdb.value)), \(imdb.votes) votes → "
                + String(format: "%.2f", weighted(imdb.value, votes: imdb.votes))
        }
        if let traits { return "new: TMDB \(String(format: "%.1f", traits.rating)), \(traits.votes) votes" }
        return "no rating"
    }

    // MARK: The catalogue

    struct Recipe: Sendable {
        enum Media: Sendable { case movie, series, both }
        let id: String
        let title: String
        let media: Media
        /// TMDB's discover query for films and for shows.
        let movie: [String: String]?
        let tv: [String: String]?
        /// Rows of a kind: kept apart, at most two a tab.
        let group: String
        /// For a row about no trait (acclaimed, new, short): how well it
        /// suits anyone, 0…1.
        let broad: Double
        /// In season (Christmas, Halloween…): lifted while it lasts, and why.
        var season: String? = nil

        /// What the row leaves out, as traits.
        var excluded: [String] {
            var out: [String] = []
            for query in [movie, tv].compactMap({ $0 }) {
                for part in (query["without_genres"] ?? "").split(whereSeparator: { $0 == "," || $0 == "|" }) {
                    out += Int(part).map(CueRows.genre) ?? []
                }
                for part in (query["without_keywords"] ?? "").split(whereSeparator: { $0 == "," || $0 == "|" }) {
                    out.append("k:\(part)")
                }
            }
            return out
        }

        /// What the row is about, as traits: each list a condition met by
        /// any of its traits.
        var about: [[String]] {
            var out: [[String]] = []
            for (query, isMovie) in [(movie, true), (tv, false)] {
                guard let query else { continue }
                for condition in Self.conditions(query, isMovie: isMovie) where !out.contains(condition) {
                    out.append(condition)
                }
            }
            return out
        }

        static func conditions(_ query: [String: String], isMovie: Bool) -> [[String]] {
            var out: [[String]] = []
            func split(_ key: String, _ make: (String) -> [String]) {
                guard let value = query[key] else { return }
                for part in value.split(separator: ",") {
                    out.append(part.split(separator: "|").flatMap { make(String($0)) })
                }
            }
            split("with_genres") { Int($0).map(CueRows.genre) ?? [] }
            split("with_keywords") { ["k:\($0)"] }
            split("with_original_language") { ["l:\($0)"] }
            split("with_origin_country") { ["o:\($0)"] }
            split("with_companies") { ["c:\($0)"] }
            split("with_networks") { ["n:\($0)"] }
            let from = query["primary_release_date.gte"] ?? query["first_air_date.gte"]
            let to = query["primary_release_date.lte"] ?? query["first_air_date.lte"]
            if let from = from.flatMap({ Int($0.prefix(4)) }), let to = to.flatMap({ Int($0.prefix(4)) }),
               from / 10 == to / 10, to - from >= 5 {
                out.append(["d:\(from / 10 * 10)"])
            }
            return out
        }
    }

    private static func film(_ id: String, _ title: String, _ group: String, broad: Double = 0,
                             _ query: [String: String]) -> Recipe {
        Recipe(id: id, title: title, media: .movie, movie: query, tv: nil, group: group, broad: broad)
    }

    private static func show(_ id: String, _ title: String, _ group: String, broad: Double = 0,
                             _ query: [String: String]) -> Recipe {
        Recipe(id: id, title: title, media: .series, movie: nil, tv: query, group: group, broad: broad)
    }

    private static func both(_ id: String, _ title: String, _ group: String, broad: Double = 0,
                             movie: [String: String], tv: [String: String]) -> Recipe {
        Recipe(id: id, title: title, media: .both, movie: movie, tv: tv, group: group, broad: broad)
    }

    /// A row about a keyword (or several, any of them), films and shows.
    private static func keyword(_ id: String, _ title: String, _ group: String, _ keywords: String,
                                media: Recipe.Media = .both) -> Recipe {
        let query = ["with_keywords": keywords]
        switch media {
        case .movie: return film(id, title, group, query)
        case .series: return show(id, title, group, query)
        case .both: return both(id, title, group, movie: query, tv: query)
        }
    }

    private static func genres(_ ids: String) -> [String: String] { ["with_genres": ids] }

    private static func date(_ date: Date) -> String { dayKey(date) }

    /// Every row Cue can make beyond the fixed ones (trending, cinemas,
    /// services, "Because you watched", top picks). Keyword, studio and
    /// network ids checked against TMDB (2026-11-11).
    static func catalogue(now: Date) -> [Recipe] {
        let days = 86_400.0
        let recent = date(now.addingTimeInterval(-90 * days))
        let recentShows = date(now.addingTimeInterval(-120 * days))
        let today = date(now)
        func years(_ from: Int, _ to: Int, tv: Bool = false) -> [String: String] {
            tv ? ["first_air_date.gte": "\(from)-01-01", "first_air_date.lte": "\(to)-12-31"]
               : ["primary_release_date.gte": "\(from)-01-01", "primary_release_date.lte": "\(to)-12-31",
                  "vote_count.gte": "500"]
        }
        let japanese = ["with_original_language": "ja"]
        return [
            // Genres
            film("action.films", "Action Movies", "action", genres("28")),
            show("action.shows", "Action & Adventure Series", "action", genres("10759")),
            film("adventure", "Adventure Movies", "adventure", genres("12")),
            film("comedy.films", "Comedies", "comedy", genres("35")),
            show("comedy.shows", "Comedy Series", "comedy", genres("35")),
            film("crime.films", "Crime Movies", "crime", genres("80")),
            show("crime.shows", "Crime Series", "crime", genres("80")),
            film("thrillers", "Thrillers", "thriller", genres("53")),
            film("horror", "Horror Movies", "horror", genres("27")),
            film("scifi.films", "Sci-Fi Movies", "scifi", genres("878")),
            show("scifi.shows", "Sci-Fi & Fantasy Series", "scifi", genres("10765")),
            film("fantasy.films", "Fantasy Movies", "fantasy", genres("14")),
            film("romance", "Romantic Movies", "romance", genres("10749")),
            film("romcoms", "Romantic Comedies", "romance", genres("10749,35")),
            film("animation.films", "Animated Movies", "animation", genres("16") + ["without_keywords": "210024"]),
            show("animation.adult", "Animated Series for Grown-Ups", "animation",
                 genres("16") + ["without_genres": "10762,10751", "with_original_language": "en"]),
            film("family.films", "Family Movies", "family", genres("10751")),
            show("kids.shows", "Kids' Shows", "family", genres("10762")),
            film("docs.films", "Documentaries", "docs", genres("99") + ["vote_count.gte": "60"]),
            show("docs.shows", "Docuseries", "docs", genres("99") + ["vote_count.gte": "20"]),
            film("mystery.films", "Mystery Movies", "mystery", genres("9648")),
            show("mystery.shows", "Mystery Series", "mystery", genres("9648")),
            film("war.films", "War Movies", "war", genres("10752")),
            show("war.shows", "War & Politics Series", "war", genres("10768")),
            both("westerns", "Westerns", "western", movie: genres("37"), tv: genres("37")),
            film("history.films", "Historical Movies", "history", genres("36")),
            film("music.films", "Music Movies", "music", genres("10402")),
            show("reality", "Reality TV", "reality", genres("10764") + ["vote_count.gte": "10"]),
            film("drama.films", "Dramas", "drama", genres("18")),
            show("drama.shows", "Drama Series", "drama", genres("18")),
            film("actioncomedies", "Action Comedies", "action", genres("28,35")),
            film("scifithrillers", "Sci-Fi Thrillers", "scifi", genres("878,53")),
            film("horrorcomedies", "Horror Comedies", "horror", genres("27,35")),
            film("crimethrillers", "Crime Thrillers", "crime", genres("80,53")),
            show("crimedramas", "Crime Dramas", "crime", genres("80,18")),
            film("animatedadventures", "Animated Family Adventures", "family", genres("16,10751,12")),
            film("fantasyadventures", "Fantasy Adventures", "fantasy", genres("14,12")),
            film("mysterythrillers", "Mystery Thrillers", "mystery", genres("9648,53")),

            // Anime
            show("anime.shows", "Anime Series", "anime", genres("16") + japanese),
            film("anime.films", "Anime Movies", "anime", genres("16") + japanese + ["vote_count.gte": "80"]),
            keyword("isekai", "Isekai", "anime", "237451", media: .series),
            keyword("shounen", "Shōnen Anime", "anime", "207826", media: .series),
            keyword("seinen", "Seinen Anime", "anime", "195668", media: .series),
            keyword("shoujo", "Shōjo Anime", "anime", "206437", media: .series),
            keyword("mecha", "Mecha", "anime", "10046"),
            show("sliceoflife", "Slice of Life", "anime", ["with_keywords": "9914"] + japanese),
            show("anime.action", "Action Anime", "anime", genres("16,10759") + japanese),
            show("anime.fantasy", "Fantasy Anime", "anime", genres("16,10765") + japanese),
            show("anime.comedy", "Comedy Anime", "anime", genres("16,35") + japanese),
            show("anime.mystery", "Anime Mysteries", "anime", genres("16,9648") + japanese),
            keyword("iyashikei", "Iyashikei: Gentle Anime", "anime", "291483", media: .series),

            // Themes
            keyword("timetravel", "Time Travel", "scifi.k", "4379"),
            keyword("heists", "Heists", "crime.k", "10051", media: .movie),
            keyword("truestory", "Based on a True Story", "true", "9672"),
            keyword("books", "Based on a Book", "book", "818"),
            keyword("superheroes", "Superheroes", "superhero", "9715"),
            keyword("zombies", "Zombies", "horror.k", "12377"),
            keyword("vampires", "Vampires", "horror.k", "3133"),
            keyword("space", "Set in Space", "scifi.k", "9882"),
            keyword("aliens", "Aliens", "scifi.k", "9951"),
            keyword("dystopia", "Dystopian Futures", "scifi.k", "4565"),
            keyword("apocalypse", "After the Apocalypse", "scifi.k", "4458|359337|12332"),
            keyword("survival", "Survival Stories", "survival", "10349"),
            keyword("serialkillers", "Serial Killers", "crime.k", "10714"),
            keyword("spies", "Spies", "spy", "470|383851"),
            keyword("martialarts", "Martial Arts", "action.k", "779", media: .movie),
            keyword("revenge", "Revenge", "action.k", "9748", media: .movie),
            keyword("comingofage", "Coming of Age", "youth", "10683"),
            keyword("roadtrips", "Road Trips", "adventure.k", "7312", media: .movie),
            keyword("twists", "Twist Endings", "thriller.k", "326438", media: .movie),
            keyword("cyberpunk", "Cyberpunk", "scifi.k", "12190"),
            keyword("ai", "Artificial Intelligence", "scifi.k", "310"),
            keyword("robots", "Robots", "scifi.k", "14544"),
            keyword("dinosaurs", "Dinosaurs", "creature", "12616", media: .movie),
            keyword("sharks", "Sharks", "creature", "15097", media: .movie),
            keyword("monsters", "Monsters", "creature", "1299|11100|161791", media: .movie),
            keyword("ghosts", "Ghost Stories", "horror.k", "162846"),
            keyword("haunted", "Haunted Houses", "horror.k", "3358", media: .movie),
            keyword("witches", "Witches", "fantasy.k", "616"),
            keyword("magic", "Magic", "fantasy.k", "2343"),
            keyword("dragons", "Dragons", "fantasy.k", "12554"),
            keyword("pirates", "Pirates", "adventure.k", "12988"),
            keyword("samurai", "Samurai", "action.k", "1462"),
            keyword("gangsters", "Gangsters", "crime.k", "3149|10391", media: .movie),
            keyword("organisedcrime", "Organised Crime", "crime.k", "10291|10391", media: .series),
            keyword("courtroom", "Courtroom Dramas", "legal", "33519"),
            keyword("lawyers", "Legal Dramas", "legal", "10909", media: .series),
            keyword("hospital", "Medical Dramas", "medical", "11612", media: .series),
            keyword("cops", "Cops", "crime.k", "6149", media: .series),
            keyword("detectives", "Detectives", "crime.k", "703"),
            keyword("sports", "Sports Stories", "sports", "333328"),
            keyword("boxing", "Boxing", "sports", "209476", media: .movie),
            keyword("racing", "Racing", "sports", "830", media: .movie),
            keyword("cooking", "Cooking", "food", "1918|18293", media: .series),
            keyword("musicals", "Musicals", "music", "4344", media: .movie),
            keyword("videogames", "Based on Video Games", "adaptation", "41645"),
            keyword("comics", "Based on Comics", "adaptation", "9717"),
            keyword("fairytales", "Fairy Tales", "fantasy.k", "3205", media: .movie),
            keyword("mythology", "Myths & Legends", "fantasy.k", "2035"),
            keyword("rome", "Ancient Rome", "history.k", "5049"),
            keyword("ww2", "World War II", "war.k", "1956"),
            keyword("coldwar", "The Cold War", "war.k", "2106"),
            keyword("smalltowns", "Small Towns", "place", "1415"),
            keyword("conspiracies", "Conspiracies", "thriller.k", "10410"),
            keyword("cults", "Cults", "thriller.k", "6158"),
            keyword("hackers", "Hackers", "thriller.k", "2157"),
            keyword("prison", "Prison", "crime.k", "378"),
            keyword("disasters", "Disasters", "action.k", "10617", media: .movie),
            keyword("foundfootage", "Found Footage", "horror.k", "163053", media: .movie),
            keyword("slashers", "Slashers", "horror.k", "12339", media: .movie),
            keyword("folkhorror", "Folk Horror", "horror.k", "209568", media: .movie),
            keyword("supernatural", "Supernatural", "horror.k", "6152"),
            keyword("parallelworlds", "Parallel Worlds", "scifi.k", "33465|336874"),
            keyword("timeloops", "Time Loops", "scifi.k", "10854"),
            keyword("satire", "Satire", "comedy.k", "8201"),
            keyword("parodies", "Parodies", "comedy.k", "9755", media: .movie),
            keyword("mockumentaries", "Mockumentaries", "comedy.k", "11800"),
            keyword("sitcoms", "Sitcoms", "comedy.k", "193171", media: .series),
            keyword("darkcomedies", "Dark Comedies", "comedy.k", "10123"),
            keyword("workplace", "Workplace Comedies", "comedy.k", "210605", media: .series),
            film("standup", "Stand-Up Comedy", "comedy.k", ["with_keywords": "9716", "vote_count.gte": "20"]),
            keyword("psychological", "Psychological Thrillers", "thriller.k", "12565"),
            keyword("political", "Political Thrillers", "thriller.k", "209817"),
            keyword("truecrime", "True Crime", "true", "33722"),
            keyword("biopics", "Biopics", "true", "5565", media: .movie),
            keyword("nature", "The Natural World", "docs", "18330"),
            keyword("spaceoperas", "Space Operas", "scifi.k", "161176"),
            keyword("swordsorcery", "Sword & Sorcery", "fantasy.k", "234213"),
            keyword("assassins", "Assassins", "action.k", "782", media: .movie),
            keyword("conartists", "Con Artists", "crime.k", "10453"),
            keyword("whodunits", "Whodunits", "mystery.k", "12570|207046"),
            keyword("perioddramas", "Period Dramas", "history.k", "15060"),
            keyword("neonoir", "Neo-Noir", "crime.k", "207268", media: .movie),
            keyword("noir", "Film Noir", "classic", "9807", media: .movie),
            keyword("cosmichorror", "Cosmic Horror", "horror.k", "215959", media: .movie),
            keyword("werewolves", "Werewolves", "horror.k", "12564", media: .movie),
            keyword("possession", "Possessions & Exorcisms", "horror.k", "2626|9712", media: .movie),
            keyword("bodyhorror", "Body Horror", "horror.k", "283085", media: .movie),
            keyword("vigilantes", "Vigilantes", "action.k", "7002"),
            keyword("cartels", "Cartels", "crime.k", "10175"),
            keyword("undercover", "Undercover", "crime.k", "1568"),
            keyword("deathgames", "Death Games", "thriller.k", "295702|285633|227620"),
            keyword("virtualworlds", "Virtual Worlds", "scifi.k", "4563"),
            keyword("invasions", "Alien Invasions", "scifi.k", "14909"),
            keyword("anthologies", "Anthologies", "format", "9706", media: .series),
            keyword("friendship", "Friendship", "youth", "6054"),
            keyword("highschool", "High School", "youth", "6270"),
            keyword("families", "Family Stories", "drama.k", "10235"),

            // Languages and countries
            show("kdramas", "Korean Dramas", "world", ["with_original_language": "ko"] + genres("18")),
            film("korean.films", "Korean Movies", "world", ["with_original_language": "ko"]),
            film("japanese.films", "Japanese Movies", "world", japanese + ["without_genres": "16"]),
            show("jdramas", "Japanese Dramas", "world", japanese + genres("18") + ["without_genres": "16"]),
            show("cdramas", "Chinese Dramas", "world", ["with_original_language": "zh"] + genres("18")),
            show("spanish.shows", "Spanish-Language Series", "world", ["with_original_language": "es"]),
            show("latam", "Latin American Series", "world", ["with_origin_country": "MX|AR|CO|BR|CL"]),
            film("french.films", "French Films", "world", ["with_original_language": "fr"]),
            film("italian.films", "Italian Films", "world", ["with_original_language": "it"]),
            show("german.shows", "German Series", "world", ["with_original_language": "de"]),
            show("turkish.shows", "Turkish Series", "world", ["with_original_language": "tr"]),
            film("bollywood", "Bollywood", "world", ["with_original_language": "hi"]),
            film("hkaction", "Hong Kong Action", "world", ["with_original_language": "cn|zh"] + genres("28")),
            show("british.crime", "British Crime Series", "world", ["with_origin_country": "GB"] + genres("80")),
            show("british.comedy", "British Comedies", "world", ["with_origin_country": "GB"] + genres("35")),
            show("nordicnoir", "Nordic Noir", "world", ["with_origin_country": "SE|DK|NO|IS|FI"] + genres("80")),

            // Eras
            film("70s", "'70s Movies", "era", years(1970, 1979)),
            film("80s", "'80s Movies", "era", years(1980, 1989)),
            film("90s", "'90s Movies", "era", years(1990, 1999)),
            film("00s", "2000s Movies", "era", years(2000, 2009)),
            show("90s.sitcoms", "'90s Sitcoms", "era", years(1990, 1999, tv: true) + genres("35")),
            film("classics", "Classics", "classic", broad: 0.3,
                 ["primary_release_date.lte": "1969-12-31", "vote_count.gte": "800", "sort_by": "vote_average.desc"]),

            // For anyone
            film("acclaimed.films", "Critically Acclaimed Movies", "acclaimed", broad: 0.5,
                 ["vote_average.gte": "7.8", "vote_count.gte": "3000", "sort_by": "vote_average.desc"]),
            show("acclaimed.shows", "Critically Acclaimed Series", "acclaimed", broad: 0.5,
                 ["vote_average.gte": "8.2", "vote_count.gte": "800", "sort_by": "vote_average.desc"]),
            show("bingeworthy", "Binge-Worthy", "acclaimed", broad: 0.45,
                 ["vote_average.gte": "8", "vote_count.gte": "1500"]),
            film("gems.films", "Hidden Gems", "gems", broad: 0.45,
                 ["vote_average.gte": "7.2", "vote_count.gte": "200", "vote_count.lte": "1500"]),
            show("gems.shows", "Hidden Gem Series", "gems", broad: 0.45,
                 ["vote_average.gte": "7.8", "vote_count.gte": "80", "vote_count.lte": "600"]),
            film("short", "Under 90 Minutes", "format", broad: 0.35,
                 ["with_runtime.lte": "90", "with_runtime.gte": "60", "vote_average.gte": "6.8"]),
            film("epics", "Epics", "format", broad: 0.3, ["with_runtime.gte": "150", "vote_average.gte": "7"]),
            show("limited", "Miniseries", "format", broad: 0.4, ["with_type": "2"]),
            film("new.films", "New Releases", "new", broad: 0.5,
                 ["primary_release_date.gte": recent, "primary_release_date.lte": today, "vote_count.gte": "50"]),
            show("new.shows", "New Series", "new", broad: 0.5,
                 ["first_air_date.gte": recentShows, "first_air_date.lte": today, "vote_count.gte": "10"]),
            film("blockbusters", "Blockbusters", "big", broad: 0.35,
                 ["vote_count.gte": "8000", "sort_by": "revenue.desc"]),

            // Studios and networks
            film("a24", "A24", "studio", ["with_companies": "41077"]),
            film("ghibli", "Studio Ghibli", "studio", ["with_companies": "10342", "vote_count.gte": "100"]),
            film("pixar", "Pixar", "studio", ["with_companies": "3"]),
            both("marvel", "Marvel Studios", "studio", movie: ["with_companies": "420"], tv: ["with_companies": "420"]),
            both("dc", "DC", "studio", movie: ["with_companies": "128064|9993"], tv: ["with_companies": "9993"]),
            both("lucasfilm", "Lucasfilm", "studio", movie: ["with_companies": "1"], tv: ["with_companies": "1"]),
            film("blumhouse", "Blumhouse Horror", "studio", ["with_companies": "3172"]),
            film("dreamworks", "DreamWorks Animation", "studio", ["with_companies": "521"]),
            film("neon", "NEON", "studio", ["with_companies": "90733", "vote_count.gte": "100"]),
            film("stopmotion", "Stop-Motion: LAIKA & Aardman", "studio", ["with_companies": "11537|297", "vote_count.gte": "100"]),
            film("disney", "Disney", "studio", ["with_companies": "2"]),
            show("hbo", "HBO Originals", "network", ["with_networks": "49"]),
            show("fx", "FX Originals", "network", ["with_networks": "88"]),
            show("amc", "AMC Originals", "network", ["with_networks": "174"]),
            show("britishtv", "From British TV", "network", ["with_networks": "4|332|26|9"]),
            show("adultswim", "Adult Swim", "network", ["with_networks": "80"]),
            show("apple", "Apple Originals", "network", ["with_networks": "2552"]),
            show("netflix", "Netflix Originals", "network", ["with_networks": "213"]),
            show("showtime", "Showtime", "network", ["with_networks": "67"]),
        ] + seasonal(now: now)
    }

    /// Rows for the time of year, only while it lasts (from, to: month and
    /// day, inclusive; across the new year where `from` is later).
    static func seasonal(now: Date) -> [Recipe] {
        let parts = Calendar.current.dateComponents([.month, .day], from: now)
        let today = (parts.month ?? 1) * 100 + (parts.day ?? 1)
        func during(_ from: Int, _ to: Int) -> Bool {
            from <= to ? (from...to).contains(today) : today >= from || today <= to
        }
        var out: [Recipe] = []
        func add(_ from: Int, _ to: Int, _ season: String, _ recipe: Recipe) {
            guard during(from, to) else { return }
            var recipe = recipe
            recipe.season = season
            out.append(recipe)
        }
        add(1001, 1031, "Halloween", keyword("halloween", "Halloween", "season", "3335|9694"))
        add(1001, 1031, "Halloween", film("halloween.family", "Spooky, Not Scary", "season",
                                          ["with_keywords": "3335|162846|616", "with_genres": "10751|16"]))
        add(1125, 1226, "Christmas", keyword("christmas", "Christmas Movies", "season", "207317|1991|272288", media: .movie))
        add(1125, 1226, "Christmas", film("christmas.family", "Christmas for the Family", "season",
                                          ["with_keywords": "207317|1991", "with_genres": "10751"]))
        add(1215, 1226, "Christmas", show("christmas.shows", "Christmas Episodes & Specials", "season",
                                          ["with_keywords": "207317|1991", "vote_count.gte": "5"]))
        add(1227, 101, "New Year", film("newyear", "New Year's Eve", "season", ["with_keywords": "613", "vote_count.gte": "30"]))
        add(1115, 1130, "Thanksgiving", film("thanksgiving", "Thanksgiving", "season", ["with_keywords": "4543", "vote_count.gte": "30"]))
        add(201, 214, "Valentine's Day", film("valentines", "Date Night", "season",
                                              ["with_genres": "10749", "vote_average.gte": "7", "vote_count.gte": "500"]))
        add(102, 228, "winter", keyword("winter", "Snowed In", "season", "10794|1442", media: .movie))
        add(601, 630, "Pride Month", keyword("pride", "Pride", "season", "158718"))
        add(615, 831, "summer", keyword("summer", "Summer Movies", "season", "13088|14714|966", media: .movie))
        add(615, 831, "summer", film("summer.blockbusters", "Summer Blockbusters", "season",
                                     ["sort_by": "revenue.desc", "vote_count.gte": "3000", "with_genres": "28|12"]))
        return out
    }

    // MARK: Lists

    /// A build's lists: how many were asked for, how many TMDB failed
    /// (`TMDBService.CueList.failed`). Past `failedShare` the build is
    /// `degraded`.
    final class Health: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var asked = 0
        private(set) var failed = 0
        func note(failed didFail: Bool) {
            lock.withLock { asked += 1; if didFail { failed += 1 } }
        }
        var summary: String { lock.withLock { "\(failed) of \(asked) lists failed" } }
        var degraded: Bool { lock.withLock { Double(failed) > Double(asked) * failedShare } }
    }
    @TaskLocal static var health: Health?
    static let failedShare = 0.1

    /// One list's titles. No deadline: a slow list is waited for (the saved
    /// rows show meanwhile); one cut short was a row lost for the day.
    private static func list(_ path: String, _ query: [String: String] = [:], isMovie: Bool) async -> [Title] {
        let answer = await TMDBService.cueList(path, query: query, isMovie: isMovie)
        health?.note(failed: answer.failed)
        if answer.failed { AppProbe.warn("cue rows", "\(path) failed: \(answer.titles.count) titles") }
        return answer.titles
    }

    /// Films and shows taken in turn.
    private static func interleave(_ a: [Title], _ b: [Title]) -> [Title] {
        var out: [Title] = []
        for index in 0..<max(a.count, b.count) {
            if index < a.count { out.append(a[index]) }
            if index < b.count { out.append(b[index]) }
        }
        return out
    }

    private static func discover(_ query: [String: String], isMovie: Bool, page: Int) async -> [Title] {
        var full = isMovie
            ? ["sort_by": "popularity.desc", "vote_count.gte": "150", "include_adult": "false"]
            : ["sort_by": "popularity.desc", "vote_count.gte": "50", "without_genres": "10763,10767",
               "include_adult": "false"]
        full.merge(query) { $1 }
        if page > 1 { full["page"] = String(page) }
        return await list(isMovie ? "/discover/movie" : "/discover/tv", full, isMovie: isMovie)
    }

    /// A recipe's titles: TMDB's pages until `fetchUntil` you haven't seen
    /// (or a page comes back short: the list's end).
    private static func titles(of recipe: Recipe, seen: Set<String>) async -> [Title] {
        func page(_ number: Int) async -> (titles: [Title], full: Bool) {
            async let films: [Title] = recipe.movie == nil ? [] : discover(recipe.movie!, isMovie: true, page: number)
            async let shows: [Title] = recipe.tv == nil ? [] : discover(recipe.tv!, isMovie: false, page: number)
            let (a, b) = (await films, await shows)
            // (A page loses a few to missing pictures or ids: "full" is near 20.)
            return (interleave(a, b), max(a.count, b.count) >= 15)
        }
        var all: [Title] = []
        for number in 1...maxPages {
            let next = await page(number)
            all += next.titles
            if !next.full || all.filter({ !seen.contains($0.item.id) }).count >= fetchUntil { break }
        }
        return all
    }

    /// The rows every day has.
    private struct Fixed: Sendable {
        var trendingAll: [Title] = []
        var trendingMovies: [Title] = []
        var trendingShows: [Title] = []
        var cinemas: [Title] = []
        var comingSoon: [Title] = []
        var onTheAir: [Title] = []
        var airingToday: [Title] = []
        var popularMovies: [Title] = []
        var popularShows: [Title] = []
        var topMovies: [Title] = []
        var topShows: [Title] = []

        /// What's popular now: what a taste is read against.
        var pool: [Title] { trendingAll + trendingMovies + trendingShows + popularMovies + popularShows + topMovies + topShows }
        var all: [Title] { pool + cinemas + comingSoon + onTheAir + airingToday }
    }

    private static func fixed(region: String) async -> Fixed {
        async let trendingAll = list("/trending/all/day", isMovie: true)
        async let trendingMovies = list("/trending/movie/week", isMovie: true)
        async let trendingShows = list("/trending/tv/week", isMovie: false)
        async let cinemas = list("/movie/now_playing", ["region": region], isMovie: true)
        async let comingSoon = list("/movie/upcoming", ["region": region], isMovie: true)
        async let onTheAir = list("/tv/on_the_air", isMovie: false)
        async let airingToday = list("/tv/airing_today", isMovie: false)
        async let popularMovies = list("/movie/popular", ["region": region], isMovie: true)
        async let popularShows = list("/tv/popular", isMovie: false)
        async let topMovies = list("/movie/top_rated", isMovie: true)
        async let topShows = list("/tv/top_rated", isMovie: false)
        return Fixed(trendingAll: await trendingAll, trendingMovies: await trendingMovies,
                     trendingShows: await trendingShows, cinemas: await cinemas, comingSoon: await comingSoon,
                     onTheAir: await onTheAir, airingToday: await airingToday,
                     popularMovies: await popularMovies, popularShows: await popularShows,
                     topMovies: await topMovies, topShows: await topShows)
    }

    private struct Service: Sendable {
        let provider: TMDBService.WatchProvider
        let films: [Title]
        let shows: [Title]
    }

    /// The country's subscription services with enough on them, most
    /// important first.
    private static func services(count: Int, region: String) async -> [Service] {
        async let movieSide = TMDBService.watchProviders(isMovie: true, region: region)
        async let showSide = TMDBService.watchProviders(isMovie: false, region: region)
        var seen = Set<Int>()
        // (Ad tiers and channels inside another store repeat a service.)
        let candidates = (await movieSide + showSide).filter { provider in
            let name = provider.name.lowercased()
            return !name.contains("with ads") && !name.contains("channel") && seen.insert(provider.id).inserted
        }.prefix(8)
        let filled = await boundedConcurrentMap(Array(candidates), limit: 8) { provider -> Service in
            let query = ["with_watch_providers": String(provider.id), "watch_region": region,
                         "with_watch_monetization_types": "flatrate"]
            async let films = discover(query, isMovie: true, page: 1)
            async let shows = discover(query, isMovie: false, page: 1)
            return Service(provider: provider, films: await films, shows: await shows)
        }
        return Array(filled.filter { $0.films.count + $0.shows.count >= 12 }.prefix(count))
    }

    // MARK: Building

    /// One tab's rows, made in order: a title in two rows already stays
    /// out of the next, one in one row goes further back.
    private struct Layout {
        let tab: String
        let model: Model
        let seen: Set<String>
        /// Shows you started and left: allowed, further back.
        let left: Set<String>
        /// Not for Me: out of every row.
        let out: Set<String>
        let passes: Passes
        let day: String
        /// What you watched (For You's "Like …"), and today's top 10.
        let known: [Known]
        let top10: Set<String>
        /// The keywords the catalogue's rows are about (TMDB's others can
        /// be noise: "duringcreditsstinger").
        let curated: Set<String>
        var rows: [Row] = []
        var why: [Why] = []
        var used: [String: Int] = [:]
        var themed: [String] = []

        /// Adds a row if enough is left. `fresh`: what you've seen stays
        /// out. `keepOrder`: the list's order is its point (trending, new);
        /// else the best for you first, then the better and more popular.
        @discardableResult
        mutating func add(_ id: String, _ title: String, _ titles: [Title], fresh: Bool = true,
                          keepOrder: Bool = false, minimum: Int = CueRows.minimumTitles,
                          own: Bool = false, ranked: Bool = false, reasons: Bool = false,
                          showcase: Showcase? = nil, shape: CardShape = .poster,
                          subtitles: [String: String]? = nil, whys given: [String: String]? = nil,
                          reason: String, notes: [String]? = nil) -> Bool {
            var unique = Set<String>()
            let candidates = titles.filter {
                unique.insert($0.item.id).inserted && !out.contains($0.item.id)
                    && !(fresh && seen.contains($0.item.id))
            }
            var ordered = candidates
            if !keepOrder {
                let affinities = candidates.map(model.affinity)
                let top = max(affinities.max() ?? 0, 0.0001)
                let count = Double(max(candidates.count, 1))
                let scored = candidates.enumerated().map { index, title -> (Title, Double) in
                    let score = 0.5 * affinities[index] / top
                        + 0.25 * CueRows.quality(title.traits)
                        + 0.25 * (1 - Double(index) / count)
                        + 0.15 * CueRows.jitter(day, id, title.item.id)
                        - 0.35 * Double(used[title.item.id] ?? 0)
                        - passes.rotation(title.item.id)
                        - (left.contains(title.item.id) ? 0.3 : 0)
                    return (title, score)
                }
                ordered = scored.sorted { $0.1 > $1.1 }.map(\.0)
            }
            // (Your own rows show all of theirs: a title elsewhere twice is
            // still one you left or finished.)
            // (A ranking keeps its places: none skipped for being elsewhere.)
            let allowed = ordered.filter { own || ranked || (used[$0.item.id] ?? 0) < 2 }
            let shown = allowed.prefix(ranked ? CueRows.rankedLength : CueRows.rowLength)
            guard shown.count >= minimum else { return false }
            let spare = ranked || showcase != nil || (shape != .poster && shape != .plain)
                ? [] : Array(allowed.dropFirst(shown.count).prefix(CueRows.spareLength))
            for title in shown { used[title.item.id, default: 0] += 1 }
            var badges: [String: CardBadge] = reasons
                ? CueRows.varied(Array(shown + spare), model: model, known: known, curated: curated) : [:]
            for title in shown + spare {
                if let showcase {
                    badges[title.item.id] = showcase.badges[title.item.id]
                } else if reasons {
                    continue
                } else if let person = CueRows.person(title, taste: model.taste) {
                    badges[title.item.id] = person
                } else if id != "top10", top10.contains(title.item.id) {
                    badges[title.item.id] = CardBadge(kind: .top10, text: "Top 10")
                }
            }
            // Each title's own reason for the Why page: its badge where it
            // says one, the line under it, else the same reason For You gives.
            var whys: [String: String] = [:]
            for title in shown {
                let id = title.item.id
                if let text = given?[id] ?? showcase?.badges[id]?.text ?? subtitles?[id] {
                    whys[id] = text
                } else if !keepOrder, let badge = badges[id] ?? CueRows.reason(title, model: model, known: known,
                                                                                curated: curated) {
                    whys[id] = badge.text
                }
            }
            rows.append(Row(id: "cue.\(tab).\(id)", title: title, tabs: [tab], items: shown.map(\.item),
                            badges: badges.isEmpty ? nil : badges,
                            art: showcase?.art, shape: ranked ? .ranked : showcase != nil ? .tall : shape,
                            subtitles: subtitles, whys: whys.isEmpty ? nil : whys,
                            spare: spare.isEmpty ? nil : spare.map(\.item), fresh: fresh ? true : nil))
            why.append(Why(tab: tab, title: title, reason: reason, notes: notes))
            return true
        }
    }

    /// Someone in your taste in it: "With …" (cast), "From …" (director,
    /// creator); the one most of your watching has.
    static func person(_ title: Title, taste: Taste) -> CardBadge? {
        let cast = Set((title.traits.cast ?? []).prefix(3))
        let best = people(title.traits)
            .filter { (taste.shares["p:\($0)"] ?? 0) > 0 }
            .max { (taste.shares["p:\($0)"] ?? 0) < (taste.shares["p:\($1)"] ?? 0) }
        guard let best, let name = title.traits.labels["p:\(best)"] ?? taste.labels["p:\(best)"] else { return nil }
        return CardBadge(kind: .person, text: (cast.contains(best) ? "With " : "From ") + name)
    }

    /// Why a title is in For You, always: someone in your taste, else the
    /// trait of yours it carries most (Anime, Heist, Korean), else a hidden
    /// gem, else the title you watched it's most like.
    static func reason(_ title: Title, model: Model, known: [Known], curated: Set<String>) -> CardBadge? {
        reasons(title, model: model, known: known, curated: curated).first
    }

    /// Why a title fits you, most personal first (decided 2026-12-08: a broad
    /// genre won too often, "Animation" saying nothing): someone in your
    /// taste; "Like <a title you watched>" where it shares much of what the
    /// title is (`likeShare`); a theme, studio or network you lean to; your
    /// language or anime; a broad genre; a looser "Like". Quality is never
    /// the reason (every pick clears the bar: it's a fact, `HomeRow.badges`).
    /// Each step's next best after it, for a row's variety (`varied`).
    static func reasons(_ title: Title, model: Model, known: [Known], curated: Set<String>) -> [CardBadge] {
        var out: [CardBadge] = []
        if let person = person(title, taste: model.taste) { out.append(person) }
        let own = features(title.traits)
        func strength(_ feature: String) -> Double { weight(feature) * model.idf(feature) }
        let whole = own.reduce(0) { $0 + strength($1) }
        let likes = known.filter { $0.weight > 0 && $0.traits.name != nil && $0.traits.imdbID != title.item.id }
            .map { k in (k, features(k.traits).intersection(own).reduce(0) { $0 + strength($1) }) }
            .sorted { $0.1 > $1.1 }
        if let strong = likes.first, whole > 0, strong.1 / whole >= likeShare, let name = strong.0.traits.name {
            out.append(CardBadge(kind: .taste, text: "Like " + name))
        }
        let mine = own.filter { feature in
            guard let family = feature.first, "gklnc".contains(family), feature != "l:en",
                  family != "k" || curated.contains(feature),
                  (model.taste.shares[feature] ?? 0) >= 0.1 else { return false }
            return true
        }.sorted { model.pull($0) * strength($0) > model.pull($1) * strength($1) }
        let anime = title.traits.language == "ja" && title.traits.genres.contains(16)
        func badge(_ feature: String) -> CardBadge {
            switch feature.first {
            case "c", "n": return CardBadge(kind: .taste, text: "From " + label(feature, model.taste))
            default: return CardBadge(kind: .taste, text: label(feature, model.taste))
            }
        }
        // Themes and makers, then a language (anime said so), then genres.
        out += mine.filter { "knc".contains($0.first!) }.prefix(2).map(badge)
        if anime, mine.contains("g:16") || mine.contains("l:ja") {
            out.append(CardBadge(kind: .taste, text: "Anime"))
        } else {
            out += mine.filter { $0.first == "l" }.prefix(1).map(badge)
        }
        out += mine.filter { $0.first == "g" && !(anime && $0 == "g:16") }.prefix(2).map(badge)
        if let loose = likes.first(where: { $0.1 > 0 }), let name = loose.0.traits.name,
           !out.contains(where: { $0.text == "Like " + name }) {
            out.append(CardBadge(kind: .taste, text: "Like " + name))
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.text).inserted }
    }

    /// "Like …" only where the two share this much of what the title is.
    static let likeShare = 0.45
    /// One reason at most this often in a row: the next best after it.
    static let reasonRepeats = 2

    /// A row's reasons in its order, none said more than `reasonRepeats`
    /// times where another reason fits.
    static func varied(_ titles: [Title], model: Model, known: [Known], curated: Set<String>) -> [String: CardBadge] {
        var counts: [String: Int] = [:]
        var out: [String: CardBadge] = [:]
        for title in titles {
            let options = reasons(title, model: model, known: known, curated: curated)
            guard let pick = options.first(where: { counts[$0.text, default: 0] < reasonRepeats }) ?? options.first
            else { continue }
            counts[pick.text, default: 0] += 1
            out[title.item.id] = pick
        }
        return out
    }

    // MARK: New & Notable

    /// A showcase row's titles, with what's new about each (its badge) and
    /// its picture (`Row.art`).
    struct Showcase: Sendable {
        let titles: [Title]
        let badges: [String: CardBadge]
        let art: [String: String]
        /// The window it was made with, and whether past your taste (the
        /// rows' reasons say it).
        var days: Double = 0
        var anyTaste = false
    }
    /// New & Notable's and Coming Soon for You's cards, and the least they show.
    static let showcaseLength = 12
    static let showcaseMinimum = 8
    /// New: out in the last 30 days; still to come: in the next 60. A row
    /// short of its minimum looks wider (`newsWider`, `comingWider`), then
    /// Coming Soon for You past your taste: the slot always fills.
    static let newsDays: Double = 30
    static let comingDays: Double = 60
    static let newsWider: [Double] = [30, 60, 90]
    static let comingWider: [Double] = [60, 90]

    /// What New & Notable picks from: the films and shows out lately or
    /// soon, and their dates (`TMDBService.news`, a day on disk).
    private struct NotablePool: Sendable {
        let films: [Title]
        let shows: [Title]
        let news: [String: TMDBService.TitleNews]
    }

    private static func notablePool(fixed: Fixed, own: [Title], now: Date) async -> NotablePool {
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd"
        func day(_ offset: Double) -> String { format.string(from: now.addingTimeInterval(offset * 86_400)) }
        async let recentFilms = discover(["primary_release_date.gte": day(-newsDays), "primary_release_date.lte": day(0),
                                          "vote_count.gte": "20"], isMovie: true, page: 1)
        async let premieres = discover(["first_air_date.gte": day(-newsDays), "first_air_date.lte": day(0),
                                        "vote_count.gte": "5"], isMovie: false, page: 1)
        async let comingShows = discover(["first_air_date.gte": day(1), "first_air_date.lte": day(comingWider.last!),
                                          "vote_count.gte": "0"], isMovie: false, page: 1)
        func unique(_ titles: [Title], _ limit: Int) -> [Title] {
            var seen = Set<String>()
            return Array(titles.filter { seen.insert($0.item.id).inserted }.prefix(limit))
        }
        let films = unique(fixed.cinemas + fixed.comingSoon + (await recentFilms) + fixed.trendingMovies, 60)
        let shows = unique(own + (await premieres) + fixed.onTheAir + (await comingShows) + fixed.trendingShows, 70)
        let found = await boundedConcurrentMap(films + shows, limit: 8) { title -> (String, TMDBService.TitleNews?) in
            (title.item.id, await TMDBService.news(tmdbID: title.tmdbID, isMovie: title.isMovie))
        }
        var news: [String: TMDBService.TitleNews] = [:]
        for (id, entry) in found { if let entry { news[id] = entry } }
        return NotablePool(films: films, shows: shows, news: news)
    }

    /// What's new about a title: a show's premiere or new season, a film
    /// out (new), or the date it comes (still to come). Nil: neither.
    private static func moment(_ title: Title, _ news: TMDBService.TitleNews, now: Date, days: Double)
        -> (badge: CardBadge, upcoming: Bool)? {
        func recent(_ date: Date?) -> Bool {
            guard let date else { return false }
            return date <= now && now.timeIntervalSince(date) <= days * 86_400
        }
        func coming(_ date: Date?) -> Bool {
            guard let date else { return false }
            return date > now && date.timeIntervalSince(now) <= days * 86_400
        }
        if title.isMovie {
            if recent(news.released) { return (CardBadge(kind: .news, text: "New"), false) }
            if coming(news.released), let date = news.released { return (dateBadge(date, now: now), true) }
            return nil
        }
        if recent(news.released) { return (CardBadge(kind: .news, text: "Premiere"), false) }
        if let latest = news.seasons.filter({ $0.value <= now }).max(by: { $0.key < $1.key }),
           latest.key > 1, recent(latest.value) {
            return (CardBadge(kind: .news, text: "New season"), false)
        }
        if coming(news.released), let date = news.released { return (dateBadge(date, now: now), true) }
        if let next = news.next, next.count == 2, next[1] == 1, coming(news.nextDate), let date = news.nextDate {
            return (dateBadge(date, now: now), true)
        }
        return nil
    }

    /// "Out Fri" within the week, else "Mar 4".
    private static func dateBadge(_ date: Date, now: Date) -> CardBadge {
        let format = DateFormatter()
        format.timeZone = TimeZone(identifier: "UTC")
        let days = date.timeIntervalSince(now) / 86_400
        format.setLocalizedDateFormatFromTemplate(days < 6 ? "EEE" : "MMMd")
        return CardBadge(kind: .returns, text: (days < 6 ? "Out " : "") + format.string(from: date))
    }

    /// New & Notable for a tab: what's new, yours first (a new season of a
    /// show you watch), then the most yours and the biggest. (What's still
    /// to come is Coming Soon for You's.)
    private static func showcase(_ candidates: [Title], pool: NotablePool, yours: Set<String>, out: Set<String>,
                                 model: Model, day: String, now: Date, days: Double = newsDays) -> Showcase {
        let fresh = moments(candidates, pool: pool, out: out, now: now, upcoming: false, days: days)
        let titles = fresh.map(\.0)
        let top = max(titles.map(model.affinity).max() ?? 0, 0.0001)
        let size = sizes(titles)
        func score(_ title: Title) -> Double {
            (yours.contains(title.item.id) ? 1 : 0) + 0.5 * model.affinity(title) / top
                + 0.5 * (size[title.item.id] ?? 0) + 0.1 * jitter(day, "notable", title.item.id)
        }
        return showcased(fresh.sorted { score($0.0) > score($1.0) }.prefix(showcaseLength), pool: pool)
    }

    /// Coming Soon for You: films and premieres of the next 60 days, and
    /// new seasons of your shows, in your taste (yours always), the most
    /// yours first; the date as the badge.
    private static func comingSoon(_ candidates: [Title], pool: NotablePool, yours: Set<String>, out: Set<String>,
                                   model: Model, day: String, now: Date, days: Double = comingDays,
                                   anyTaste: Bool = false) -> Showcase {
        let coming = moments(candidates, pool: pool, out: out, now: now, upcoming: true, days: days)
            .filter { anyTaste || model.taste.isEmpty || model.affinity($0.0) > 0 || yours.contains($0.0.item.id) }
        let titles = coming.map(\.0)
        let top = max(titles.map(model.affinity).max() ?? 0, 0.0001)
        let size = sizes(titles)
        func score(_ title: Title) -> Double {
            (yours.contains(title.item.id) ? 1 : 0) + model.affinity(title) / top
                + 0.3 * (size[title.item.id] ?? 0) + 0.1 * jitter(day, "coming", title.item.id)
        }
        return showcased(coming.sorted { score($0.0) > score($1.0) }.prefix(showcaseLength), pool: pool)
    }

    /// The candidates with something new about them (or still to come).
    private static func moments(_ candidates: [Title], pool: NotablePool, out: Set<String>, now: Date,
                                upcoming: Bool, days: Double) -> [(Title, CardBadge)] {
        candidates.compactMap { title in
            guard !out.contains(title.item.id), let news = pool.news[title.item.id],
                  let moment = moment(title, news, now: now, days: days), moment.upcoming == upcoming else { return nil }
            return (title, moment.badge)
        }
    }

    /// How big each title is among them (1: the most popular).
    private static func sizes(_ titles: [Title]) -> [String: Double] {
        let ordered = titles.sorted { $0.traits.popularity > $1.traits.popularity }
        let count = Double(max(ordered.count, 1))
        return Dictionary(ordered.enumerated().map { ($1.item.id, 1 - Double($0) / count) },
                          uniquingKeysWith: { a, _ in a })
    }

    private static func showcased(_ ordered: ArraySlice<(Title, CardBadge)>, pool: NotablePool) -> Showcase {
        var badges: [String: CardBadge] = [:]
        var art: [String: String] = [:]
        for (title, badge) in ordered {
            badges[title.item.id] = badge
            if let poster = pool.news[title.item.id]?.textless { art[title.item.id] = poster }
        }
        return Showcase(titles: ordered.map(\.0), badges: badges, art: art)
    }

    /// The best matches for your taste across everything fetched today
    /// that clear the bar (`pickBar`, stepped down 0.2 at a time to 6.6
    /// where it leaves the row short; then the rest after them, so the
    /// row fills): fit and goodness multiplied (`bangerScore`). `limit`
    /// nil: all of them, ranked (Today's Pick looks further down).
    static func topPicks(_ pool: [Title], model: Model, seen: Set<String>, passes: Passes,
                         day: String, limit: Int? = rowLength) -> [Title] {
        var unique = Set<String>()
        let candidates = pool.filter {
            !seen.contains($0.item.id)
                && unique.insert($0.item.id).inserted
        }
        // No taste yet: the better and the more popular, so the row is there
        // from the first day.
        let size = model.taste.isEmpty ? sizes(candidates) : [:]
        let top = max(candidates.map(model.affinity).max() ?? 0, 0.0001)
        func score(_ title: Title) -> Double {
            let fit = model.taste.isEmpty ? size[title.item.id] ?? 0 : model.affinity(title) / top
            return bangerScore(fit: fit, title.item.id, traits: title.traits)
                + 0.05 * jitter(day, "picks", title.item.id) - passes.rotation(title.item.id)
        }
        var bar = pickBar
        var good = candidates.filter { clears($0.item.id, traits: $0.traits, bar: bar) }
        while good.count < rowLength, bar > 6.65 {
            bar -= 0.2
            good = candidates.filter { clears($0.item.id, traits: $0.traits, bar: bar) }
        }
        let goodIDs = Set(good.map(\.item.id))
        let rest = candidates.filter { !goodIDs.contains($0.item.id) }
        let ranked = good.sorted { score($0) > score($1) } + rest.sorted { score($0) > score($1) }
        return Array(ranked.prefix(limit ?? ranked.count))
    }

    /// The catalogue's rows for a tab, best first, at most two of a group.
    private static func choose(_ ranked: [Recipe], count: Int, where keep: (Recipe) -> Bool) -> [Recipe] {
        var groups: [String: Int] = [:]
        var out: [Recipe] = []
        for recipe in ranked where out.count < count && keep(recipe) {
            guard groups[recipe.group, default: 0] < 2 else { continue }
            groups[recipe.group, default: 0] += 1
            out.append(recipe)
        }
        return out
    }

    /// No two rows of a group one after the other, where it can be helped.
    private static func spaced(_ recipes: [Recipe]) -> [Recipe] {
        var left = recipes
        var out: [Recipe] = []
        while !left.isEmpty {
            let index = left.firstIndex { $0.group != out.last?.group } ?? 0
            out.append(left.remove(at: index))
        }
        return out
    }

    private struct Seed: Sendable {
        let known: Known
        let name: String
        let titles: [Title]
    }

    /// New rows, `degraded` when TMDB failed too many of their lists.
    static func build(watches: [Watch], standings: Standings, seeds: [String], last: Saved?,
                      passes: Passes, ratings: [String: TitleRatings.Entry]) async -> Saved {
        let health = Health()
        var saved = await $health.withValue(health) {
            await make(watches: watches, standings: standings, seeds: seeds, last: last,
                       passes: passes, ratings: ratings)
        }
        saved.health = health.summary
        saved.degraded = health.degraded ? true : nil
        return saved
    }

    private static func make(watches: [Watch], standings full: Standings, seeds: [String], last: Saved?,
                             passes heard: Passes, ratings: [String: TitleRatings.Entry]) async -> Saved {
        let now = Date()
        // Passes of titles you know say nothing: you know them.
        let passes = heard.forgetting(Set(watches.map(\.id)).union(ratings.keys))
        let day = dayKey(now)
        let region = region
        // Finished or being watched: out of the rows. Left: allowed, further
        // back, and in Pick Back Up.
        let standings = full.states
        let seen = Set(standings.filter { $0.value != .left }.keys)
        let out = Set(ratings.filter { $0.value.rating == .notForMe }.keys)
        let left = Set(standings.filter { $0.value == .left }.keys).subtracting(out)
        // Dropped: out of the rows as seen, a little against its traits;
        // a rating says more (Like or Love and it's not dropped).
        let dropped = Set(standings.filter { $0.value == .dropped }.keys).filter { ratings[$0] == nil }
        func liking(_ id: String) -> Double {
            switch ratings[id]?.rating {
            case .love: return 0.5
            case .like: return 0.25
            default: return 0
            }
        }
        let byID = Dictionary(watches.map { ($0.id, $0) }) { a, _ in a }
        async let ownTask = own(watches: watches, standings: full, now: now, day: day)
        async let knownTask = known(watches, ratings: ratings, dropped: dropped, now: now)
        async let fixedTask = fixed(region: region)
        async let servicesTask = services(count: 3, region: region)
        await IMDbRatings.ready()
        let known = await knownTask
        let fixed = await fixedTask
        let taste = taste(known)
        let model = Model(taste: taste, pool: fixed.pool)
        await MainActor.run { latestModel = model }
        let previous = last.map { $0.day == day ? $0.previous : $0.picked } ?? []

        // The catalogue, scored: how much each row is about you, a share of
        // the day's chance, less if it was up yesterday.
        let recipes = catalogue(now: now)
        let relevance = recipes.map { recipe -> (value: Double, because: String?) in
            relevanceOf(recipe, model)
        }
        let topRelevance = max(zip(recipes, relevance).filter { !$0.0.about.isEmpty }.map(\.1.value).max() ?? 0, 0.0001)
        var score: [String: Double] = [:]
        var reason: [String: String] = [:]
        var notes: [String: [String]] = [:]
        for (recipe, rel) in zip(recipes, relevance) {
            let chance = jitter(day, recipe.id)
            let fit = recipe.about.isEmpty ? recipe.broad : rel.value / topRelevance
            // Rows you go through without looking along sink; rows you
            // explore rise a little.
            let (passed, explored) = passes.row(recipe.id, day: day)
            let habit = 0.06 * Double(min(explored, 2)) - 0.08 * Double(min(passed, 3))
            let inSeason = recipe.season == nil ? 0 : 0.3
            let value = (taste.isEmpty
                ? chance + 0.3 * recipe.broad
                : 0.65 * fit + 0.35 * chance - (previous.contains(recipe.id) ? 0.12 : 0)) + habit + inSeason
            score[recipe.id] = value
            func days(_ n: Int) -> String { n == 1 ? "1 day" : "\(n) days" }
            var said: [String] = []
            if passed > 0 { said.append("You scrolled past it on \(days(passed)) lately, so it comes up less.") }
            if explored > 0 { said.append("You looked through it on \(days(explored)) lately, so it comes up more.") }
            notes[recipe.id] = said
            if let season = recipe.season {
                reason[recipe.id] = "It's \(season): here while the season lasts."
            } else if taste.isEmpty {
                reason[recipe.id] = "One of today's rows. Cue doesn't know your taste yet."
            } else if let feature = rel.because, (taste.shares[feature] ?? 0) > 0 {
                let share = Int(((taste.shares[feature] ?? 0) * 100).rounded())
                reason[recipe.id] = "\(label(feature, taste)) is \(share) % of what you watch."
            } else if recipe.about.isEmpty {
                reason[recipe.id] = "A row for anyone, one of today's."
            } else {
                reason[recipe.id] = "Close to your taste, one of today's."
            }
        }
        let ranked = recipes.sorted { (score[$0.id] ?? 0) > (score[$1.id] ?? 0) }
        let homeRecipes = choose(ranked, count: 21) { _ in true }
        // Outside your taste (the large rows' draw): the catalogue by the
        // day's chance alone, what was up yesterday further back.
        let tasteIDs = Set(homeRecipes.map(\.id))
        let openRecipes = taste.isEmpty ? [] : choose(recipes.sorted {
            func chance(_ recipe: Recipe) -> Double {
                jitter(day, "open", recipe.id) - (previous.contains(recipe.id) ? 0.3 : 0)
            }
            return chance($0) > chance($1)
        }, count: 8) { !tasteIDs.contains($0.id) }
        var needed: [String: Recipe] = [:]
        for recipe in homeRecipes + openRecipes { needed[recipe.id] = recipe }
        let fetched = Dictionary(uniqueKeysWithValues: await boundedConcurrentMap(Array(needed.values), limit: 4) {
            recipe -> (String, [Title]) in (recipe.id, await titles(of: recipe, seen: seen))
        })

        // "Because you watched": your latest title always, two more of your
        // recent five by the day; the first film and show for their tabs.
        let recent = known.filter { ($0.watch.watched > 0 || $0.watch.started) && $0.weight > 0 }
            .sorted { $0.watch.last > $1.watch.last }
            .prefix(6)
        var chosen = Array(recent.prefix(1))
        chosen += recent.dropFirst().sorted {
            jitter(day, "seed", $0.watch.id) + liking($0.watch.id) > jitter(day, "seed", $1.watch.id) + liking($1.watch.id)
        }.prefix(2)
        var seedKnown = chosen
        for isMovie in [true, false] where !seedKnown.contains(where: { $0.isMovie == isMovie }) {
            if let first = recent.first(where: { $0.isMovie == isMovie }) { seedKnown.append(first) }
        }
        let seedRows = await boundedConcurrentMap(seedKnown, limit: 4) { known -> Seed in
            let path = known.isMovie ? "/movie/\(known.tmdbID)/recommendations" : "/tv/\(known.tmdbID)/recommendations"
            return Seed(known: known, name: known.traits.name ?? "",
                        titles: await list(path, isMovie: known.isMovie))
        }.filter { !$0.name.isEmpty }
        let services = await servicesTask
        let own = await ownTask
        // Acclaimed You Haven't Seen (Watch Again's stand-in) gets two more
        // pages of the best rated.
        func moreAcclaimed() async -> [Title] {
            async let films = list("/movie/top_rated", ["page": "2"], isMovie: true)
            async let shows = list("/tv/top_rated", ["page": "2"], isMovie: false)
            return await films + shows
        }
        let acclaimedExtra = own.rewatch.count < minimumOwn ? await moreAcclaimed() : []
        // The best-ten grids, always one person's and one studio's or
        // network's. Each draws (`fromTaste`): from your taste (the family's
        // three with the most pull, the day picking among them, then the
        // rest of it), or from outside it (who and what is behind today's
        // popular and acclaimed titles, the day picking); the other side
        // after, then both again with half the vote floor. The first with
        // ten. Which comes first alternates by the day.
        // (Studios and networks: the catalogue's, and anime's by name.)
        let studiosKnown = Set(recipes.flatMap { $0.about.joined() }.filter { $0.hasPrefix("c:") || $0.hasPrefix("n:") })
        var names = taste.labels
        let world = fixed.all + fetched.values.flatMap { $0 }
        for title in world { names.merge(title.traits.labels) { mine, _ in mine } }
        func allowed(_ feature: String) -> Bool {
            feature.hasPrefix("p:") || studiosKnown.contains(feature)
                || (feature.hasPrefix("c:") && animeStudios.contains((names[feature] ?? "").lowercased()))
        }
        func fromYours(_ prefixes: [String]) -> [String] {
            let features = taste.shares.keys
                .filter { feature in prefixes.contains { feature.hasPrefix($0) } && (taste.shares[feature] ?? 0) > 0
                    && allowed(feature) }
                .sorted { model.pull($0) > model.pull($1) }
            let top = max(features.first.map(model.pull) ?? 0, 0.0001)
            func score(_ feature: String) -> Double { 0.65 * model.pull(feature) / top + 0.35 * jitter(day, "grid", feature) }
            return features.prefix(gridChoice).sorted { score($0) > score($1) } + features.dropFirst(gridChoice)
        }
        // Outside your taste: counted across today's popular and acclaimed
        // titles, the day ordering the busiest dozen.
        func fromWorld(person: Bool) -> [String] {
            var counts: [String: Int] = [:]
            let lists = fixed.topMovies + fixed.topShows + fixed.trendingAll + fixed.trendingMovies
                + fixed.trendingShows + fixed.popularMovies + fixed.popularShows
            for title in lists {
                let features = person
                    ? people(title.traits).map { "p:\($0)" }
                    : title.traits.companies.prefix(3).map { "c:\($0)" } + title.traits.networks.prefix(2).map { "n:\($0)" }
                for feature in Set(features) where names[feature] != nil && allowed(feature) {
                    counts[feature, default: 0] += 1
                }
            }
            return counts.keys.sorted { counts[$0]! != counts[$1]! ? counts[$0]! > counts[$1]! : $0 < $1 }
                .prefix(12)
                .sorted { jitter(day, "grid.world", $0) > jitter(day, "grid.world", $1) }
        }
        typealias Grid = (id: String, title: String, name: String, titles: [Title], yours: Bool, whys: [String: String])
        func makeGrid(_ feature: String, floorShare: Double, yours: Bool) async -> Grid? {
            guard let id = Int(feature.dropFirst(2)), let name = names[feature] else { return nil }
            let person = feature.hasPrefix("p:")
            let titles: [Title]
            if person {
                titles = await TMDBService.cuePersonTitles(personID: id)
            } else {
                let key = feature.hasPrefix("c:") ? "with_companies" : "with_networks"
                let query = [key: String(id), "sort_by": "vote_count.desc"]
                async let films: [Title] = feature.hasPrefix("c:") ? discover(query, isMovie: true, page: 1) : []
                async let shows = discover(query, isMovie: false, page: 1)
                titles = interleave(await films, await shows)
            }
            let essentials = jitter(day, "essentials", feature) < essentialsChance
            let floor = Int(Double(person ? personVotes : studioVotes) * floorShare)
            var unique = Set<String>()
            let ranked = titles
                .filter { title in
                    unique.insert(title.item.id).inserted && !out.contains(title.item.id)
                        && !title.traits.genres.contains(10770)
                        && !(title.isMovie && (title.traits.runtime ?? shortFilm) < shortFilm)
                }
                .compactMap { title -> (Title, Double)? in
                    guard let rating = IMDbRatings.rating(title.item.id), rating.votes >= floor else { return nil }
                    return (title, essentials ? Double(rating.votes) : weighted(rating.value, votes: rating.votes))
                }
                .sorted { $0.1 > $1.1 }
                .map(\.0)
            guard ranked.count >= rankedLength else { return nil }
            let ten = Array(ranked.prefix(rankedLength))
            // Each title's place, in the grid's own terms.
            var whys: [String: String] = [:]
            for title in ten {
                guard let rating = IMDbRatings.rating(title.item.id) else { continue }
                whys[title.item.id] = "IMDb \(String(format: "%.1f", rating.value)), \(rating.votes.formatted()) votes"
            }
            return (feature.replacingOccurrences(of: ":", with: "."),
                    essentials ? "Essentials: \(name)" : "The Best of \(name)", name, ten, yours, whys)
        }
        func grid(person: Bool) async -> Grid? {
            let mine = fromYours(person ? ["p:"] : ["c:", "n:"])
            let theirs = fromWorld(person: person).filter { !mine.prefix(gridChoice).contains($0) }
            let tasteFirst = !mine.isEmpty && fromTaste(day, person ? "grid.person" : "grid.studio")
            let order = tasteFirst ? [(mine, true), (theirs, false)] : [(theirs, false), (mine, true)]
            var tried = 0
            for floorShare in [1.0, 0.5] {
                for (list, yours) in order {
                    for feature in list.prefix(gridChoice * 2) where tried < 16 {
                        tried += 1
                        if let made = await makeGrid(feature, floorShare: floorShare, yours: yours) { return made }
                    }
                }
            }
            return nil
        }
        async let personGrid = grid(person: true)
        async let studioGrid = grid(person: false)
        let personMade = await personGrid
        let studioMade = await studioGrid
        let gridsMade = [personMade, studioMade].compactMap { $0 }
        let notable = await notablePool(fixed: fixed, own: own.newEpisodes, now: now)
        // Yours: shows you watch, finished or left (their new seasons come
        // first); films you've seen or are watching, and anything dropped,
        // stay out.
        let yours = Set(standings.filter { $0.value != .dropped }.keys)
        let notableOut = out.union(standings.filter { $0.value == .dropped }.keys)
            .union(notable.films.map(\.item.id).filter { standings[$0] != nil })
        // Each the narrowest that fills (`newsWider`, `comingWider`).
        let notables = interleave(notable.films, notable.shows)
        var homeShowcase = Showcase(titles: [], badges: [:], art: [:])
        for days in newsWider where homeShowcase.titles.count < showcaseMinimum {
            homeShowcase = showcase(notables, pool: notable, yours: yours, out: notableOut, model: model,
                                    day: day, now: now, days: days)
            homeShowcase.days = days
        }
        var homeComing = Showcase(titles: [], badges: [:], art: [:])
        for (days, anyTaste) in comingWider.map({ ($0, false) }) + [(comingWider.last!, true)]
        where homeComing.titles.count < showcaseMinimum {
            homeComing = comingSoon(notables, pool: notable, yours: yours, out: notableOut, model: model,
                                    day: day, now: now, days: days, anyTaste: anyTaste)
            homeComing.days = days
            homeComing.anyTaste = anyTaste
        }

        let pool = fixed.all + fetched.values.flatMap { $0 } + seedRows.flatMap(\.titles)
        await MainActor.run { latestPool = pool }
        let picksReason = taste.isEmpty
            ? "The best rated and most popular today, until Cue knows your taste."
            : "Your closest matches among the \(Set(pool.map(\.item.id)).count) titles Cue looked at today."
        let newReason = "Shows with a new episode this week, yours first."
        let outsideReason = "Outside your taste today, to find something new."
        let serviceReason = "One of the biggest services in \(Locale.current.localizedString(forRegionCode: region) ?? region)."

        /// A large row, as every Because You Watched.
        @discardableResult
        func becauseRow(_ layout: inout Layout, _ seed: Seed?) -> Bool {
            guard let seed else { return false }
            return layout.add("because.\(seed.known.watch.id)", "Because You Watched \(seed.name)", seed.titles,
                              reason: "Like \(seed.name), one of the last things you watched.")
        }
        @discardableResult
        func serviceRow(_ layout: inout Layout, _ index: Int) -> Bool {
            guard index < services.count else { return false }
            let service = services[index]
            let titles: [Title]
            switch layout.tab {
            case "movie": titles = service.films
            case "series": titles = service.shows
            default: titles = interleave(service.films, service.shows)
            }
            return layout.add("service.\(service.provider.id)", "Popular on \(service.provider.name)", titles,
                              fresh: false, reason: serviceReason)
        }
        /// The tab's catalogue rows, `count` of them, with the fixed rows
        /// set in among them (`inserts`, by how many catalogue rows come
        /// before).
        func themed(_ layout: inout Layout, _ picks: [Recipe], count: Int,
                    inserts: [(Int, (inout Layout) -> Void)]) {
            var done = 0
            func insert(upTo position: Int) {
                while done < inserts.count, inserts[done].0 <= position {
                    inserts[done].1(&layout)
                    done += 1
                }
            }
            for recipe in spaced(picks) where layout.themed.count < count {
                insert(upTo: layout.themed.count)
                guard let titles = fetched[recipe.id] else { continue }
                if layout.add("r.\(recipe.id)", recipe.title, titles, reason: reason[recipe.id] ?? "", notes: notes[recipe.id]) {
                    layout.themed.append(recipe.id)
                }
            }
            insert(upTo: .max)
        }

        /// Shows you started and left, the most watched and latest first.
        @discardableResult
        func pickBackUp(_ layout: inout Layout) -> Bool {
            layout.add("pickbackup", "Pick Back Up", own.pickBackUp, fresh: false, keepOrder: true, minimum: minimumOwn, own: true,
                       shape: .poster, reason: "Shows you started and left for over a month.")
        }
        /// What you finished long ago, for the season where it fits, else
        /// from a year ago, else any: plain posters, when you finished each
        /// under it.
        @discardableResult
        func rewatch(_ layout: inout Layout) -> Bool {
            let relative = RelativeDateTimeFormatter()
            relative.unitsStyle = .full
            var finished: [String: String] = [:]
            for title in own.rewatch {
                guard let last = byID[title.item.id]?.last else { continue }
                finished[title.item.id] = "Finished " + relative.localizedString(for: last, relativeTo: now)
            }
            let tab = layout.tab
            let media: (Title) -> Bool = { title in
                switch tab {
                case "movie": return title.isMovie
                case "series": return !title.isMovie
                default: return true
                }
            }
            func ranked(_ titles: [Title]) -> [Title] {
                titles.filter(media).sorted {
                    func score(_ t: Title) -> Double {
                        amount(byID[t.item.id] ?? Watch(id: "", type: "", last: now)) + 0.3 * quality(t.traits)
                            + 0.3 * jitter(day, "rewatch", t.item.id) + 2 * liking(t.item.id)
                    }
                    return score($0) > score($1)
                }
            }
            for (season, keywords) in seasonalKeywords(now: now) {
                let titles = ranked(own.rewatch.filter { !Set($0.traits.keywords).isDisjoint(with: keywords) })
                if layout.add("rewatch.season", "\(season.prefix(1).uppercased() + season.dropFirst()) Favourites",
                              titles, fresh: false, keepOrder: true, minimum: minimumOwn, own: true,
                              shape: .plain, subtitles: finished, reason: "It's \(season): titles for it you finished before.") { return true }
            }
            let yearAgo = ranked(own.rewatch.filter { title in
                let ago = now.timeIntervalSince(byID[title.item.id]?.last ?? now) / 86_400
                return (335...395).contains(ago)
            })
            if jitter(day, "rewatch.year") < 0.5,
               layout.add("rewatch.year", "A Year Ago This Month", yearAgo, fresh: false, keepOrder: true,
                          minimum: minimumOwn, own: true, shape: .plain, subtitles: finished, reason: "What you were watching a year ago this month.") { return true }
            if layout.add("rewatch", "Watch Again", ranked(own.rewatch), fresh: false, keepOrder: true,
                          minimum: minimumOwn, own: true, shape: .plain, subtitles: finished,
                          reason: "Titles you finished at least \(rewatchAfterDays) days ago, the most watched first.") { return true }
            // Nothing to watch again yet (a new profile): the slot keeps its
            // place with the acclaimed you haven't seen, drawn as every pick
            // (`fromTaste`): the most yours first, or the day's chance.
            let tasteFirst = !taste.isEmpty && fromTaste(day, "acclaimed")
            var unique = Set<String>()
            let acclaimed = (pool + acclaimedExtra).filter {
                media($0) && isAcclaimed($0.item.id) && unique.insert($0.item.id).inserted
            }
            let top = max(acclaimed.map(model.affinity).max() ?? 0, 0.0001)
            func score(_ title: Title) -> Double {
                (tasteFirst ? 0.6 * model.affinity(title) / top : 0) + 0.25 * quality(title.traits)
                    + (tasteFirst ? 0.15 : 0.75) * jitter(day, "acclaimed", title.item.id)
            }
            var scores: [String: String] = [:]
            for title in acclaimed {
                if let rating = IMDbRatings.rating(title.item.id) {
                    scores[title.item.id] = "IMDb " + String(format: "%.1f", rating.value)
                }
            }
            return layout.add("acclaimed", "Acclaimed You Haven't Seen", acclaimed.sorted { score($0) > score($1) },
                              keepOrder: true, shape: .plain, subtitles: scores,
                              reason: tasteFirst
                                  ? "Nothing to watch again yet, so acclaimed titles you haven't seen (IMDb 8+), the most like you first."
                                  : "Nothing to watch again yet, so acclaimed titles you haven't seen (IMDb 8+), outside your taste today.")
        }

        let homeSeeds = seedRows.filter { seed in chosen.contains { $0.watch.id == seed.known.watch.id } }
        func seed(_ index: Int) -> Seed? { index < homeSeeds.count ? homeSeeds[index] : nil }

        let top10 = Set(fixed.trendingAll.prefix(10).map(\.item.id))
        let curated = Set(recipes.flatMap { $0.about.joined() }.filter { $0.hasPrefix("k:") })
        // TODAY'S PICK (the full-width card): your best match, the same all
        // day, not one up in the last week; on Home nowhere else that day
        // (not Top Picks, no row, not the billboard: `HomeViewModel`).
        let allPicks = topPicks(pool, model: model, seen: seen.union(left).union(out), passes: passes, day: day,
                                limit: nil)
        let picksList = Array(allPicks.prefix(rowLength))
        // Today's Pick: the best of them that clears its own, higher bar
        // (`todayGrade`); Top Picks' first where none does.
        let todayGrade = allPicks.filter { Self.todayGrade($0.item.id) }
        let spotlightFrom = todayGrade.isEmpty ? picksList : todayGrade
        var spotlights = (last?.spotlights ?? [:]).filter { now.timeIntervalSince($0.value) < 4 * spotlightRest }
        let todays = spotlights.filter { Calendar.current.isDate($0.value, inSameDayAs: now) }.keys
        let spotlight = spotlightFrom.first { todays.contains($0.item.id) }
            ?? spotlightFrom.first { spotlights[$0.item.id].map { now.timeIntervalSince($0) >= spotlightRest } ?? true }
        if let spotlight {
            PlayerProbe.event("picks", "today's pick \(spotlight.item.name)"
                              + (todayGrade.isEmpty ? " (none clears its bar)" : "") + " — "
                              + describe(spotlight.item.id, traits: spotlight.traits))
        }
        if let spotlight, spotlights[spotlight.item.id].map({ !Calendar.current.isDate($0, inSameDayAs: now) }) ?? true {
            spotlights[spotlight.item.id] = now
        }
        var home = Layout(tab: "home", model: model, seen: seen, left: left,
                          out: out.union([spotlight?.item.id].compactMap { $0 }), passes: passes, day: day,
                          known: known, top10: top10, curated: curated)
        // HOME: the special rows at fixed places, `homeLarge` large rows
        // between them by score — the catalogue's and your own (Because You
        // Watched, Pick Back Up, the services, rewatch), never two of a group
        // side by side — your latest Because You Watched the first of them.
        // A special row that doesn't make it closes up.
        // (Continue Watching and Saved for Later come before, `HomeView`.)
        struct Large {
            let score: Double
            let group: String
            let add: (inout Layout) -> Bool
        }
        var large: [Large] = []
        for recipe in homeRecipes {
            guard let titles = fetched[recipe.id] else { continue }
            large.append(Large(score: score[recipe.id] ?? 0, group: recipe.group) { layout in
                guard layout.add("r.\(recipe.id)", recipe.title, titles, reason: reason[recipe.id] ?? "", notes: notes[recipe.id]) else { return false }
                layout.themed.append(recipe.id)
                return true
            })
        }
        // Your own rows on the catalogue's scale (fit, then the day's chance).
        for index in 1..<3 {
            large.append(Large(score: 0.65 * 0.9 + 0.35 * jitter(day, "because.\(index)"), group: "because") {
                becauseRow(&$0, seed(index))
            })
        }
        for index in 0..<3 {
            large.append(Large(score: 0.65 * 0.5 + 0.35 * jitter(day, "service.\(index)") - 0.05 * Double(index),
                               group: "service") { serviceRow(&$0, index) })
        }
        large.append(Large(score: 0.65 * 0.8 + 0.35 * jitter(day, "pickbackup"), group: "own") { pickBackUp(&$0) })
        // Each slot draws (`fromTaste`): the taste queue (the catalogue by
        // fit and chance, your own rows) or the open one (the catalogue by
        // chance alone); the other when its own runs dry.
        var queue = large.sorted { $0.score > $1.score }
        var open: [Large] = openRecipes.compactMap { recipe in
            guard let titles = fetched[recipe.id] else { return nil }
            return Large(score: 0, group: recipe.group) { layout in
                guard layout.add("r.\(recipe.id)", recipe.title, titles,
                                 reason: outsideReason,
                                 notes: notes[recipe.id]) else { return false }
                layout.themed.append(recipe.id)
                return true
            }
        }
        var lastGroup: String?
        var groups: [String: Int] = [:]
        var placed = 0
        func take(_ list: inout [Large], _ layout: inout Layout) -> Bool {
            // (The catalogue's kinds at most two, as `choose`: the two
            // queues together could make four.)
            let mine: Set<String> = ["because", "service", "own"]
            while let index = list.firstIndex(where: {
                $0.group != lastGroup && (mine.contains($0.group) || groups[$0.group, default: 0] < 2)
            })
                ?? list.firstIndex(where: { $0.group != lastGroup }) {
                let entry = list.remove(at: index)
                if entry.add(&layout) {
                    lastGroup = entry.group
                    groups[entry.group, default: 0] += 1
                    placed += 1
                    return true
                }
            }
            return false
        }
        func nextLarge(_ layout: inout Layout) {
            guard placed < homeLarge else { return }
            // (The first slot is always taste's: your latest Because You
            // Watched, or the best fit when it's too short.)
            if placed == 0 || fromTaste(day, "large.\(placed)") {
                if !take(&queue, &layout) { _ = take(&open, &layout) }
            } else if !take(&open, &layout) {
                _ = take(&queue, &layout)
            }
        }
        if becauseRow(&home, seed(0)) {
            lastGroup = "because"
            groups["because", default: 0] += 1
            placed += 1
        } else {
            nextLarge(&home)
        }
        func gridRow(_ layout: inout Layout, _ grid: Grid?) -> Bool {
            guard let grid else { return false }
            return layout.add("best.\(grid.id)", grid.title, grid.titles, fresh: false, keepOrder: true,
                            minimum: rankedLength, own: true, ranked: true,
                            whys: grid.whys,
                            reason: (grid.yours ? "\(grid.name) is in what you watch" : "Outside your taste today")
                                + (grid.title.hasPrefix("Essentials")
                                    ? ": their ten best known, by IMDb votes."
                                    : ": their ten best, by IMDb rating."))
        }
        // The fixed rows, each followed by a large row: never two large rows
        // side by side. One that doesn't make it takes its large row with it.
        // Their shapes keep their places (`fixedPattern`); which row of a
        // shape goes where is the day's weighted draw (`fixedWeights`):
        // the one most used is first most days, the others come up too.
        typealias FixedRow = (inout Layout) -> Bool
        let picksRow: FixedRow = { $0.add("picks", "Top Picks for You", picksList, keepOrder: true, reasons: true,
                                       shape: .tall, reason: picksReason) }
        let top10Row: FixedRow = { $0.add("top10", "Top 10 Today", fixed.trendingAll, fresh: false, keepOrder: true,
                                       ranked: true, reason: "What everyone's watching today, ranked.") }
        let episodesRow: FixedRow = { $0.add("ontheair", "New Episodes This Week",
                                          own.newEpisodes + fixed.onTheAir + fixed.airingToday, fresh: false,
                                          keepOrder: true, shape: .episode, reason: newReason) }
        let notableRow: FixedRow = { $0.add("newnotable", "New & Notable", homeShowcase.titles, fresh: false,
                                         keepOrder: true, minimum: showcaseMinimum, own: true, showcase: homeShowcase,
                                         reason: "New seasons of your shows first, then the biggest premieres of the last \(Int(homeShowcase.days)) days most like what you watch.") }
        let spotlightRow: FixedRow = { layout in
            guard let spotlight else { return false }
            let reason = CueRows.reason(spotlight, model: model, known: known, curated: curated)
            layout.rows.append(Row(id: "cue.home.spotlight", title: "Today's Pick for You", tabs: ["home"],
                                   items: [spotlight.item], badges: reason.map { [spotlight.item.id: $0] },
                                   shape: .spotlight, whys: reason.map { [spotlight.item.id: $0.text] }))
            layout.why.append(Why(tab: "home", title: "Today's Pick for You",
                                  reason: taste.isEmpty ? "One of today's best, until Cue knows your taste."
                                      : "Your best match today. It won't be picked again for a week."))
            return true
        }
        let comingRow: FixedRow = { $0.add("comingsoon", "Coming Soon for You", homeComing.titles, fresh: false,
                                        keepOrder: true, minimum: showcaseMinimum, own: true, showcase: homeComing,
                                        reason: homeComing.anyTaste
                                            ? "The biggest titles out in the next \(Int(homeComing.days)) days: little in your taste is coming."
                                            : "Out in the next \(Int(homeComing.days)) days and in your taste, your shows first.") }
        let fixedByID: [String: FixedRow] = [
            "picks": picksRow, "top10": top10Row, "ontheair": episodesRow, "newnotable": notableRow,
            "spotlight": spotlightRow, "comingsoon": comingRow, "rewatch": { rewatch(&$0) },
            "person": { gridRow(&$0, personMade) }, "studio": { gridRow(&$0, studioMade) },
        ]
        var drawn = Dictionary(uniqueKeysWithValues: fixedWeights.map { family, weights in
            (family, weightedOrder(weights, day: day, key: "fixed.\(family)"))
        })
        let fixedRows: [FixedRow] = fixedPattern.compactMap { family -> FixedRow? in
            guard let id = drawn[family]?.first else { return nil }
            drawn[family]?.removeFirst()
            return fixedByID[id]
        }
        for row in fixedRows where row(&home) { nextLarge(&home) }

        let tasteLines = taste.shares.keys
            .sorted { model.pull($0) > model.pull($1) }
            .prefix(30)
            .map { TasteLine(label: label($0, taste), share: taste.shares[$0] ?? 0,
                             kind: $0.first.map(String.init), lift: model.lift($0)) }
        // The tall and ranked cards' pictures, chosen once the rows are
        // laid out, in the background (about 1 s for 40 titles); the build
        // waits 10 s at most, for a bad network, and takes what's chosen by
        // then (3 s left titles on their old pictures until the next build).
        var rows = home.rows
        var titleByID: [String: Title] = [:]
        let shown: [Title] = pool + homeShowcase.titles + own.newEpisodes
        for title in shown + fixed.onTheAir + own.airingToday + fixed.airingToday + gridsMade.flatMap(\.titles) {
            titleByID[title.item.id] = title
        }
        let chosenList = Array(Set(rows.filter { $0.shape == .tall || $0.shape == .ranked }
            .flatMap { $0.items.map(\.id) })).compactMap { titleByID[$0] }
        let choosing = Task {
            _ = await boundedConcurrentMap(chosenList, limit: 8) { title in
                await TMDBService.cardScene(tmdbID: title.tmdbID, isMovie: title.isMovie)
            }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let once = OnceFlag()
            Task { await choosing.value; if once.claim() { done.resume() } }
            Task { try? await Task.sleep(for: .seconds(10)); if once.claim() { done.resume() } }
        }
        var scenes: [String: String] = [:]
        for title in chosenList {
            scenes[title.item.id] = await TMDBService.cardScene(tmdbID: title.tmdbID, isMovie: title.isMovie, cachedOnly: true)
        }
        for index in rows.indices where rows[index].shape == .tall || rows[index].shape == .ranked {
            var art = rows[index].art ?? [:]
            for item in rows[index].items { if let scene = scenes[item.id] { art[item.id] = scene } }
            rows[index].art = art
        }
        // The episode rows' episodes (each show's newest, TMDB's); a show
        // whose episode isn't found leaves the row.
        let episodeShows = Array(Set(rows.filter { $0.shape == .episode }.flatMap { $0.items.map(\.id) }))
            .compactMap { titleByID[$0] }
        let found = await boundedConcurrentMap(episodeShows, limit: 8) { title in
            (title.item.id, await TMDBService.latestEpisode(tmdbID: title.tmdbID))
        }
        let episodes = Dictionary(found.compactMap { id, card in card.map { (id, $0) } },
                                  uniquingKeysWith: { a, _ in a })
        for index in rows.indices where rows[index].shape == .episode {
            let row = rows[index]
            rows[index] = Row(id: row.id, title: row.title, tabs: row.tabs,
                              items: row.items.filter { episodes[$0.id] != nil }, badges: row.badges,
                              art: row.art, shape: row.shape,
                              episodes: episodes.filter { id, _ in row.items.contains { $0.id == id } },
                              subtitles: row.subtitles, whys: row.whys)
        }
        return Saved(builtAt: now, seeds: seeds, rows: rows, day: day,
                     picked: Array(Set(home.themed)), previous: previous,
                     titles: known.count, taste: tasteLines, why: home.why,
                     // By name: the watch's, else TMDB's (a watch saved without
                     // one showed its IMDb id); none, left out.
                     dropped: watches.filter { dropped.contains($0.id) }.compactMap { watch in
                         watch.name.isEmpty ? known.first { $0.watch.id == watch.id }?.traits.name : watch.name
                     },
                     droppedTitles: watches.filter { dropped.contains($0.id) }.compactMap { watch -> LeftOut? in
                         let name = watch.name.isEmpty ? known.first { $0.watch.id == watch.id }?.traits.name : watch.name
                         guard let name else { return nil }
                         let note = watch.type == "movie"
                             ? "Stopped at \(Int((watch.progress * 100).rounded())) %"
                             : watch.watched == 1 ? "Left after 1 episode" : "Left after \(watch.watched) episodes"
                         return LeftOut(id: watch.id, type: watch.type, name: name, note: note)
                     },
                     version: version, spotlights: spotlights)
    }

    /// How much a row is about you: its traits' pull (each condition its
    /// best trait; the mean and the weakest, halved), leaning to films or
    /// shows as you do. `because`: the trait that pulls most.
    private static func relevanceOf(_ recipe: Recipe, _ model: Model) -> (value: Double, because: String?) {
        let conditions = recipe.about
        var value = recipe.broad
        var because: String?
        if !conditions.isEmpty {
            var pulls: [Double] = []
            var best = -1.0
            for condition in conditions {
                var top = 0.0
                for feature in condition {
                    let pull = model.pull(feature)
                    top = max(top, pull)
                    if pull > best { best = pull; because = feature }
                }
                pulls.append(top)
            }
            value = (pulls.reduce(0, +) / Double(pulls.count) + (pulls.min() ?? 0)) / 2
            // What it leaves out: only the part of your watching it keeps
            // counts (Japanese dramas for an anime watcher: little).
            let excluded = recipe.excluded
            if !excluded.isEmpty {
                let all = model.taste.share(conditions, none: [])
                if all > 0 { value *= model.taste.share(conditions, none: excluded) / all }
            }
        }
        let films = model.taste.movieShare
        switch recipe.media {
        case .movie: value *= 0.5 + films
        case .series: value *= 1.5 - films
        case .both: break
        }
        return (value, because)
    }
}

private func + (lhs: [String: String], rhs: [String: String]) -> [String: String] {
    lhs.merging(rhs) { $1 }
}

// MARK: - Where you are in what you watched

extension CueRows {
    /// A title you watched or started, for the rows: finished (a film
    /// watched, a show caught up) and being watched (Continue Watching, or
    /// an episode in the last 30 days) stay out; left (a show started, then
    /// untouched) is allowed and gets Pick Back Up; dropped (a film
    /// stopped early, a show given a try) stays out and counts a little
    /// against its traits.
    enum Standing: Sendable { case finished, watching, left, dropped }

    struct Standings: Sendable {
        var states: [String: Standing] = [:]
        /// Your shows' latest aired episode (New Episodes, Airing Today).
        var aired: [String: Date] = [:]
    }

    /// Untouched this long, a show you started counts as left (Next Up's
    /// window: it's gone from Continue Watching by then).
    static let leftAfter: TimeInterval = 30 * 24 * 60 * 60
    /// A film stopped before this share, untouched `droppedFilmAfter`:
    /// dropped. A show with at most `droppedEpisodes` watched, untouched
    /// `leftAfter`: dropped (more, and it's left: Pick Back Up).
    static let droppedShare = 0.2
    static let droppedFilmAfter: TimeInterval = 14 * 24 * 60 * 60
    static let droppedEpisodes = 2
    /// Shows looked up for where you are (their episode lists, the add-ons').
    static let standingShows = 80

    /// A show is measured by the furthest episode watched: a season skipped
    /// behind it doesn't count; only an aired episode after it leaves the
    /// show unfinished.
    @MainActor static func standings(_ history: BillboardPicks.History?) async -> Standings {
        guard let history else { return Standings() }
        let now = Date()
        var out = Standings()
        var shows: [Watch] = []
        for watch in history.watches where watch.watched > 0 || watch.started {
            if watch.type == "movie" {
                out.states[watch.id] = watch.watched > 0 ? .finished
                    : watch.progress < droppedShare && now.timeIntervalSince(watch.last) > droppedFilmAfter ? .dropped
                    : .watching
            } else {
                shows.append(watch)
            }
        }
        let checked = Array(shows.prefix(standingShows))
        let found: [String: (caughtUp: Bool?, aired: Date?)] = await withTaskGroup(
            of: (String, Bool?, Date?).self) { group in
            guard let addonManager = AddonManager.shared else { return [:] }
            for watch in checked {
                group.addTask { @MainActor in
                    let meta = await SeriesEpisodes.fullMeta(
                        for: MetaItem(id: watch.id, type: watch.type, name: watch.id), addonManager: addonManager)
                    let aired = SeriesEpisodes.latestAired(in: meta)?.aired
                    let all = SeriesEpisodes.inPlayOrder(meta).filter { ($0.season ?? 0) > 0 }
                    guard !all.isEmpty else { return (watch.id, nil, aired) }
                    let watched = { (ep: MetaVideo) in history.watchedEpisode(watch.id, ep.season ?? 0, ep.episode ?? 0) }
                    guard let furthest = all.lastIndex(where: watched) else { return (watch.id, false, aired) }
                    return (watch.id, !all[(furthest + 1)...].contains(where: \.hasAired), aired)
                }
            }
            var found: [String: (caughtUp: Bool?, aired: Date?)] = [:]
            for await (id, caughtUp, aired) in group { found[id] = (caughtUp, aired) }
            return found
        }
        for watch in shows {
            out.aired[watch.id] = found[watch.id]?.aired
            let untouched = now.timeIntervalSince(watch.last) > leftAfter
            if found[watch.id]?.caughtUp == true, watch.watched > 0 {
                out.states[watch.id] = .finished
            } else if untouched, watch.watched <= droppedEpisodes {
                out.states[watch.id] = .dropped
            } else if watch.watched == 0 {
                out.states[watch.id] = .watching
            } else {
                out.states[watch.id] = watch.started || now.timeIntervalSince(watch.last) < leftAfter ? .watching : .left
            }
        }
        return out
    }

    /// Your own rows' titles: shows left, and what you finished long ago.
    struct Own: Sendable {
        var pickBackUp: [Title] = []
        var rewatch: [Title] = []
        /// Your shows with an episode out this week, the latest first.
        var newEpisodes: [Title] = []
        var airingToday: [Title] = []
    }

    /// Watch Again and its kind: finished at least this long ago.
    static let rewatchAfterDays = 90
    /// Finished titles looked up for it (a request each, kept a month).
    static let rewatchLookups = 60

    static func own(watches: [Watch], standings full: Standings, now: Date, day: String) async -> Own {
        let standings = full.states
        let weekAgo = now.addingTimeInterval(-7 * 86_400)
        let airing = watches.filter { watch in full.aired[watch.id].map { $0 > weekAgo } ?? false }
            .sorted { (full.aired[$0.id] ?? now) > (full.aired[$1.id] ?? now) }
        let left = watches.filter { standings[$0.id] == .left }
            .sorted { engagement($0, now: now) > engagement($1, now: now) }
            .prefix(rowLength)
        let longAgo = now.addingTimeInterval(-Double(rewatchAfterDays) * 86_400)
        // A year ago first (its row needs them), then the most watched, a
        // little of the day's chance among them.
        let finished = watches.filter { standings[$0.id] == .finished && $0.last < longAgo }
            .sorted { a, b in
                func score(_ w: Watch) -> Double {
                    let ago = now.timeIntervalSince(w.last) / 86_400
                    return ((335...395).contains(ago) ? 1 : 0) + amount(w) + 0.5 * jitter(day, "rewatch", w.id)
                }
                return score(a) > score(b)
            }
            .prefix(rewatchLookups)
        struct Box: Sendable { let title: Title? }
        async let leftTitles = boundedConcurrentMap(Array(left), limit: 8) {
            Box(title: await TMDBService.cueTitle(imdbID: $0.id, type: $0.type))
        }
        async let airingTitles = boundedConcurrentMap(airing, limit: 8) {
            Box(title: await TMDBService.cueTitle(imdbID: $0.id, type: $0.type))
        }
        async let finishedTitles = boundedConcurrentMap(Array(finished), limit: 8) {
            Box(title: await TMDBService.cueTitle(imdbID: $0.id, type: $0.type))
        }
        let yours = await airingTitles.compactMap(\.title)
        let today = yours.filter { full.aired[$0.item.id].map(Calendar.current.isDateInToday) ?? false }
        return Own(pickBackUp: await leftTitles.compactMap(\.title), rewatch: await finishedTitles.compactMap(\.title),
                   newEpisodes: yours, airingToday: today)
    }

    /// The seasonal rows' keywords in season now, by season.
    static func seasonalKeywords(now: Date) -> [(String, Set<Int>)] {
        var out: [(String, Set<Int>)] = []
        for recipe in seasonal(now: now) {
            guard let season = recipe.season else { continue }
            let text = [recipe.movie?["with_keywords"], recipe.tv?["with_keywords"]].compactMap { $0 }.joined(separator: "|")
            let ids = Set(text.split(whereSeparator: { $0 == "|" || $0 == "," }).compactMap { Int($0) })
            guard !ids.isEmpty else { continue }
            if let index = out.firstIndex(where: { $0.0 == season }) { out[index].1.formUnion(ids) }
            else { out.append((season, ids)) }
        }
        return out
    }
}

// MARK: - What you pass over

extension CueRows {
    /// What you looked at on Cue's rows and left: a title the focus rested
    /// on (`dwell`) and didn't open, a row gone through without moving
    /// along it. Days, not times: one count a day. On the device, per
    /// profile, the last `keep` days. Titles only rotate (decided
    /// 2026-11-24): a few passes move one back a little, making room,
    /// never out and never the taste (focus resting is no judgement: out
    /// after three days hid shows you liked); titles you have history with
    /// (watched, started, saved, rated) don't count (`forgetting`).
    struct Passes: Codable, Sendable {
        /// Title id: the days it was looked at and not opened.
        var titles: [String: [String]] = [:]
        /// Catalogue row (recipe id): the days gone through, and explored.
        var passedRows: [String: [String]] = [:]
        var exploredRows: [String: [String]] = [:]

        static let keep = 30
        /// A title's passes count this long, at most `rotationCap` of them,
        /// each `rotationStep` back in its rows.
        static let titleWindow = 14
        static let rotationCap = 3
        static let rotationStep = 0.08
        /// A row's habit: the last two weeks.
        static let rowWindow = 14


        /// How far back a title moves: its recent passes, capped.
        func rotation(_ id: String) -> Double {
            let since = CueRows.dayKey(Date().addingTimeInterval(-Double(Self.titleWindow) * 86_400))
            let recent = (titles[id] ?? []).filter { $0 >= since }.count
            return Self.rotationStep * Double(min(recent, Self.rotationCap))
        }

        /// Without the titles you know.
        func forgetting(_ ids: Set<String>) -> Passes {
            var out = self
            out.titles = titles.filter { !ids.contains($0.key) }
            return out
        }

        func row(_ recipe: String, day: String) -> (passed: Int, explored: Int) {
            let since = CueRows.dayKey(Date().addingTimeInterval(-Double(Self.rowWindow) * 86_400))
            let explored = (exploredRows[recipe] ?? []).filter { $0 >= since }
            let passed = (passedRows[recipe] ?? []).filter { $0 >= since && !explored.contains($0) }
            return (passed.count, explored.count)
        }

        mutating func prune(today: String) {
            let since = CueRows.dayKey(Date().addingTimeInterval(-Double(Self.keep) * 86_400))
            func trim(_ map: inout [String: [String]]) {
                map = map.compactMapValues { days in
                    let kept = days.filter { $0 >= since }
                    return kept.isEmpty ? nil : kept
                }
            }
            trim(&titles)
            trim(&passedRows)
            trim(&exploredRows)
        }
    }

    /// Records `Passes` from Home's, Movies' and Series' focus.
    @MainActor final class Memory {
        static let shared = Memory()

        /// Focus resting this long on a title is looking at it.
        static let dwell: Double = 1.5
        /// Moving this far along a row is exploring it.
        static let explore = 2

        private var passes = Passes()
        private var profile: Int?
        private var dwellTask: Task<Void, Never>?
        private var saveTask: Task<Void, Never>?
        private var current: (row: String, furthest: Int)?

        private static var activeProfile: Int {
            UserDefaults.standard.object(forKey: ProfileStore.activeKey) as? Int ?? 1
        }

        private static func url(_ profile: Int) -> URL {
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("CueCache/cue-rows/passes-p\(profile).json")
        }

        /// This profile's passes (read again after a profile change).
        func snapshot() -> Passes {
            load()
            return passes
        }

        private func load() {
            let active = Self.activeProfile
            guard profile != active else { return }
            saveTask?.cancel()
            saveTask = nil
            profile = active
            current = nil
            passes = (try? Data(contentsOf: Self.url(active)))
                .flatMap { try? JSONDecoder().decode(Passes.self, from: $0) } ?? Passes()
        }

        func forgetProfile(_ id: Int) {
            guard profile == id else { return }
            saveTask?.cancel()
            saveTask = nil
            profile = nil
            current = nil
            passes = Passes()
        }

        /// The catalogue row behind a row id ("cue.home.r.horror"), if any.
        private static func recipe(_ row: String) -> String? {
            guard row.hasPrefix("cue."), let range = row.range(of: ".r.") else { return nil }
            return String(row[range.upperBound...])
        }

        func focused(row: String, item: MetaItem, index: Int) {
            guard row.hasPrefix("cue.") else { finishRow(); dwellTask?.cancel(); return }
            load()
            if current?.row != row {
                finishRow()
                current = (row, index)
            } else if let furthest = current?.furthest, index > furthest {
                current?.furthest = index
            }
            dwellTask?.cancel()
            let id = item.id
            dwellTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.dwell))
                guard !Task.isCancelled, let self else { return }
                self.mark(id)
            }
        }

        /// The billboard card focused on a title by you (Left/Right, coming
        /// in), not its own paging: a rest there is a pass as in a row.
        func billboardFocused(_ item: MetaItem) {
            load()
            finishRow()
            dwellTask?.cancel()
            let id = item.id
            dwellTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.dwell))
                guard !Task.isCancelled, let self else { return }
                self.mark(id)
            }
        }

        func opened(_ id: String) {
            load()
            dwellTask?.cancel()
            if passes.titles.removeValue(forKey: id) != nil { save() }
            if let row = current?.row, let recipe = Self.recipe(row) {
                note(&passes.exploredRows, recipe)
                current = nil
            }
        }

        private func mark(_ id: String) {
            note(&passes.titles, id)
        }

        private func finishRow() {
            guard let (row, furthest) = current else { return }
            current = nil
            guard let recipe = Self.recipe(row) else { return }
            if furthest >= Self.explore { note(&passes.exploredRows, recipe) }
            else { note(&passes.passedRows, recipe) }
        }

        private func note(_ map: inout [String: [String]], _ key: String) {
            let today = CueRows.dayKey(Date())
            guard map[key]?.last != today else { return }
            map[key, default: []].append(today)
            save()
        }

        private func save() {
            saveTask?.cancel()
            guard let profile else { return }
            saveTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.profile == profile else { return }
                self.passes.prune(today: CueRows.dayKey(Date()))
                let snapshot = self.passes
                let url = Self.url(profile)
                await Task.detached(priority: .utility) {
                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                             withIntermediateDirectories: true)
                    if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
                }.value
            }
        }
    }
}

// MARK: - Your ratings

/// Thumbs on a title: Not for Me, I Like This, Love This. On the device,
/// per profile, never sent to Nuvio. Cue's rows read them: liked and loved
/// count more in the taste and seed Because You Watched more often; Not for
/// Me is out of every row Cue makes and the billboard, its traits pulling
/// the taste down a little. Search, More Like This, collections and cast
/// pages still show it.
@MainActor final class TitleRatings: ObservableObject {
    static let shared = TitleRatings()

    enum Rating: String, Codable, Sendable, CaseIterable {
        /// `like` and `love` are no longer set (Details' Like went
        /// 2026-11-24: watching says it); older ones still count. `starter`:
        /// a new profile's picks, never shown as ratings (`seedStarter`).
        case notForMe, like, love, starter

        var name: String {
            switch self {
            case .notForMe: return "Not for Me"
            case .like: return "I Like This"
            case .love: return "Liked"
            case .starter: return "Picked at Setup"
            }
        }

        /// Its symbol, everywhere it's shown: a crossed heart, ✓, ♥ (thumbs,
        /// then ✕, were before); `filled` for the current one.
        func symbol(filled: Bool = false) -> String {
            switch self {
            case .notForMe: return filled ? "heart.slash.fill" : "heart.slash"
            case .like: return "checkmark"
            case .love, .starter: return filled ? "heart.fill" : "heart"
            }
        }
    }

    struct Entry: Codable, Sendable {
        let rating: Rating
        let at: Date
        let type: String
        let name: String
    }

    /// Bumped on every change (views redraw from it).
    @Published private(set) var version = 0
    private var entries: [String: Entry] = [:]
    private var profile: Int?

    private static var activeProfile: Int {
        UserDefaults.standard.object(forKey: ProfileStore.activeKey) as? Int ?? 1
    }

    /// Not a cache: Clear Cache leaves it (`KeptFiles`).
    private static func url(_ profile: Int) -> URL {
        KeptFiles.url("ratings-p\(profile).json")
    }

    private func load() {
        let active = Self.activeProfile
        guard profile != active else { return }
        profile = active
        entries = (try? Data(contentsOf: Self.url(active)))
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    func forgetProfile(_ id: Int) {
        guard profile == id else { return }
        profile = nil
        entries = [:]
        version &+= 1
    }

    func rating(_ id: String) -> Rating? {
        load()
        return entries[id]?.rating
    }

    /// What Your Ratings shows: everything but the setup's picks.
    func shown() -> [String: Entry] {
        snapshot().filter { $0.value.rating != .starter }
    }

    /// This profile's ratings (read again after a profile change).
    func snapshot() -> [String: Entry] {
        load()
        return entries
    }

    /// Sets it; the same rating again clears it.
    /// The cards' hold menus' Not for Me: checked while it holds, Select
    /// again clears it.
    static func notForMeEntry(_ item: MetaItem) -> MenuEntry {
        MenuEntry(title: "Not for Me", icon: Rating.notForMe.symbol(),
                  checked: shared.rating(item.id) == .notForMe) { shared.rate(item, .notForMe) }
    }

    func rate(_ item: MetaItem, _ rating: Rating) {
        load()
        if entries[item.id]?.rating == rating {
            entries[item.id] = nil
        } else {
            entries[item.id] = Entry(rating: rating, at: Date(), type: item.type, name: item.name)
        }
        store()
    }

    /// Why These Rows' Remove: these ratings gone.
    func clear(_ ids: [String]) {
        load()
        let before = entries.count
        for id in ids { entries[id] = nil }
        if entries.count != before { store() }
    }

    private func store() {
        version &+= 1
        guard let profile else { return }
        let url = Self.url(profile)
        let all = entries
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(all) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// For the rows' rebuild check: a change makes new rows on the next load.
    var signature: [String] {
        snapshot().map { "rated:\($0.key):\($0.value.rating.rawValue)" }.sorted()
    }
}
