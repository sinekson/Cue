import Foundation
import UIKit
import Vision

// MARK: - Cue's own rows (see `CueRows`)

extension TMDBService {
    /// A title's traits beyond a list's: its IMDb id (the add-ons, Nuvio and
    /// the ratings key on it), its logo, and what a taste reads (genres,
    /// keywords, studios and networks, language, countries, year). One
    /// request (`append_to_response`), kept a month.
    struct TitleTraits: Codable, Sendable {
        let imdbID: String?
        let name: String?
        let year: Int?
        let logo: String?
        var genres: [Int]
        let keywords: [Int]
        let companies: [Int]
        let networks: [Int]
        let language: String?
        let countries: [String]
        let votes: Int
        let rating: Double
        let popularity: Double
        let runtime: Int?
        /// The keywords', studios' and networks' names by feature
        /// ("k:4379": "time travel"), for the Why page.
        let labels: [String: String]
        /// For a title that comes from no list (one you watched): its own
        /// pictures and text. (Absent in what was kept before them.)
        var poster: String? = nil
        var backdrop: String? = nil
        var overview: String? = nil
        /// Its top cast and its directors (a show: its creators), TMDB's
        /// person ids, their names in `labels` ("p:17419"). nil: kept
        /// before people were read (asked again).
        var cast: [Int]? = nil
        var crew: [Int]? = nil
    }

    private static let traitsCache = DiskCache<TitleTraits>(name: "tmdb-traits")
    private static let traitsTTL: TimeInterval = 30 * 24 * 60 * 60

    /// The language's two letters (logos are tagged by those alone).
    private static var languageCode: String { String(preferredLanguage.prefix(2)) }

