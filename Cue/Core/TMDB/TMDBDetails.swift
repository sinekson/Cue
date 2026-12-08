import Foundation
import UIKit
import Vision

extension TMDBService {
    // MARK: - Detail enrichment (cast, more-like-this, collection)

    /// A cast member with a headshot, used on the Detail screen and clickable
    /// through to a Cast Detail filmography.
    struct CastMember: Identifiable, Hashable {
        let id: Int
        let name: String
        let character: String?
        let profileURL: String?
    }

    /// A movie collection ("belongs to") reference from TMDB.
    struct CollectionRef: Hashable {
        let id: Int
        let name: String
        let backdropURL: String?
    }

    /// A production company / network with a logo.
    struct Company: Identifiable, Hashable {
        let id: Int
        let name: String
        let logoURL: String
        /// A TV network (its id is a network's, not a company's).
        var isNetwork = false
    }

    /// Season and episode counts of a series, for compact meta lines.
    struct ShowSize: Hashable, Codable, Sendable {
        let seasons: Int
        let episodes: Int
    }

    /// Per-episode extras (rating, air date, better still) keyed by episode
    /// number, resolved from a TMDB season.
    struct EpisodeExtra: Hashable {
        let rating: Double?
        let airDate: String?
        let still: String?
        /// Episode length in minutes, when TMDB has it.
        var runtime: Int? = nil
    }

    /// A YouTube trailer/teaser. `youtubeKey` feeds the stream extractor.
    struct Trailer: Identifiable, Hashable {
        let id: String        // TMDB video id
        let name: String
        let youtubeKey: String
    }

    /// Everything the Detail screen pulls from TMDB in one call.
    struct Detail {
        var cast: [CastMember] = []
        var crew: [CastMember] = []      // director + writers, shown first in "Creator and Cast"
        var moreLikeThis: [MetaItem] = []
        var collection: CollectionRef?
        var companies: [Company] = []
        var trailers: [Trailer] = []
        var director: String?
        var country: String?             // primary production country name
        var language: String?            // spoken/original language, uppercased ISO (e.g. "EN")
        var releaseDate: String?         // ISO date for the localized full-date meta line
        var contentRating: String?        // US certification/rating, e.g. PG-13, R, TV-MA
        /// The title block's facts (creator line, status, runtime, …).
        var facts = TitleFacts()
        /// Details' About section: what the title block leaves out.
        var about = About()
    }

    /// Details' About section's facts beyond the title block's.
    struct About: Equatable {
        /// The title in its own language, when it differs.
        var originalTitle: String?
        /// Every production country.
        var countries: [String] = []
        /// Production companies (with or without a logo), and a show's networks.
        var studios: [String] = []
        var networks: [String] = []
        /// A film's, in US dollars (0 / unknown: nil).
        var budget: Int?
        var revenue: Int?
        /// A show's first and last air dates (ISO).
        var lastAirDate: String?
        /// TMDB's genres (with their ids: a genre's titles — see `titlesByGenre`).
        var genres: [Genre] = []
        /// TMDB's keywords ("based on novel", "time travel"), shown as tags.
        var keywords: [Keyword] = []
    }

    struct Keyword: Hashable, Sendable {
        let id: Int
        let name: String
    }

    struct Genre: Hashable, Sendable {
        let id: Int
        let name: String
    }

    /// What the title block (Detail overview and Home's billboard) shows
    /// beyond the catalog's own fields: "Creator: …", ENDED / ONGOING,
    /// certification, runtime, country, language.
    struct TitleFacts: Equatable, Codable, Sendable {
        var creatorLine: String?
        var contentRating: String?
        /// "ENDED" / "ONGOING" — series only.
        var status: String?
        /// A movie's runtime, or a series' episode runtime.
        var runtimeMinutes: Int?
        var country: String?
        var language: String?
        /// In TMDB's Animation genre (the player's Original Audio: Anime).
        var isAnimation: Bool?
        /// The one-line tagline ("Fear can hold you prisoner…"), if any.
        var tagline: String?
        /// For the cards' badges (`TitleRecords.fact`): a show's finale
        /// (the last aired or the next episode, TMDB's episode type), and
        /// whether it ends the show; a miniseries.
        var finale: Date?
        var finaleEndsShow: Bool?
        var limited: Bool?
        /// A series' state, all TMDB's (the status and news badges,
        /// `TitleRecords.status`/`news`): its status as TMDB words it
        /// ("Returning Series", "Ended", "In Production"…), its last aired
        /// and next episode, and each season's first day.
        var tvStatus: String?
        var lastEpisode: EpisodeMark?
        var nextEpisode: EpisodeMark?
        var seasonStarts: [Int: Date]?

        /// An episode by TMDB's numbering and its day.
        struct EpisodeMark: Equatable, Codable, Sendable {
            let season: Int
            let episode: Int
            let aired: Date
        }

        /// Series: "Creator: …" (TMDB's creators, else writers, else
        /// directors). Movies: "Director: …" (else "Writer: …"). Two names
        /// at most.
        static func creatorLine(isMovie: Bool, creators: [String],
                                directors: [String], writers: [String]) -> String? {
            func line(_ names: [String], _ one: String, _ many: String) -> String? {
                let unique = names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                guard !unique.isEmpty else { return nil }
                return "\(unique.count > 1 ? many : one): \(unique.prefix(2).joined(separator: ", "))"
            }
            if isMovie {
                return line(directors, "Director", "Directors") ?? line(writers, "Writer", "Writers")
            }
            return line(creators, "Creator", "Creator") ?? line(writers, "Creator", "Creator")
                ?? line(directors, "Creator", "Creator")
        }

