import Foundation
import SwiftUI

// MARK: - Tonight (decision helper)

/// TONIGHT: Cozy session-based picker (Movies or Shows + Length) feeding a
/// swipeable deck where `↑` shortlists + steers proximate recommendations and
/// `↓` passes + pivots away. Zero launch cost.
@MainActor
final class TonightModel: ObservableObject {
    enum Kind: String, CaseIterable, Identifiable {
        case movie, show
        var id: String { rawValue }

        var title: String {
            switch self {
            case .movie: "Movies"
            case .show: "Shows"
            }
        }

        var subtitle: String {
            switch self {
            case .movie: "One story tonight"
            case .show: "Start a new series"
            }
        }

        var icon: String {
            switch self {
            case .movie: "film"
            case .show: "tv"
            }
        }
    }

    enum Length: String, CaseIterable, Identifiable {
        case any, short, standard, long
        var id: String { rawValue }

        static let presets: [Length] = [.short, .standard, .long]

        func pillTitle(for kind: Kind) -> String {
            switch (self, kind) {
            case (.any, _): "Any Length"
            case (.short, .movie): "Quick (<105m)"
            case (.standard, .movie): "Standard"
            case (.long, .movie): "Epic (145m+)"
            case (.short, .show): "Miniseries"
            case (.standard, .show): "A Few Seasons"
            case (.long, .show): "Long Binge"
            }
        }

        func cardTitle(for kind: Kind) -> String {
            switch (self, kind) {
            case (.any, _): "Any Length"
            case (.short, .movie): "Quick"
            case (.standard, .movie): "Standard"
            case (.long, .movie): "Epic"
            case (.short, .show): "Miniseries"
            case (.standard, .show): "Few Seasons"
            case (.long, .show): "Long Binge"
            }
        }

        func cardDetail(for kind: Kind) -> String {
            switch (self, kind) {
            case (.any, _): "All runtimes"
            case (.short, .movie): "Under 105 min"
            case (.standard, .movie): "95–150 min"
            case (.long, .movie): "145 min+"
            case (.short, .show): "Limited run"
            case (.standard, .show): "Easy to finish"
            case (.long, .show): "Multi-season"
            }
        }

        func icon(for kind: Kind) -> String {
            switch self {
            case .any: "infinity"
            case .short: kind == .show ? "rectangle.stack.fill" : "hare.fill"
            case .standard: "clock"
            case .long: kind == .show ? "square.stack.3d.up.fill" : "hourglass"
            }
        }

        fileprivate func apply(to query: inout [String: String], isMovie: Bool) {
            if isMovie {
                switch self {
                case .any: break
                case .short: query["with_runtime.lte"] = "105"
                case .standard: query["with_runtime.gte"] = "95"; query["with_runtime.lte"] = "150"
                case .long: query["with_runtime.gte"] = "145"
                }
            } else {
                switch self {
                case .any: break
                case .short: query["with_type"] = "2"
                case .standard: break
                case .long: query["sort_by"] = "vote_count.desc"
                }
            }
        }
    }

    struct Pick: Identifiable, Equatable {
        let item: MetaItem
        let reason: String
        var id: String { item.id }
    }

    enum Phase: Equatable { case idle, loading, results }

    @Published private(set) var phase: Phase = .idle
    @Published var kind: Kind = .movie
    @Published var length: Length = .any
    @Published private(set) var activeSessionKind: Kind?
    @Published private(set) var picks: [Pick] = []
    @Published private(set) var shortlist: [Pick] = []
    @Published private(set) var passedCount = 0
    @Published private(set) var startArt: [String: String] = [:]

    enum Swipe { case liked, passed, skipped }

    /// A card's vote: the session's only record. Tonight's taste is worked
    /// out from these each time (`taste()`), so a vote changed on a card
    /// gone back to is exact. Nothing leaves the session: Down is "not
    /// tonight", not "not for me" (Home's taste never sees these).
    private struct Vote {
        let pick: Pick
        var action: Swipe
    }

    /// A title that can come in, and where it came from.
    private struct Candidate {
        var item: MetaItem
        /// The wide band's: the order found (the lanes taken in turns) and
        /// what it is ("Popular comedy"). nil: only a like's recommendation.
        var wideOrder: Int?
        var wideReason: String?
        /// The liked titles whose TMDB recommendations it is.
        var recOf: [String] = []
        var enriched = false
    }