    /// `pictures`: asked again where what's kept has none (`cueTitle`).
    /// `bulk`: one of many (a list's titles): the network asked through
    /// `bulkGate`, so a rows build can't put hundreds in flight at once.
    static func traits(tmdbID: Int, isMovie: Bool, pictures: Bool = false, bulk: Bool = false) async -> TitleTraits? {
        let language = languageCode
        let key = "\(isMovie ? "m" : "t"):\(tmdbID):\(language)"
        if var hit = await traitsCache.value(for: key, ttl: traitsTTL), !pictures || hit.backdrop != nil,
           hit.cast != nil {
            if !isMovie { hit.genres = showGenres(hit.genres, keywords: hit.keywords) }
            return hit
        }
        struct Body: Decodable {
            struct Named: Decodable { let id: Int; let name: String? }
            struct Keywords: Decodable { let keywords: [Named]?; let results: [Named]? }
            struct External: Decodable { let imdb_id: String? }
            struct Logo: Decodable { let file_path: String; let iso_639_1: String?; let vote_average: Double? }
            struct Images: Decodable { let logos: [Logo]? }
            struct Country: Decodable { let iso_3166_1: String }
            struct Person: Decodable { let id: Int; let name: String?; let job: String? }
            struct Credits: Decodable { let cast: [Person]?; let crew: [Person]? }
            let imdb_id: String?
            let credits: Credits?
            let created_by: [Person]?
            let title: String?
            let name: String?
            let release_date: String?
            let first_air_date: String?
            let external_ids: External?
            let genres: [Named]?
            let keywords: Keywords?
            let production_companies: [Named]?
            let networks: [Named]?
            let original_language: String?
            let origin_country: [String]?
            let production_countries: [Country]?
            let vote_count: Int?
            let vote_average: Double?
            let popularity: Double?
            let runtime: Int?
            let episode_run_time: [Int]?
            let images: Images?
            let poster_path: String?
            let backdrop_path: String?
            let overview: String?
        }
        let path = isMovie ? "/movie/\(tmdbID)" : "/tv/\(tmdbID)"
        let query = [
            "language": preferredLanguage,
            "append_to_response": "external_ids,images,keywords,credits",
            "include_image_language": "\(language),en,null",
        ]
        if bulk { await bulkGate.enter() }
        let fetched: Body? = try? await get(path, query: query)
        if bulk { await bulkGate.leave() }
        guard let body = fetched else { return nil }
        // The best-voted logo in the language, else English, else one with
        // no text; PNGs only (an SVG doesn't decode).
        let logos = (body.images?.logos ?? []).filter { !$0.file_path.hasSuffix(".svg") }
        func best(_ code: String?) -> Body.Logo? {
            logos.filter { $0.iso_639_1 == code }.max { ($0.vote_average ?? 0) < ($1.vote_average ?? 0) }
        }
        let logo = best(language) ?? best("en") ?? best(nil)
        let imdb = body.imdb_id ?? body.external_ids?.imdb_id
        let keywords = (body.keywords?.keywords ?? body.keywords?.results) ?? []
        let companies = body.production_companies ?? []
        let networks = body.networks ?? []
        var labels: [String: String] = [:]
        for (prefix, named) in [("k", keywords), ("c", companies), ("n", networks)] {
            for entry in named { if let name = entry.name { labels["\(prefix):\(entry.id)"] = name } }
        }
        let cast = Array((body.credits?.cast ?? []).prefix(5))
        let crew = Array((isMovie ? (body.credits?.crew ?? []).filter { $0.job == "Director" }
                                  : (body.created_by ?? [])).prefix(2))
        for person in cast + crew { if let name = person.name { labels["p:\(person.id)"] = name } }
        let date = isMovie ? body.release_date : body.first_air_date
        let facts = TitleTraits(
            imdbID: (imdb?.hasPrefix("tt") == true) ? imdb : nil,
            name: isMovie ? body.title : body.name,
            year: date.flatMap { Int($0.prefix(4)) },
            logo: imageURL(logo?.file_path, size: "original"),
            genres: isMovie ? (body.genres ?? []).map(\.id)
                : showGenres((body.genres ?? []).map(\.id), keywords: keywords.map(\.id)),
            keywords: keywords.map(\.id),
            companies: companies.map(\.id),
            networks: networks.map(\.id),
            language: body.original_language,
            countries: body.origin_country ?? (body.production_countries ?? []).map(\.iso_3166_1),
            votes: body.vote_count ?? 0,
            rating: body.vote_average ?? 0,
            popularity: body.popularity ?? 0,
            runtime: body.runtime ?? body.episode_run_time?.first,
            labels: labels,
            poster: imageURL(body.poster_path, size: "w500"),
            backdrop: imageURL(body.backdrop_path, size: "original"),
            overview: body.overview,
            cast: cast.map(\.id),
            crew: crew.map(\.id))
        await traitsCache.store(facts, for: key)
        if let imdb = facts.imdbID {
            let idKey = "\(isMovie ? "m" : "t"):\(tmdbID)"
            storeIMDB(imdb, for: idKey)
            await imdbDiskCache.store(imdb, for: idKey)
        }
        return facts
    }

    /// TMDB's shows have no Romance genre (films' 10749): a show is one by
    /// its keywords (romance, romcom, love triangle, first love…; not
    /// "love", "shoujo" or "harem", which say less), Romance second after
    /// its first genre ("Animation, Romance, Comedy"), so the facts line,
    /// the taste and Discover read it as a film's.
    static let romanceKeywords = "9840|9799|128|157303|10048|3691|269719|239884|188237|212760|289844|280003|18425"
    private static let romanceKeywordIDs = Set(romanceKeywords.split(separator: "|").compactMap { Int($0) })

    /// A list's genre names with a show's Romance (from its traits) added.
    private static func withRomance(_ names: [String]?, _ facts: TitleTraits, isMovie: Bool) -> [String]? {
        guard !isMovie, facts.genres.contains(10749), var names, !names.contains("Romance") else { return names }
        names.insert("Romance", at: min(1, names.count))
        return names
    }

    static func showGenres(_ genres: [Int], keywords: [Int]) -> [Int] {
        guard !genres.contains(10749), keywords.contains(where: romanceKeywordIDs.contains) else { return genres }
        var out = genres
        out.insert(10749, at: min(1, out.count))
        return out
    }

    /// A title as Cue's rows weigh it: what the row shows, and its traits.
    struct CueTitle: Sendable {
        let item: MetaItem
        let tmdbID: Int
        let isMovie: Bool
        let traits: TitleTraits
    }