        /// TMDB's series status as the badge's word.
        static func status(_ raw: String?, isMovie: Bool) -> String? {
            guard !isMovie, let raw, !raw.isEmpty else { return nil }
            return ["Ended", "Canceled"].contains(raw) ? "ENDED" : "ONGOING"
        }
    }

    private static let factsLock = NSLock()
    private static var factsCache: [String: TitleFacts] = [:]

    private static func cachedFacts(_ key: String) -> TitleFacts? {
        factsLock.lock(); defer { factsLock.unlock() }
        return factsCache[key]
    }
    private static let factsDisk = DiskCache<TitleFacts>(name: "tmdb-facts-v2")

    private static func storeFacts(_ facts: TitleFacts, for key: String) {
        factsLock.lock(); defer { factsLock.unlock() }
        factsCache[key] = facts
    }


    /// The title block's facts on their own — for Home's billboard, which
    /// has no Detail page load behind it. One light request per title
    /// (credits + certification only), remembered for the session.
    static func facts(for meta: MetaItem) async -> TitleFacts? {
        // (v4: with the badges' facts — older stored facts lack them.)
        let key = "v4:\(meta.type):\(meta.id):\(preferredLanguage)"
        if let hit = cachedFacts(key) { return hit }
        // On disk for a day: a relaunch doesn't ask again.
        if let stored = await factsDisk.value(for: key, ttl: 24 * 60 * 60) {
            storeFacts(stored, for: key)
            return stored
        }
        guard hasAPIKey,
              let (tmdbID, isMovie) = await resolveTMDBID(from: meta.id, type: meta.type) else { return nil }
        struct Response: Decodable {
            struct Person: Decodable { let name: String }
            struct CrewDTO: Decodable { let name: String; let job: String? }
            struct Credits: Decodable { let crew: [CrewDTO]? }
            struct CountryDTO: Decodable { let name: String? }
            struct ReleaseDates: Decodable { let results: [ReleaseCountry]? }
            struct ReleaseCountry: Decodable { let iso_3166_1: String?; let release_dates: [ReleaseInfo]? }
            struct ReleaseInfo: Decodable { let certification: String? }
            struct ContentRatings: Decodable { let results: [TVRating]? }
            struct TVRating: Decodable { let iso_3166_1: String?; let rating: String? }
            let created_by: [Person]?
            let credits: Credits?
            let status: String?
            let runtime: Int?
            let episode_run_time: [Int]?
            let production_countries: [CountryDTO]?
            let original_language: String?
            let genres: [Genre]?
            struct Genre: Decodable { let id: Int }
            let release_dates: ReleaseDates?
            let content_ratings: ContentRatings?
            let tagline: String?
            struct Episode: Decodable {
                let air_date: String?
                let episode_type: String?
                let season_number: Int?
                let episode_number: Int?
            }
            let last_episode_to_air: Episode?
            let next_episode_to_air: Episode?
            let type: String?
            struct Season: Decodable { let season_number: Int; let air_date: String? }
            let seasons: [Season]?
        }
        let path = isMovie ? "/movie/\(tmdbID)" : "/tv/\(tmdbID)"
        guard let body: Response = try? await get(path, query: [
            "append_to_response": isMovie ? "credits,release_dates" : "credits,content_ratings"
        ]) else { return nil }
        let crew = body.credits?.crew ?? []
        var facts = TitleFacts()
        facts.creatorLine = TitleFacts.creatorLine(
            isMovie: isMovie,
            creators: (body.created_by ?? []).map(\.name),
            directors: crew.filter { $0.job == "Director" }.map(\.name),
            writers: crew.filter { ["Writer", "Screenplay"].contains($0.job ?? "") }.map(\.name))
        facts.status = TitleFacts.status(body.status, isMovie: isMovie)
        facts.runtimeMinutes = isMovie ? body.runtime : body.episode_run_time?.first
        facts.country = body.production_countries?.first?.name
        facts.language = body.original_language?.uppercased()
        facts.isAnimation = body.genres.map { $0.contains { $0.id == 16 } }
        let tagline = body.tagline?.trimmingCharacters(in: .whitespacesAndNewlines)
        facts.tagline = tagline?.isEmpty == false ? tagline : nil
        let finale = [body.next_episode_to_air, body.last_episode_to_air]
            .compactMap { $0 }.first { $0.episode_type == "finale" }
        facts.finale = finale?.air_date.flatMap { isoDateOnly.date(from: $0) }
        facts.finaleEndsShow = ["Ended", "Canceled"].contains(body.status ?? "")
        facts.limited = body.type == "Miniseries"
        if !isMovie {
            func mark(_ episode: Response.Episode?) -> TitleFacts.EpisodeMark? {
                guard let episode, let season = episode.season_number, let number = episode.episode_number,
                      let aired = episode.air_date.flatMap({ isoDateOnly.date(from: $0) }) else { return nil }
                return TitleFacts.EpisodeMark(season: season, episode: number, aired: aired)
            }
            facts.tvStatus = body.status
            facts.lastEpisode = mark(body.last_episode_to_air)
            facts.nextEpisode = mark(body.next_episode_to_air)
            var starts: [Int: Date] = [:]
            for season in body.seasons ?? [] where season.season_number > 0 {
                if let start = season.air_date.flatMap({ isoDateOnly.date(from: $0) }) {
                    starts[season.season_number] = start
                }
            }
            facts.seasonStarts = starts
        }
        if isMovie {
            let countries = body.release_dates?.results ?? []
            let us = countries.first { $0.iso_3166_1 == "US" } ?? countries.first
            facts.contentRating = us?.release_dates?.compactMap {
                let c = $0.certification?.trimmingCharacters(in: .whitespaces)
                return c?.isEmpty == false ? c : nil
            }.first
        } else {
            let rows = body.content_ratings?.results ?? []
            let rating = (rows.first { $0.iso_3166_1 == "US" } ?? rows.first)?.rating?
                .trimmingCharacters(in: .whitespaces)
            facts.contentRating = rating?.isEmpty == false ? rating : nil
        }
        storeFacts(facts, for: key)
        await factsDisk.store(facts, for: key)
        return facts
    }