    /// Where a card comes from: close to tonight's likes, a step away
    /// (sharing something), or wide (what exists, whatever the votes).
    /// Taken in turns, so the votes never take the whole deck over
    /// (`compose`).
    private enum Band { case close, near, wide }

    /// Tonight's taste: each feature's pull from the likes and the passes,
    /// newest votes counting most.
    private struct Taste {
        var liked: [String: Double] = [:]
        var passed: [String: Double] = [:]
        /// The liked titles, newest first.
        var likes: [Pick] = []
    }

    /// Cards composed ahead of the peeking one.
    private static let tailLength = 10
    /// Each older vote counts this much of the one after it.
    private static let recency = 0.8
    /// A like's pull this strong (about two features shared with recent
    /// likes): close.
    private static let closeAt = 4.0
    /// A wide card left out when "not tonight" pulls this hard on it.
    private static let wideRefusedAt = 4.0
    /// The cap on sameness: at most this many of one kind (anime, a genre)
    /// in any ten cards, and never three in a row.
    private static let kindCap = 3

    private var generation = 0
    private var votes: [Vote] = [] {
        didSet { passedCount = votes.reduce(0) { $0 + ($1.action == .passed ? 1 : 0) } }
    }
    private var pool: [String: Candidate] = [:]
    private var traitsByID: [String: TMDBService.TitleTraits] = [:]
    private var traitsAsked: Set<String> = []
    private var recsAsked: Set<String> = []
    private var enriching: Set<String> = []
    private var nextWideOrder = 0
    /// The band each card was composed from: a refill (every press) goes
    /// on from the last kept card's, or every third card was a close one.
    private var bandByID: [String: Band] = [:]
    private struct PreparedDeck {
        var pool: [String: Candidate]
        var nextWideOrder: Int
        var bandByID: [String: Band]
        var picks: [Pick]
    }

    private var lanePage = 1
    private var isFetchingWide = false
    private var refillQueued = false
    private var watched: WatchedStore?
    private var preparedDecks: [Kind: PreparedDeck] = [:]
    private var prewarmTasks: [Kind: Task<PreparedDeck?, Never>] = [:]
    private var prewarmGeneration = 0
    private var loadingStartArt = false

    private struct StartArtSlot {
        let key: String
        let isMovie: Bool
        let isTall: Bool
        let candidates: [Int]
    }

    private static let startArtSlots: [StartArtSlot] = [
        // Movies (hero + 3 length tiers, disjoint iconic pools)
        StartArtSlot(key: "hero.movie", isMovie: true, isTall: true,
                     candidates: [157336, 335984, 155, 693134, 27205, 438631]),
        StartArtSlot(key: "length.movie.short", isMovie: true, isTall: false,
                     candidates: [120467, 244786, 862, 76, 500]),
        StartArtSlot(key: "length.movie.standard", isMovie: true, isTall: false,
                     candidates: [496243, 329865, 76341, 603, 530915]),
        StartArtSlot(key: "length.movie.long", isMovie: true, isTall: false,
                     candidates: [120, 872585, 238, 122]),
        // Shows (hero + 3 length tiers, disjoint iconic pools)
        StartArtSlot(key: "hero.show", isMovie: false, isTall: true,
                     candidates: [95396, 1396, 76331, 46648, 136315, 83867]),
        StartArtSlot(key: "length.show.short", isMovie: false, isTall: false,
                     candidates: [87108, 87739, 4613, 79788]),
        StartArtSlot(key: "length.show.standard", isMovie: false, isTall: false,
                     candidates: [70523, 62560, 54650, 96677]),
        StartArtSlot(key: "length.show.long", isMovie: false, isTall: false,
                     candidates: [1398, 60059, 1399, 1438, 1104]),
    ]

