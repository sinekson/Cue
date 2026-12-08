import Foundation
import UIKit
import Vision

extension TMDBService {
    // MARK: Browse pages (genre, tag, studio, network, person)

    /// One page of a browse list (twenty titles): the total TMDB knows of,
    /// and whether more follow.
    struct BrowsePage: Sendable {
        let items: [MetaItem]
        let total: Int
        let hasMore: Bool
    }

    private static let browsePageSize = 20

    /// A page of titles by a discover filter (`with_genres`, `with_keywords`,
    /// `with_companies`, `with_networks`), movies or shows, the best known
    /// first: by votes — lasting fame (TMDB's popularity is mostly this
    /// week's; it can't sort by a blend), as `studioBestKnown`.
    /// `keep`: a test on TMDB's id before the titles are made (Discover's
    /// anime genre, by AniList: no request per title it drops).
    static func browse(filter: [String: String], isMovie: Bool, page: Int,
                       language: String = preferredLanguage,
                       keep: (@Sendable (TMDBRawItem) async -> Bool)? = nil) async -> BrowsePage {
        var query = filter
        query["sort_by"] = filter["sort_by"] ?? "vote_count.desc"
        query["page"] = String(page)
        let result = await discoverPage(path: isMovie ? "/discover/movie" : "/discover/tv", with: query,
                                        isMovie: isMovie, language: language)
        var shown = result.items.filter { $0.poster != nil }
        if let keep {
            let kept = await withTaskGroup(of: (Int, Bool).self) { group in
                for (index, item) in shown.enumerated() {
                    group.addTask { (index, await keep(item)) }
                }
                var out = Set<Int>()
                for await (index, ok) in group where ok { out.insert(index) }
                return out
            }
            shown = shown.enumerated().filter { kept.contains($0.offset) }.map(\.element)
        }
        return BrowsePage(items: await mapToMetaItems(shown), total: result.total,
                          hasMore: page < min(result.pages, 500))
    }

    private static func discoverPage(path: String, with extra: [String: String], isMovie: Bool,
                                     language: String) async -> (items: [TMDBRawItem], total: Int, pages: Int) {
        var query = ["language": language, "page": "1", "sort_by": "popularity.desc"]
        extra.forEach { query[$0.key] = $0.value }
        struct DiscoverResponse: Decodable {
            let results: [Result]?
            let total_results: Int?
            let total_pages: Int?
        }
        struct Result: Decodable {
            let id: Int; let title: String?; let name: String?
            let poster_path: String?; let backdrop_path: String?
            let overview: String?; let release_date: String?; let first_air_date: String?
            let vote_average: Double?; let vote_count: Int?
            let genre_ids: [Int]?
        }
        guard let body: DiscoverResponse = try? await get(path, query: query) else { return ([], 0, 0) }
        let items: [TMDBRawItem] = (body.results ?? []).compactMap { r in
            guard let title = r.title ?? r.name, !title.isEmpty else { return nil }
            return TMDBRawItem(
                tmdbID: r.id, isMovie: isMovie, name: title,
                poster: imageURL(r.poster_path, size: "w500") ?? imageURL(r.backdrop_path, size: "w780"),
                background: imageURL(r.backdrop_path, size: "original"),
                description: r.overview,
                releaseInfo: (r.release_date ?? r.first_air_date).map { String($0.prefix(4)) },
                rating: r.vote_average,
                genres: genreNames(r.genre_ids, isMovie: isMovie),
                genreIDs: r.genre_ids ?? [],
                votes: r.vote_count ?? 0
            )
        }
        return (items, body.total_results ?? items.count, body.total_pages ?? 1)
    }

    /// A studio's best-known titles, films and shows together, by their
    /// votes (lasting fame) — Search's Top Results after the studio.
    static func studioBestKnown(id: Int, limit: Int) async -> [MetaItem] {
        let filter = ["with_companies": String(id), "sort_by": "vote_count.desc"]
        async let movies = discoverPage(path: "/discover/movie", with: filter, isMovie: true,
                                        language: preferredLanguage)
        async let shows = discoverPage(path: "/discover/tv", with: filter, isMovie: false,
                                       language: preferredLanguage)
        let all = await (movies.items + shows.items).filter { $0.poster != nil }.sorted { $0.votes > $1.votes }
        // (A few more than asked for: some have no IMDb id.)
        return Array(await mapToMetaItems(Array(all.prefix(limit * 2))).filter { $0.id.hasPrefix("tt") }.prefix(limit))
    }