    private struct TraitsBox: Sendable { let facts: TitleTraits? }

    /// Title lookups for lists in flight at once, across every list: a rows
    /// build asks for 40 lists together, and 24 per list (the old window)
    /// was a thousand requests — past TMDB's limit, and a cold build on the
    /// Apple TV lost most of its lists to it.
    static let bulkGate = Gate(48)

    /// At most `count` callers between `enter` and `leave`; the rest wait
    /// in turn.
    actor Gate {
        private var free: Int
        private var waiting: [CheckedContinuation<Void, Never>] = []
        init(_ count: Int) { free = count }
        func enter() async {
            if free > 0 { free -= 1; return }
            await withCheckedContinuation { waiting.append($0) }
        }
        func leave() {
            if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
        }
    }

    /// A list as Cue's rows take it: its titles, and whether TMDB really
    /// answered (the list itself, and three in four of its titles' lookups).
    struct CueList: Sendable {
        var titles: [CueTitle] = []
        var failed = false
    }

    /// A list's titles as rows show them: TMDB's poster (in the language),
    /// backdrop and logo; only those with an IMDb id and both pictures.
    private static func cueTitles(_ raw: [TMDBRawItem], limit: Int) async -> CueList {
        let pictured = raw.filter { $0.poster != nil && $0.background != nil }
        let all = await boundedConcurrentMap(pictured, limit: pictured.count) { item in
            TraitsBox(facts: await traits(tmdbID: item.tmdbID, isMovie: item.isMovie, bulk: true))
        }
        var seen = Set<String>()
        var titles: [CueTitle] = []
        for (index, item) in pictured.enumerated() where titles.count < limit {
            // (Talk and news shows: never in a row, trending or not.)
            guard index < all.count, let facts = all[index].facts, let imdb = facts.imdbID,
                  !facts.genres.contains(where: { $0 == 10763 || $0 == 10767 }),
                  seen.insert(imdb).inserted else { continue }
            let meta = MetaItem(
                id: imdb, type: item.isMovie ? "movie" : "series", name: item.name,
                poster: item.poster, background: item.background,
                logo: facts.logo ?? "https://images.metahub.space/logo/medium/\(imdb)/img",
                description: item.description, releaseInfo: item.releaseInfo,
                genres: withRomance(item.genres, facts, isMovie: item.isMovie))
            titles.append(CueTitle(item: meta, tmdbID: item.tmdbID, isMovie: item.isMovie, traits: facts))
        }
        let missed = all.filter { $0.facts == nil }.count
        return CueList(titles: titles, failed: missed * 4 > pictured.count)
    }

    /// One of TMDB's lists (trending, popular, top rated, now playing,
    /// upcoming, on the air, discover, recommendations) as a row's titles.
    /// `isMovie`: what a list without media types holds.
    static func cueList(_ path: String, query: [String: String] = [:], isMovie: Bool,
                        limit: Int = 20) async -> CueList {
        var query = query
        query["language"] = preferredLanguage
        guard let body: PickList = try? await get(path, query: query) else { return CueList(failed: true) }
        return await cueTitles(body.raw(defaultMovie: isMovie, limit: limit * 2), limit: limit)
    }