    /// Loads curated, textless artwork for Tonight's 8 start-screen cards
    /// using Home's tall-poster (`news.textless`) and square Top 10 (`cardScene`)
    /// pipelines, completely independent of what tonight's engine recommends.
    func loadStartArtIfNeeded() {
        guard startArt.count < Self.startArtSlots.count, !loadingStartArt else { return }
        loadingStartArt = true
        let missing = Self.startArtSlots.filter { startArt[$0.key] == nil }
        Task {
            let resolved = await withTaskGroup(of: (String, String?).self) { group in
                for slot in missing {
                    group.addTask {
                        for id in slot.candidates.shuffled() {
                            if slot.isTall {
                                if let textless = await TMDBService.news(tmdbID: id, isMovie: slot.isMovie)?.textless {
                                    return (slot.key, textless)
                                }
                            }
                            if let scene = await TMDBService.cardScene(tmdbID: id, isMovie: slot.isMovie) {
                                return (slot.key, scene)
                            }
                        }
                        return (slot.key, nil)
                    }
                }
                var map: [String: String] = [:]
                for await (key, url) in group {
                    if let url { map[key] = url }
                }
                return map
            }
            startArt.merge(resolved) { current, _ in current }
            loadingStartArt = false
        }
    }

    /// Lazily prepares Any Length decks for both Movies and Shows when Tonight
    /// appears so selecting either opens immediately.
    func prewarm(library: LibraryStore, watched: WatchedStore) {
        let gen = prewarmGeneration
        for targetKind in Kind.allCases {
            guard preparedDecks[targetKind] == nil, prewarmTasks[targetKind] == nil else { continue }
            prewarmTasks[targetKind] = Task { [weak self] in
                guard let self else { return nil }
                let deck = await self.buildDeck(kind: targetKind, length: .any, library: library, watched: watched)
                guard gen == self.prewarmGeneration else { return nil }
                self.prewarmTasks[targetKind] = nil
                guard !deck.picks.isEmpty else { return nil }
                self.preparedDecks[targetKind] = deck
                return deck
            }
        }
    }

    func startSession(kind: Kind, length: Length, library: LibraryStore, watched: WatchedStore) {
        self.kind = kind
        self.length = length
        activeSessionKind = kind

        if length == .any, let ready = preparedDecks.removeValue(forKey: kind) {
            generation += 1
            adopt(ready, watched: watched)
            return
        }

        Task {
            if length == .any, let task = prewarmTasks[kind] {
                generation += 1
                let mine = generation
                resetSession()
                self.watched = watched
                phase = .loading
                let ready = await task.value
                guard mine == generation else { return }
                if let ready {
                    preparedDecks.removeValue(forKey: kind)
                    adopt(ready, watched: watched)
                    return
                }
            }
            await generate(library: library, watched: watched)
        }
    }

    func cancelLoading() {
        generation += 1
        phase = picks.isEmpty ? .idle : .results
    }

    func endSession() {
        generation += 1
        activeSessionKind = nil
        picks = []
        resetSession()
        phase = .idle
    }

    func resetForProfileChange() {
        prewarmGeneration += 1
        prewarmTasks.values.forEach { $0.cancel() }
        prewarmTasks = [:]
        preparedDecks = [:]
        endSession()
    }

    func removeFromShortlist(_ pick: Pick) {
        shortlist.removeAll { $0.id == pick.id }
    }

    private func resetSession() {
        shortlist = []
        votes = []
        pool = [:]
        traitsByID = [:]
        traitsAsked = []
        recsAsked = []
        enriching = []
        nextWideOrder = 0
        bandByID = [:]
        lanePage = 1
        isFetchingWide = false
        refillQueued = false
    }

    // MARK: Votes

    /// A vote on the front card. Up (liked): on tonight's shortlist, its
    /// recommendations asked for. Down (passed): "not tonight", things like
    /// it pushed back. Right (skipped): no opinion, only not shown again.
    /// The cards ahead are composed again from the votes.
    func vote(_ pick: Pick, _ action: Swipe) {
        guard let index = picks.firstIndex(where: { $0.id == pick.id }) else { return }
        record(pick, action)
        picks.remove(at: index)
        refill()
    }

    /// Left: the last vote (or skip) taken back, its card the front one
    /// again. Nothing recomposed: the cards lined up stay, the next vote
    /// composes from the votes as they are then.
    func undo(_ pick: Pick) {
        guard let i = votes.lastIndex(where: { $0.pick.id == pick.id }) else { return }
        votes.remove(at: i)
        shortlist.removeAll { $0.id == pick.id }
        picks.removeAll { $0.id == pick.id }
        picks.insert(pick, at: 0)
    }