    // Cache imdb→(tmdbID,isMovie) resolutions from /find.
    static var findCache: [String: (Int, Bool)] = [:]

    /// Resolve a MetaItem id to a TMDB id. Handles `tt…` (imdb, via /find),
    /// `tmdb:<n>`, and returns nil for id schemes TMDB can't map.
    static func resolveTMDBID(from id: String, type: String) async -> (id: Int, isMovie: Bool)? {
        let wantMovie = !(type == "series" || type == "tv")
        if id.hasPrefix("tmdb:") {
            guard let n = Int(id.dropFirst("tmdb:".count)) else { return nil }
            return (n, wantMovie)
        }
        guard id.hasPrefix("tt") else { return nil }
        if let hit = cachedFind(id) { return hit }
        struct FindResponse: Decodable {
            struct M: Decodable { let id: Int }
            let movie_results: [M]?
            let tv_results: [M]?
        }
        guard let body: FindResponse = try? await get("/find/\(id)", query: ["external_source": "imdb_id"]) else {
            // A FAILED request (`/find` is the most rate-limited endpoint and
            // the first hit of every Detail screen) is not "no match". Remember
            // which so callers don't cache a negative for a title TMDB does know.
            noteFindFailure(id)
            return nil
        }
        let result: (Int, Bool)?
        if wantMovie, let m = body.movie_results?.first { result = (m.id, true) }
        else if let t = body.tv_results?.first { result = (t.id, false) }
        else if let m = body.movie_results?.first { result = (m.id, true) }
        else { result = nil }
        if let result { storeFind(result, for: id) }
        clearFindFailure(id)
        return result
    }

    /// Ids whose most recent `/find` REQUEST failed (as opposed to answering
    /// "no match"). Callers that cache a negative on a nil resolve consult this
    /// so a 429 or a blip is retried next time instead of pinned for the session.
    private static var findFailures: Set<String> = []
    private static func noteFindFailure(_ id: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        findFailures.insert(id)
    }
    private static func clearFindFailure(_ id: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        findFailures.remove(id)
    }
    private static func lastFindFailed(_ id: String) -> Bool {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return findFailures.contains(id)
    }