    /// A person's titles — their cast credits and what they directed, movies
    /// and shows — kept whole: a page of them is cut from it (`credits`).
    struct PersonCredits: Sendable {
        fileprivate struct Entry: Sendable {
            let raw: TMDBRawItem
            let popularity: Double
            let votes: Int
            let date: String
            var genres: [Int] = []
            var language: String = ""
            var average: Double = 0
        }
        fileprivate let entries: [Entry]

        static let empty = PersonCredits(entries: [])

    }

    static func personCredits(id: Int, language: String = preferredLanguage) async -> PersonCredits {
        struct Response: Decodable { let cast: [Credit]?; let crew: [Credit]? }
        struct Credit: Decodable {
            let id: Int; let title: String?; let name: String?; let media_type: String?
            let poster_path: String?; let backdrop_path: String?
            let overview: String?; let release_date: String?; let first_air_date: String?
            let vote_average: Double?; let vote_count: Int?; let popularity: Double?
            let genre_ids: [Int]?; let job: String?; let original_language: String?
        }
        guard let body: Response = try? await get("/person/\(id)/combined_credits",
                                                   query: ["language": language]) else { return .empty }
        // Talk shows and news: the person appearing as themselves, not work.
        let notWork: Set<Int> = [10767, 10763]
        let credits = (body.cast ?? []) + (body.crew ?? []).filter { $0.job == "Director" }
        var seen = Set<String>()
        let entries: [PersonCredits.Entry] = credits.compactMap { c in
            let isTV = c.media_type?.lowercased() == "tv"
            // Movie and TV ids are separate TMDB namespaces: dedupe per
            // namespace or a film and a show sharing a number lose one.
            guard let title = c.title ?? c.name, !title.isEmpty,
                  c.poster_path != nil,
                  notWork.isDisjoint(with: c.genre_ids ?? []),
                  seen.insert((isTV ? "t" : "m") + String(c.id)).inserted else { return nil }
            let date = c.release_date ?? c.first_air_date ?? ""
            return PersonCredits.Entry(
                raw: TMDBRawItem(
                    tmdbID: c.id, isMovie: !isTV, name: title,
                    poster: imageURL(c.poster_path, size: "w500"),
                    background: imageURL(c.backdrop_path, size: "original"),
                    description: c.overview,
                    releaseInfo: date.isEmpty ? nil : String(date.prefix(4)),
                    rating: c.vote_average),
                popularity: c.popularity ?? 0, votes: c.vote_count ?? 0, date: date,
                genres: c.genre_ids ?? [], language: c.original_language ?? "", average: c.vote_average ?? 0)
        }
        return PersonCredits(entries: entries)
    }

    /// A person's best-known titles, films and shows together — what they
    /// played (voice roles too) or directed, by votes and popularity (log
    /// scale) — Search's Top Results after the person.
    static func bestKnown(_ credits: PersonCredits, limit: Int) async -> [MetaItem] {
        let ranked = credits.entries.sorted { fame($0) > fame($1) }
        return Array(await mapToMetaItems(ranked.prefix(limit * 2).map(\.raw))
            .filter { $0.id.hasPrefix("tt") }.prefix(limit))
    }

    /// A credit's fame: its votes (lasting) and popularity (now).
    private static func fame(_ entry: PersonCredits.Entry) -> Double {
        log1p(Double(entry.votes)) + log1p(entry.popularity)
    }