    private func record(_ pick: Pick, _ action: Swipe) {
        votes.append(Vote(pick: pick, action: action))
        if action == .liked {
            if !shortlist.contains(where: { $0.id == pick.id }) { shortlist.append(pick) }
            askRecommendations(for: pick)
        } else {
            shortlist.removeAll { $0.id == pick.id }
        }
        if action != .skipped { askTraits([pick.item]) }
    }

    // MARK: Taste

    private func decade(of item: MetaItem) -> Int? {
        if let y = traitsByID[item.id]?.year { return (y / 10) * 10 }
        return item.year.flatMap { Int($0.prefix(4)) }.map { ($0 / 10) * 10 }
    }

    /// What a title is, as features: genres, decade, keywords and a
    /// language other than English once its traits are known.
    private func features(_ item: MetaItem) -> [String] {
        var out = (item.genres ?? []).map { "g:" + $0.lowercased() }
        if let decade = decade(of: item) { out.append("d:\(decade)") }
        if let traits = traitsByID[item.id] {
            out += traits.keywords.map { "k:\($0)" }
            if let language = traits.language, language != "en" { out.append("l:" + language) }
        }
        return out
    }

    private static func weight(_ feature: String) -> Double {
        switch feature.first {
        case "g": 2
        case "k": 1.5
        case "l": 2
        default: 1
        }
    }

    private func taste() -> Taste {
        var taste = Taste()
        var weight = 1.0
        for vote in votes.reversed() where vote.action != .skipped {
            for feature in features(vote.pick.item) {
                let pull = weight * Self.weight(feature)
                if vote.action == .liked { taste.liked[feature, default: 0] += pull }
                else { taste.passed[feature, default: 0] += pull }
            }
            if vote.action == .liked { taste.likes.append(vote.pick) }
            weight *= Self.recency
        }
        return taste
    }

    /// Anime, else animation, else its first genre: what the cap counts.
    private func kindOf(_ item: MetaItem) -> String {
        let genres = (item.genres ?? []).map { $0.lowercased() }
        if genres.contains("animation") {
            return traitsByID[item.id]?.language == "ja" ? "anime" : "animation"
        }
        return genres.first ?? "other"
    }

    // MARK: Composing

    /// The cards after the peeking one composed again from the pool: the
    /// front and the peeking card never change under you.
    private func refill() {
        let fixed = Array(picks.prefix(2))
        let recent = votes.suffix(8).map(\.pick.item) + fixed.map(\.item)
        let taken = Set(votes.map(\.pick.id) + fixed.map(\.id))
        picks = fixed + compose(Self.tailLength, recent: recent, taken: taken,
                                after: fixed.last.map { pool[$0.id] } ?? nil)
        prepareAhead()
        fetchWideIfLow()
    }