    /// A person's titles (a person row's): their real roles only — a
    /// film's top four billed, a show's regular (5+ episodes), or as its
    /// director or creator — as a list's titles (pictures and IMDb ids).
    static func cuePersonTitles(personID: Int, limit: Int = 40) async -> [CueTitle] {
        struct Credit: Decodable {
            let id: Int
            let media_type: String?
            let title: String?
            let name: String?
            let poster_path: String?
            let backdrop_path: String?
            let overview: String?
            let release_date: String?
            let first_air_date: String?
            let vote_average: Double?
            let vote_count: Int?
            let genre_ids: [Int]?
            let order: Int?
            let episode_count: Int?
            let job: String?
        }
        struct Body: Decodable { let cast: [Credit]?; let crew: [Credit]? }
        guard let body: Body = try? await get("/person/\(personID)/combined_credits",
                                              query: ["language": preferredLanguage]) else { return [] }
        let jobs: Set<String> = ["Director", "Creator", "Series Director", "Original Story", "Original Concept"]
        let roles = (body.cast ?? []).filter { credit in
            credit.media_type == "movie" ? (credit.order ?? 99) < 4 : (credit.episode_count ?? 0) >= 5
        } + (body.crew ?? []).filter { jobs.contains($0.job ?? "") }
        var seen = Set<String>()
        let raw = roles
            .filter { seen.insert("\($0.media_type ?? ""):\($0.id)").inserted && ($0.vote_count ?? 0) >= 50 }
            .sorted { ($0.vote_count ?? 0) > ($1.vote_count ?? 0) }
            .compactMap { credit -> TMDBRawItem? in
                let isMovie = credit.media_type == "movie"
                guard credit.media_type == "movie" || credit.media_type == "tv",
                      let name = isMovie ? credit.title : credit.name, !name.isEmpty else { return nil }
                let date = isMovie ? credit.release_date : credit.first_air_date
                let genres = (credit.genre_ids ?? []).compactMap { isMovie ? movieGenres[$0] : tvGenres[$0] }
                return TMDBRawItem(
                    tmdbID: credit.id, isMovie: isMovie, name: name,
                    poster: imageURL(credit.poster_path, size: "w500"),
                    background: imageURL(credit.backdrop_path, size: "original"),
                    description: credit.overview, releaseInfo: date.map { String($0.prefix(4)) },
                    rating: credit.vote_average, genres: genres.isEmpty ? nil : genres)
            }
        return await cueTitles(Array(raw.prefix(limit * 2)), limit: limit).titles
    }

    /// A title you watched as a row shows it (Pick Back Up, Watch Again):
    /// TMDB's pictures, as a list's; nil without both.
    static func cueTitle(imdbID: String, type: String) async -> CueTitle? {
        guard let (tmdbID, isMovie) = await resolveTMDBID(from: imdbID, type: type),
              let facts = await traits(tmdbID: tmdbID, isMovie: isMovie, pictures: true),
              let poster = facts.poster, let backdrop = facts.backdrop else { return nil }
        let meta = MetaItem(
            id: imdbID, type: isMovie ? "movie" : "series", name: facts.name ?? imdbID,
            poster: poster, background: backdrop,
            logo: facts.logo ?? "https://images.metahub.space/logo/medium/\(imdbID)/img",
            description: facts.overview, releaseInfo: facts.year.map(String.init),
            genres: facts.genres.compactMap { CueRows.genreNames[$0] })
        return CueTitle(item: meta, tmdbID: tmdbID, isMovie: isMovie, traits: facts)
    }

    /// A title you watched, by its IMDb id: its TMDB id and traits.
    static func cueTraits(imdbID: String, type: String) async -> (tmdbID: Int, isMovie: Bool, traits: TitleTraits)? {
        guard let (tmdbID, isMovie) = await resolveTMDBID(from: imdbID, type: type),
              let traits = await traits(tmdbID: tmdbID, isMovie: isMovie) else { return nil }
        return (tmdbID, isMovie, traits)
    }

    /// What New & Notable reads (`CueRows`): a film's release, a show's
    /// premiere, its seasons' starts and next episode, and its poster with
    /// no text on it (TMDB's language-less ones). Kept a day.
    struct TitleNews: Codable, Sendable {
        let released: Date?
        /// A show's seasons (specials left out): number and first date.
        let seasons: [Int: Date]
        /// A show's next episode: season, episode, date.
        let next: [Int]?
        let nextDate: Date?
        let textless: String?
    }

    private static let newsCache = DiskCache<TitleNews>(name: "tmdb-news")