    /// Pull cast (with headshots), recommendations/similar, and collection for
    /// a title in a single append_to_response call. Best-effort: returns nil on
    /// any failure so callers keep their Cinemeta fallbacks.
    static func detail(imdbID: String, type: String, language: String = preferredLanguage) async -> Detail? {
        guard let (tmdbID, isMovie) = await resolveTMDBID(from: imdbID, type: type) else { return nil }
        struct DetailResponse: Decodable {
            struct Credits: Decodable { let cast: [CastDTO]?; let crew: [CrewDTO]? }
            struct GenreDTO: Decodable { let id: Int; let name: String }
            let genres: [GenreDTO]?
            /// A film's under `keywords`, a show's under `results`.
            struct Keywords: Decodable { let keywords: [GenreDTO]?; let results: [GenreDTO]? }
            let keywords: Keywords?
            struct CastDTO: Decodable {
                let id: Int; let name: String; let character: String?; let profile_path: String?
            }
            struct CrewDTO: Decodable {
                let id: Int; let name: String; let job: String?; let profile_path: String?
            }
            struct RecoResponse: Decodable { let results: [RecoItem]? }
            struct RecoItem: Decodable {
                let id: Int; let title: String?; let name: String?; let media_type: String?
                let poster_path: String?; let backdrop_path: String?
                let overview: String?; let release_date: String?; let first_air_date: String?
                let vote_average: Double?
            }
            struct BelongsTo: Decodable { let id: Int; let name: String; let backdrop_path: String? }
            struct CompanyDTO: Decodable { let id: Int; let name: String; let logo_path: String? }
            struct CountryDTO: Decodable { let iso_3166_1: String?; let name: String? }
            struct Videos: Decodable { let results: [VideoDTO]? }
            struct VideoDTO: Decodable {
                let id: String; let key: String; let name: String
                let site: String?; let type: String?; let official: Bool?
            }
            struct ReleaseDates: Decodable { let results: [ReleaseCountry]? }
            struct ReleaseCountry: Decodable { let iso_3166_1: String?; let release_dates: [ReleaseInfo]? }
            struct ReleaseInfo: Decodable { let certification: String?; let type: Int? }
            struct ContentRatings: Decodable { let results: [TVRating]? }
            struct TVRating: Decodable { let iso_3166_1: String?; let rating: String? }
            let credits: Credits?
            let recommendations: RecoResponse?
            let similar: RecoResponse?
            let belongs_to_collection: BelongsTo?
            let production_companies: [CompanyDTO]?
            let production_countries: [CountryDTO]?
            let original_language: String?
            let release_date: String?
            let first_air_date: String?
            let last_air_date: String?
            let original_title: String?
            let original_name: String?
            let budget: Int?
            let revenue: Int?
            let networks: [CompanyDTO]?
            let videos: Videos?
            let release_dates: ReleaseDates?
            let content_ratings: ContentRatings?
            struct Person: Decodable { let id: Int?; let name: String; let profile_path: String? }
            let created_by: [Person]?
            /// A show's cast across all its seasons (with episode counts).
            struct Aggregate: Decodable { let cast: [AggregateCast]? }
            struct AggregateCast: Decodable {
                let id: Int; let name: String; let profile_path: String?
                let roles: [Role]?; let total_episode_count: Int?
                struct Role: Decodable { let character: String?; let episode_count: Int? }
            }
            let aggregate_credits: Aggregate?
            let status: String?
            let runtime: Int?
            let episode_run_time: [Int]?
        }
        let path = isMovie ? "/movie/\(tmdbID)" : "/tv/\(tmdbID)"
        let appended = isMovie
            ? "credits,recommendations,similar,videos,release_dates,keywords"
            : "credits,aggregate_credits,recommendations,similar,videos,content_ratings,keywords"
        // From disk when it can be (stale-while-revalidate): fresh 3 days,
        // 7 for an ended show; kept 30 (docs/LOADING-PLAN.md §2).
        guard let body: DetailResponse = try? await cachedGet(
            path, query: ["language": language, "append_to_response": appended],
            fresh: { ["Ended", "Canceled"].contains($0.status ?? "") ? 7 * day : 3 * day },
            keep: 30 * day
        ) else { return nil }

        func movieCertification(_ dates: DetailResponse.ReleaseDates?) -> String? {
            let countries = dates?.results ?? []
            let preferred = countries.first { $0.iso_3166_1 == "US" } ?? countries.first
            let releases = preferred?.release_dates ?? []
            let rankedTypes = [3, 2, 4, 5, 1, 6]
            for type in rankedTypes {
                if let cert = releases.first(where: { $0.type == type })?.certification,
                   !cert.trimmingCharacters(in: .whitespaces).isEmpty {
                    return cert
                }
            }
            return releases.compactMap { cert in
                let value = cert.certification?.trimmingCharacters(in: .whitespaces)
                return value?.isEmpty == false ? value : nil
            }.first
        }

        func tvContentRating(_ ratings: DetailResponse.ContentRatings?) -> String? {
            let rows = ratings?.results ?? []
            let preferred = rows.first { $0.iso_3166_1 == "US" } ?? rows.first
            let rating = preferred?.rating?.trimmingCharacters(in: .whitespaces)
            return rating?.isEmpty == false ? rating : nil
        }

        var detail = Detail()
        // Portraits (2:3) at a size for Details' cards on a 4K screen.
        let portrait = "h632"
        // A show: everyone across its seasons, most episodes first (the
        // main cast who left early too); its role with the most episodes.
        // A film: the billing order.
        var castMembers: [CastMember]
        if !isMovie, let aggregate = body.aggregate_credits?.cast, !aggregate.isEmpty {
            castMembers = aggregate
                .sorted { ($0.total_episode_count ?? 0) > ($1.total_episode_count ?? 0) }
                .prefix(24).map { member in
                    let role = member.roles?.max { ($0.episode_count ?? 0) < ($1.episode_count ?? 0) }
                    return CastMember(id: member.id, name: member.name, character: role?.character,
                                      profileURL: imageURL(member.profile_path, size: portrait))
                }
        } else {
            castMembers = (body.credits?.cast ?? []).prefix(24).map {
                CastMember(id: $0.id, name: $0.name, character: $0.character,
                           profileURL: imageURL($0.profile_path, size: portrait))
            }
        }
        // Director + writers first (shown ahead of the cast in "Creator and
        // Cast"), ONE ENTRY PER PERSON.
        //
        // TMDB lists a writer-director once per job, and a crew member can also
        // be billed in the cast — so the row that renders `crew + cast` used to
        // get duplicate identifiers for any auteur title (Nolan, the Coens, an
        // actor-director like Eastwood), which is undefined behaviour in a
        // SwiftUI ForEach. Merge each person's jobs into one label, fold in
        // their acting credit, and take four PEOPLE rather than four credits.
        let crew = body.credits?.crew ?? []
        let importantJobs = ["Director", "Writer", "Screenplay", "Creator"]
        var crewOrder: [Int] = []
        var crewJobs: [Int: [String]] = [:]
        var crewInfo: [Int: (name: String, profile: String?)] = [:]
        // A show's creators first (TMDB lists them apart from the crew).
        for creator in body.created_by ?? [] {
            guard let id = creator.id, crewJobs[id] == nil else { continue }
            crewOrder.append(id)
            crewJobs[id] = ["Creator"]
            crewInfo[id] = (creator.name, imageURL(creator.profile_path, size: portrait))
        }
        for member in crew where importantJobs.contains(member.job ?? "") {
            let job = member.job ?? ""
            if crewJobs[member.id] == nil {
                crewOrder.append(member.id)
                crewJobs[member.id] = [job]
                crewInfo[member.id] = (member.name, imageURL(member.profile_path, size: portrait))
            } else if !(crewJobs[member.id]?.contains(job) ?? true) {
                crewJobs[member.id]?.append(job)
            }
        }
        detail.crew = crewOrder.prefix(4).compactMap { id -> CastMember? in
            guard let info = crewInfo[id], let jobs = crewJobs[id] else { return nil }
            var label = jobs.joined(separator: ", ")
            // Also in the cast: keep the character here so nothing is lost when
            // the duplicate entry is dropped below.
            if let character = castMembers.first(where: { $0.id == id })?.character,
               !character.isEmpty {
                label += " · \(character)"
            }
            return CastMember(id: id, name: info.name, character: label, profileURL: info.profile)
        }
        let crewIDs = Set(detail.crew.map(\.id))
        castMembers.removeAll { crewIDs.contains($0.id) }
        // TMDB also lists one person twice within `cast` itself (dual roles, and
        // "Self" / "Self - archive footage" in documentaries). Deduplicating
        // crew against cast is not enough on its own: the row that renders
        // `crew + cast` would still get a repeated identifier.
        var seenCast = Set<Int>()
        detail.cast = castMembers.filter { seenCast.insert($0.id).inserted }
        detail.director = crew.first { $0.job == "Director" }?.name
            ?? crew.first { $0.job == "Creator" }?.name
        detail.country = body.production_countries?.first?.name
        detail.language = body.original_language?.uppercased()
        detail.releaseDate = body.release_date ?? body.first_air_date
        detail.contentRating = isMovie
            ? movieCertification(body.release_dates)
            : tvContentRating(body.content_ratings)
        detail.facts = TitleFacts(
            creatorLine: TitleFacts.creatorLine(
                isMovie: isMovie,
                creators: (body.created_by ?? []).map(\.name),
                directors: crew.filter { $0.job == "Director" }.map(\.name),
                writers: crew.filter { ["Writer", "Screenplay"].contains($0.job ?? "") }.map(\.name)),
            contentRating: detail.contentRating,
            status: TitleFacts.status(body.status, isMovie: isMovie),
            runtimeMinutes: isMovie ? body.runtime : body.episode_run_time?.first,
            country: detail.country,
            language: detail.language)
        let recoResults = (body.recommendations?.results?.isEmpty == false)
            ? body.recommendations?.results
            : body.similar?.results
        // (Not yet out, or without any picture — a blank card: left out,
        // before the cap, so the row still fills.)
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let raw = (recoResults ?? []).compactMap { r -> TMDBRawItem? in
            let itemIsTV = (r.media_type?.lowercased() == "tv") || (!isMovie && r.media_type == nil)
            guard let title = r.title ?? r.name, !title.isEmpty else { return nil }
            guard r.poster_path != nil || r.backdrop_path != nil else { return nil }
            guard let released = r.release_date ?? r.first_air_date, !released.isEmpty, released <= today
            else { return nil }
            return TMDBRawItem(
                tmdbID: r.id, isMovie: !itemIsTV, name: title,
                poster: imageURL(r.poster_path, size: "w500") ?? imageURL(r.backdrop_path, size: "w780"),
                background: imageURL(r.backdrop_path, size: "original"),
                description: r.overview,
                releaseInfo: (r.release_date ?? r.first_air_date).map { String($0.prefix(4)) },
                rating: r.vote_average
            )
        }
        // Only the items the row actually shows. This resolve sits INSIDE
        // `detail()`, so every id looked up here delayed the publication of the
        // cast, crew, director, trailers and content rating — holding the top of
        // the title page hostage to a row further down that most viewers never
        // scroll to. Anything past the cap keeps its `tmdb:` id, which opens
        // correctly: `DetailViewModel.load` canonicalises on open.
        detail.moreLikeThis = await mapToMetaItems(Array(raw.prefix(moreLikeThisResolveCap)))
        if let bt = body.belongs_to_collection {
            detail.collection = CollectionRef(id: bt.id, name: bt.name,
                                              backdropURL: imageURL(bt.backdrop_path, size: "w780"))
        }
        let originalTitle = isMovie ? body.original_title : body.original_name
        let tmdbGenres = (body.genres ?? []).map(\.id)
        let anime = await animeGenres(tmdbGenres, tmdbID: tmdbID, isMovie: isMovie)
        detail.about = About(
            originalTitle: originalTitle,
            countries: (body.production_countries ?? []).compactMap(\.name),
            studios: (body.production_companies ?? []).map(\.name),
            networks: (body.networks ?? []).map(\.name),
            budget: body.budget.flatMap { $0 > 0 ? $0 : nil },
            revenue: body.revenue.flatMap { $0 > 0 ? $0 : nil },
            lastAirDate: isMovie ? nil : body.last_air_date,
            genres: Genres.shown(Genres.cue(tmdbGenres, isMovie: isMovie,
                                            keywords: (body.keywords?.keywords ?? body.keywords?.results ?? []).map(\.id),
                                            anime: anime))
                .compactMap { id in Genres.name(id).map { Genre(id: id, name: $0) } },
            keywords: (body.keywords?.keywords ?? body.keywords?.results ?? []).map { Keyword(id: $0.id, name: $0.name) })
        // A show's networks first (where it airs), then the studios.
        let networks = (body.networks ?? []).compactMap { n -> Company? in
            guard let logo = imageURL(n.logo_path, size: "w300") else { return nil }
            return Company(id: n.id, name: n.name, logoURL: logo, isNetwork: true)
        }
        detail.companies = networks + (body.production_companies ?? []).compactMap { c in
            guard let logo = imageURL(c.logo_path, size: "w300") else { return nil }
            return Company(id: c.id, name: c.name, logoURL: logo)
        }
        // YouTube trailers/teasers, official first, "Trailer" before "Teaser".
        let videos = (body.videos?.results ?? []).filter {
            ($0.site?.caseInsensitiveCompare("YouTube") == .orderedSame)
                && ["Trailer", "Teaser"].contains($0.type ?? "")
        }
        detail.trailers = videos
            .sorted { a, b in
                if (a.official ?? false) != (b.official ?? false) { return (a.official ?? false) }
                return (a.type == "Trailer" ? 0 : 1) < (b.type == "Trailer" ? 0 : 1)
            }
            .map { Trailer(id: $0.id, name: $0.name, youtubeKey: $0.key) }
        return detail
    }