    /// Again on the next turn: several answers (traits, recommendations)
    /// arriving together make one.
    private func queueRefill() {
        guard !refillQueued else { return }
        refillQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.refillQueued else { return }
            self.refillQueued = false
            guard self.phase == .results, !self.picks.isEmpty else { return }
            self.refill()
        }
    }

    /// `count` cards: the bands in turns (close, near, wide; all wide with
    /// no likes yet), each the best it has that keeps the cap on sameness;
    /// a band with none gives its turn to the next. Only if nothing keeps
    /// the cap does it give way.
    private func compose(_ count: Int, recent: [MetaItem], taken: Set<String>,
                         after previous: Candidate? = nil) -> [Pick] {
        compose(count, recent: recent, taken: taken, after: previous,
                in: pool, bandByID: &bandByID, kind: activeSessionKind ?? kind, watched: watched)
    }

    private func compose(_ count: Int, recent: [MetaItem], taken: Set<String>,
                         after previous: Candidate? = nil,
                         in pool: [String: Candidate],
                         bandByID: inout [String: Band],
                         kind targetKind: Kind,
                         watched: WatchedStore?) -> [Pick] {
        let taste = taste()
        let notForMe = Self.notForMe()
        var lists: [Band: [(Candidate, Double)]] = [.close: [], .near: [], .wide: []]
        let liked = Set(taste.likes.map(\.id))
        for candidate in pool.values {
            let item = candidate.item
            guard !taken.contains(item.id),
                  eligible(item, kind: targetKind, notForMe: notForMe, watched: watched) else { continue }
            var like = 0.0, pass = 0.0
            for feature in features(item) {
                like += taste.liked[feature] ?? 0
                pass += taste.passed[feature] ?? 0
            }
            let recommended = candidate.recOf.contains { liked.contains($0) }
            if recommended || like >= Self.closeAt, like + (recommended ? Self.closeAt : 0) > pass {
                lists[.close]!.append((candidate, like - pass + (recommended ? Self.closeAt : 0)))
            } else if like > 0, like > pass {
                lists[.near]!.append((candidate, like - pass))
            } else if let order = candidate.wideOrder, pass < Self.wideRefusedAt {
                lists[.wide]!.append((candidate, -Double(order)))
            }
        }
        for band in lists.keys { lists[band]!.sort { $0.1 > $1.1 } }

        let turns: [Band] = taste.likes.isEmpty ? [.wide] : [.close, .near, .wide]
        var kinds = recent.map(kindOf)
        // The like that brought the last card: two of one like's
        // recommendations never follow each other (four Spider-Man films in
        // a row).
        var lastSource = Set(previous?.recOf ?? []).intersection(liked)
        var used = Set<String>()
        var out: [Pick] = []
        func fits(_ candidate: Candidate) -> Bool {
            if !lastSource.isDisjoint(with: candidate.recOf) { return false }
            let kind = kindOf(candidate.item)
            let last = kinds.suffix(2)
            if last.count == 2, last.allSatisfy({ $0 == kind }) { return false }
            return kinds.suffix(9).filter { $0 == kind }.count < Self.kindCap
        }
        func take(_ band: Band, capped: Bool) -> Candidate? {
            guard let found = lists[band]!.first(where: { !used.contains($0.0.item.id) && (!capped || fits($0.0)) })
            else { return nil }
            return found.0
        }
        var turn = previous.flatMap { bandByID[$0.item.id] }.flatMap { turns.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        while out.count < count {
            let band = turns[turn % turns.count]
            turn += 1
            let order = [band] + [Band.close, .near, .wide].filter { $0 != band }
            var chosen: (Candidate, Band)?
            for capped in [true, false] {
                for b in order { if let c = take(b, capped: capped) { chosen = (c, b); break } }
                if chosen != nil { break }
            }
            guard let (candidate, from) = chosen else { break }
            used.insert(candidate.item.id)
            bandByID[candidate.item.id] = from
            kinds.append(kindOf(candidate.item))
            lastSource = Set(candidate.recOf).intersection(liked)
            out.append(Pick(item: candidate.item, reason: reason(candidate, band: from, taste: taste)))
        }
        return out
    }

    /// Why it's here: the like that brought it ("Because you liked …"),
    /// the like it's most like ("Similar to …"), else what it is.
    private func reason(_ candidate: Candidate, band: Band, taste: Taste) -> String {
        if band != .wide {
            if let like = taste.likes.first(where: { candidate.recOf.contains($0.id) }) {
                return "Because you liked \(like.item.name)"
            }
            let mine = Set(features(candidate.item))
            let closest = taste.likes.max { a, b in
                Set(features(a.item)).intersection(mine).map(Self.weight).reduce(0, +)
                    < Set(features(b.item)).intersection(mine).map(Self.weight).reduce(0, +)
            }
            if let closest { return "Similar to \(closest.item.name)" }
        }
        return candidate.wideReason ?? "Something different"
    }

    private static func notForMe() -> Set<String> {
        Set(TitleRatings.shared.snapshot().filter { $0.value.rating == .notForMe }.keys)
    }

    private func eligible(_ item: MetaItem, notForMe: Set<String>) -> Bool {
        eligible(item, kind: activeSessionKind ?? kind, notForMe: notForMe, watched: watched)
    }

    private func eligible(_ item: MetaItem, kind targetKind: Kind, notForMe: Set<String>, watched: WatchedStore?) -> Bool {
        guard item.background != nil, !notForMe.contains(item.id) else { return false }
        guard targetKind == .movie ? !item.isSeries : item.isSeries else { return false }
        return item.isSeries || !(watched?.isWatched(contentID: item.id) ?? false)
    }

    // MARK: Filling the pool

    private func addWide(_ items: [MetaItem], reason: String) {
        Self.addWide(items, reason: reason, into: &pool, nextWideOrder: &nextWideOrder)
    }

    private static func addWide(_ items: [MetaItem], reason: String,
                                into pool: inout [String: Candidate],
                                nextWideOrder: inout Int) {
        for item in items {
            if var existing = pool[item.id] {
                if existing.wideOrder == nil {
                    existing.wideOrder = nextWideOrder
                    existing.wideReason = reason
                    nextWideOrder += 1
                    pool[item.id] = existing
                }
                continue
            }
            pool[item.id] = Candidate(item: item, wideOrder: nextWideOrder, wideReason: reason)
            nextWideOrder += 1
        }
    }

    /// A like's TMDB recommendations, into the pool as its own.
    private func askRecommendations(for pick: Pick) {
        guard recsAsked.insert(pick.id).inserted else { return }
        let mine = generation
        Task {
            let recs = await TMDBService.recommendations(imdbID: pick.item.id, type: pick.item.type, limit: 12)
            guard mine == generation else { return }
            for item in recs {
                if pool[item.id] != nil {
                    pool[item.id]!.recOf.append(pick.id)
                } else {
                    pool[item.id] = Candidate(item: item, recOf: [pick.id])
                }
            }
            askTraits(recs)
            queueRefill()
        }
    }

    /// The wide lanes' next page when the unused wide titles run low.
    private func fetchWideIfLow() {
        let taken = Set(votes.map(\.pick.id) + picks.map(\.id))
        let left = pool.values.filter { $0.wideOrder != nil && !taken.contains($0.item.id) }.count
        guard left < 15, !isFetchingWide else { return }
        isFetchingWide = true
        lanePage += 1
        let mine = generation
        let page = lanePage
        Task {
            let lanes = await fetchLanes(page: page)
            guard mine == generation else { return }
            isFetchingWide = false
            addLanes(lanes)
            queueRefill()
        }
    }

    private func fetchLanes(page: Int) async -> [(reason: String, items: [MetaItem])] {
        await fetchLanes(for: activeSessionKind ?? kind, length: length, page: page)
    }

    private func fetchLanes(for targetKind: Kind, length selectedLength: Length, page: Int) async -> [(reason: String, items: [MetaItem])] {
        let isMovie = targetKind == .movie
        return await withTaskGroup(of: (Int, String, [MetaItem]).self) { group in
            for (index, lane) in Self.lanes(isMovie: isMovie).enumerated() {
                group.addTask {
                    var query = lane.filter
                    selectedLength.apply(to: &query, isMovie: isMovie)
                    var items = await TMDBService.browse(filter: query, isMovie: isMovie, page: page).items
                    if items.count < 4 {
                        items += await TMDBService.browse(filter: lane.filter, isMovie: isMovie, page: page).items
                    }
                    return (index, lane.reason, items.shuffled())
                }
            }
            var found: [(Int, String, [MetaItem])] = []
            for await entry in group { found.append(entry) }
            return found.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
        }
    }

    /// The lanes taken in turns, so the wide band's order mixes them.
    private func addLanes(_ lanes: [(reason: String, items: [MetaItem])]) {
        Self.addLanes(lanes, into: &pool, nextWideOrder: &nextWideOrder)
    }

    private static func addLanes(_ lanes: [(reason: String, items: [MetaItem])],
                                 into pool: inout [String: Candidate],
                                 nextWideOrder: inout Int) {
        let longest = lanes.map(\.items.count).max() ?? 0
        for i in 0..<longest {
            for lane in lanes where i < lane.items.count {
                addWide([lane.items[i]], reason: lane.reason, into: &pool, nextWideOrder: &nextWideOrder)
            }
        }
    }

    /// Traits (keywords, language) for titles voted on and the cards
    /// coming: the taste and the cap read them.
    private func askTraits(_ items: [MetaItem]) {
        let wanted = items.filter { traitsByID[$0.id] == nil && traitsAsked.insert($0.id).inserted }
        guard !wanted.isEmpty else { return }
        let mine = generation
        Task {
            var found: [String: TMDBService.TitleTraits] = [:]
            await withTaskGroup(of: (String, TMDBService.TitleTraits?).self) { group in
                for item in wanted {
                    group.addTask {
                        guard let (tmdbID, isMovie) = await TMDBService.resolveTMDBID(from: item.id, type: item.type)
                        else { return (item.id, nil) }
                        return (item.id, await TMDBService.traits(tmdbID: tmdbID, isMovie: isMovie))
                    }
                }
                for await (id, traits) in group { if let traits { found[id] = traits } }
            }
            guard mine == generation, !found.isEmpty else { return }
            traitsByID.merge(found) { $1 }
            queueRefill()
        }
    }

    /// The next cards whole (pictures, logo, records) before they're seen,
    /// and their traits asked for.
    private func prepareAhead() {
        let ahead = Array(picks.prefix(6))
        askTraits(ahead.map(\.item))
        let raw = ahead.filter { pool[$0.id]?.enriched == false && !enriching.contains($0.id) }
        guard !raw.isEmpty else { return }
        raw.forEach { enriching.insert($0.id) }
        let mine = generation
        Task {
            let done = await enrich(raw)
            guard mine == generation else { return }
            for pick in done {
                enriching.remove(pick.id)
                pool[pick.id]?.item = pick.item
                pool[pick.id]?.enriched = true
                if let i = picks.firstIndex(where: { $0.id == pick.id }) {
                    picks[i] = Pick(item: pick.item, reason: picks[i].reason)
                }
            }
            prefetchAround(picks.first?.id)
        }
    }

    /// The wide band's lanes: what exists, whatever tonight's votes.
    private static func lanes(isMovie: Bool) -> [(reason: String, filter: [String: String])] {
        [
            ("Popular comedy", [
                "with_genres": "35", "vote_average.gte": "6.8", "vote_count.gte": "250",
                "include_adult": "false", "sort_by": "popularity.desc"
            ]),
            (isMovie ? "Acclaimed thrillers & mysteries" : "Acclaimed mysteries & crime", [
                "with_genres": isMovie ? "53|9648" : "9648|80", "vote_average.gte": "7.0",
                "vote_count.gte": "250", "include_adult": "false", "sort_by": "vote_count.desc"
            ]),
            (isMovie ? "Popular action & sci-fi" : "Popular sci-fi & fantasy", [
                "with_genres": isMovie ? "28|878|14" : "10759|10765", "vote_average.gte": "7.0",
                "vote_count.gte": "250", "include_adult": "false", "sort_by": "popularity.desc"
            ]),
            ("Acclaimed drama", [
                "with_genres": "18", "vote_average.gte": "7.5", "vote_count.gte": "500",
                "include_adult": "false", "sort_by": "vote_average.desc"
            ]),
            (isMovie ? "Popular crime, horror & animation" : "Popular crime & animation", [
                "with_genres": isMovie ? "80|27|16" : "80|16", "vote_average.gte": "7.0",
                "vote_count.gte": "250", "include_adult": "false", "sort_by": "popularity.desc"
            ]),
        ]
    }

    func prefetchAround(_ pickID: String?) {
        guard !picks.isEmpty else { return }
        let idx = pickID.flatMap { id in picks.firstIndex(where: { $0.id == id }) } ?? 0
        let lower = max(0, idx - 1)
        let upper = min(picks.count - 1, idx + 2)
        let targets = Array(picks[lower...upper])
        Task {
            await FixedFocusImages.prefetch(targets.flatMap { p -> [(String?, CGFloat)] in
                [(TMDBService.originalSize(p.item.background) ?? p.item.poster, PictureSize.screen),
                 (p.item.logo, PictureSize.logo)]
            }, within: .milliseconds(600))
            await warmBands(for: targets)
        }
    }

    /// What the opening into Details reads at the press, for the cards
    /// near the front: Details' background (its bands of the card's picture,
    /// the one Details keeps) and the picture's faces (its framing). Late,
    /// the page stayed on the app's background and the bands came after.
    private func warmBands(for picks: [Pick]) async {
        for pick in picks {
            guard let url = DetailPreparer.homePicture(pick.item) else { continue }
            await StagePictureView.prepareFaces(url)
            if TitleBands.shared.cached(url) == nil { _ = await TitleBands.shared.image(for: url) }
        }
    }

    /// A session: Saved for Later's first (two at random), then the lanes
    /// in turns; the first cards whole before the deck shows.
    func generate(library: LibraryStore, watched: WatchedStore) async {
        generation += 1
        let mine = generation
        resetSession()
        self.watched = watched
        phase = .loading

        let deck = await buildDeck(kind: activeSessionKind ?? kind, length: length, library: library, watched: watched)
        guard mine == generation else { return }
        adopt(deck, watched: watched)
    }

    private func buildDeck(kind targetKind: Kind, length selectedLength: Length,
                           library: LibraryStore, watched: WatchedStore) async -> PreparedDeck {
        var localPool: [String: Candidate] = [:]
        var localWideOrder = 0
        var localBandByID: [String: Band] = [:]
        let notForMe = Self.notForMe()
        let saved = library.sorted.map(\.metaItem).filter {
            eligible($0, kind: targetKind, notForMe: notForMe, watched: watched)
        }.shuffled().prefix(2)
        Self.addWide(Array(saved), reason: "From your Saved list", into: &localPool, nextWideOrder: &localWideOrder)

        let lanes = await fetchLanes(for: targetKind, length: selectedLength, page: 1)
        Self.addLanes(lanes, into: &localPool, nextWideOrder: &localWideOrder)

        var first = compose(Self.tailLength + 2, recent: [], taken: [],
                            in: localPool, bandByID: &localBandByID, kind: targetKind, watched: watched)
        let whole = await enrich(Array(first.prefix(3)))
        for pick in whole {
            localPool[pick.id]?.item = pick.item
            localPool[pick.id]?.enriched = true
            if let i = first.firstIndex(where: { $0.id == pick.id }) { first[i] = pick }
        }
        let targets: [(String?, CGFloat)] = first.prefix(3).flatMap { pick -> [(String?, CGFloat)] in
            [(TMDBService.originalSize(pick.item.background) ?? pick.item.poster, PictureSize.screen),
             (pick.item.logo, PictureSize.logo)]
        }
        await FixedFocusImages.prefetch(targets, within: .milliseconds(700))
        return PreparedDeck(pool: localPool, nextWideOrder: localWideOrder, bandByID: localBandByID, picks: first)
    }

    private func adopt(_ deck: PreparedDeck, watched: WatchedStore) {
        resetSession()
        self.watched = watched
        pool = deck.pool
        nextWideOrder = deck.nextWideOrder
        bandByID = deck.bandByID
        picks = deck.picks
        phase = .results
        prepareAhead()
        prefetchAround(deck.picks.first?.id)

        let trailerTargets = deck.picks.prefix(3).map { ($0.item, Int?.none, Date?.none) }
        Task.detached(priority: .utility) {
            await TrailerResolver.warm(trailerTargets)
        }
    }

    private func enrich(_ picks: [Pick]) async -> [Pick] {
        let art = await withTaskGroup(of: (String, String?, String?).self) { group in
            for pick in picks {
                let item = pick.item
                group.addTask {
                    async let bg = TitlePictures.shared.picture(for: item)
                    async let logo = TMDBService.cueLogo(imdbID: item.id, type: item.type)
                    async let records = TitleRecords.shared.refresh(item, [.show, .facts, .ratings])
                    _ = await records
                    return (item.id, await bg, await logo)
                }
            }
            var map: [String: (bg: String?, logo: String?)] = [:]
            for await (id, bg, logo) in group { map[id] = (bg, logo) }
            return map
        }
        return picks.map { pick in
            let item = pick.item
            let found = art[pick.id]
            let bg = found?.bg ?? item.background
            let logo = found?.logo ?? item.logo ?? BillboardPicks.metaHubLogo(item.id)
            let updated = MetaItem(
                id: item.id, type: item.type, name: item.name, poster: item.poster,
                background: bg, logo: logo, description: item.description,
                releaseInfo: item.releaseInfo, imdbRating: item.imdbRating,
                runtime: item.runtime, genres: item.genres, cast: item.cast, videos: item.videos)
            return Pick(item: updated, reason: pick.reason)
        }
    }
}