    static func news(tmdbID: Int, isMovie: Bool) async -> TitleNews? {
        let key = "\(isMovie ? "m" : "t"):\(tmdbID)"
        if let hit = await newsCache.value(for: key, ttl: 24 * 60 * 60) { return hit }
        struct Body: Decodable {
            struct Season: Decodable { let season_number: Int; let air_date: String? }
            struct Episode: Decodable { let season_number: Int; let episode_number: Int; let air_date: String? }
            struct Poster: Decodable { let file_path: String; let vote_average: Double?; let width: Int?; let height: Int? }
            struct Images: Decodable { let posters: [Poster]? }
            let release_date: String?
            let first_air_date: String?
            let seasons: [Season]?
            let next_episode_to_air: Episode?
            let images: Images?
        }
        guard let body: Body = try? await get(isMovie ? "/movie/\(tmdbID)" : "/tv/\(tmdbID)", query: [
            "append_to_response": "images", "include_image_language": "null",
        ]) else { return nil }
        let format = DateFormatter()
        format.dateFormat = "yyyy-MM-dd"
        format.timeZone = TimeZone(identifier: "UTC")
        func date(_ text: String?) -> Date? { text.flatMap { $0.isEmpty ? nil : format.date(from: $0) } }
        var seasons: [Int: Date] = [:]
        for season in body.seasons ?? [] where season.season_number > 0 {
            if let start = date(season.air_date) { seasons[season.season_number] = start }
        }
        let poster = (body.images?.posters ?? [])
            .filter { !$0.file_path.hasSuffix(".svg") && ($0.height ?? 0) >= 1000 }
            .max { ($0.vote_average ?? 0) < ($1.vote_average ?? 0) }
        let next = body.next_episode_to_air
        let news = TitleNews(released: date(isMovie ? body.release_date : body.first_air_date),
                             seasons: seasons,
                             next: next.map { [$0.season_number, $0.episode_number] },
                             nextDate: date(next?.air_date),
                             textless: imageURL(poster?.file_path, size: "original"))
        await newsCache.store(news, for: key)
        return news
    }

    /// A small square card's picture (Top 10): the best of the title's
    /// text-free posters (made to be looked at; backdrops are the page's
    /// background, and the first often cut badly: The Odyssey's black
    /// band), else of its backdrops, cut to a square around its faces —
    /// not too dark, no large black area, a face in it. Kept 30 days.
    private static let sceneCache = DiskCache<String>(name: "tmdb-card-pictures")
    private static let sceneQueue = DispatchQueue(label: "cue.card-scenes", qos: .utility)