    /// A show's newest episode, aired or airing today (New Episodes' cards):
    /// TMDB's next one when it's due today or earlier, else its last.
    static func latestEpisode(tmdbID: Int) async -> CueRows.EpisodeCard? {
        struct Episode: Decodable {
            let air_date: String?
            let season_number: Int?
            let episode_number: Int?
            let name: String?
            let still_path: String?
        }
        struct Response: Decodable {
            let last_episode_to_air: Episode?
            let next_episode_to_air: Episode?
        }
        guard let body: Response = try? await get("/tv/\(tmdbID)") else { return nil }
        let today = Calendar.current.startOfDay(for: Date()).addingTimeInterval(86_399)
        let next = body.next_episode_to_air
        let due = next?.air_date.flatMap { isoDateOnly.date(from: $0) }.map { $0 <= today } ?? false
        guard let episode = due ? next : body.last_episode_to_air,
              let season = episode.season_number, let number = episode.episode_number else { return nil }
        return CueRows.EpisodeCard(season: season, episode: number, name: episode.name,
                                   still: imageURL(episode.still_path, size: "original"),
                                   aired: episode.air_date.flatMap { isoDateOnly.date(from: $0) })
    }

    /// Per-episode extras for a season, keyed by episode number. Used to show
    /// ratings + air dates on the Detail episode row. Best-effort.
    static func seasonEpisodes(imdbID: String, type: String, season: Int) async -> [Int: EpisodeExtra] {
        let cacheKey = "\(type):\(imdbID):s\(season)"
        if let cached = cachedSeasonEpisodes(cacheKey) { return cached }
        guard let (tmdbID, _) = await resolveTMDBID(from: imdbID, type: type) else {
            if !lastFindFailed(imdbID) { storeSeasonEpisodes([:], for: cacheKey) }
            return [:]
        }
        struct SeasonResponse: Decodable {
            struct Episode: Decodable {
                let episode_number: Int?
                let vote_average: Double?
                let air_date: String?
                let still_path: String?
                let runtime: Int?
            }
            let episodes: [Episode]?
        }
        // From disk when it can be: a season whose episodes all aired more
        // than two weeks ago doesn't change (fresh 30 days); the current one
        // 12 h. Kept 60 days.
        guard let body: SeasonResponse = try? await cachedGet(
            "/tv/\(tmdbID)/season/\(season)",
            fresh: { body in
                let cutoff = Date().addingTimeInterval(-14 * day)
                let dates = (body.episodes ?? []).map { $0.air_date.flatMap(ReleaseDateParser.parse) }
                let settled = !dates.isEmpty && dates.allSatisfy { ($0 ?? .distantFuture) < cutoff }
                return settled ? 30 * day : 12 * 60 * 60
            },
            keep: 60 * day
        ) else {
            return [:]   // transient failure — not cached, retried next time
        }
        var map: [Int: EpisodeExtra] = [:]
        for ep in body.episodes ?? [] {
            guard let n = ep.episode_number else { continue }
            map[n] = EpisodeExtra(
                rating: (ep.vote_average ?? 0) > 0 ? ep.vote_average : nil,
                airDate: ep.air_date,
                still: imageURL(ep.still_path, size: "w300"),
                runtime: ep.runtime
            )
        }
        storeSeasonEpisodes(map, for: cacheKey)
        return map
    }