    /// A page of a person's movies or shows, read through a discover
    /// query as TMDB would (Discover's words on a person's page): genres
    /// (all asked), language, dates, votes, the order. Keywords aren't in
    /// credits: asked only when a word needs them (a show's Fantasy,
    /// Sci-Fi, Romance…: `Genres.query`), each title's traits (kept a
    /// month), and only for the titles the rest let through. The best
    /// known: `fame`.
    static func credits(_ credits: PersonCredits, filter: [String: String], isMovie: Bool,
                        page: Int) async -> BrowsePage {
        func ids(_ key: String) -> Set<Int> {
            Set((filter[key] ?? "").split(whereSeparator: { $0 == "," || $0 == "|" }).compactMap { Int($0) })
        }
        let with = ids("with_genres"), without = ids("without_genres")
        let languages = filter["with_original_language"].map { Set($0.split(separator: "|").map(String.init)) }
        let dateKeys = isMovie ? ["primary_release_date"] : ["first_air_date", "air_date"]
        let from = dateKeys.compactMap { filter["\($0).gte"] }.first
        let to = dateKeys.compactMap { filter["\($0).lte"] }.first
        let minAverage = filter["vote_average.gte"].flatMap(Double.init)
        let minVotes = filter["vote_count.gte"].flatMap(Int.init)
        let maxVotes = filter["vote_count.lte"].flatMap(Int.init)
        var kept = credits.entries.filter { entry in
            guard entry.raw.isMovie == isMovie else { return false }
            let genres = Set(entry.genres)
            if !with.isSubset(of: genres) || !without.isDisjoint(with: genres) { return false }
            if let languages, !languages.contains(entry.language) { return false }
            if let from, entry.date.isEmpty || entry.date < from { return false }
            if let to, entry.date.isEmpty || entry.date > to { return false }
            if let minAverage, entry.average < minAverage { return false }
            if let minVotes, entry.votes < minVotes { return false }
            if let maxVotes, entry.votes > maxVotes { return false }
            return true
        }
        // "a|b,c": every group asked, any keyword of a group (TMDB's).
        let groups = (filter["with_keywords"] ?? "").split(separator: ",").map {
            Set($0.split(separator: "|").compactMap { Int($0) })
        }.filter { !$0.isEmpty }
        if !groups.isEmpty {
            let known = await withTaskGroup(of: (Int, [Int]?).self) { group in
                for entry in kept {
                    let id = entry.raw.tmdbID
                    group.addTask { (id, await traits(tmdbID: id, isMovie: isMovie, bulk: true)?.keywords) }
                }
                var all: [Int: Set<Int>] = [:]
                for await (id, keywords) in group { if let keywords { all[id] = Set(keywords) } }
                return all
            }
            kept = kept.filter { entry in
                guard let keywords = known[entry.raw.tmdbID] else { return false }
                return groups.allSatisfy { !$0.isDisjoint(with: keywords) }
            }
        }
        let order = filter["sort_by"] ?? "vote_count.desc"
        let list: [PersonCredits.Entry] = kept.sorted { a, b in
            if order.hasPrefix("popularity") { return a.popularity > b.popularity }
            if order.hasPrefix("vote_average") { return a.average > b.average }
            if order.contains("date") { return a.date > b.date }
            return fame(a) > fame(b)
        }
        let total = list.count
        let start = (page - 1) * browsePageSize
        guard start < list.count else { return BrowsePage(items: [], total: total, hasMore: false) }
        let end = min(start + browsePageSize, list.count)
        return BrowsePage(items: await mapToMetaItems(list[start ..< end].map(\.raw)),
                          total: total, hasMore: end < list.count)
    }
}

// MARK: - A browse page's subject (Discover round a person, studio, network)

extension TMDBService {
    /// One of a subject's titles, as its starting points read them.
    struct WorkTitle: Sendable {
        let tmdbID: Int
        let isMovie: Bool
        let genres: [Int]
        let language: String
        let year: Int?
        let votes: Int
        let average: Double
    }

    /// A person's titles, the best known first (`fame`).
    static func work(of credits: PersonCredits) -> [WorkTitle] {
        credits.entries.sorted { fame($0) > fame($1) }.map { entry in
            WorkTitle(tmdbID: entry.raw.tmdbID, isMovie: entry.raw.isMovie, genres: entry.genres,
                      language: entry.language, year: Int(entry.date.prefix(4)), votes: entry.votes,
                      average: entry.average)
        }
    }

    struct RelatedEntry: Sendable { let id: Int; let name: String }
    static var brandWorkCache: [String: [WorkTitle]] = [:]
    static var relatedEntityCache: [String: [RelatedEntry]] = [:]
    private static let browseMetaCacheLimit = 64