    static func cardScene(tmdbID: Int, isMovie: Bool, cachedOnly: Bool = false) async -> String? {
        let key = "\(isMovie ? "m" : "t"):\(tmdbID)"
        if let hit = await sceneCache.value(for: key, ttl: 30 * 24 * 60 * 60) { return hit.isEmpty ? nil : hit }
        if cachedOnly { return nil }
        struct Body: Decodable {
            struct Backdrop: Decodable { let file_path: String; let vote_average: Double?; let height: Int? }
            struct Images: Decodable { let backdrops: [Backdrop]?; let posters: [Backdrop]? }
            let backdrop_path: String?
            let images: Images?
        }
        guard let body: Body = try? await get(isMovie ? "/movie/\(tmdbID)" : "/tv/\(tmdbID)", query: [
            "append_to_response": "images", "include_image_language": "null",
        ]) else { return nil }
        func best(_ pictures: [Body.Backdrop]?) -> [String] {
            (pictures ?? []).filter { !$0.file_path.hasSuffix(".svg") }
                .sorted { ($0.vote_average ?? 0) > ($1.vote_average ?? 0) }.map(\.file_path)
        }
        var paths = best(body.images?.posters?.filter { ($0.height ?? 0) >= 1000 })
        if paths.isEmpty {
            paths = best(body.images?.backdrops)
            if let main = body.backdrop_path { paths.insert(main, at: 0) }
        }
        var unique = Set<String>()
        // Three, judged small.
        paths = Array(paths.filter { unique.insert($0).inserted }.prefix(3))
        let scored = await boundedConcurrentMap(paths, limit: 3) { path -> (String, Double, CGPoint?) in
            guard let url = imageURL(path, size: "w300").flatMap(URL.init),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data)?.cgImage else { return (path, -.infinity, nil) }
            // Vision blocks its thread: never on Swift's pool (a dozen at
            // once filled it and stalled every task in the app).
            return await withCheckedContinuation { done in
                sceneQueue.async {
                    let faces = faces(image)
                    done.resume(returning: (path, sceneScore(image, faces: faces), faces))
                }
            }
        }
        // The main backdrop first among equals.
        let best = scored.enumerated().max { a, b in
            a.element.1 + (a.offset == 0 ? 0.05 : 0) < b.element.1 + (b.offset == 0 ? 0.05 : 0)
        }?.element
        let chosen = best.flatMap { $0.1 > -.infinity ? imageURL($0.0, size: "original") : nil }
        // Its faces, found here already: the card goes in cut around them.
        if let chosen, let best { await PictureFaces.record(chosen, best.2) }
        await sceneCache.store(chosen ?? "", for: key)
        return chosen
    }

    /// Where a picture's largest faces (half the largest's size or more)
    /// are together, across and down (0–1). Nil: no face. Blocks its thread.
    nonisolated static func faces(_ image: CGImage) -> CGPoint? {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let found = (request.results ?? []).sorted { $0.boundingBox.width > $1.boundingBox.width }
        let large = found.filter { $0.boundingBox.width >= (found.first?.boundingBox.width ?? 0) / 2 }
        guard !large.isEmpty else { return nil }
        let count = CGFloat(large.count)
        // Vision's y is from the foot.
        return CGPoint(x: large.reduce(0) { $0 + $1.boundingBox.midX } / count,
                       y: 1 - large.reduce(0) { $0 + $1.boundingBox.midY } / count)
    }

    /// How well a picture cut to `aspect` around its faces (as the card
    /// cuts it) reads: a face, a middling light, little pure black.
    private static func sceneScore(_ image: CGImage, faces point: CGPoint?, aspect: CGFloat = 1) -> Double {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let faces = width / height > aspect ? point?.x : point?.y
        let cut: CGRect
        if width / height <= aspect {
            // Down it (a poster in a square, a backdrop in the band).
            let centre = faces ?? (height > width ? 0.4 : 0.5)
            let side = width / aspect
            cut = CGRect(x: 0, y: min(max(0, centre * height - side / 2), height - side), width: width, height: side)
        } else {
            let centre = faces ?? 0.5
            let side = height * aspect
            cut = CGRect(x: min(max(0, centre * width - side / 2), max(0, width - side)), y: 0,
                         width: min(side, width), height: height)
        }
        guard let square = image.cropping(to: cut) else { return -.infinity }
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return -.infinity }
        context.draw(square, in: CGRect(x: 0, y: 0, width: side, height: side))
        var total = 0.0, black = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let light = (0.2126 * Double(pixels[i]) + 0.7152 * Double(pixels[i + 1])
                         + 0.0722 * Double(pixels[i + 2])) / 255
            total += light
            if light < 0.06 { black += 1 }
        }
        let count = Double(side * side)
        let mean = total / count
        let face = faces == nil ? 0 : 0.4
        let light = 1 - min(1, abs(mean - 0.35) / 0.35)
        return face + 0.3 * light - 1.0 * (black / count)
    }

    /// A title's TMDB logo by its IMDb id (Cue's own rows: the billboard's
    /// picks as the rows').
    static func cueLogo(imdbID: String, type: String) async -> String? {
        await cueTraits(imdbID: imdbID, type: type)?.traits.logo
    }

    /// A streaming service in a country (JustWatch's data, through TMDB).
    struct WatchProvider: Sendable, Codable, Hashable {
        let id: Int
        let name: String
        let logo: String?
    }

    /// The country's services for films or shows, most important first
    /// (TMDB's own order for the country).
    static func watchProviders(isMovie: Bool, region: String) async -> [WatchProvider] {
        struct Body: Decodable {
            struct Result: Decodable {
                let provider_id: Int
                let provider_name: String
                let logo_path: String?
                let display_priorities: [String: Int]?
            }
            let results: [Result]?
        }
        guard let body: Body = try? await get("/watch/providers/\(isMovie ? "movie" : "tv")",
                                              query: ["watch_region": region, "language": preferredLanguage])
        else { return [] }
        return (body.results ?? [])
            .sorted { ($0.display_priorities?[region] ?? .max) < ($1.display_priorities?[region] ?? .max) }
            .map { WatchProvider(id: $0.provider_id, name: $0.provider_name,
                                 logo: imageURL($0.logo_path, size: "original")) }
    }
}