    /// A season's extras in the episode lists' numbering (IMDb's, Cinemeta's:
    /// what stream add-ons are asked in): TMDB's own season, and for the
    /// episodes it lacks, the TMDB episode aired the same day (a day either
    /// side when that's the only one) in an earlier season — TMDB numbers
    /// some shows otherwise (Frieren's second season is its season 1 from
    /// episode 29). `videos`: the list's episodes, with their dates.
    static func seasonEpisodes(imdbID: String, type: String, season: Int,
                               videos: [MetaVideo]) async -> [Int: EpisodeExtra] {
        var extras = await seasonEpisodes(imdbID: imdbID, type: type, season: season)
        let missing = videos.filter { $0.season == season && $0.episode.map { extras[$0] == nil } == true }
        guard season > 1, !missing.isEmpty else { return extras }
        func day(_ text: String?) -> Date? {
            guard let text else { return nil }
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.date(from: String(text.prefix(10)))
        }
        var dated: [(Date, EpisodeExtra)] = []
        for earlier in stride(from: season - 1, through: 1, by: -1) {
            let found = await seasonEpisodes(imdbID: imdbID, type: type, season: earlier)
            dated += found.values.compactMap { extra in day(extra.airDate).map { ($0, extra) } }
        }
        for video in missing {
            guard let episode = video.episode, let aired = day(video.released) else { continue }
            let same = dated.filter { $0.0 == aired }
            let near = dated.filter { abs($0.0.timeIntervalSince(aired)) <= 86_400 }
            if let match = same.count == 1 ? same.first : (same.isEmpty && near.count == 1 ? near.first : nil) {
                extras[episode] = match.1
            }
        }
        return extras
    }

    /// The YouTube trailer keys for a title — the hero's billboard preview.
    ///
    /// The dedicated /videos endpoint rather than `detail`: a hero rest
    /// shouldn't pay for credits, recommendations and release dates it will
    /// never show. Same ranking as `detail` — YouTube only, Trailer/Teaser
    /// only, official first, Trailer before Teaser.
    ///
    /// The whole ranked list is kept, not just the winner: an empty array is a
    /// cached MISS, a missing entry means "not looked up yet". Misses are
    /// cached because browsing wanders across the same handful of titles all
    /// evening, and a title with no trailer would otherwise re-ask on every
    /// visit.
    /// Guarded by `cacheLock`, like every other cache in this file — this one
    /// was the exception. `trailerKeys` is a nonisolated async static, so
    /// the hero-trailer layer calls it OFF the main actor, and stepping across
    /// a poster row starts the next lookup without awaiting the previous one:
    /// two concurrent tasks mutating a plain Dictionary is a corrupted hash
    /// table or EXC_BAD_ACCESS, exactly what the note at the top of this file
    /// warns about.
    static var trailerKeyCache: [String: [String]] = [:]