    private static func cachedBrandWork(_ key: String) -> [WorkTitle]? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return brandWorkCache[key]
    }
    private static func storeBrandWork(_ value: [WorkTitle], for key: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        _ = cachePurgeObserver
        capped(&brandWorkCache, limit: browseMetaCacheLimit)
        brandWorkCache[key] = value
    }
    private static func cachedRelatedEntities(_ key: String) -> [RelatedEntry]? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return relatedEntityCache[key]
    }
    private static func storeRelatedEntities(_ value: [RelatedEntry], for key: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        _ = cachePurgeObserver
        capped(&relatedEntityCache, limit: browseMetaCacheLimit)
        relatedEntityCache[key] = value
    }

    /// A studio's or network's best-known titles (two pages a side, a
    /// network's shows only), by votes.
    static func work(brand id: Int, isNetwork: Bool) async -> [WorkTitle] {
        let cacheKey = "\(isNetwork ? "n" : "c"):\(id)"
        if let cached = cachedBrandWork(cacheKey) { return cached }

        struct Response: Decodable { let results: [Result]? }
        struct Result: Decodable {
            let id: Int; let genre_ids: [Int]?; let original_language: String?
            let release_date: String?; let first_air_date: String?
            let vote_count: Int?; let vote_average: Double?
        }
        let sides = isNetwork ? [false] : [true, false]
        let pages = await withTaskGroup(of: [WorkTitle].self) { group in
            for isMovie in sides {
                for page in 1...2 {
                    group.addTask {
                        let query = [isNetwork ? "with_networks" : "with_companies": String(id),
                                     "sort_by": "vote_count.desc", "page": String(page)]
                        guard let body: Response = try? await get(isMovie ? "/discover/movie" : "/discover/tv",
                                                                  query: query) else { return [] }
                        return (body.results ?? []).map { r in
                            WorkTitle(tmdbID: r.id, isMovie: isMovie, genres: r.genre_ids ?? [],
                                      language: r.original_language ?? "",
                                      year: (r.release_date ?? r.first_air_date).flatMap { Int($0.prefix(4)) },
                                      votes: r.vote_count ?? 0, average: r.vote_average ?? 0)
                        }
                    }
                }
            }
            var all: [WorkTitle] = []
            for await titles in group { all += titles }
            return all
        }
        let sorted = pages.sorted { $0.votes > $1.votes }
        if !sorted.isEmpty { storeBrandWork(sorted, for: cacheKey) }
        return sorted
    }

    /// Who a person works with most: the top cast and directors (a
    /// show's creators) of their ten best-known titles, twice at least,
    /// the most often first. Names from the titles' records.
    static func collaborators(of person: Int, in titles: [WorkTitle], limit: Int = 5) async -> [(id: Int, name: String)] {
        let cacheKey = "p:\(person):\(limit)"
        if let cached = cachedRelatedEntities(cacheKey) { return cached.map { ($0.id, $0.name) } }

        let traits = await boundedConcurrentMap(Array(titles.prefix(10)), limit: 6) { title in
            await TMDBService.traits(tmdbID: title.tmdbID, isMovie: title.isMovie, bulk: true)
        }
        var counts: [Int: Int] = [:]
        var names: [Int: String] = [:]
        for case let found? in traits {
            for id in Set((found.cast ?? []) + (found.crew ?? [])) where id != person {
                counts[id, default: 0] += 1
                if let name = found.labels["p:\(id)"] { names[id] = name }
            }
        }
        let result = counts.filter { $0.value >= 2 && names[$0.key] != nil }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map { RelatedEntry(id: $0.key, name: names[$0.key]!) }
        if !result.isEmpty { storeRelatedEntities(result, for: cacheKey) }
        return result.map { ($0.id, $0.name) }
    }

    /// Studios (or networks) like this one: whose titles TMDB recommends
    /// beside its five best known, three times at least, the most often
    /// first.
    static func kindred(brand id: Int, isNetwork: Bool, in titles: [WorkTitle],
                        limit: Int = 5) async -> [(id: Int, name: String)] {
        let cacheKey = "k:\(isNetwork ? "n" : "c"):\(id):\(limit)"
        if let cached = cachedRelatedEntities(cacheKey) { return cached.map { ($0.id, $0.name) } }

        struct Response: Decodable { let results: [Result]? }
        struct Result: Decodable { let id: Int }
        let lists = await boundedConcurrentMap(Array(titles.prefix(5)), limit: 5) { title -> [WorkTitle] in
            let path = title.isMovie ? "/movie/\(title.tmdbID)/recommendations" : "/tv/\(title.tmdbID)/recommendations"
            guard let body: Response = try? await get(path) else { return [] }
            return (body.results ?? []).prefix(6).map {
                WorkTitle(tmdbID: $0.id, isMovie: title.isMovie, genres: [], language: "", year: nil, votes: 0, average: 0)
            }
        }
        var seen = Set<String>()
        let recommended = Array(
            lists.flatMap { $0 }
                .filter { seen.insert("\($0.isMovie)\($0.tmdbID)").inserted }
                .prefix(24)
        )
        let traits = await boundedConcurrentMap(recommended, limit: 8) { title in
            await TMDBService.traits(tmdbID: title.tmdbID, isMovie: title.isMovie, bulk: true)
        }
        let prefix = isNetwork ? "n" : "c"
        var counts: [Int: Int] = [:]
        var names: [Int: String] = [:]
        for case let found? in traits {
            for other in Set(isNetwork ? found.networks : found.companies) where other != id {
                counts[other, default: 0] += 1
                if let name = found.labels["\(prefix):\(other)"] { names[other] = name }
            }
        }
        let result = counts.filter { $0.value >= 3 && names[$0.key] != nil }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map { RelatedEntry(id: $0.key, name: names[$0.key]!) }
        if !result.isEmpty { storeRelatedEntities(result, for: cacheKey) }
        return result.map { ($0.id, $0.name) }
    }
}