    private static func cachedTrailerKeys(_ key: String) -> [String]? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return trailerKeyCache[key]
    }

    private static func storeTrailerKeys(_ value: [String], for key: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        // Capped like the id maps: this was the one cache in the file that never
        // evicted, so a long browse accumulated an entry per title viewed.
        capped(&trailerKeyCache, limit: idCacheLimit)
        trailerKeyCache[key] = value
    }

    /// Every YouTube trailer/teaser TMDB lists for a title, best first.
    ///
    /// The callers used to take the top-ranked key and stop there, which made
    /// one geo-restricted video enough to leave a title with no preview at
    /// all — the everyday case when the box leaves the house through a VPN
    /// exit in another country, since YouTube restricts trailers by region
    /// like any other upload. TMDB usually lists several, and the ones behind
    /// the first are often not restricted at all.
    ///
    /// A show's `season` (the one the billboard or Details is about): that
    /// season's trailers first — "Thousand-Year Blood War", not Bleach's 2004
    /// one — then the show's. With `aired` (an episode of it), TMDB's season
    /// is the one airing then: the add-ons number seasons their own way
    /// (Bleach's TYBW is the add-on's 17, TMDB's 2).
    static func trailerKeys(id: String, type: String, season: Int? = nil, aired: Date? = nil) async -> [String] {
        let cacheKey = "\(type):\(id)" + (season.map { "#\($0)" } ?? "")
        if let hit = cachedTrailerKeys(cacheKey) { return hit }
        guard let (tmdbID, isMovie) = await resolveTMDBID(from: id, type: type) else {
            // A failed `/find` is not a miss: caching [] here branded the title
            // trailer-less for the whole session on one transient error — the
            // rule the sibling caches (contentRating/seasonEpisodes/episodeCast)
            // already follow via `lastFindFailed`.
            if !lastFindFailed(id) { storeTrailerKeys([], for: cacheKey) }
            return []
        }
        struct VideosResponse: Decodable {
            struct Video: Decodable {
                let key: String?
                let site: String?
                let type: String?
                let official: Bool?
                let name: String?
                let size: Int?
                let iso_639_1: String?
                let published_at: String?
            }
            let results: [Video]?
        }
        let show = isMovie ? "/movie/\(tmdbID)/videos" : "/tv/\(tmdbID)/videos"
        var tmdbSeason = season
        if !isMovie, season != nil {
            struct Seasons: Decodable {
                struct Season: Decodable { let season_number: Int?; let air_date: String? }
                let seasons: [Season]?
            }
            let day: TimeInterval = 24 * 60 * 60
            let list: Seasons? = try? await cachedGet("/tv/\(tmdbID)", fresh: { _ in day }, keep: 30 * day)
            let seasons = (list?.seasons ?? []).filter { ($0.season_number ?? 0) > 0 }
            if let aired {
                // The last season to start by then (a day's slack for time zones).
                tmdbSeason = seasons
                    .compactMap { s in s.air_date.flatMap(ReleaseDateParser.parse).map { (s.season_number!, $0) } }
                    .filter { $0.1 <= aired.addingTimeInterval(day) }
                    .max { $0.1 < $1.1 }?.0
            } else if !seasons.contains(where: { $0.season_number == season }) {
                tmdbSeason = nil
            }
        }
        let paths = tmdbSeason.map { ["/tv/\(tmdbID)/season/\($0)/videos", show] } ?? [show]
        // A `language` alone returns only that language's videos — often none
        // outside English; ask for it, English and the untagged ones.
        let language = String(preferredLanguage.prefix(2)).lowercased()
        let wanted = language == "en" ? "en,null" : "\(language),en,null"
        var bodies: [VideosResponse?] = []
        for path in paths {
            // On disk for a day (refreshed behind): the billboard's titles
            // are asked at every launch.
            let day: TimeInterval = 24 * 60 * 60
            bodies.append(try? await cachedGet(path, query: [
                "language": preferredLanguage, "include_video_language": wanted,
            ], fresh: { (_: VideosResponse) in day }, keep: 30 * day))
        }
        // Best first, as TMDB's own Play Trailer and then some: a real
        // trailer (not a recap, a clip, a fan edit, a character trailer or a
        // re-release promo under the Trailer label); a Trailer over a Teaser;
        // official; in the user's language, then English; 1080p or more (720p
        // over less); then
        // the newest, the final cut (TMDB's choice). Subtitles burned in
        // (anime's "[Subtitled]") give way to a clean one, the dub, out within
        // 150 days of it; an older clean one is an earlier part's: the newest
        // stays. (Preferring names saying "Official Trailer" took The
        // Odyssey's first cut over its newest, and a 2014 720p over a 1080p.)
        let junk = /\b(recap|clips?|scenes?|featurettes?|behind the scenes|reactions?|fan[ -]?made|fan edit|tv spots?|spots?|reviews?|best reviewed|explained|breakdown|anniversary|blu-?ray|dvd|vhs|collection|fest|screening|special look|sneak peek|livestream|character|visual|commercial|advert|available now)\b/
        let burned = /\[subtitled\]|\b(subtitled|eng(lish)? ?subs?)\b|\[sub\]/
        func rank(_ v: VideosResponse.Video) -> [Int] {
            let name = (v.name ?? "").lowercased()
            let tongue = (v.iso_639_1 ?? "").lowercased()
            return [
                name.contains(junk) ? 1 : 0,
                v.type == "Trailer" ? 0 : 1,
                (v.official ?? false) ? 0 : 1,
                tongue == language ? 0 : tongue == "en" ? 1 : 2,
                (v.size ?? 0) >= 1080 ? 0 : (v.size ?? 0) >= 720 ? 1 : 2,
            ]
        }
        func day(_ v: VideosResponse.Video) -> Date? {
            v.published_at.flatMap { TMDBService.localDay(String($0.prefix(10))) }
        }
        func ranked(_ body: VideosResponse?) -> [String] {
            var list = (body?.results ?? [])
            .filter {
                ($0.site?.caseInsensitiveCompare("YouTube") == .orderedSame)
                    && ["Trailer", "Teaser"].contains($0.type ?? "")
            }
            .map { (video: $0, rank: rank($0)) }
            .sorted { a, b in
                if a.rank != b.rank { return a.rank.lexicographicallyPrecedes(b.rank) }
                return (a.video.published_at ?? "") > (b.video.published_at ?? "")
            }
            func isBurned(_ v: VideosResponse.Video) -> Bool { (v.name ?? "").lowercased().contains(burned) }
            if let first = list.first, isBurned(first.video), let when = day(first.video),
               let clean = list.firstIndex(where: { entry in
                   guard entry.rank == first.rank, !isBurned(entry.video), let other = day(entry.video) else { return false }
                   return abs(other.timeIntervalSince(when)) <= 150 * 24 * 60 * 60
               }) {
                list.insert(list.remove(at: clean), at: 0)
            }
            return list.compactMap { $0.video.key }
        }
        var keys: [String] = []
        for key in bodies.flatMap(ranked) where !keys.contains(key) { keys.append(key) }
        // A failed REQUEST is not a miss — leave it uncached so a flaky
        // network doesn't brand the title trailer-less for the session.
        if !bodies.contains(where: { $0 == nil }) { storeTrailerKeys(keys, for: cacheKey) }
        return keys
    }

    /// The whole episode list for a series, as `MetaVideo`s the detail page
    /// can render directly.
    ///
    /// The LAST RESORT behind the meta add-ons: a catalog-only add-on can hand
    /// out series whose ids no installed meta provider really serves, and the
    /// detail page then had a title, a backdrop, and no way to pick an episode.
    /// TMDB knows the season/episode structure of essentially every series, so
    /// when every add-on comes back without a `videos` array this fills it in.
    ///
    /// Episode ids follow Stremio's `<series id>:<season>:<episode>` shape, so
    /// everything downstream — progress keys, watched state, the stream search
    /// — behaves exactly as it does for a Cinemeta series.
    static func episodes(for seriesID: String, type: String,
                         language: String = preferredLanguage) async -> [MetaVideo] {
        guard let (tmdbID, isMovie) = await resolveTMDBID(from: seriesID, type: type), !isMovie else {
            return []
        }
        struct ShowResponse: Decodable {
            struct SeasonRef: Decodable {
                let season_number: Int?
                let episode_count: Int?
            }
            let seasons: [SeasonRef]?
        }
        guard let show: ShowResponse = try? await get("/tv/\(tmdbID)", query: ["language": language]) else {
            return []
        }
        // Specials (season 0) included — `MetaItem.playbackSeasons` already
        // knows to prefer the numbered seasons and only fall back to 0.
        let numbers = (show.seasons ?? [])
            .compactMap(\.season_number)
            .filter { $0 >= 0 && ($0 > 0 || (show.seasons?.first { $0.season_number == 0 }?.episode_count ?? 0) > 0) }
            .sorted()
        guard !numbers.isEmpty else { return [] }

        struct SeasonResponse: Decodable {
            struct Episode: Decodable {
                let episode_number: Int?
                let name: String?
                let overview: String?
                let air_date: String?
                let still_path: String?
            }
            let episodes: [Episode]?
        }
        var out: [MetaVideo] = []
        // Serial, not concurrent: a long-running show is 20+ season requests
        // and TMDB rate-limits per IP. Capped for the same reason — nobody is
        // scrolling past fifty seasons, and this only ever runs as a fallback.
        for season in numbers.prefix(50) {
            guard let body: SeasonResponse = try? await get(
                "/tv/\(tmdbID)/season/\(season)", query: ["language": language]
            ) else { continue }
            for episode in body.episodes ?? [] {
                guard let number = episode.episode_number else { continue }
                out.append(MetaVideo(
                    id: "\(seriesID):\(season):\(number)",
                    title: episode.name,
                    season: season,
                    episode: number,
                    thumbnail: imageURL(episode.still_path, size: "w300"),
                    overview: episode.overview,
                    released: episode.air_date
                ))
            }
        }
        return out
    }

    /// The parts of a TMDB collection as MetaItems (for the "belongs to" row).
    /// A collection's parts' text-free pictures (`cardScene`), by the
    /// ids `collectionItems` gives them.
    static func collectionScenes(id: Int, language: String = preferredLanguage) async -> [String: String] {
        guard let raw = try? await resolveCollection(id: id, language: language) else { return [:] }
        let pairs = await boundedConcurrentMap(raw, limit: 4) { item -> [String] in
            let id = await imdbID(tmdbID: item.tmdbID, isMovie: true) ?? "tmdb:\(item.tmdbID)"
            return await cardScene(tmdbID: item.tmdbID, isMovie: true).map { [id, $0] } ?? []
        }
        return Dictionary(pairs.filter { $0.count == 2 }.map { ($0[0], $0[1]) }, uniquingKeysWith: { a, _ in a })
    }

    static func collectionItems(id: Int, language: String = preferredLanguage) async -> [MetaItem] {
        guard let raw = try? await resolveCollection(id: id, language: language) else { return [] }
        return await mapToMetaItems(raw)
    }

}
